#ifndef FLUTTER_PLUGIN_XUE_HUA_NAVITE_CACHE_MANAGER_SRC_DOWNLOAD_DOWNLOAD_CONTROL_H_
#define FLUTTER_PLUGIN_XUE_HUA_NAVITE_CACHE_MANAGER_SRC_DOWNLOAD_DOWNLOAD_CONTROL_H_

#include <atomic>
#include <memory>
#include <mutex>
#include <vector>

#include "active_win_http_handle.h"

namespace xue_hua_navite_cache_manager {

/// 活跃下载任务的无锁状态标志与活跃 WinHTTP 句柄中断控制器。
///
/// Thread-safe pause/cancel controller tracking active WinHTTP request handles so
/// pause/cancel immediately unblocks `WinHttpReceiveResponse` / `WinHttpReadData`.
struct DownloadControl {
  std::atomic<bool> paused{false};
  std::atomic<bool> canceled{false};
  std::atomic<bool> delete_partial_on_cancel{true};

  bool IsStopped() const {
    return paused.load(std::memory_order_acquire) ||
           canceled.load(std::memory_order_acquire);
  }

  /// 注册活跃请求句柄；若任务已停止则立刻关闭句柄 / Registers an active handle, aborting immediately if stopped.
  void RegisterHandle(const std::shared_ptr<ActiveWinHttpHandle>& handle);

  /// 注销已结束的请求句柄 / Unregisters a completed request handle.
  void UnregisterHandle(const std::shared_ptr<ActiveWinHttpHandle>& handle);

  /// 立即关闭当前任务关联的所有活跃 WinHTTP 请求句柄 / Aborts all active WinHTTP handles for this task.
  void AbortAllHandles();

 private:
  std::mutex handles_mu_;
  std::vector<std::shared_ptr<ActiveWinHttpHandle>> active_handles_;
};

}  // namespace xue_hua_navite_cache_manager

#endif  // FLUTTER_PLUGIN_XUE_HUA_NAVITE_CACHE_MANAGER_SRC_DOWNLOAD_DOWNLOAD_CONTROL_H_
