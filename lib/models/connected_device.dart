/// Represents a device registered under the user's cloud account (`public.user_devices`).
class ConnectedDevice {
  final String id;
  final String deviceId;
  final String deviceName;
  final String platform;
  final String appVersion;
  final bool isRevoked;
  final DateTime lastSeenAt;
  final DateTime createdAt;
  final bool isCurrentDevice;

  const ConnectedDevice({
    required this.id,
    required this.deviceId,
    required this.deviceName,
    required this.platform,
    this.appVersion = '',
    this.isRevoked = false,
    required this.lastSeenAt,
    required this.createdAt,
    this.isCurrentDevice = false,
  });

  factory ConnectedDevice.fromMap(
    Map<String, dynamic> map, {
    required String currentDeviceId,
  }) {
    final deviceId = (map['device_id']?.toString() ?? '').trim();
    final now = DateTime.now().toUtc();
    return ConnectedDevice(
      id: map['id']?.toString() ?? deviceId,
      deviceId: deviceId,
      deviceName: (map['device_name']?.toString() ?? '').trim().isNotEmpty
          ? map['device_name'].toString().trim()
          : 'MultiPad Device',
      platform: (map['platform']?.toString() ?? 'unknown').trim().toLowerCase(),
      appVersion: (map['app_version']?.toString() ?? '').trim(),
      isRevoked: map['is_revoked'] == true || map['is_revoked'] == 1,
      lastSeenAt:
          DateTime.tryParse(map['last_seen_at']?.toString() ?? '')?.toUtc() ??
              now,
      createdAt:
          DateTime.tryParse(map['created_at']?.toString() ?? '')?.toUtc() ??
              now,
      isCurrentDevice: currentDeviceId.isNotEmpty && deviceId == currentDeviceId,
    );
  }
}
