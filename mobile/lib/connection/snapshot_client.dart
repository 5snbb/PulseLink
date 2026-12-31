import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart' show kReleaseMode;

import 'cancel_token.dart';
import 'connection_config.dart';
import 'snapshot_models.dart';

/// 快照请求相关异常基类。
sealed class SnapshotException implements Exception {
  const SnapshotException(this.message);

  final String message;

  @override
  String toString() => message;
}

class SnapshotTimeoutException extends SnapshotException {
  const SnapshotTimeoutException(super.message);
}

class SnapshotCancelledException extends SnapshotException {
  const SnapshotCancelledException() : super('请求已取消');
}

class SnapshotAuthException extends SnapshotException {
  const SnapshotAuthException(super.message);
}

class SnapshotHttpException extends SnapshotException {
  const SnapshotHttpException(super.message, {required this.statusCode});

  final int statusCode;
}

class SnapshotConnectionException extends SnapshotException {
  const SnapshotConnectionException(super.message);
}

/// 快照客户端抽象，便于测试注入假实现。
abstract class SnapshotClient {
  Future<HardwareSnapshot> fetchSnapshot(
    ConnectionConfig config, {
    Duration timeout = const Duration(seconds: 5),
    CancelToken? cancelToken,
  });

  /// 主动取消所有进行中的请求（切换设备/断开时调用）。
  void cancelPending();

  /// 释放底层资源。
  void dispose();
}

/// 基于 `dart:io` HttpClient 的最小只读 HTTP 客户端。
///
/// 只访问用户配置的地址，不跟随重定向，避免令牌被转发到其他主机；release 模式拒绝
/// 明文 HTTP，仅 debug 允许局域网 HTTP 联调。
class HttpSnapshotClient implements SnapshotClient {
  final Set<HttpClient> _activeClients = <HttpClient>{};

  @override
  Future<HardwareSnapshot> fetchSnapshot(
    ConnectionConfig config, {
    Duration timeout = const Duration(seconds: 5),
    CancelToken? cancelToken,
  }) async {
    if (config.host.trim().isEmpty) {
      throw const SnapshotConnectionException('电脑地址不能为空');
    }
    if (config.port < 1 || config.port > 65535) {
      throw const SnapshotConnectionException('端口必须在 1–65535 之间');
    }
    if (config.protocol != 'http' && config.protocol != 'https') {
      throw SnapshotConnectionException('不支持的协议: ${config.protocol}');
    }
    if (kReleaseMode && config.protocol == 'http') {
      throw const SnapshotConnectionException(
        'Release 版本要求使用 HTTPS；明文 HTTP 仅用于 debug 联调',
      );
    }
    if (cancelToken?.isCancelled ?? false) {
      throw const SnapshotCancelledException();
    }

    final client = HttpClient()..connectionTimeout = timeout;
    _activeClients.add(client);
    var timedOut = false;

    void onCancel() {
      client.close(force: true);
    }

    cancelToken?.addListener(onCancel);

    try {
      final snapshot = await _performRequest(client, config).timeout(
        timeout,
        onTimeout: () {
          timedOut = true;
          client.close(force: true);
          throw SnapshotTimeoutException('请求超时（${timeout.inSeconds} 秒内未收到快照）');
        },
      );

      if (cancelToken?.isCancelled ?? false) {
        throw const SnapshotCancelledException();
      }
      return snapshot;
    } on SnapshotException {
      rethrow;
    } catch (error) {
      if (cancelToken?.isCancelled ?? false) {
        throw const SnapshotCancelledException();
      }
      if (timedOut) {
        throw SnapshotTimeoutException('请求超时（${timeout.inSeconds} 秒内未收到快照）');
      }
      throw SnapshotConnectionException('无法连接电脑端：$error');
    } finally {
      cancelToken?.removeListener(onCancel);
      _activeClients.remove(client);
      client.close(force: true);
    }
  }

  Future<HardwareSnapshot> _performRequest(
    HttpClient client,
    ConnectionConfig config,
  ) async {
    final request = await client.getUrl(config.snapshotUri);
    request.followRedirects = false;
    request.headers.set(HttpHeaders.acceptHeader, 'application/json');
    if (config.token.isNotEmpty) {
      request.headers.set(
        HttpHeaders.authorizationHeader,
        'Bearer ${config.token}',
      );
    }

    final response = await request.close();
    final body = await utf8.decoder.bind(response).join();

    if (response.statusCode == 401 || response.statusCode == 403) {
      throw const SnapshotAuthException('访问令牌无效或缺失（HTTP 401/403）');
    }
    if (response.statusCode != 200) {
      final suffix = body.length > 160 ? body.substring(0, 160) : body;
      throw SnapshotHttpException(
        '电脑端返回错误 HTTP ${response.statusCode}${suffix.isEmpty ? '' : '：$suffix'}',
        statusCode: response.statusCode,
      );
    }

    try {
      final decoded = jsonDecode(body);
      if (decoded is! Map) {
        throw const SnapshotParseException('快照 JSON 根节点必须是对象');
      }
      return HardwareSnapshot.fromJson(decoded.cast<String, dynamic>());
    } on SnapshotParseException catch (error) {
      throw SnapshotConnectionException('快照格式解析失败：${error.message}');
    } on FormatException catch (error) {
      throw SnapshotConnectionException('快照 JSON 解析失败：${error.message}');
    }
  }

  @override
  void cancelPending() {
    final clients = List<HttpClient>.of(_activeClients);
    _activeClients.clear();
    for (final client in clients) {
      client.close(force: true);
    }
  }

  @override
  void dispose() {
    cancelPending();
  }
}
