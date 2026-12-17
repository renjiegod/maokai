import '../emby/uhd.dart';

/// One relay request. Retain only categories and counters, never headers,
/// query strings, raw Range values or the path of the video.
class UhdRequestTrace {
  UhdRequestTrace(this.number, String? range)
    : rangeKind = switch (range) {
        null => 'full',
        _ when range.startsWith('bytes=0-') => 'start',
        _ when RegExp(r'^bytes=[1-9][0-9]*-').hasMatch(range) => 'offset',
        _ => 'other',
      };

  final int number;
  final String rangeKind;
  final _timer = Stopwatch()..start();
  String _gateway = 'origin';
  int _redirects = 0;
  UhdVideoAuth? _decision;
  String _step = 'connect';
  bool _hasData = false;

  void hop(Uri origin, Uri target, int redirects, UhdVideoAuth? decision) {
    _gateway = decision == null ? 'origin' : uhdGatewayKind(origin, target);
    _redirects = redirects;
    _decision = decision;
    _step = 'connect';
  }

  void requesting() => _step = 'headers';
  void responding() => _step = 'body';

  // Called once per non-empty response, even if a seek cancels it early.
  Stream<List<int>> observe(
    Stream<List<int>> input,
    void Function() firstData,
  ) {
    return input.map((chunk) {
      if (!_hasData && chunk.isNotEmpty) {
        _hasData = true;
        firstData();
      }
      return chunk;
    });
  }

  Map<String, Object> details(int readsWithData) => {
    'mediaRequest': number,
    'rangeKind': rangeKind,
    'readsWithData': readsWithData,
    'receivedData': _hasData,
    'requestMs': _timer.elapsedMilliseconds,
    'requestStep': _step,
    'redirects': _redirects,
    'gateway': _gateway,
    if (_decision != null) ...{
      'authDecision': _decision!.name,
      'videoAuth': _step == 'connect'
          ? 'not_sent'
          : _decision == UhdVideoAuth.verified
          ? 'header'
          : 'anonymous',
    },
  };
}
