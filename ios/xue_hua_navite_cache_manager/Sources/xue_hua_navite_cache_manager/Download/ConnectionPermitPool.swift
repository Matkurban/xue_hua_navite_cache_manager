import Foundation

/// 支持按缓存键立即唤醒取消的连接许可池。
///
/// Global HTTP connection permit pool that tracks waiters per cache key so pause/cancel
/// immediately wakes and exits queued chunk requests.
internal final class ConnectionPermitPool: @unchecked Sendable {
  private let lock = NSLock()
  private var maxPermits: Int
  private var inUsePermits: Int = 0
  private var pendingWaiters: [ConnectionPermitWaiter] = []

  init(maxPermits: Int) {
    self.maxPermits = max(1, maxPermits)
  }

  /// 动态平滑更新连接数上限 / Dynamically updates the maximum permit limit.
  func updateLimit(_ newLimit: Int) {
    var granted: [(Bool) -> Void] = []
    lock.lock()
    maxPermits = max(1, newLimit)
    while inUsePermits < maxPermits && !pendingWaiters.isEmpty {
      inUsePermits += 1
      granted.append(pendingWaiters.removeFirst().callback)
    }
    lock.unlock()
    granted.forEach { $0(true) }
  }

  /// 申请一个连接许可；若成功回调 `true`，若在等待期间被暂停/取消则回调 `false` / Acquires a permit.
  func acquire(forKey key: String, _ callback: @escaping (Bool) -> Void) {
    lock.lock()
    if inUsePermits < maxPermits {
      inUsePermits += 1
      lock.unlock()
      callback(true)
    } else {
      pendingWaiters.append(ConnectionPermitWaiter(key: key, callback: callback))
      lock.unlock()
    }
  }

  /// 立即移除并唤醒指定缓存键的所有等待项（以取消状态 `false` 退出）/ Immediately wakes waiters for `key` with `false`.
  func cancelWaiters(forKey key: String) {
    var canceledCallbacks: [(Bool) -> Void] = []
    lock.lock()
    var remaining: [ConnectionPermitWaiter] = []
    for waiter in pendingWaiters {
      if waiter.key == key {
        canceledCallbacks.append(waiter.callback)
      } else {
        remaining.append(waiter)
      }
    }
    pendingWaiters = remaining
    lock.unlock()
    canceledCallbacks.forEach { $0(false) }
  }

  /// 归还一个已获取的连接许可并唤醒下一位等待者 / Releases one permit and wakes the next waiter.
  func release() {
    var nextCallback: ((Bool) -> Void)?
    lock.lock()
    inUsePermits = max(0, inUsePermits - 1)
    if inUsePermits < maxPermits && !pendingWaiters.isEmpty {
      inUsePermits += 1
      nextCallback = pendingWaiters.removeFirst().callback
    }
    lock.unlock()
    nextCallback?(true)
  }
}
