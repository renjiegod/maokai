import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../cloud/remote.dart';
import '../diagnostics.dart';
import '../emby/emby.dart';
import '../network/global_proxy.dart';
import '../playback/desktop_media_source.dart';
import '../playback/playback_plan.dart';
import '../playback/session_reporter.dart';
import 'local_transcode.dart';
import 'network.dart';
import 'renderer_client.dart';
import 'upnp.dart';

/// What Emby may send to an unknown DLNA renderer. Containers and codecs most
/// TVs from the last decade play natively; everything else becomes an
/// H.264/AAC MPEG-TS stream (not HLS, which few renderers support).
Map<String, Object?> dlnaDeviceProfile({
  bool compatible = false,
  bool localTranscode = false,
  bool maokaiReceiver = false,
  int? bitrate,
}) => {
  'Name': 'Maokai DLNA',
  'MaxStreamingBitrate': localTranscode ? 1000000000 : bitrate ?? 120000000,
  'MaxStaticBitrate': localTranscode ? 1000000000 : bitrate ?? 200000000,
  'SupportedMediaTypes': 'Video',
  'DirectPlayProfiles': compatible
      ? [
          {
            'Type': 'Video',
            'Container': 'mp4,m4v',
            'VideoCodec': 'h264',
            'AudioCodec': 'aac,mp3',
          },
        ]
      : [
          {
            'Type': 'Video',
            'Container': 'mp4,m4v,mkv,mov,ts,m2ts,mpegts,webm,avi',
            'VideoCodec': 'h264,hevc,mpeg2video,vp9,av1',
            'AudioCodec': localTranscode
                ? 'aac,mp3,ac3,eac3,mp2,flac,opus,vorbis,pcm,dts,dca,truehd,alac'
                : maokaiReceiver
                ? 'aac,mp3,ac3,eac3,mp2,flac,opus,vorbis,pcm'
                : 'aac,mp3',
          },
        ],
  // Unknown renderers may decode the video but silently drop surround audio.
  if (!localTranscode && (!maokaiReceiver || compatible))
    'CodecProfiles': [
      {
        'Type': 'VideoAudio',
        'Conditions': [
          {
            'Condition': 'LessThanEqual',
            'Property': 'AudioChannels',
            'Value': '2',
            'IsRequired': false,
          },
        ],
      },
    ],
  'TranscodingProfiles': [
    {
      'Type': 'Video',
      'Context': 'Streaming',
      'Protocol': 'http',
      'Container': 'ts',
      'VideoCodec': 'h264',
      'AudioCodec': 'aac',
      'MaxAudioChannels': '2',
      'BreakOnNonKeyFrames': false,
    },
  ],
  'SubtitleProfiles': [
    for (final format in [
      'srt',
      'subrip',
      'ass',
      'ssa',
      'vtt',
      'pgs',
      'pgssub',
      'dvdsub',
    ])
      {'Format': format, 'Method': localTranscode ? 'Embed' : 'Encode'},
  ],
};

/// Match the default track Emby would play, skipping sidecar tracks which
/// are absent from the file passed to FFmpeg.
int? castAudioTrack(EmbyMediaSource source) {
  final tracks = source.streams
      .where((stream) => stream.type == 'Audio' && !stream.isExternal)
      .toList();
  if (tracks.isEmpty) return null;
  final preferred = tracks.indexWhere(
    (track) => track.index == source.defaultAudioStreamIndex,
  );
  if (preferred >= 0) return preferred;
  final fallback = tracks.indexWhere((track) => track.isDefault);
  return fallback >= 0 ? fallback : 0;
}

enum CastPhase {
  connecting,
  loading,
  playing,
  paused,
  buffering,
  ended,
  stopped,
  error,
}

enum DlnaCastMode { automatic, relay, localTranscode, serverCompatible }

/// Plays Emby titles on a DLNA renderer and keeps Emby informed of progress.
class DlnaCastSession extends ChangeNotifier implements RemotePlayable {
  DlnaCastSession({
    required this.api,
    required this.store,
    required this._account,
    required this.device,
    required EmbyItem item,
    List<EmbyItem> queue = const [],
    this.autoNext = true,
    this.bitrate,
    this._mode = DlnaCastMode.automatic,
    this.findTranscoder = bundledTranscoder,
    this.sealCast,
  }) : item = item,
       queue = queue.any((entry) => entry.id == item.id)
           ? List.unmodifiable(queue)
           : List.unmodifiable([item, ...queue]),
       _client = DlnaRendererClient(device);

  final Future<String?> Function(Map<String, Object?> data)? sealCast;
  final EmbyApi api;
  final EmbyStore store;
  final UpnpDevice device;
  final List<EmbyItem> queue;
  final bool autoNext;
  final int? bitrate;
  final EmbyAccount _account;
  final DlnaRendererClient _client;
  final Future<String?> Function() findTranscoder;

  DlnaCastMode _mode;
  DlnaCastMode get mode => _mode;

  EmbyItem item;
  PlaybackPlan? plan;
  CastPhase phase = CastPhase.connecting;
  AppDiagnostic? error;
  Duration _rendererPosition = Duration.zero;
  Duration _rendererDuration = Duration.zero;
  Duration _offset = Duration.zero;
  int? volume;
  bool _muted = false;
  bool _readingVolume = false;
  int _volumeRevision = 0;
  DateTime? _volumeReadAt;

  int? get effectiveVolume => _muted && volume != null ? 0 : volume;
  bool viaRelay = false;
  bool receiverOffered = false;

  DesktopMediaSource? _relay;
  DlnaLocalTranscode? _encoder;
  SessionReporter? _reporter;
  Timer? _poll;
  Timer? _heartbeat;
  Duration? _pendingSeek;
  DateTime? _loadedAt;
  bool _seenPlaying = false;
  bool _closed = false;
  bool _polling = false;
  int _failures = 0;
  int _generation = 0;
  Duration? _seekHold;
  DateTime? _seekHoldUntil;

  EmbyAccount get account => _account;
  int get index => queue.indexWhere((entry) => entry.id == item.id);
  bool get hasPrevious => index > 0;
  bool get hasNext => index >= 0 && index + 1 < queue.length;
  bool get active => !_closed && phase != CastPhase.stopped;
  bool get transcoding =>
      _encoder != null || plan?.mode == DeliveryMode.transcode;

  Duration get position {
    final hold = _seekHold;
    if (hold != null &&
        _seekHoldUntil != null &&
        DateTime.now().isBefore(_seekHoldUntil!)) {
      return hold;
    }
    return _offset + _rendererPosition;
  }

  Duration get duration {
    final negotiated = fromTicks(
      plan?.source.runTimeTicks ?? item.runtimeTicks,
    );
    if (negotiated > Duration.zero) return negotiated;
    return _offset + _rendererDuration;
  }

  void _update() {
    if (!_closed) notifyListeners();
  }

  /// Starts casting [item], from [start] or the saved resume point.
  Future<void> begin({Duration? start}) async {
    RemotePlayback.instance.attach(this);
    var from = start;
    if (from == null) {
      final server = item.userData.played ? 0 : item.userData.positionTicks;
      from = fromTicks(server);
    }
    unawaited(_fetchVolume());
    await _load(item, from);
  }

  Future<void> _fetchVolume() async {
    if (_readingVolume || _closed) return;
    _readingVolume = true;
    _volumeReadAt = DateTime.now();
    final revision = _volumeRevision;
    try {
      final level = await _client.volume();
      if (level == null || _closed || revision != _volumeRevision) return;
      // Some TVs implement GetVolume but not GetMute.
      final muted = await _client.muted().catchError((Object _) => null);
      if (_closed || revision != _volumeRevision) return;
      volume = level.clamp(0, 100);
      _muted = muted ?? _muted;
      _update();
    } catch (_) {
      // Volume control is optional.
    } finally {
      _readingVolume = false;
    }
  }

  Future<void> _load(
    EmbyItem entry,
    Duration start, {
    bool anchored = false,
  }) async {
    if (_closed) return;
    final generation = ++_generation;
    final id = DiagnosticLog.newId();
    _poll?.cancel();
    _heartbeat?.cancel();
    await _release();
    if (_closed || generation != _generation) return;
    item = entry;
    phase = CastPhase.loading;
    error = null;
    _seenPlaying = false;
    _failures = 0;
    _rendererPosition = Duration.zero;
    _rendererDuration = Duration.zero;
    _pendingSeek = null;
    viaRelay = false;
    receiverOffered = false;
    _seekHold = start;
    _seekHoldUntil = DateTime.now().add(const Duration(seconds: 30));
    _update();
    var stage = 'playback_info';
    final mode = _mode;
    final local = mode == DlnaCastMode.localTranscode;
    try {
      final executable = local ? await findTranscoder() : null;
      if (_closed || generation != _generation) return;
      if (local && executable == null) {
        throw const EmbyException(EmbyErrorKind.server, '当前安装包缺少本机转码器。');
      }
      final compatible = mode == DlnaCastMode.serverCompatible;
      final info = await api.playbackInfo(
        account,
        entry.id,
        deviceProfile: dlnaDeviceProfile(
          compatible: compatible,
          maokaiReceiver: device.isMaokai,
          localTranscode: local,
          bitrate: bitrate,
        ),
        positionTicks: anchored && !local ? toTicks(start) : 0,
        maxStreamingBitrate: local ? null : bitrate,
        directPlayOnly: local,
        forceTranscode: compatible,
        diagnosticId: id,
      );
      if (_closed || generation != _generation) return;
      stage = 'choose_source';
      final negotiated = PlaybackPlan.resolve(
        api: api,
        account: account,
        item: entry,
        info: info,
        bitrate: local ? null : bitrate,
        originalOnly: local,
        forceTranscode: compatible,
        subtitleFormats: const {},
      );
      plan = negotiated;
      final transcoded = local || negotiated.mode == DeliveryMode.transcode;
      // A progressive transcode starts at StartTimeTicks; others are seekable.
      _offset = local || (transcoded && anchored) ? start : Duration.zero;
      _pendingSeek = transcoded ? null : (start > Duration.zero ? start : null);
      if (!local &&
          transcoded &&
          !anchored &&
          start > const Duration(seconds: 5)) {
        // Restart the transcode at the resume point instead of seeking a pipe.
        unawaited(
          api
              .stopEncodings(
                account,
                negotiated.playSessionId,
                diagnosticId: id,
              )
              .catchError((Object _) {}),
        );
        await _load(entry, start, anchored: true);
        return;
      }

      stage = 'stream_url';
      final media = _withExtension(negotiated);
      final route = globalProxy.routeFor(account.route);
      final offerOriginal =
          mode == DlnaCastMode.automatic &&
          sealCast != null &&
          negotiated.mode == DeliveryMode.original &&
          device.isMaokai;
      final relay =
          offerOriginal ||
          local ||
          mode == DlnaCastMode.relay ||
          route.proxy != null ||
          media.scheme == 'https';
      viaRelay = relay;
      final Uri url;
      if (relay) {
        final address = await LanNetwork.relayAddress(device.location.host);
        if (_closed || generation != _generation) return;
        if (address == null) {
          throw const EmbyException(
            EmbyErrorKind.network,
            '找不到与电视处于同一局域网的网络地址。',
          );
        }
        final source = DesktopMediaSource(
          route: route,
          headers: api.mediaHeaders(account, media),
          diagnosticId: id,
          bindAddress: local ? null : InternetAddress.anyIPv4,
          advertisedHost: local ? null : address.address,
          operation: 'DLNA 投屏转发',
        );
        await source.start();
        if (_closed || generation != _generation) {
          await source.close();
          return;
        }
        _relay = source;
        final input = source.expose(media, hls: negotiated.hls);
        if (local) {
          stage = 'local_transcode';
          final encoder = DlnaLocalTranscode(
            executable: executable!,
            input: input,
            startAt: start,
            audioTrack: castAudioTrack(negotiated.source),
            onFailure: (failure) {
              if (_closed || generation != _generation) return;
              _generation++;
              _fail(
                DiagnosticLog.shared.record(
                  id: id,
                  operation: 'DLNA 本机转码',
                  code: 'local_transcode',
                  message: failure.message,
                ),
              );
            },
          );
          url = await encoder.serve(address);
          if (_closed || generation != _generation) {
            await encoder.close();
            return;
          }
          _encoder = encoder;
        } else {
          url = input;
        }
      } else {
        url = _withToken(media);
      }
      if (_closed || generation != _generation) return;

      // For two Maokai devices on the LAN the ordinary URL remains usable
      // even without a shared login. Only the signed-in receiver can open the
      // reference and construct a new URL using its own Emby credentials.
      String? reference;
      if (offerOriginal) {
        reference = await sealCast?.call({
          'udn': device.udn,
          'relay': url.toString(),
          'issued': DateTime.now().millisecondsSinceEpoch,
          'account': account.key,
          'item': entry.id,
          'source': negotiated.source.id,
          'session': negotiated.playSessionId,
        });
        if (_closed || generation != _generation) return;
        receiverOffered = reference != null;
      }
      stage = 'set_uri';
      final metadata = didlVideo(
        id: entry.id,
        title: _title(entry),
        uri: url,
        mimeType: transcoded
            ? 'video/mp2t'
            : videoMimeType(container: negotiated.source.container, uri: media),
        duration: duration > Duration.zero ? duration - _offset : null,
        series: entry.seriesName,
        transcoded: transcoded,
        castReference: reference,
        contentFeatures: local ? localTranscodeFeatures : null,
      );
      try {
        await _client.setUri(url, metadata);
      } on UpnpFault {
        // Some renderers refuse a new URI while another one plays.
        try {
          await _client.stop();
        } catch (_) {}
        await _client.setUri(url, metadata);
      }
      if (_closed || generation != _generation) return;
      stage = 'play';
      await _client.play();
      _reporter = SessionReporter(
        api,
        account,
        entry,
        negotiated,
        diagnosticId: id,
      );
      _loadedAt = DateTime.now();
      _poll = Timer.periodic(
        const Duration(seconds: 1),
        (_) => unawaited(_refresh(generation)),
      );
      _update();
    } catch (failure, stack) {
      if (_closed || generation != _generation) return;
      _fail(
        recordFailure(
          failure,
          stack,
          operation: 'DLNA 投屏',
          message: failure is EmbyException && local
              ? failure.message
              : failure is UpnpFault
              ? '${device.friendlyName} 拒绝播放：$failure'
              : failure is SocketException || failure is TimeoutException
              ? '连接不到 ${device.friendlyName}。请确认它已开机并在同一局域网。'
              : '无法投屏到 ${device.friendlyName}。',
          id: id,
          context: {
            ...account.route.diagnosticContext,
            'stage': stage,
            'delivery': ?plan?.mode.name,
            'relay': viaRelay,
            'castMode': mode.name,
          },
        ),
      );
    }
  }

  String _title(EmbyItem entry) {
    final season = entry.seasonNumber;
    final episode = entry.episodeNumber;
    if (entry.seriesName == null || season == null || episode == null) {
      return entry.name;
    }
    return '${entry.seriesName} S${season.toString().padLeft(2, '0')}'
        'E${episode.toString().padLeft(2, '0')} ${entry.name}';
  }

  /// Renderers guess the format from the URL; `stream` becomes `stream.mkv`.
  Uri _withExtension(PlaybackPlan plan) {
    final url = plan.url;
    final container = plan.source.container?.split(',').first.toLowerCase();
    final segments = [...url.pathSegments];
    if (plan.mode != DeliveryMode.original ||
        container == null ||
        container.isEmpty ||
        segments.isEmpty ||
        segments.last.toLowerCase() != 'stream') {
      return url;
    }
    segments[segments.length - 1] = 'stream.$container';
    return url.replace(pathSegments: segments);
  }

  Uri _withToken(Uri url) {
    final query = Map<String, String>.of(url.queryParameters);
    final hasToken = query.keys.any((key) => key.toLowerCase() == 'api_key');
    if (!hasToken) query['api_key'] = account.token;
    return url.replace(queryParameters: query);
  }

  Future<void> _refresh(int generation) async {
    if (_polling || _closed || generation != _generation) return;
    _polling = true;
    try {
      final state = await _client.transportState();
      final info = await _client.positionInfo();
      if (_closed || generation != _generation) return;
      _failures = 0;
      if (volume != null &&
          DateTime.now().difference(_volumeReadAt!) >=
              const Duration(seconds: 5)) {
        unawaited(_fetchVolume());
      }
      _rendererPosition = info.position;
      if (info.duration != null && info.duration! > Duration.zero) {
        _rendererDuration = info.duration!;
      }
      final before = phase;
      switch (state) {
        case RendererTransport.playing:
          phase = CastPhase.playing;
        case RendererTransport.paused:
          phase = CastPhase.paused;
        case RendererTransport.transitioning:
          phase = CastPhase.buffering;
        case RendererTransport.stopped || RendererTransport.noMedia:
          if (!_seenPlaying) {
            final waited = DateTime.now().difference(_loadedAt!);
            if (waited > const Duration(seconds: 40)) {
              _fail(
                DiagnosticLog.shared.record(
                  operation: 'DLNA 投屏',
                  code: 'startup_timeout',
                  message: '${device.friendlyName} 没有开始播放。可以开启「兼容模式」后重试。',
                  context: {'delivery': ?plan?.mode.name, 'relay': viaRelay},
                ),
              );
              return;
            }
            phase = CastPhase.loading;
          } else {
            _finish();
            return;
          }
      }
      if (phase == CastPhase.playing || phase == CastPhase.paused) {
        if (!_seenPlaying) {
          _seenPlaying = true;
          _reporter?.start(_payload());
          _heartbeat = Timer.periodic(const Duration(seconds: 10), (_) {
            if (phase == CastPhase.playing) _report('TimeUpdate');
          });
        } else if (before == CastPhase.playing && phase == CastPhase.paused) {
          _report('Pause');
        } else if (before == CastPhase.paused && phase == CastPhase.playing) {
          _report('Unpause');
        }
        final seek = _pendingSeek;
        if (seek != null && phase == CastPhase.playing) {
          _pendingSeek = null;
          try {
            await _client.seek(seek);
            _seekHoldUntil = DateTime.now().add(const Duration(seconds: 4));
          } catch (_) {
            _seekHold = null;
          }
        } else if (_pendingSeek == null &&
            _seekHold != null &&
            ((_offset + _rendererPosition) - _seekHold!).abs() <
                const Duration(seconds: 3)) {
          _seekHold = null;
        } else if (_pendingSeek == null &&
            _seekHoldUntil != null &&
            DateTime.now().isAfter(_seekHoldUntil!)) {
          _seekHold = null;
        }
      }
      _update();
    } catch (failure) {
      if (_closed || generation != _generation) return;
      if (++_failures >= 6) {
        _fail(
          DiagnosticLog.shared.record(
            operation: 'DLNA 投屏',
            code: 'network',
            message: '与 ${device.friendlyName} 的连接中断。',
            cause: failure,
          ),
        );
      }
    } finally {
      _polling = false;
    }
  }

  void _finish() {
    final total = duration;
    final watched = _offset + _rendererPosition;
    final nearEnd =
        total > Duration.zero && watched >= total - const Duration(seconds: 40);
    _poll?.cancel();
    _heartbeat?.cancel();
    if (nearEnd) {
      phase = CastPhase.ended;
      unawaited(_release(finished: true));
      if (autoNext && hasNext) {
        unawaited(_load(queue[index + 1], Duration.zero));
        return;
      }
    } else {
      // Stopped from the TV's own remote.
      phase = CastPhase.stopped;
      unawaited(_release());
      RemotePlayback.instance.detach(this);
    }
    _update();
  }

  void _fail(AppDiagnostic failure) {
    _poll?.cancel();
    _heartbeat?.cancel();
    error = failure;
    phase = CastPhase.error;
    _update();
    if (_mode == DlnaCastMode.localTranscode) unawaited(_release());
  }

  Map<String, Object?> _payload() {
    final reporter = _reporter!;
    return {
      ...reporter.payload(
        position: position,
        paused: phase != CastPhase.playing,
        canSeek: true,
        speed: 1,
      ),
      'PlayMethod': plan?.mode.playMethod ?? 'DirectStream',
    };
  }

  void _report(String event) {
    final reporter = _reporter;
    if (reporter == null || !_seenPlaying) return;
    reporter.progress(_payload(), event);
    unawaited(
      store
          .saveResumePoint(account, item.id, toTicks(position))
          .catchError((Object _) {}),
    );
  }

  Future<void> _release({bool finished = false}) async {
    final reporter = _reporter;
    _reporter = null;
    final relay = _relay;
    _relay = null;
    final encoder = _encoder;
    _encoder = null;
    if (reporter != null) {
      final ticks = finished ? 0 : toTicks(position);
      if (_seenPlaying) {
        unawaited(
          store
              .saveResumePoint(account, reporter.item.id, ticks)
              .catchError((Object _) {}),
        );
      }
      unawaited(
        reporter
            .stop({
              ...reporter.payload(
                position: finished ? duration : position,
                paused: true,
                canSeek: true,
                speed: 1,
              ),
            }, timeout: const Duration(seconds: 3))
            .catchError((Object _) {}),
      );
    }
    if (encoder != null) await encoder.close();
    if (relay != null && encoder != null) {
      await relay.close();
    } else if (relay != null) {
      // Give the renderer a moment to finish reading before closing the relay.
      unawaited(
        Future<void>.delayed(const Duration(seconds: 2))
            .then((_) => relay.close()),
      );
    }
  }

  Future<void> _command(
    String operation,
    Future<void> Function() action,
  ) async {
    try {
      await action();
    } catch (failure, stack) {
      final diagnostic = recordFailure(
        failure,
        stack,
        operation: operation,
        message: '${device.friendlyName} 未能完成操作：$failure',
      );
      throw RemoteFailure(diagnostic.message);
    }
  }

  // ---- controls ----

  @override
  Listenable get changes => this;

  @override
  RemoteState get remoteState {
    final season = item.seasonNumber;
    final episode = item.episodeNumber;
    final subtitle = [
      device.friendlyName,
      ?item.seriesName,
      if (season != null && episode != null)
        'S${season.toString().padLeft(2, '0')}E${episode.toString().padLeft(2, '0')}',
    ].join(' · ');
    return RemoteState(
      status: switch (phase) {
        CastPhase.connecting || CastPhase.loading => RemoteStatus.loading,
        CastPhase.playing => RemoteStatus.playing,
        CastPhase.paused => RemoteStatus.paused,
        CastPhase.buffering => RemoteStatus.buffering,
        CastPhase.ended => RemoteStatus.ended,
        CastPhase.stopped => RemoteStatus.idle,
        CastPhase.error => RemoteStatus.error,
      },
      serverId: account.serverId,
      itemId: item.id,
      title: item.name,
      subtitle: subtitle,
      position: position,
      duration: duration,
      hasPrevious: hasPrevious,
      hasNext: hasNext,
      volume: effectiveVolume,
    );
  }

  @override
  Future<void> toggle() => phase == CastPhase.playing ? pause() : play();

  @override
  Future<void> play() async {
    if (phase == CastPhase.ended || phase == CastPhase.error) {
      await retry();
      return;
    }
    await _command('DLNA 继续播放', _client.play);
    phase = CastPhase.playing;
    _update();
  }

  @override
  Future<void> pause() async {
    await _command('DLNA 暂停', _client.pause);
    phase = CastPhase.paused;
    _update();
  }

  @override
  Future<void> seek(Duration target) async {
    if (plan == null) return;
    final bound = duration;
    if (target < Duration.zero) target = Duration.zero;
    if (bound > Duration.zero && target > bound) target = bound;
    _seekHold = target;
    _seekHoldUntil = DateTime.now().add(const Duration(seconds: 6));
    _update();
    if (transcoding) {
      // A progressive transcode cannot seek; restart it at the new point.
      await _load(item, target, anchored: true);
      return;
    }
    await _command('DLNA 跳转进度', () => _client.seek(target));
    _report('TimeUpdate');
  }

  @override
  Future<void> setVolume(int value) async {
    final level = value.clamp(0, 100);
    final revision = ++_volumeRevision;
    await _command('DLNA 调整音量', () async {
      await _client.setVolume(level);
      // SetVolume and SetMute are independent on many TVs. Never unmute
      // on connection, only after the user explicitly raises the volume.
      if (_muted && level > 0 && !_closed && revision == _volumeRevision) {
        await _client.setMuted(false);
      }
    });
    if (_closed || revision != _volumeRevision) return;
    _volumeRevision++;
    volume = level;
    _muted = false;
    _update();
  }

  Future<void> retry() =>
      _load(item, position == Duration.zero ? Duration.zero : position);

  Future<void> setMode(DlnaCastMode value) async {
    if (_mode == value) return;
    _mode = value;
    await _load(item, position);
  }

  @override
  Future<void> next() async {
    if (!hasNext) throw const RemoteFailure('已经是最后一集。');
    final entry = queue[index + 1];
    await _load(entry, fromTicks(entry.userData.positionTicks));
  }

  @override
  Future<void> previous() async {
    if (!hasPrevious) throw const RemoteFailure('已经是第一集。');
    final entry = queue[index - 1];
    await _load(entry, fromTicks(entry.userData.positionTicks));
  }

  /// Stops the renderer and ends the session.
  @override
  Future<void> stop() async {
    if (_closed) return;
    _generation++;
    _poll?.cancel();
    _heartbeat?.cancel();
    phase = CastPhase.stopped;
    _update();
    try {
      await _client.stop().timeout(const Duration(seconds: 4));
    } catch (_) {
      // The TV may already be off.
    }
    await _release();
    RemotePlayback.instance.detach(this);
  }

  @override
  void dispose() {
    _closed = true;
    _poll?.cancel();
    _heartbeat?.cancel();
    RemotePlayback.instance.detach(this);
    unawaited(_release());
    _client.close();
    super.dispose();
  }
}

/// The DLNA cast that keeps running while the user browses elsewhere.
class DlnaCasting extends ChangeNotifier {
  DlnaCasting._();

  static final instance = DlnaCasting._();

  DlnaCastSession? _session;

  DlnaCastSession? get session => _session;

  Future<DlnaCastSession> start(
    DlnaCastSession session, {
    Duration? start,
  }) async {
    final previous = _session;
    _session = session;
    session.addListener(notifyListeners);
    notifyListeners();
    if (previous != null) {
      previous.removeListener(notifyListeners);
      if (previous.device.udn != session.device.udn) {
        await previous.stop();
      }
      previous.dispose();
    }
    unawaited(session.begin(start: start));
    return session;
  }

  Future<void> end() async {
    final session = _session;
    if (session == null) return;
    _session = null;
    session.removeListener(notifyListeners);
    notifyListeners();
    await session.stop();
    session.dispose();
  }
}
