import 'upnp.dart';

/// Device and service descriptions for Maokai's DLNA media renderer.

const _mimeTypes = [
  'video/mp4',
  'video/x-matroska',
  'video/x-mkv',
  'video/mp2t',
  'video/mpeg',
  'video/quicktime',
  'video/webm',
  'video/x-msvideo',
  'video/avi',
  'video/x-flv',
  'video/x-ms-wmv',
  'video/3gpp',
  'application/vnd.apple.mpegurl',
  'application/x-mpegurl',
  'audio/mpeg',
  'audio/mp4',
  'audio/aac',
  'audio/flac',
  'audio/x-flac',
  'audio/wav',
  'audio/ogg',
];

final sinkProtocolInfo = [for (final mime in _mimeTypes) 'http-get:*:$mime:*']
    .join(',');

String deviceDescription({required String name, required String udn}) =>
    '<?xml version="1.0" encoding="utf-8"?>'
    '<root xmlns="urn:schemas-upnp-org:device-1-0" '
    'xmlns:dlna="urn:schemas-dlna-org:device-1-0">'
    '<specVersion><major>1</major><minor>0</minor></specVersion>'
    '<device>'
    '<deviceType>$mediaRendererType</deviceType>'
    '<friendlyName>${xmlEscape(name)}</friendlyName>'
    '<manufacturer>Maokai</manufacturer>'
    '<manufacturerURL>https://github.com/renjiegod/maokai</manufacturerURL>'
    '<modelDescription>Maokai Media Renderer</modelDescription>'
    '<modelName>Maokai</modelName>'
    '<modelNumber>1</modelNumber>'
    '<UDN>${xmlEscape(udn)}</UDN>'
    '<dlna:X_DLNADOC>DMR-1.50</dlna:X_DLNADOC>'
    '<serviceList>'
    '${_service('AVTransport', avTransportType)}'
    '${_service('RenderingControl', renderingControlType)}'
    '${_service('ConnectionManager', connectionManagerType)}'
    '</serviceList>'
    '</device></root>';

String _service(String name, String type) =>
    '<service>'
    '<serviceType>$type</serviceType>'
    '<serviceId>urn:upnp-org:serviceId:$name</serviceId>'
    '<SCPDURL>/dlna/$name.xml</SCPDURL>'
    '<controlURL>/dlna/$name/control</controlURL>'
    '<eventSubURL>/dlna/$name/event</eventSubURL>'
    '</service>';

typedef _Arg = (String name, bool input, String variable);
typedef _Var = (
  String name,
  String type, {
  bool events,
  List<String> allowed,
  (int, int)? range,
});

String _scpd(Map<String, List<_Arg>> actions, List<_Var> variables) {
  final body = StringBuffer(
    '<?xml version="1.0" encoding="utf-8"?>'
    '<scpd xmlns="urn:schemas-upnp-org:service-1-0">'
    '<specVersion><major>1</major><minor>0</minor></specVersion>'
    '<actionList>',
  );
  actions.forEach((name, args) {
    body.write('<action><name>$name</name>');
    if (args.isNotEmpty) {
      body.write('<argumentList>');
      for (final (arg, input, variable) in args) {
        body.write(
          '<argument><name>$arg</name>'
          '<direction>${input ? 'in' : 'out'}</direction>'
          '<relatedStateVariable>$variable</relatedStateVariable>'
          '</argument>',
        );
      }
      body.write('</argumentList>');
    }
    body.write('</action>');
  });
  body.write('</actionList><serviceStateTable>');
  for (final (name, type, :events, :allowed, :range) in variables) {
    body.write(
      '<stateVariable sendEvents="${events ? 'yes' : 'no'}">'
      '<name>$name</name><dataType>$type</dataType>',
    );
    if (allowed.isNotEmpty) {
      body.write('<allowedValueList>');
      for (final value in allowed) {
        body.write('<allowedValue>$value</allowedValue>');
      }
      body.write('</allowedValueList>');
    }
    if (range != null) {
      body.write(
        '<allowedValueRange><minimum>${range.$1}</minimum>'
        '<maximum>${range.$2}</maximum><step>1</step></allowedValueRange>',
      );
    }
    body.write('</stateVariable>');
  }
  body.write('</serviceStateTable></scpd>');
  return body.toString();
}

_Var _v(
  String name,
  String type, {
  bool events = false,
  List<String> allowed = const [],
  (int, int)? range,
}) => (name, type, events: events, allowed: allowed, range: range);

const _instance = ('InstanceID', true, 'A_ARG_TYPE_InstanceID');

final _avTransport = _scpd(
  {
    'SetAVTransportURI': [
      _instance,
      ('CurrentURI', true, 'AVTransportURI'),
      ('CurrentURIMetaData', true, 'AVTransportURIMetaData'),
    ],
    'SetNextAVTransportURI': [
      _instance,
      ('NextURI', true, 'NextAVTransportURI'),
      ('NextURIMetaData', true, 'NextAVTransportURIMetaData'),
    ],
    'GetMediaInfo': [
      _instance,
      ('NrTracks', false, 'NumberOfTracks'),
      ('MediaDuration', false, 'CurrentMediaDuration'),
      ('CurrentURI', false, 'AVTransportURI'),
      ('CurrentURIMetaData', false, 'AVTransportURIMetaData'),
      ('NextURI', false, 'NextAVTransportURI'),
      ('NextURIMetaData', false, 'NextAVTransportURIMetaData'),
      ('PlayMedium', false, 'PlaybackStorageMedium'),
      ('RecordMedium', false, 'RecordStorageMedium'),
      ('WriteStatus', false, 'RecordMediumWriteStatus'),
    ],
    'GetTransportInfo': [
      _instance,
      ('CurrentTransportState', false, 'TransportState'),
      ('CurrentTransportStatus', false, 'TransportStatus'),
      ('CurrentSpeed', false, 'TransportPlaySpeed'),
    ],
    'GetPositionInfo': [
      _instance,
      ('Track', false, 'CurrentTrack'),
      ('TrackDuration', false, 'CurrentTrackDuration'),
      ('TrackMetaData', false, 'CurrentTrackMetaData'),
      ('TrackURI', false, 'CurrentTrackURI'),
      ('RelTime', false, 'RelativeTimePosition'),
      ('AbsTime', false, 'AbsoluteTimePosition'),
      ('RelCount', false, 'RelativeCounterPosition'),
      ('AbsCount', false, 'AbsoluteCounterPosition'),
    ],
    'GetDeviceCapabilities': [
      _instance,
      ('PlayMedia', false, 'PossiblePlaybackStorageMedia'),
      ('RecMedia', false, 'PossibleRecordStorageMedia'),
      ('RecQualityModes', false, 'PossibleRecordQualityModes'),
    ],
    'GetTransportSettings': [
      _instance,
      ('PlayMode', false, 'CurrentPlayMode'),
      ('RecQualityMode', false, 'CurrentRecordQualityMode'),
    ],
    'GetCurrentTransportActions': [
      _instance,
      ('Actions', false, 'CurrentTransportActions'),
    ],
    'Stop': [_instance],
    'Play': [_instance, ('Speed', true, 'TransportPlaySpeed')],
    'Pause': [_instance],
    'Seek': [
      _instance,
      ('Unit', true, 'A_ARG_TYPE_SeekMode'),
      ('Target', true, 'A_ARG_TYPE_SeekTarget'),
    ],
    'Next': [_instance],
    'Previous': [_instance],
  },
  [
    _v('LastChange', 'string', events: true),
    _v('A_ARG_TYPE_InstanceID', 'ui4'),
    _v(
      'TransportState',
      'string',
      allowed: [
        'STOPPED',
        'PLAYING',
        'PAUSED_PLAYBACK',
        'TRANSITIONING',
        'NO_MEDIA_PRESENT',
      ],
    ),
    _v('TransportStatus', 'string', allowed: ['OK', 'ERROR_OCCURRED']),
    _v('TransportPlaySpeed', 'string', allowed: ['1']),
    _v('NumberOfTracks', 'ui4', range: (0, 1)),
    _v('CurrentTrack', 'ui4', range: (0, 1)),
    _v('CurrentMediaDuration', 'string'),
    _v('CurrentTrackDuration', 'string'),
    _v('CurrentTrackMetaData', 'string'),
    _v('CurrentTrackURI', 'string'),
    _v('AVTransportURI', 'string'),
    _v('AVTransportURIMetaData', 'string'),
    _v('NextAVTransportURI', 'string'),
    _v('NextAVTransportURIMetaData', 'string'),
    _v('PlaybackStorageMedium', 'string', allowed: ['NETWORK', 'NONE']),
    _v('RecordStorageMedium', 'string', allowed: ['NOT_IMPLEMENTED']),
    _v('RecordMediumWriteStatus', 'string', allowed: ['NOT_IMPLEMENTED']),
    _v('PossiblePlaybackStorageMedia', 'string'),
    _v('PossibleRecordStorageMedia', 'string'),
    _v('PossibleRecordQualityModes', 'string'),
    _v('CurrentPlayMode', 'string', allowed: ['NORMAL']),
    _v('CurrentRecordQualityMode', 'string', allowed: ['NOT_IMPLEMENTED']),
    _v('CurrentTransportActions', 'string'),
    _v('RelativeTimePosition', 'string'),
    _v('AbsoluteTimePosition', 'string'),
    _v('RelativeCounterPosition', 'i4'),
    _v('AbsoluteCounterPosition', 'i4'),
    _v(
      'A_ARG_TYPE_SeekMode',
      'string',
      allowed: ['REL_TIME', 'ABS_TIME', 'TRACK_NR'],
    ),
    _v('A_ARG_TYPE_SeekTarget', 'string'),
  ],
);

const _channel = ('Channel', true, 'A_ARG_TYPE_Channel');

final _renderingControl = _scpd(
  {
    'ListPresets': [
      _instance,
      ('CurrentPresetNameList', false, 'PresetNameList'),
    ],
    'SelectPreset': [_instance, ('PresetName', true, 'A_ARG_TYPE_PresetName')],
    'GetMute': [_instance, _channel, ('CurrentMute', false, 'Mute')],
    'SetMute': [_instance, _channel, ('DesiredMute', true, 'Mute')],
    'GetVolume': [_instance, _channel, ('CurrentVolume', false, 'Volume')],
    'SetVolume': [_instance, _channel, ('DesiredVolume', true, 'Volume')],
  },
  [
    _v('LastChange', 'string', events: true),
    _v('A_ARG_TYPE_InstanceID', 'ui4'),
    _v('A_ARG_TYPE_Channel', 'string', allowed: ['Master']),
    _v('PresetNameList', 'string'),
    _v('A_ARG_TYPE_PresetName', 'string', allowed: ['FactoryDefaults']),
    _v('Mute', 'boolean'),
    _v('Volume', 'ui2', range: (0, 100)),
  ],
);

final _connectionManager = _scpd(
  {
    'GetProtocolInfo': [
      ('Source', false, 'SourceProtocolInfo'),
      ('Sink', false, 'SinkProtocolInfo'),
    ],
    'GetCurrentConnectionIDs': [
      ('ConnectionIDs', false, 'CurrentConnectionIDs'),
    ],
    'GetCurrentConnectionInfo': [
      ('ConnectionID', true, 'A_ARG_TYPE_ConnectionID'),
      ('RcsID', false, 'A_ARG_TYPE_RcsID'),
      ('AVTransportID', false, 'A_ARG_TYPE_AVTransportID'),
      ('ProtocolInfo', false, 'A_ARG_TYPE_ProtocolInfo'),
      ('PeerConnectionManager', false, 'A_ARG_TYPE_ConnectionManager'),
      ('PeerConnectionID', false, 'A_ARG_TYPE_ConnectionID'),
      ('Direction', false, 'A_ARG_TYPE_Direction'),
      ('Status', false, 'A_ARG_TYPE_ConnectionStatus'),
    ],
  },
  [
    _v('SourceProtocolInfo', 'string', events: true),
    _v('SinkProtocolInfo', 'string', events: true),
    _v('CurrentConnectionIDs', 'string', events: true),
    _v(
      'A_ARG_TYPE_ConnectionStatus',
      'string',
      allowed: [
        'OK',
        'ContentFormatMismatch',
        'InsufficientBandwidth',
        'UnreliableChannel',
        'Unknown',
      ],
    ),
    _v('A_ARG_TYPE_ConnectionManager', 'string'),
    _v('A_ARG_TYPE_Direction', 'string', allowed: ['Input', 'Output']),
    _v('A_ARG_TYPE_ProtocolInfo', 'string'),
    _v('A_ARG_TYPE_ConnectionID', 'i4'),
    _v('A_ARG_TYPE_AVTransportID', 'i4'),
    _v('A_ARG_TYPE_RcsID', 'i4'),
  ],
);

String? serviceDescription(String service) => switch (service) {
  'AVTransport' => _avTransport,
  'RenderingControl' => _renderingControl,
  'ConnectionManager' => _connectionManager,
  _ => null,
};
