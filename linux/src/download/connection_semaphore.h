#ifndef XUE_HUA_NAVITE_CACHE_MANAGER_LINUX_SRC_DOWNLOAD_CONNECTION_SEMAPHORE_H_
#define XUE_HUA_NAVITE_CACHE_MANAGER_LINUX_SRC_DOWNLOAD_CONNECTION_SEMAPHORE_H_

#include <condition_variable>
#include <functional>
#include <memory>
#include <mutex>

#include "download_control.h"

namespace xue_hua_cache {

/// 全局 HTTP 连接并发信号量，防止多文件并发 × 多分片导致连接与 FD 耗尽。
/// Global HTTP connection semaphore capping active `curl` transfers across all
/// files and chunk workers.
class ConnectionSemaphore {
 public:
  explicit ConnectionSemaphore(int limit);

  /// 动态更新全局最大并发连接上限并唤醒等待者。
  /// Dynamically updates the global connection limit and notifies waiters.
  void SetLimit(int limit);

  /// 唤醒全部等待连接许可的线程 / Wakes all threads waiting for a permit.
  void NotifyAll();

  /// 获取一个连接许可；若 `control` 停止或 `should_stop` 返回真则立即返回 `false`。
  /// Acquires a permit; returns `false` immediately if stopped or
  /// `should_stop()` is true.
  bool Acquire(const std::shared_ptr<DownloadControl>& control,
               const std::function<bool()>& should_stop = nullptr);

  /// 释放一个连接许可并唤醒下一个等待者。
  /// Releases a connection permit and wakes the next waiter.
  void Release();

 private:
  std::mutex mu_;
  std::condition_variable cv_;
  int limit_ = 12;
  int active_ = 0;
};

/// 获取全局共享的连接并发信号量实例。
/// Returns the global shared `ConnectionSemaphore` singleton.
ConnectionSemaphore& GetConnectionSemaphore();

}  // namespace xue_hua_cache

#endif  // XUE_HUA_NAVITE_CACHE_MANAGER_LINUX_SRC_DOWNLOAD_CONNECTION_SEMAPHORE_H_
