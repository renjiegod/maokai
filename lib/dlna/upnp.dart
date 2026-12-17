import 'package:xml/xml.dart';

/// UPnP/DLNA protocol pieces that do not touch the network: SSDP messages,
/// SOAP envelopes, device descriptions, DIDL-Lite metadata and time values.

const ssdpGroup = '239.255.255.250';
const ssdpPort = 1900;

const mediaRendererType = 'urn:schemas-upnp-org:device:MediaRenderer:1';
const avTransportType = 'urn:schemas-upnp-org:service:AVTransport:1';
const renderingControlType = 'urn:schemas-upnp-org:service:RenderingControl:1';
const connectionManagerType =
    'urn:schemas-upnp-org:service:ConnectionManager:1';

String xmlEscape(String value) => value
    .replaceAll('&', '&amp;')
    .replaceAll('<', '&lt;')
    .replaceAll('>', '&gt;')
    .replaceAll('"', '&quot;')
    .replaceAll("'", '&apos;');

/// Formats a UPnP time value (`H+:MM:SS`).
String formatUpnpTime(Duration value) {
  if (value.isNegative) value = Duration.zero;
  final hours = value.inHours;
  final minutes = value.inMinutes.remainder(60).toString().padLeft(2, '0');
  final seconds = value.inSeconds.remainder(60).toString().padLeft(2, '0');
  return '$hours:$minutes:$seconds';
}

/// Parses `H+:MM:SS[.F+]` or `H+:MM:SS.F0/F1`. Returns null for
/// `NOT_IMPLEMENTED` and malformed values.
Duration? parseUpnpTime(String? value) {
  final text = value?.trim();
  if (text == null || text.isEmpty) return null;
  final match = RegExp(r'^\+?(\d+):(\d{1,2}):(\d{1,2})(?:\.(\d+)(?:/(\d+))?)?$')
      .firstMatch(text);
  if (match == null) return null;
  final hours = int.parse(match[1]!);
  final minutes = int.parse(match[2]!);
  final seconds = int.parse(match[3]!);
  var millis = 0;
  final fraction = match[4];
  if (fraction != null) {
    final divisor = match[5];
    if (divisor != null) {
      final d = int.parse(divisor);
      if (d > 0) millis = (int.parse(fraction) * 1000 / d).round();
    } else {
      millis = (double.parse('0.$fraction') * 1000).round();
    }
  }
  return Duration(
    hours: hours,
    minutes: minutes,
    seconds: seconds,
    milliseconds: millis,
  );
}

// ---- SSDP ----

class SsdpMessage {
  const SsdpMessage(this.startLine, this.headers);

  /// `M-SEARCH * HTTP/1.1`, `NOTIFY * HTTP/1.1` or `HTTP/1.1 200 OK`.
  final String startLine;

  /// Header names in upper case.
  final Map<String, String> headers;

  bool get isSearch => startLine.toUpperCase().startsWith('M-SEARCH');
  bool get isNotify => startLine.toUpperCase().startsWith('NOTIFY');
  bool get isResponse => startLine.toUpperCase().startsWith('HTTP/');

  String? operator [](String name) => headers[name.toUpperCase()];

  static SsdpMessage? parse(String text) {
    final lines = text.split(RegExp(r'\r?\n'));
    if (lines.isEmpty || lines.first.trim().isEmpty) return null;
    final headers = <String, String>{};
    for (final line in lines.skip(1)) {
      final colon = line.indexOf(':');
      if (colon <= 0) continue;
      headers[line.substring(0, colon).trim().toUpperCase()] = line
          .substring(colon + 1)
          .trim();
    }
    return SsdpMessage(lines.first.trim(), headers);
  }
}

String ssdpSearch(String target, {int mx = 2}) =>
    'M-SEARCH * HTTP/1.1\r\n'
    'HOST: $ssdpGroup:$ssdpPort\r\n'
    'MAN: "ssdp:discover"\r\n'
    'MX: $mx\r\n'
    'ST: $target\r\n'
    'USER-AGENT: Maokai/1.0 UPnP/1.0 DLNADOC/1.50\r\n'
    '\r\n';

String ssdpSearchResponse({
  required String target,
  required String usn,
  required Uri location,
  required String server,
  int maxAge = 1800,
}) =>
    'HTTP/1.1 200 OK\r\n'
    'CACHE-CONTROL: max-age=$maxAge\r\n'
    'EXT:\r\n'
    'LOCATION: $location\r\n'
    'SERVER: $server\r\n'
    'ST: $target\r\n'
    'USN: $usn\r\n'
    'BOOTID.UPNP.ORG: 1\r\n'
    'CONFIGID.UPNP.ORG: 1\r\n'
    '\r\n';

String ssdpNotify({
  required String target,
  required String usn,
  required bool alive,
  Uri? location,
  String? server,
  int maxAge = 1800,
}) {
  final buffer = StringBuffer()
    ..write('NOTIFY * HTTP/1.1\r\n')
    ..write('HOST: $ssdpGroup:$ssdpPort\r\n')
    ..write('NT: $target\r\n')
    ..write('NTS: ${alive ? 'ssdp:alive' : 'ssdp:byebye'}\r\n')
    ..write('USN: $usn\r\n');
  if (alive) {
    buffer
      ..write('CACHE-CONTROL: max-age=$maxAge\r\n')
      ..write('LOCATION: $location\r\n')
      ..write('SERVER: $server\r\n');
  }
  buffer
    ..write('BOOTID.UPNP.ORG: 1\r\n')
    ..write('CONFIGID.UPNP.ORG: 1\r\n')
    ..write('\r\n');
  return buffer.toString();
}

// ---- device descriptions ----

class UpnpService {
  const UpnpService({
    required this.type,
    required this.controlUrl,
    required this.eventUrl,
  });

  final String type;
  final Uri controlUrl;
  final Uri? eventUrl;
}

class UpnpDevice {
  const UpnpDevice({
    required this.location,
    required this.udn,
    required this.deviceType,
    required this.friendlyName,
    required this.services,
    this.manufacturer,
    this.modelName,
  });

  final Uri location;
  final String udn;
  final String deviceType;
  final String friendlyName;
  final String? manufacturer;
  final String? modelName;
  final List<UpnpService> services;

  UpnpService? service(String typePrefix) {
    final prefix = typePrefix.replaceFirst(RegExp(r':\d+$'), ':');
    return services.where((s) => s.type.startsWith(prefix)).firstOrNull;
  }

  bool get isRenderer => service(avTransportType) != null;
  bool get isMaokai => manufacturer == 'Maokai' && modelName == 'Maokai';
}

String? _childText(XmlElement parent, String name) {
  final child = parent.childElements
      .where((e) => e.localName == name)
      .firstOrNull;
  final text = child?.innerText.trim();
  return text == null || text.isEmpty ? null : text;
}

Iterable<XmlElement> _children(XmlElement parent, String name) =>
    parent.childElements.where((e) => e.localName == name);

/// Parses a UPnP device description and returns the first device (root or
/// embedded) that offers AVTransport, or the root device otherwise.
UpnpDevice parseDeviceDescription(String xml, Uri location) {
  final document = XmlDocument.parse(xml);
  final root = document.rootElement;
  final base = Uri.tryParse(_childText(root, 'URLBase') ?? '') ?? location;
  final resolveBase = base.hasScheme ? base : location;

  Uri resolve(String path) => resolveBase.resolve(path);

  UpnpDevice read(XmlElement device) {
    final services = <UpnpService>[];
    for (final list in _children(device, 'serviceList')) {
      for (final service in _children(list, 'service')) {
        final type = _childText(service, 'serviceType');
        final control = _childText(service, 'controlURL');
        if (type == null || control == null) continue;
        final event = _childText(service, 'eventSubURL');
        services.add(
          UpnpService(
            type: type,
            controlUrl: resolve(control),
            eventUrl: event == null ? null : resolve(event),
          ),
        );
      }
    }
    return UpnpDevice(
      location: location,
      udn: _childText(device, 'UDN') ?? location.toString(),
      deviceType: _childText(device, 'deviceType') ?? '',
      friendlyName: _childText(device, 'friendlyName') ?? location.host,
      manufacturer: _childText(device, 'manufacturer'),
      modelName: _childText(device, 'modelName'),
      services: services,
    );
  }

  final top = _children(root, 'device').firstOrNull;
  if (top == null) {
    throw const FormatException('UPnP 设备描述缺少 device 节点。');
  }
  final all = <XmlElement>[];
  void walk(XmlElement device) {
    all.add(device);
    for (final list in _children(device, 'deviceList')) {
      _children(list, 'device').forEach(walk);
    }
  }

  walk(top);
  for (final device in all) {
    final parsed = read(device);
    if (parsed.isRenderer) return parsed;
  }
  return read(top);
}

// ---- SOAP ----

String soapEnvelope(
  String serviceType,
  String action,
  Map<String, String> arguments, {
  bool response = false,
}) {
  final name = response ? '${action}Response' : action;
  final body = StringBuffer();
  arguments.forEach((key, value) {
    body.write('<$key>${xmlEscape(value)}</$key>');
  });
  return '<?xml version="1.0" encoding="utf-8"?>'
      '<s:Envelope xmlns:s="http://schemas.xmlsoap.org/soap/envelope/" '
      's:encodingStyle="http://schemas.xmlsoap.org/soap/encoding/">'
      '<s:Body><u:$name xmlns:u="$serviceType">$body</u:$name></s:Body>'
      '</s:Envelope>';
}

String soapFault(int code, String description) =>
    '<?xml version="1.0" encoding="utf-8"?>'
    '<s:Envelope xmlns:s="http://schemas.xmlsoap.org/soap/envelope/" '
    's:encodingStyle="http://schemas.xmlsoap.org/soap/encoding/">'
    '<s:Body><s:Fault><faultcode>s:Client</faultcode>'
    '<faultstring>UPnPError</faultstring><detail>'
    '<UPnPError xmlns="urn:schemas-upnp-org:control-1-0">'
    '<errorCode>$code</errorCode>'
    '<errorDescription>${xmlEscape(description)}</errorDescription>'
    '</UPnPError></detail></s:Fault></s:Body></s:Envelope>';

class SoapCall {
  const SoapCall(this.action, this.arguments);

  final String action;
  final Map<String, String> arguments;

  String? operator [](String name) => arguments[name];

  /// Parses a SOAP request or response body. For responses the action name
  /// keeps its `Response` suffix.
  static SoapCall parse(String xml) {
    final document = XmlDocument.parse(xml);
    final body = document.descendantElements
        .where((e) => e.localName == 'Body')
        .firstOrNull;
    final call = body?.childElements.firstOrNull;
    if (call == null) throw const FormatException('SOAP 消息缺少 Body。');
    if (call.localName == 'Fault') {
      final code = call.descendantElements
          .where((e) => e.localName == 'errorCode')
          .firstOrNull
          ?.innerText;
      final description = call.descendantElements
          .where((e) => e.localName == 'errorDescription')
          .firstOrNull
          ?.innerText;
      throw UpnpFault(int.tryParse(code?.trim() ?? '') ?? 0, description);
    }
    return SoapCall(call.localName, {
      for (final argument in call.childElements)
        argument.localName: argument.innerText,
    });
  }
}

class UpnpFault implements Exception {
  const UpnpFault(this.code, [this.description]);

  final int code;
  final String? description;

  @override
  String toString() =>
      'UPnP 错误 $code${description == null ? '' : '：$description'}';
}

// ---- DIDL-Lite ----

class DidlItem {
  const DidlItem({
    this.title,
    this.creator,
    this.mimeType,
    this.protocolInfo,
    this.uri,
    this.duration,
    this.albumArt,
    this.upnpClass,
    this.castReference,
  });

  final String? title;
  final String? creator;
  final String? mimeType;
  final String? protocolInfo;
  final Uri? uri;
  final Duration? duration;
  final Uri? albumArt;
  final String? upnpClass;
  final String? castReference;

  bool get isVideo =>
      (upnpClass?.contains('videoItem') ?? false) ||
      (mimeType?.startsWith('video/') ?? false);
  bool get isAudio =>
      (upnpClass?.contains('audioItem') ?? false) ||
      (mimeType?.startsWith('audio/') ?? false);
  bool get isImage =>
      (upnpClass?.contains('imageItem') ?? false) ||
      (mimeType?.startsWith('image/') ?? false);

  /// Returns null for empty or unreadable metadata; DIDL is optional.
  static DidlItem? parse(String? xml) {
    final text = xml?.trim();
    if (text == null || text.isEmpty || text == 'NOT_IMPLEMENTED') return null;
    try {
      final document = XmlDocument.parse(text);
      final item = document.descendantElements
          .where((e) => e.localName == 'item')
          .firstOrNull;
      if (item == null) return null;
      String? child(String name) => item.childElements
          .where((e) => e.localName == name)
          .firstOrNull
          ?.innerText
          .trim();
      final res = item.childElements
          .where((e) => e.localName == 'res')
          .firstOrNull;
      final protocol = res?.getAttribute('protocolInfo');
      final parts = protocol?.split(':');
      final mime = parts != null && parts.length >= 3 ? parts[2] : null;
      final resText = res?.innerText.trim();
      final art = child('albumArtURI');
      return DidlItem(
        title: child('title'),
        castReference: child('maokaiOriginal'),
        creator: child('creator') ?? child('artist'),
        upnpClass: child('class'),
        protocolInfo: protocol,
        mimeType: mime == null || mime == '*' ? null : mime.toLowerCase(),
        uri: resText == null || resText.isEmpty ? null : Uri.tryParse(resText),
        duration: parseUpnpTime(res?.getAttribute('duration')),
        albumArt: art == null || art.isEmpty ? null : Uri.tryParse(art),
      );
    } on XmlException {
      return null;
    }
  }
}

/// DLNA flags for a streamed, seekable item (byte ranges and time seek).
const dlnaStreamingFlags =
    'DLNA.ORG_OP=01;DLNA.ORG_CI=0;DLNA.ORG_FLAGS=01700000000000000000000000000000';

String didlVideo({
  required String id,
  required String title,
  required Uri uri,
  required String mimeType,
  Duration? duration,
  Uri? poster,
  String? series,
  int? size,
  bool transcoded = false,
  String? contentFeatures,
  String? castReference,
}) {
  final flags =
      contentFeatures ??
      (transcoded
          ? 'DLNA.ORG_OP=10;DLNA.ORG_CI=1;DLNA.ORG_FLAGS=01700000000000000000000000000000'
          : dlnaStreamingFlags);
  final attributes = StringBuffer(
    'protocolInfo="http-get:*:${xmlEscape(mimeType)}:$flags"',
  );
  if (duration != null && duration > Duration.zero) {
    attributes.write(' duration="${formatUpnpTime(duration)}.000"');
  }
  if (size != null && size > 0) attributes.write(' size="$size"');
  return '<DIDL-Lite xmlns="urn:schemas-upnp-org:metadata-1-0/DIDL-Lite/" '
      'xmlns:dc="http://purl.org/dc/elements/1.1/" '
      'xmlns:upnp="urn:schemas-upnp-org:metadata-1-0/upnp/" '
      'xmlns:dlna="urn:schemas-dlna-org:metadata-1-0/">'
      '<item id="${xmlEscape(id)}" parentID="0" restricted="1">'
      '<dc:title>${xmlEscape(title)}</dc:title>'
      '${series == null ? '' : '<upnp:seriesTitle>${xmlEscape(series)}</upnp:seriesTitle>'}'
      '<upnp:class>object.item.videoItem</upnp:class>'
      '${poster == null ? '' : '<upnp:albumArtURI>${xmlEscape(poster.toString())}</upnp:albumArtURI>'}'
      '${castReference == null ? '' : '<mk:maokaiOriginal xmlns:mk="urn:maokai:cast:1">${xmlEscape(castReference)}</mk:maokaiOriginal>'}'
      '<res $attributes>${xmlEscape(uri.toString())}</res>'
      '</item></DIDL-Lite>';
}

/// Guesses the MIME type a renderer expects for a stream URL or container.
String videoMimeType({String? container, Uri? uri}) {
  final hint =
      (container?.split(',').first ??
              uri?.pathSegments.lastOrNull?.split('.').lastOrNull ??
              '')
          .toLowerCase();
  return switch (hint) {
    'mkv' || 'matroska' => 'video/x-matroska',
    'mp4' || 'm4v' => 'video/mp4',
    'mov' => 'video/quicktime',
    'webm' => 'video/webm',
    'avi' => 'video/x-msvideo',
    'ts' || 'mpegts' || 'm2ts' => 'video/mp2t',
    'm3u8' => 'application/vnd.apple.mpegurl',
    'wmv' || 'asf' => 'video/x-ms-wmv',
    'flv' => 'video/x-flv',
    'mpg' || 'mpeg' => 'video/mpeg',
    _ => 'video/mp4',
  };
}

/// Builds a `LastChange` event body for AVTransport or RenderingControl.
String lastChangeEvent(String namespace, Map<String, String> values) {
  final inner = StringBuffer('<Event xmlns="$namespace"><InstanceID val="0">');
  values.forEach((key, value) {
    if (key == 'Volume' || key == 'Mute') {
      inner.write('<$key channel="Master" val="${xmlEscape(value)}"/>');
    } else {
      inner.write('<$key val="${xmlEscape(value)}"/>');
    }
  });
  inner.write('</InstanceID></Event>');
  return '<?xml version="1.0" encoding="utf-8"?>'
      '<e:propertyset xmlns:e="urn:schemas-upnp-org:event-1-0">'
      '<e:property><LastChange>${xmlEscape(inner.toString())}</LastChange>'
      '</e:property></e:propertyset>';
}

const avTransportEventNamespace = 'urn:schemas-upnp-org:metadata-1-0/AVT/';
const renderingControlEventNamespace = 'urn:schemas-upnp-org:metadata-1-0/RCS/';
