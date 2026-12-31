import 'dart:async';
import 'dart:math' as math;

import 'cancel_token.dart';
import 'connection_config.dart';
import 'connection_status.dart';
import 'snapshot_client.dart';
import 'snapshot_models.dart';

typedef PollingTimerFactory = Timer Function(
  Duration duration,
  void Function() callback,
);

/// 负责单设备定时轮询、请求超时、防重入与失败指数退避重连。
///
/// 关键约束：
/// - 同一时刻最多一个请求在途，定时触发或手动刷新都不会并发堆积；
/// - 失败后按 1s、2s、4s… 指数退避，封顶 30s；
/// - 暂停、后台切换、断开或 dispose 会取消定时器与在途请求；
/// - 每次请求带 generation，旧请求完成后不会污染新状态或回调。
class PollingService {
  PollingService({
    required this.client,
    required this.config,
    required this.onSnapshot,
    required this.onStatus,
    Duration pollInterval = const Duration(seconds: 5),
    this.requestTimeout = const Duration(seconds: 5),
    this.backoffBase = const Duration(seconds: 1),
    this.backoffMax = const Duration(seconds: 30),
    PollingTimerFactory? timerFactory,
    DateTime Function()? clock,
  }) : _timerFactory =
           timerFactory ?? ((duration, callback) => Timer(duration, callback)),
       _clock = clock ?? DateTime.now {
    _pollInterval = pollInterval;
  }

  final SnapshotClient client;
  final ConnectionConfig config;
  final void Function(HardwareSnapshot snapshot) onSnapshot;
  final void Function(ConnectionStatus status) onStatus;
  final Duration requestTimeout;
  final Duration backoffBase;
  final Duration backoffMax;
  final PollingTimerFactory _timerFactory;
  final DateTime Function() _clock;

  late Duration _pollInterval;
  Timer? _timer;
  CancelToken? _activeCancelToken;
  Future<void>? _activeFetch;
  bool _inFlight = false;
  bool _enabled = false;
  bool _appActive = true;
  bool _disposed = false;
  int _generation = 0;
  int _retryAttempt = 0;
  ConnectionPhase _phase = ConnectionPhase.disconnected;
  String? _error;
  DateTime? _lastUpdatedAt;
  bool _isFetching = false;

  bool get isDisposed => _disposed;

  Duration get pollInterval => _pollInterval;

  ConnectionStatus get currentStatus => ConnectionStatus(
    phase: _phase,
    errorMessage: _error,
    lastUpdatedAt: _lastUpdatedAt,
    retryAttempt: _retryAttempt,
    autoRefreshEnabled: _enabled,
    isFetching: _isFetching,
  );

  /// 根据失败次数计算指数退避时长（第 1 次失败为 base，之后翻倍并封顶 max）。
  Duration backoffFor(int attempt) {
    if (attempt <= 0) {
      return Duration.zero;
    }
    final exponent = math.min(attempt - 1, 30);
    final multiplier = 1 << exponent;
    final millis = math.min(
      backoffMax.inMilliseconds,
      backoffBase.inMilliseconds * multiplier,
    );
    return Duration(milliseconds: millis);
  }

  /// 开启/暂停自动定时请求。
  void setEnabled(bool enabled) {
    if (_disposed || _enabled == enabled) {
      return;
    }
    _enabled = enabled;
    if (!enabled) {
      _cancelTimerAndInflight();
      _retryAttempt = 0;
      _phase = ConnectionPhase.paused;
      _isFetching = false;
      _emit();
      return;
    }
    _retryAttempt = 0;
    if (_appActive) {
      _scheduleImmediate();
    } else {
      _phase = ConnectionPhase.paused;
      _emit();
    }
  }

  /// App 前后台切换：后台暂停定时与在途请求，回前台按配置恢复。
  void setAppActive(bool active) {
    if (_disposed || _appActive == active) {
      return;
    }
    _appActive = active;
    if (!active) {
      _cancelTimerAndInflight();
      _isFetching = false;
      if (_enabled) {
        _phase = ConnectionPhase.paused;
        _emit();
      }
      return;
    }
    if (_enabled) {
      _scheduleImmediate();
    }
  }

  /// 更新轮询周期；若当前处于正常轮询阶段，按新周期重新调度。
  void setInterval(Duration interval) {
    if (_disposed || interval == _pollInterval) {
      return;
    }
    _pollInterval = interval;
    if (_enabled && _appActive && !_inFlight) {
      _cancelTimer();
      if (_phase == ConnectionPhase.retrying && _retryAttempt > 0) {
        _scheduleTimer(backoffFor(_retryAttempt));
      } else {
        _scheduleTimer(_pollInterval);
      }
    }
  }

  /// 立即刷新一次（即使自动刷新暂停也可用）；若已有请求在途则复用同一 Future，
  /// 不会并发发起第二个请求。
  Future<void> refreshNow() {
    if (_disposed) {
      return Future<void>.value();
    }
    if (_inFlight && _activeFetch != null) {
      return _activeFetch!;
    }
    _cancelTimer();
    return _startFetch(manual: true);
  }

  void _scheduleImmediate() {
    if (_disposed || !_enabled || !_appActive || _inFlight) {
      return;
    }
    _cancelTimer();
    _phase = _phase == ConnectionPhase.online
        ? ConnectionPhase.online
        : ConnectionPhase.connecting;
    _emit();
    _startFetch(manual: false);
  }

  Future<void> _startFetch({required bool manual}) {
    if (_disposed || _inFlight) {
      return _activeFetch ?? Future<void>.value();
    }
    _inFlight = true;
    _isFetching = true;
    final generation = ++_generation;
    final future = _performFetch(generation, manual: manual);
    _activeFetch = future;
    return future.whenComplete(() {
      if (generation == _generation) {
        _inFlight = false;
        _activeFetch = null;
      }
    });
  }

  Future<void> _performFetch(int generation, {required bool manual}) async {
    final cancelToken = CancelToken();
    _activeCancelToken = cancelToken;

    if (_phase != ConnectionPhase.online) {
      _phase = ConnectionPhase.connecting;
    }
    _error = null;
    _isFetching = true;
    _emit();

    try {
      final snapshot = await client.fetchSnapshot(
        config,
        timeout: requestTimeout,
        cancelToken: cancelToken,
      );
      if (_disposed || generation != _generation || cancelToken.isCancelled) {
        return;
      }
      _retryAttempt = 0;
      _lastUpdatedAt = _clock();
      _phase = ConnectionPhase.online;
      _error = null;
      _isFetching = false;
      onSnapshot(snapshot);
      _emit();

      if (_enabled && _appActive && generation == _generation) {
        _scheduleTimer(_pollInterval);
      }
    } on SnapshotCancelledException {
      // 暂停/断开/dispose 主动取消，由取消方负责更新状态，这里不再回写。
    } catch (error) {
      if (_disposed || generation != _generation || cancelToken.isCancelled) {
        return;
      }
      _isFetching = false;
      _error = _describeError(error);
      _retryAttempt += 1;
      final running = _enabled && _appActive;
      if (running) {
        _phase = ConnectionPhase.retrying;
        _emit();
        _scheduleTimer(backoffFor(_retryAttempt));
      } else {
        _phase = ConnectionPhase.paused;
        _emit();
      }
    } finally {
      if (identical(_activeCancelToken, cancelToken)) {
        _activeCancelToken = null;
      }
      if (generation == _generation) {
        _isFetching = false;
      }
    }
  }

  String _describeError(Object error) {
    if (error is SnapshotException) {
      return error.message;
    }
    return '请求失败：$error';
  }

  void _scheduleTimer(Duration delay) {
    if (_disposed || !_enabled || !_appActive) {
      return;
    }
    _cancelTimer();
    _timer = _timerFactory(delay, () {
      _timer = null;
      if (_disposed || !_enabled || !_appActive) {
        return;
      }
      _startFetch(manual: false);
    });
  }

  void _cancelTimer() {
    _timer?.cancel();
    _timer = null;
  }

  void _cancelTimerAndInflight() {
    _cancelTimer();
    _generation += 1;
    _inFlight = false;
    _activeFetch = null;
    final token = _activeCancelToken;
    _activeCancelToken = null;
    token?.cancel();
    _isFetching = false;
  }

  void _emit() {
    if (_disposed) {
      return;
    }
    onStatus(currentStatus);
  }

  /// 取消所有定时器与在途请求，之后不再触发任何回调。
  void dispose() {
    if (_disposed) {
      return;
    }
    _disposed = true;
    _enabled = false;
    _generation += 1;
    _cancelTimer();
    final token = _activeCancelToken;
    _activeCancelToken = null;
    token?.cancel();
    _inFlight = false;
    _activeFetch = null;
    _isFetching = false;
  }
}
