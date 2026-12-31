import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pulselink_mobile/connection/cancel_token.dart';
import 'package:pulselink_mobile/connection/connection_config.dart';
import 'package:pulselink_mobile/connection/snapshot_client.dart';

import 'test_support.dart';

void main() {
  late HttpServer server;
  late HttpSnapshotClient client;
  late List<HttpRequest> requests;

  setUp(() async {
    requests = <HttpRequest>[];
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    client = HttpSnapshotClient();
  });

  tearDown(() async {
    client.dispose();
    await server.close(force: true);
  });

  ConnectionConfig configFor({String token = 'secret-token'}) {
    return ConnectionConfig(
      host: '127.0.0.1',
      port: server.port,
      protocol: 'http',
      token: token,
    );
  }

  test('成功请求携带 Bearer 令牌并解析快照', () async {
    server.listen((request) async {
      requests.add(request);
      request.response.headers.contentType = ContentType.json;
      request.response.write(jsonEncode(sampleSnapshotJson(cpuUsage: 21.5)));
      await request.response.close();
    });

    final snapshot = await client.fetchSnapshot(
      configFor(),
      timeout: const Duration(seconds: 2),
    );

    expect(snapshot.cpu.usagePercent, 21.5);
    expect(snapshot.cpu.temperatureC, isNull);
    expect(requests, hasLength(1));
    expect(requests.single.uri.path, '/snapshot');
    expect(
      requests.single.headers.value(HttpHeaders.authorizationHeader),
      'Bearer secret-token',
    );
  });

  test('401 映射为 SnapshotAuthException', () async {
    server.listen((request) async {
      request.response.statusCode = HttpStatus.unauthorized;
      request.response.write('{"error":"unauthorized"}');
      await request.response.close();
    });

    await expectLater(
      client.fetchSnapshot(
        configFor(token: 'wrong'),
        timeout: const Duration(seconds: 2),
      ),
      throwsA(isA<SnapshotAuthException>()),
    );
  });

  test('非 200 映射为 SnapshotHttpException', () async {
    server.listen((request) async {
      request.response.statusCode = HttpStatus.internalServerError;
      request.response.write('{"error":"collect_failed"}');
      await request.response.close();
    });

    await expectLater(
      client.fetchSnapshot(configFor(), timeout: const Duration(seconds: 2)),
      throwsA(
        isA<SnapshotHttpException>().having(
          (error) => error.statusCode,
          'statusCode',
          500,
        ),
      ),
    );
  });

  test('响应超时抛出 SnapshotTimeoutException 并主动取消底层请求', () async {
    server.listen((request) async {
      await Future<void>.delayed(const Duration(milliseconds: 400));
      try {
        request.response.write(jsonEncode(sampleSnapshotJson()));
        await request.response.close();
      } on Object {
        // 客户端超时关闭连接后忽略写入异常。
      }
    });

    final stopwatch = Stopwatch()..start();
    await expectLater(
      client.fetchSnapshot(
        configFor(),
        timeout: const Duration(milliseconds: 80),
      ),
      throwsA(isA<SnapshotTimeoutException>()),
    );
    stopwatch.stop();
    expect(stopwatch.elapsedMilliseconds, lessThan(350));
  });

  test('取消令牌能中止在途请求', () async {
    server.listen((request) async {
      await Future<void>.delayed(const Duration(milliseconds: 800));
      try {
        request.response.write(jsonEncode(sampleSnapshotJson()));
        await request.response.close();
      } on Object {
        // 取消后忽略。
      }
    });

    final token = CancelToken();
    final future = client.fetchSnapshot(
      configFor(),
      timeout: const Duration(seconds: 2),
      cancelToken: token,
    );
    await Future<void>.delayed(const Duration(milliseconds: 30));
    token.cancel();

    await expectLater(future, throwsA(isA<SnapshotCancelledException>()));
  });

  test('非法端口或地址快速失败', () async {
    await expectLater(
      client.fetchSnapshot(
        const ConnectionConfig(
          host: '',
          port: 8765,
          protocol: 'http',
          token: '',
        ),
      ),
      throwsA(isA<SnapshotConnectionException>()),
    );
    await expectLater(
      client.fetchSnapshot(
        ConnectionConfig(
          host: '127.0.0.1',
          port: 0,
          protocol: 'http',
          token: '',
        ),
      ),
      throwsA(isA<SnapshotConnectionException>()),
    );
  });
}
