import 'dart:async';

/// 轻量取消令牌：用于中止进行中的请求并让定时器/切设备逻辑及时失效。
class CancelToken {
  bool _cancelled = false;
  final List<void Function()> _listeners = <void Function()>[];
  final Completer<void> _completer = Completer<void>();

  bool get isCancelled => _cancelled;

  Future<void> get cancelled => _completer.future;

  void addListener(void Function() listener) {
    if (_cancelled) {
      listener();
      return;
    }
    _listeners.add(listener);
  }

  void removeListener(void Function() listener) {
    _listeners.remove(listener);
  }

  void cancel() {
    if (_cancelled) {
      return;
    }
    _cancelled = true;
    if (!_completer.isCompleted) {
      _completer.complete();
    }
    final listeners = List<void Function()>.of(_listeners);
    _listeners.clear();
    for (final listener in listeners) {
      listener();
    }
  }
}
