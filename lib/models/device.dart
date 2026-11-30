class RemoteDevice {
  final String id;
  final String baseUrl;
  final String roomId;
  final String? capability;
  final List<String> recoveryRoomIds;
  final String label;
  final String? desktopName;
  final DateTime createdAt;
  final bool pinned;

  const RemoteDevice({
    required this.id,
    required this.baseUrl,
    required this.roomId,
    required this.label,
    required this.createdAt,
    this.capability,
    this.recoveryRoomIds = const [],
    this.desktopName,
    this.pinned = false,
  });

  String get roomIdSuffix =>
      roomId.length <= 6 ? roomId : roomId.substring(roomId.length - 6);

  static final _unsafeNameCharacters = RegExp(
    r'[\x00-\x1f\x7f-\x9f\u202a-\u202e\u2066-\u2069]',
  );

  static String? readDesktopName(Object? value) {
    if (value is! String ||
        value.length > 64 ||
        _unsafeNameCharacters.hasMatch(value)) {
      return null;
    }
    final name = value.trim();
    return name.isEmpty ? null : name;
  }

  Map<String, dynamic> toJson() => {
    'id': id,
    'baseUrl': baseUrl,
    'roomId': roomId,
    if (capability != null) 'capability': capability,
    if (recoveryRoomIds.isNotEmpty) 'recoveryRoomIds': recoveryRoomIds,
    'label': label,
    if (desktopName != null) 'desktopName': desktopName,
    'createdAt': createdAt.toIso8601String(),
    'pinned': pinned,
  };

  static RemoteDevice fromJson(Map<String, dynamic> json) => RemoteDevice(
    id: json['id'] as String,
    baseUrl: json['baseUrl'] as String,
    roomId: json['roomId'] as String,
    capability: json['capability'] as String?,
    recoveryRoomIds: List.unmodifiable(
      (json['recoveryRoomIds'] as List? ?? const []).whereType<String>(),
    ),
    label: json['label'] as String,
    desktopName: readDesktopName(json['desktopName']),
    createdAt: DateTime.parse(json['createdAt'] as String),
    pinned: json['pinned'] as bool? ?? false,
  );

  RemoteDevice copyWith({
    String? label,
    String? desktopName,
    bool? pinned,
    bool clearCapability = false,
  }) => RemoteDevice(
    id: id,
    baseUrl: baseUrl,
    roomId: roomId,
    capability: clearCapability ? null : capability,
    recoveryRoomIds: clearCapability ? const [] : recoveryRoomIds,
    label: label ?? this.label,
    desktopName: desktopName ?? this.desktopName,
    createdAt: createdAt,
    pinned: pinned ?? this.pinned,
  );
}
