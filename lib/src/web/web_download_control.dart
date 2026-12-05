import 'dart:async';
import 'dart:math' as math;

import 'package:web/web.dart' as web;

/// 活跃下载任务的取消与暂停控制句柄。
///
/// Cancellation and pause control handle for an active Web download.
final class WebDownloadControl {
  /// 构造下载控制句柄。
  ///
  /// Constructs a Web download control handle.
  WebDownloadControl();

  /// 标记是否触发暂停 / Whether pause has been requested.
  bool paused = false;

  /// 标记是否触发取消 / Whether cancel has been requested.
  bool canceled = false;

  /// 取消时是否删除临时断点 / Whether to delete partial data on cancel.
  bool deletePartialOnCancel = true;

  /// 当前活跃的所有 `AbortController` 集合 / Active `AbortController` instances.
  final Set<web.AbortController> controllers = <web.AbortController>{};

  /// 是否已处于暂停或取消状态 / Whether either paused or canceled.
  bool get isStopped => paused || canceled;

  /// 立即中止当前任务关联的全部 `fetch()` 请求。
  ///
  /// Immediately aborts all active `fetch()` requests belonging to this task.
  void abortAll() {
    for (final web.AbortController c in List<web.AbortController>.from(
      controllers,
    )) {
      try {
        c.abort();
      } catch (_) {}
    }
    controllers.clear();
  }
}

/// 异步全局连接计数信号量，用于限制 Web 端并发 `fetch()` 连接总数。
///
/// Async semaphore enforcing the global `maxTotalDownloadConnections` cap on Web.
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
  final List<Completer<void>> _waiters = <Completer<void>>[];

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

  /// 获取一个连接许可。
  ///
  /// Acquires one connection permit.
  ///
  /// 返回 / Returns:
  /// 获取许可后完成的 [Future] / A [Future] that completes once a permit is acquired.
  Future<void> acquire() {
    if (_inUse < _maxPermits) {
      _inUse++;
      return Future<void>.value();
    }
    final Completer<void> completer = Completer<void>();
    _waiters.add(completer);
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
      final Completer<void> next = _waiters.removeAt(0);
      if (!next.isCompleted) {
        _inUse++;
        next.complete();
      }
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
