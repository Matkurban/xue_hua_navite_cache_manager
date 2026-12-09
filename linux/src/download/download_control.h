#ifndef XUE_HUA_NAVITE_CACHE_MANAGER_LINUX_SRC_DOWNLOAD_DOWNLOAD_CONTROL_H_
#define XUE_HUA_NAVITE_CACHE_MANAGER_LINUX_SRC_DOWNLOAD_DOWNLOAD_CONTROL_H_

#include <glib.h>

#include <atomic>
#include <condition_variable>
#include <cstdint>
#include <functional>
#include <mutex>
#include <vector>

namespace xue_hua_cache {

/// 单个下载任务的无锁暂停/取消控制器与活跃 `curl` 子进程追踪器。
/// Lock-free pause/cancel controller tracking active child `curl` PIDs so
/// pause and cancel trigger immediate `SIGTERM` termination without PID reuse
/// races.
struct DownloadControl {
  std::atomic<bool> canceled{false};
  std::atomic<bool> paused{false};
  std::atomic<bool> delete_partial{true};

  std::mutex pid_mutex;
  std::vector<GPid> active_pids;

  std::mutex sleep_mutex;
  std::condition_variable sleep_cv;

  /// 判断任务是否已收到暂停或取消信号。
  /// Returns true if the download has been paused or canceled.
  bool IsStopped() const {
    return canceled.load(std::memory_order_acquire) ||
           paused.load(std::memory_order_acquire);
  }

  /// 注册活跃子进程 PID；若此时任务已停止则立即在持锁下发送 SIGTERM。
  /// Registers an active child PID; sends SIGTERM under lock if already stopped.
  void RegisterPid(GPid pid);

  /// 注销即将 `waitpid` 回收的子进程 PID（必须在 `waitpid` 前调用以防 PID 复用竞态）。
  /// Unregisters a child PID before `waitpid` to prevent PID reuse races.
  void UnregisterPid(GPid pid);

  /// 在持锁下向全部活跃子进程发送 SIGTERM 并唤醒所有退避等待。
  /// Sends SIGTERM under `pid_mutex` to all active child PIDs and wakes sleeps.
  void AbortAll();

  /// 请求暂停任务（保留断点）。
  /// Requests pausing the download while preserving its checkpoint.
  void RequestPause();

  /// 请求取消任务（可选删除未完成断点文件）。
  /// Requests canceling the download, optionally removing partial files.
  void RequestCancel(bool remove_partial);

  /// 可中断的退避休眠（暂停、取消或可选 [should_stop] 为真时立即唤醒）。
  /// Interruptible backoff sleep waking immediately on pause, cancel, or
  /// [should_stop].
  void SleepInterruptible(int64_t ms,
                          const std::function<bool()>& should_stop = nullptr);
};

}  // namespace xue_hua_cache

#endif  // XUE_HUA_NAVITE_CACHE_MANAGER_LINUX_SRC_DOWNLOAD_DOWNLOAD_CONTROL_H_
