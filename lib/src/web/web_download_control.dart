import 'dart:async';
import 'dart:math' as math;

import 'package:web/web.dart' as web;

/// 活跃下载任务的取消、暂停与同胞致命错误控制句柄。
///
/// Cancellation, pause, and sibling fatal-error control handle for an active Web download.
final class WebDownloadControl {
  /// 构造下载控制句柄。
  ///
  /// Constructs a Web download control handle.
  WebDownloadControl();

  /// 标记是否触发暂停 / Whether pause has been requested.
  bool paused = false;

  /// 标记是否触发取消 / Whether cancel has been requested.
  bool canceled = false;

  /// 标记是否因致命错误或远端变更而中止 / Whether aborted due to a fatal error or remote mutation.
  bool failed = false;

  /// 取消时是否删除临时断点 / Whether to delete partial data on cancel.
  bool deletePartialOnCancel = true;

  /// 当前活跃的所有 `AbortController` 集合 / Active `AbortController` instances.
  final Set<web.AbortController> controllers = <web.AbortController>{};

  final List<void Function()> _stopListeners = <void Function()>[];

  /// 是否已处于用户暂停或取消状态 / Whether either paused or canceled.
  bool get isStopped => paused || canceled;

  /// 是否已因暂停、取消或致命错误而中止 / Whether paused, canceled, or failed.
  bool get isAborted => paused || canceled || failed;

  /// 注册任务中止监听回调（若已中止则立即触发）。
  ///
  /// Registers a callback invoked when this download is paused, canceled, or failed.
  ///
  /// 参数 / Parameters:
  /// - [listener]: 中止时执行的回调函数 / Callback invoked on abort.
  void addStopListener(void Function() listener) {
    if (isAborted) {
      listener();
      return;
    }
    _stopListeners.add(listener);
  }

  /// 移除已注册的中止监听回调。
  ///
  /// Unregisters a previously added stop listener.
  ///
  /// 参数 / Parameters:
  /// - [listener]: 待移除的回调函数 / Callback to remove.
  void removeStopListener(void Function() listener) {
    _stopListeners.remove(listener);
  }

  /// 立即中止当前任务关联的全部 `fetch()` 请求并唤醒所有等待信号量的协程。
  ///
  /// Immediately aborts all active `fetch()` requests belonging to this task
  /// and wakes all waiters blocked on semaphore acquisition.
  void abortAll() {
    for (final web.AbortController c in List<web.AbortController>.from(
      controllers,
    )) {
      try {
        c.abort();
      } catch (_) {}
    }
    controllers.clear();
    if (_stopListeners.isNotEmpty) {
      final List<void Function()> listeners = List<void Function()>.from(
        _stopListeners,
      );
      _stopListeners.clear();
      for (final void Function() fn in listeners) {
        try {
          fn();
        } catch (_) {}
      }
    }
  }

  /// 标记致命错误并立即中止所有活跃请求与排队等待者。
  ///
  /// Marks the task as failed and immediately aborts all active requests and waiters.
  void markFailed() {
    failed = true;
    abortAll();
  }
}

final class _SemaphoreWaiter {
  _SemaphoreWaiter(this.completer, this.control, this.onStop);

  final Completer<bool> completer;
  final WebDownloadControl control;
  final void Function() onStop;
}

/// 异步全局连接计数信号量，支持暂停/取消/致命错误即时中断等待。
///
/// Async semaphore enforcing the global `maxTotalDownloadConnections` cap on Web
/// with immediate interruptible wakeup when a download stops or fails.
final class WebAsyncSemaphore {
  /// 构造容量为 [_maxPermits] 的信号量。
  ///
  /// Constructs a semaphore with [_maxPermits] permits.
  ///
  /// 参数 / Parameters:
  /// - [_maxPermits]: 最大并发连接数上限 / Maximum concurrent permit count.
  WebAsyncSemaphore(this._maxPermits);

  int _maxPermits;
  int _inUse = 0;
  final List<_SemaphoreWaiter> _waiters = <_SemaphoreWaiter>[];

  /// 动态更新最大连接数上限并唤醒可继续执行的等待者。
  ///
  /// Dynamically updates the maximum permit limit and drains queued waiters.
  ///
  /// 参数 / Parameters:
  /// - [limit]: 新的最大并发连接数 / New maximum permit count.
  void updateLimit(int limit) {
    _maxPermits = math.max(1, limit);
    _drain();
  }

  /// 获取一个连接许可；若 [control] 已暂停、取消或失败则立即返回 `false`。
  ///
  /// Acquires one connection permit; returns `false` immediately if [control] is aborted.
  ///
  /// 参数 / Parameters:
  /// - [control]: 当前下载控制句柄 / Active download control handle.
  ///
  /// 返回 / Returns:
  /// 成功获取许可返回 `true`，被中断返回 `false` / `true` if acquired, `false` if interrupted.
  Future<bool> acquire(WebDownloadControl control) {
    if (control.isAborted) {
      return Future<bool>.value(false);
    }
    if (_inUse < _maxPermits) {
      _inUse++;
      return Future<bool>.value(true);
    }
    final Completer<bool> completer = Completer<bool>();
    late final _SemaphoreWaiter waiter;
    void onStop() {
      _waiters.remove(waiter);
      if (!completer.isCompleted) {
        completer.complete(false);
      }
    }

    waiter = _SemaphoreWaiter(completer, control, onStop);
    _waiters.add(waiter);
    control.addStopListener(onStop);
    return completer.future;
  }

  /// 释放一个连接许可并唤醒下一个等待者。
  ///
  /// Releases one connection permit and wakes the next waiter if any.
  void release() {
    if (_inUse > 0) {
      _inUse--;
    }
    _drain();
  }

  /// 在存在可用连接许可时按 FIFO 顺序唤醒排队中的等待者。
  ///
  /// Wakes queued waiters in FIFO order while permit capacity is available.
  void _drain() {
    while (_inUse < _maxPermits && _waiters.isNotEmpty) {
      final _SemaphoreWaiter next = _waiters.removeAt(0);
      next.control.removeStopListener(next.onStop);
      if (next.completer.isCompleted) {
        continue;
      }
      if (next.control.isAborted) {
        next.completer.complete(false);
        continue;
      }
      _inUse++;
      next.completer.complete(true);
    }
  }
}

/// 基于滑动窗口与 EWMA 的下载速率平滑追踪器。
///
/// Sliding-window EWMA download speed tracker.
final class WebSpeedTracker {
  /// 构造速率追踪器。
  ///
  /// Constructs a speed tracker.
  ///
  /// 参数 / Parameters:
  /// - [initialBytes]: 初始已下载字节数 / Initial cumulative downloaded bytes.
  WebSpeedTracker(int initialBytes)
    : _lastBytes = initialBytes,
      _lastSampleMs = DateTime.now().millisecondsSinceEpoch;

  int _lastBytes;
  int _lastSampleMs;
  double _ewmaSpeed = 0.0;

  /// 根据最新累计字节数采样并返回平滑速率（字节/秒）。
  ///
  /// Samples latest cumulative bytes and returns smoothed speed in bytes/sec.
  ///
  /// 参数 / Parameters:
  /// - [currentBytes]: 当前累计接收字节数 / Current cumulative received bytes.
  ///
  /// 返回 / Returns:
  /// 平滑后的实时下载速率（字节/秒）/ Smoothed download speed in bytes per second.
  int sample(int currentBytes) {
    final int now = DateTime.now().millisecondsSinceEpoch;
    final int dt = now - _lastSampleMs;
    if (dt >= 250) {
      final int delta = math.max(0, currentBytes - _lastBytes);
      final double instant = delta * 1000.0 / dt;
      _ewmaSpeed = _ewmaSpeed <= 0.0
          ? instant
          : (_ewmaSpeed * 0.65 + instant * 0.35);
      _lastBytes = currentBytes;
      _lastSampleMs = now;
    }
    return _ewmaSpeed.round();
  }
}

/// 服务端文件变更触发重启的内部异常标记。
///
/// Internal exception signaling remote file mutation during chunked transfer.
final class WebRemoteMutationException implements Exception {
  /// 构造变更异常。
  ///
  /// Constructs a mutation exception.
  ///
  /// 参数 / Parameters:
  /// - [reason]: 变更原因描述 / Human-readable mutation reason.
  const WebRemoteMutationException(this.reason);

  /// 变更原因描述 / Description of the detected mutation.
  final String reason;
}
