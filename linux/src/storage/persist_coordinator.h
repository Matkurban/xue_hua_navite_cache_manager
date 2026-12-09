#ifndef XUE_HUA_NAVITE_CACHE_MANAGER_LINUX_SRC_STORAGE_PERSIST_COORDINATOR_H_
#define XUE_HUA_NAVITE_CACHE_MANAGER_LINUX_SRC_STORAGE_PERSIST_COORDINATOR_H_

#include <atomic>
#include <chrono>
#include <condition_variable>
#include <functional>
#include <mutex>
#include <string>
#include <thread>

namespace xue_hua_cache {

/// 后台防抖索引持久化协调器，合并高频写入并在退出前自动刷盘。
/// Debounced background index persistence coordinator coalescing frequent
/// metadata updates and flushing cleanly on shutdown.
class PersistCoordinator {
 public:
  using FlushCallback = std::function<void(const std::string& override_subdir)>;

  PersistCoordinator(std::atomic<bool>& dirty_flag, FlushCallback flush_cb);
  PersistCoordinator(const PersistCoordinator&) = delete;
  PersistCoordinator& operator=(const PersistCoordinator&) = delete;
  ~PersistCoordinator();

  void Schedule();
  void FlushNow(const std::string& override_subdir = "");

 private:
  void Loop();

  std::atomic<bool>& dirty_flag_;
  FlushCallback flush_cb_;
  std::mutex mu_;
  std::mutex flush_mutex_;
  std::condition_variable cv_;
  std::thread thread_;
  bool stopping_ = false;
  bool scheduled_ = false;
  std::chrono::steady_clock::time_point deadline_{};
};

}  // namespace xue_hua_cache

#endif  // XUE_HUA_NAVITE_CACHE_MANAGER_LINUX_SRC_STORAGE_PERSIST_COORDINATOR_H_
