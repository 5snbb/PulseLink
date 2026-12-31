/// 连接电脑端 Agent 所需的地址与认证信息（不包含设备名称等持久化元数据）。
class ConnectionConfig {
  const ConnectionConfig({
    required this.host,
    required this.port,
    required this.protocol,
    required this.token,
  });

  final String host;
  final int port;
  final String protocol;
  final String token;

  bool get isSecure => protocol == 'https';

  Uri get snapshotUri {
    final trimmed = host.trim();
    final normalizedHost = trimmed.startsWith('[') && trimmed.endsWith(']')
        ? trimmed.substring(1, trimmed.length - 1)
        : trimmed;
    return Uri(
      scheme: isSecure ? 'https' : 'http',
      host: normalizedHost,
      port: port,
      path: '/snapshot',
    );
  }

  String get baseUrl => '$protocol://$host:$port';

  @override
  bool operator ==(Object other) {
    return other is ConnectionConfig &&
        other.host == host &&
        other.port == port &&
        other.protocol == protocol &&
        other.token == token;
  }

  @override
  int get hashCode => Object.hash(host, port, protocol, token);
}
