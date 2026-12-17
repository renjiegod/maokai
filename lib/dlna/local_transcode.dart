import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:uuid/uuid.dart';

import '../emby/emby.dart';

const _channel = MethodChannel('maokai/dlna');

Future<String?> bundledTranscoder() async {
  final executable = p.dirname(Platform.resolvedExecutable);
  final String? path;
  if (Platform.isAndroid) {
    path = await _channel.invokeMethod<String>('transcoderPath');
  } else if (Platform.isMacOS) {
    path = p.join(p.dirname(executable), 'Helpers', 'ffmpeg');
  } else if (Platform.isWindows) {
    path = p.join(executable, 'ffmpeg.exe');
  } else {
    return null;
  }
  return path != null && await File(path).exists() ? path : null;
}

const localTranscodeFeatures =
    'DLNA.ORG_OP=00;DLNA.ORG_CI=1;DLNA.ORG_FLAGS=01700000000000000000000000000000';

/// Gives the renderer a LAN HTTP URL. FFmpeg reads from the app's loopback
/// relay so the source stays on the selected route with normal authentication.
class DlnaLocalTranscode {
  DlnaLocalTranscode({
    required this.executable,
    required this.input,
    required this.startAt,
    this.audioTrack,
    required this.onFailure,
  });

  final String executable;
  final Uri input;
  final Duration startAt;

  /// Zero-based position among embedded audio tracks, not all file streams.
  final int? audioTrack;
  final void Function(EmbyException) onFailure;
  final _path = '/${const Uuid().v4()}/stream.ts';
  HttpServer? _server;
  bool _closed = false;
  // Some TVs probe a URL with GET, then reopen it to play. Each GET needs its
  // own stream beginning, but the number of concurrent encoders is bounded.
  final _processes = <Process>{};
  int _readers = 0;

  Future<Uri> serve(InternetAddress address) async {
    final server = await HttpServer.bind(address, 0);
    _server = server;
    server.listen((request) => unawaited(_serve(request)));
    return Uri(
      scheme: 'http',
      host: address.address,
      port: server.port,
      path: _path,
    );
  }

  Future<void> _serve(HttpRequest request) async {
    final response = request.response;
    if (request.uri.path != _path || _closed) {
      response.statusCode = HttpStatus.notFound;
      await response.close();
      return;
    }
    if (request.method != 'GET' && request.method != 'HEAD') {
      response.statusCode = HttpStatus.methodNotAllowed;
      await response.close();
      return;
    }
    response.headers
      ..contentType = ContentType('video', 'mp2t')
      ..set(HttpHeaders.cacheControlHeader, 'no-store')
      ..set('contentFeatures.dlna.org', localTranscodeFeatures)
      ..set('transferMode.dlna.org', 'Streaming');
    if (request.method == 'HEAD') {
      await response.close();
      return;
    }
    if (_readers >= 2) {
      response.statusCode = HttpStatus.serviceUnavailable;
      await response.close();
      return;
    }

    _readers++;
    Process? process;
    StreamIterator<List<int>>? output;
    bool wroteData = false;
    Timer? startup;
    EmbyException? failure;
    // Consume errors from the sink's separate completion future as well as
    // addStream/close when a TV drops the connection.
    unawaited(response.done.then<void>((_) {}, onError: (Object _) {}));
    try {
      final encoder = process = await Process.start(
        executable,
        [
          '-nostdin',
          '-hide_banner',
          '-loglevel',
          'error',
          '-protocol_whitelist',
          'http,tcp',
          '-rw_timeout',
          '15000000',
          // Even -ss 0 triggers a seek to the index on some Matroska files.
          // A continuous HTTP stream cannot serve that range.
          if (startAt > Duration.zero) ...[
            '-ss',
            (startAt.inMicroseconds / 1000000).toStringAsFixed(6),
          ],
          '-i',
          input.toString(),
          '-map',
          '0:V:0',
          '-map',
          audioTrack == null ? '0:a:0?' : '0:a:$audioTrack',
          '-sn',
          '-dn',
          '-vf',
          'scale=min(iw\\,1280):min(ih\\,720):'
              'force_original_aspect_ratio=decrease:force_divisible_by=2',
          '-fpsmax',
          '30',
          '-pix_fmt',
          'yuv420p',
          '-c:v',
          'libopenh264',
          '-threads:v',
          '4',
          '-b:v',
          '3000k',
          '-g',
          '60',
          '-c:a',
          'aac',
          '-ac',
          '2',
          '-ar',
          '48000',
          '-b:a',
          '160k',
          '-f',
          'mpegts',
          '-muxdelay',
          '0',
          'pipe:1',
        ],
        environment: {'no_proxy': '127.0.0.1', 'NO_PROXY': '127.0.0.1'},
      );
      if (_closed) {
        encoder.kill(ProcessSignal.sigkill);
        return;
      }
      _processes.add(encoder);
      unawaited(
        encoder.stdin.close().then<void>((_) {}, onError: (Object _) {}),
      );
      // Native errors may echo a URL. Keep them out of persisted diagnostics.
      unawaited(encoder.stderr.drain<void>());
      startup = Timer(const Duration(seconds: 25), () {
        encoder.kill(ProcessSignal.sigkill);
      });
      final chunks = output = StreamIterator(encoder.stdout);
      if (!await chunks.moveNext()) {
        throw const EmbyException(EmbyErrorKind.server, '本机转码未能读取或编码这段视频。');
      }
      wroteData = true;
      startup.cancel();
      await response.addStream(_remaining(chunks));
      final code = await encoder.exitCode;
      if (code != 0) {
        throw const EmbyException(EmbyErrorKind.server, '本机转码未能读取或编码这段视频。');
      }
    } catch (error) {
      if (!_closed && error is! SocketException && error is! HttpException) {
        if (!wroteData) response.statusCode = HttpStatus.badGateway;
        failure = error is EmbyException
            ? error
            : const EmbyException(EmbyErrorKind.server, '无法运行本机转码器。');
      }
    } finally {
      startup?.cancel();
      if (process != null) {
        _processes.remove(process);
        process.kill(ProcessSignal.sigkill);
      }
      await output?.cancel();
      _readers--;
      try {
        await response.close();
      } catch (_) {
        // Disconnects from a renderer probe or a stopped cast are expected.
      }
      if (!_closed && _readers == 0 && failure != null) onFailure(failure);
    }
  }

  Stream<List<int>> _remaining(StreamIterator<List<int>> chunks) async* {
    do {
      yield chunks.current;
    } while (await chunks.moveNext());
  }

  Future<void> close() async {
    _closed = true;
    for (final process in _processes) {
      process.kill(ProcessSignal.sigkill);
    }
    await _server?.close(force: true);
  }
}
