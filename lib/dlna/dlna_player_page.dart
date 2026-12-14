import 'package:material_ui/material_ui.dart';

import '../emby/emby.dart';
import '../playback/engine_factory.dart';
import '../playback/player_engine.dart';
import '../playback/player_extras.dart';
import '../playback/player_page.dart';
import '../subtitles/subtitle_style.dart';
import '../ui/app_controller.dart';
import 'dlna_receiver_session.dart';
import 'receiver_source.dart';
import 'renderer_service.dart';

export 'dlna_receiver_session.dart' show DlnaReceiverSession;

/// Plays what a DLNA controller (a phone app, another player) cast here,
/// reusing the full [PlayerPage] controls and features.
class DlnaPlayerPage extends StatefulWidget {
  const DlnaPlayerPage({
    super.key,
    required this.media,
    this.controller,
    this.openCast,
    this.television = false,
    this.engine,
    this.engines,
    this.extras,
    this.subtitleStyle,
    this.service,
  });

  final DlnaMedia media;
  final AppController? controller;
  final OpenCastReference? openCast;
  final bool television;
  final PlayerEngine? engine;
  final PlayerEngines? engines;
  final PlayerExtras? extras;

  /// How subtitles in the cast video look; the app's style if null.
  final SubtitleStyleStore? subtitleStyle;
  final DlnaRendererService? service;

  @override
  State<DlnaPlayerPage> createState() => _DlnaPlayerPageState();
}

class _DlnaPlayerPageState extends State<DlnaPlayerPage> {
  late final AppController _controller;
  late final DlnaReceiverSession _session;
  PlayerExtras? _extras;

  @override
  void initState() {
    super.initState();
    final owned = widget.controller == null
        ? AppController(EmbyApi(), _NoopEmbyStore())
        : null;
    _controller = widget.controller ?? owned!;
    _session = DlnaReceiverSession(
      widget.media,
      service: widget.service,
      ownedController: owned,
      controller: widget.controller,
      openCast: widget.openCast,
    );
    _extras = widget.extras ?? _withSubtitleStyle(widget.subtitleStyle);
  }

  PlayerExtras? _withSubtitleStyle(SubtitleStyleStore? style) {
    if (style == null) return null;
    final shared = PlayerExtras.shared;
    return PlayerExtras(
      danmaku: shared.danmaku,
      subtitleSettings: shared.subtitleSettings,
      subtitleStyle: style,
      library: shared.library,
      web: shared.web,
      subtitleProviders: shared.subtitleProviders,
      autoDelay: shared.autoDelay,
      anime4k: shared.anime4k,
    );
  }

  @override
  Widget build(BuildContext context) => PlayerPage(
    controller: _controller,
    account: _session.account,
    item: _session.currentItem,
    autoplay: false,
    resume: false,
    startPosition: Duration.zero,
    engine: widget.engine,
    engines: widget.engines,
    direct: _session.direct,
    extras: _extras,
    television: widget.television,
    dlna: _session,
  );
}

class _NoopEmbyStore implements EmbyStore {
  @override
  dynamic noSuchMethod(Invocation invocation) => Future<void>.value();
}
