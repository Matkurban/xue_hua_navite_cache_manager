#ifndef FLUTTER_PLUGIN_XUE_HUA_NAVITE_CACHE_MANAGER_SRC_DOWNLOAD_WORKER_JOIN_GUARD_H_
#define FLUTTER_PLUGIN_XUE_HUA_NAVITE_CACHE_MANAGER_SRC_DOWNLOAD_WORKER_JOIN_GUARD_H_

#include <thread>
#include <vector>

namespace xue_hua_navite_cache_manager {

/// 线程组 RAII 汇合守卫，确保异常路径下所有已启动工作线程都能安全 `join()`。
///
/// RAII guard joining all spawned worker threads on scope exit.
struct WorkerJoinGuard {
  std::vector<std::thread>& threads;
  explicit WorkerJoinGuard(std::vector<std::thread>& t) : threads(t) {}
  ~WorkerJoinGuard() {
    for (auto& t : threads) {
      if (t.joinable()) t.join();
    }
  }
};

}  // namespace xue_hua_navite_cache_manager

#endif  // FLUTTER_PLUGIN_XUE_HUA_NAVITE_CACHE_MANAGER_SRC_DOWNLOAD_WORKER_JOIN_GUARD_H_
