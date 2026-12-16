enum DeviceAuthState { pending, authorized, revoked }

class RemoteDevice {
  final String id;
  final String baseUrl;
  final String roomId;
  final String? capability;
  final List<String> recoveryRoomIds;
  final String label;
  final String? desktopName;
  final DateTime createdAt;
  final DateTime? lastConnectedAt;
  final DeviceAuthState authState;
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
    this.lastConnectedAt,
    DeviceAuthState? authState,
    this.pinned = false,
  }) : authState =
           authState ??
           (capability != null
               ? DeviceAuthState.pending
               : DeviceAuthState.authorized);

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

  static DeviceAuthState _parseAuthState(Object? raw, String? capability) {
    if (raw is String) {
      for (final candidate in DeviceAuthState.values) {
        if (candidate.name == raw) return candidate;
      }
    }
    return capability != null
        ? DeviceAuthState.pending
        : DeviceAuthState.authorized;
  }

  static DateTime? _parseOptionalDateTime(Object? raw) {
    if (raw is! String || raw.isEmpty) return null;
    return DateTime.tryParse(raw);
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
    if (lastConnectedAt != null)
      'lastConnectedAt': lastConnectedAt!.toIso8601String(),
    'authState': authState.name,
    'pinned': pinned,
  };

  static RemoteDevice fromJson(Map<String, dynamic> json) {
    final capability = json['capability'] as String?;
    return RemoteDevice(
      id: json['id'] as String,
      baseUrl: json['baseUrl'] as String,
      roomId: json['roomId'] as String,
      capability: capability,
      recoveryRoomIds: List.unmodifiable(
        (json['recoveryRoomIds'] as List? ?? const []).whereType<String>(),
      ),
      label: json['label'] as String,
      desktopName: readDesktopName(json['desktopName']),
      createdAt: DateTime.parse(json['createdAt'] as String),
      lastConnectedAt: _parseOptionalDateTime(json['lastConnectedAt']),
      authState: _parseAuthState(json['authState'], capability),
      pinned: json['pinned'] as bool? ?? false,
    );
  }

  RemoteDevice copyWith({
    String? label,
    String? desktopName,
    DateTime? lastConnectedAt,
    DeviceAuthState? authState,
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
    lastConnectedAt: lastConnectedAt ?? this.lastConnectedAt,
    authState:
        authState ??
        (clearCapability ? DeviceAuthState.authorized : this.authState),
    pinned: pinned ?? this.pinned,
  );
}
