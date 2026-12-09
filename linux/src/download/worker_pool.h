#ifndef XUE_HUA_NAVITE_CACHE_MANAGER_LINUX_SRC_DOWNLOAD_WORKER_POOL_H_
#define XUE_HUA_NAVITE_CACHE_MANAGER_LINUX_SRC_DOWNLOAD_WORKER_POOL_H_

#include <condition_variable>
#include <functional>
#include <mutex>
#include <queue>
#include <thread>
#include <vector>

namespace xue_hua_cache {

/// 有界后台工作线程池，用于隔离网络下载与磁盘 I/O 操作。
/// Bounded background worker pool separating network downloads and disk I/O.
class WorkerPool {
 public:
  explicit WorkerPool(int limit);
  WorkerPool(const WorkerPool&) = delete;
  WorkerPool& operator=(const WorkerPool&) = delete;
  ~WorkerPool();

  /// 调整最大并发工作线程数。
  /// Updates the maximum concurrent worker limit.
  void SetLimit(int limit);

  /// 投递一个异步任务到工作队列。
  /// Enqueues an asynchronous task for execution.
  bool Post(std::function<void()> job);

  /// 停止接收新任务并等待现有线程退出 / Stops accepting jobs and joins workers.
  void Shutdown();

 private:
  void EnsureWorkersLocked();
  void Loop();

  std::mutex mu_;
  std::condition_variable cv_;
  std::queue<std::function<void()>> jobs_;
  std::vector<std::thread> workers_;
  int limit_ = 4;
  int active_ = 0;
  bool stopping_ = false;
};

/// 获取下载任务专用线程池。
/// Returns the worker pool dedicated to network download pipelines.
WorkerPool& GetDownloadPool();

/// 获取磁盘与索引 I/O 专用线程池。
/// Returns the worker pool dedicated to disk and index I/O operations.
WorkerPool& GetIoPool();

}  // namespace xue_hua_cache

#endif  // XUE_HUA_NAVITE_CACHE_MANAGER_LINUX_SRC_DOWNLOAD_WORKER_POOL_H_
