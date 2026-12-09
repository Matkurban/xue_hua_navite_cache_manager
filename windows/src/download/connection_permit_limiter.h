#ifndef FLUTTER_PLUGIN_XUE_HUA_NAVITE_CACHE_MANAGER_SRC_DOWNLOAD_CONNECTION_PERMIT_LIMITER_H_
#define FLUTTER_PLUGIN_XUE_HUA_NAVITE_CACHE_MANAGER_SRC_DOWNLOAD_CONNECTION_PERMIT_LIMITER_H_

#include <condition_variable>
#include <functional>
#include <memory>
#include <mutex>

#include "download_control.h"

namespace xue_hua_navite_cache_manager {

/// 支持暂停/取消毫秒级中断与动态上限调整的全局连接许可控制器。
///
/// Global HTTP connection permit limiter supporting interruptible waits and dynamic limit updates.
class ConnectionPermitLimiter {
 public:
  explicit ConnectionPermitLimiter(int initial_limit = 12);

  /// 动态更新最大连接数上限并唤醒等待者 / Smoothly updates the connection limit and wakes waiters.
  void UpdateLimit(int new_limit);

  /// 唤醒所有等待连接许可的线程 / Wakes all threads waiting for a connection permit.
  void NotifyAll();

  /// 申请一个连接许可，等待期间响应 [control] 的暂停/取消信号及可选停止谓词 [should_stop]。
  ///
  /// Acquires a permit, returning false if [control] is stopped or [should_stop] returns true.
  bool Acquire(const std::shared_ptr<DownloadControl>& control,
               const std::function<bool()>& should_stop = nullptr);

  /// 归还一个已获取的连接许可 / Releases one acquired connection permit.
  void Release();

  /// 返回当前活跃连接数 / Returns the current active permit count.
  int ActiveCount() const;

 private:
  mutable std::mutex mu_;
  std::condition_variable cv_;
  int max_limit_ = 12;
  int active_ = 0;
};

}  // namespace xue_hua_navite_cache_manager

#endif  // FLUTTER_PLUGIN_XUE_HUA_NAVITE_CACHE_MANAGER_SRC_DOWNLOAD_CONNECTION_PERMIT_LIMITER_H_
