import '../connection/connection_config.dart';

/// 设备配置：名称、地址、端口、协议、令牌与轮询周期。
///
/// 令牌仅在内存中随配置返回，持久化时写入独立的安全存储键；[toMetadataJson]
/// 永不包含令牌，避免令牌泄漏到普通 JSON。
class DeviceConfig {
  const DeviceConfig({
    required this.id,
    required this.name,
    required this.host,
    required this.port,
    required this.protocol,
    required this.token,
    this.pollIntervalSeconds = 5,
  });

  static const List<int> allowedPollIntervals = <int>[2, 5, 10, 30];

  final String id;
  final String name;
  final String host;
  final int port;
  final String protocol;
  final String token;
  final int pollIntervalSeconds;

  factory DeviceConfig.create({
    String? id,
    required String name,
    required String host,
    required int port,
    required String protocol,
    required String token,
    int pollIntervalSeconds = 5,
  }) {
    final normalizedId = (id == null || id.trim().isEmpty)
        ? generateDeviceId()
        : id.trim();
    return DeviceConfig(
      id: normalizedId,
      name: name.trim(),
      host: host.trim(),
      port: port,
      protocol: protocol.trim().toLowerCase(),
      token: token.trim(),
      pollIntervalSeconds: pollIntervalSeconds,
    ).validated();
  }

  DeviceConfig validated() {
    if (id.trim().isEmpty) {
      throw ArgumentError('设备 ID 不能为空');
    }
    if (name.trim().isEmpty) {
      throw ArgumentError('设备名称不能为空');
    }
    if (host.trim().isEmpty) {
      throw ArgumentError('电脑地址不能为空');
    }
    if (port < 1 || port > 65535) {
      throw ArgumentError('端口必须在 1–65535 之间');
    }
    if (protocol != 'http' && protocol != 'https') {
      throw ArgumentError('协议必须是 http 或 https');
    }
    if (!allowedPollIntervals.contains(pollIntervalSeconds)) {
      throw ArgumentError('轮询周期必须是 2/5/10/30 秒之一');
    }
    return this;
  }

  ConnectionConfig toConnectionConfig() {
    return ConnectionConfig(
      host: host,
      port: port,
      protocol: protocol,
      token: token,
    );
  }

  DeviceConfig copyWith({
    String? name,
    String? host,
    int? port,
    String? protocol,
    String? token,
    int? pollIntervalSeconds,
  }) {
    return DeviceConfig(
      id: id,
      name: name ?? this.name,
      host: host ?? this.host,
      port: port ?? this.port,
      protocol: protocol ?? this.protocol,
      token: token ?? this.token,
      pollIntervalSeconds: pollIntervalSeconds ?? this.pollIntervalSeconds,
    );
  }

  /// 持久化元数据（明确不含 token）。
  Map<String, dynamic> toMetadataJson() {
    return <String, dynamic>{
      'id': id,
      'name': name,
      'host': host,
      'port': port,
      'protocol': protocol,
      'poll_interval_seconds': pollIntervalSeconds,
    };
  }

  factory DeviceConfig.fromMetadataJson(
    Map<String, dynamic> json, {
    required String token,
  }) {
    final id = json['id'];
    final name = json['name'];
    final host = json['host'];
    final port = json['port'];
    final protocol = json['protocol'];
    if (id is! String ||
        name is! String ||
        host is! String ||
        port is! num ||
        protocol is! String) {
      throw const FormatException('设备配置元数据字段不完整');
    }
    final interval = json['poll_interval_seconds'];
    return DeviceConfig.create(
      id: id,
      name: name,
      host: host,
      port: port.toInt(),
      protocol: protocol,
      token: token,
      pollIntervalSeconds: interval is num ? interval.toInt() : 5,
    );
  }

  @override
  bool operator ==(Object other) {
    return other is DeviceConfig &&
        other.id == id &&
        other.name == name &&
        other.host == host &&
        other.port == port &&
        other.protocol == protocol &&
        other.token == token &&
        other.pollIntervalSeconds == pollIntervalSeconds;
  }

  @override
  int get hashCode =>
      Object.hash(id, name, host, port, protocol, token, pollIntervalSeconds);

  @override
  String toString() =>
      'DeviceConfig(id: $id, name: $name, host: $host, port: $port, protocol: $protocol, interval: ${pollIntervalSeconds}s)';
}

int _deviceIdCounter = 0;

String generateDeviceId() {
  _deviceIdCounter += 1;
  return 'dev-${DateTime.now().microsecondsSinceEpoch}-$_deviceIdCounter';
}
