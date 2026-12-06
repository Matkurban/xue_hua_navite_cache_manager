#ifndef FLUTTER_PLUGIN_XUE_HUA_NAVITE_CACHE_MANAGER_CHUNKED_DOWNLOAD_ENGINE_H_
#define FLUTTER_PLUGIN_XUE_HUA_NAVITE_CACHE_MANAGER_CHUNKED_DOWNLOAD_ENGINE_H_

#include <condition_variable>
#include <cstdint>
#include <functional>
#include <map>
#include <memory>
#include <mutex>
#include <optional>
#include <queue>
#include <string>
#include <thread>
#include <vector>

#include "cache_storage_index.h"
#include "cache_types.h"

namespace xue_hua_navite_cache_manager {

/// 单次下载请求的最终执行结果 / Outcome of a scheduled download request.
struct DownloadOutcome {
  bool ok = false;
  std::optional<WireCacheFetchResult> result;
  std::string error_code;
  std::string error_msg;
};

/// 进度事件发送回调 / Progress event emitter callback.
using ProgressCallback = std::function<void(const std::string& key,
                                            const std::string& url,
                                            WireCacheTransferState state,
                                            int64_t bytes_received,
                                            int64_t total_bytes,
                                            const std::string& file_path,
                                            const std::string& error_message,
                                            int64_t speed_bytes_per_second,
                                            int64_t active_threads,
                                            int64_t completed_chunks,
                                            int64_t total_chunks,
                                            bool is_chunked,
                                            bool is_resumed)>;

/// Windows WinHTTP 零额外 RTT 首片探测多线程分片下载与断点续传引擎。
///
/// Windows WinHTTP zero-extra-RTT multi-threaded chunked download and resumable engine.
///
/// 关键并发与可靠性特性 / Key concurrency & reliability properties:
/// - 可中断 `ConnectionPermitLimiter` + `DownloadControl` 活跃 `HINTERNET` 句柄归属权中断，暂停/取消毫秒级生效；
/// - `chunk.downloaded` 与 `PartialDownloadMeta` 全部在 `coord_mu` 下同步读写，消除 C++ 数据竞争 UB；
/// - 首片（Chunk 0）读流中途失败自动交由分片重试流程从已落盘偏移续传；
/// - 暂停/取消尚未完全退出的同键请求自动排队等待旧任务收尾后再启动全新下载，避免立即续传误合并。
class ChunkedDownloadEngine {
 public:
  ChunkedDownloadEngine(CacheStorageIndex* storage,
                        ProgressCallback emit_progress);
  ~ChunkedDownloadEngine();

  ChunkedDownloadEngine(const ChunkedDownloadEngine&) = delete;
  ChunkedDownloadEngine& operator=(const ChunkedDownloadEngine&) = delete;

  /// 判断指定缓存键是否处于活跃下载状态 / Returns whether [key] is currently active.
  bool IsKeyActive(const std::string& key) const;

  /// 更新文件级并发池大小与全局连接池上限 / Updates file and global connection limits.
  void UpdateConcurrencyLimits(int max_concurrent_downloads,
                               int max_total_connections);

  /// 调度合并下载请求 / Schedules a coalesced download request.
  void ScheduleDownload(
      const WireCacheRequest& request,
      const std::function<void(const DownloadOutcome&)>& callback);

  /// 同步取消活跃下载并立即中止所有活跃 WinHTTP 句柄 / Synchronously cancels an active download.
  bool CancelDownload(const std::string& key_or_url,
                      bool delete_partial,
                      const std::function<void(std::function<void()>)>& post_io);

  /// 同步暂停活跃下载并立即中止所有活跃 WinHTTP 句柄 / Synchronously pauses an active download.
  bool PauseDownload(const std::string& key_or_url);

 private:
  struct PendingRequest {
    WireCacheRequest request;
    std::function<void(const DownloadOutcome&)> callback;
  };

  struct InFlightDownload {
    std::shared_ptr<DownloadControl> control;
    std::vector<std::function<void(const DownloadOutcome&)>> waiters;
    std::vector<PendingRequest> pending_after_stop;
  };

  DownloadOutcome ExecuteDownload(
      const WireCacheRequest& request,
      const std::shared_ptr<DownloadControl>& control);

  void FinishInFlight(const std::string& key,
                      const std::shared_ptr<InFlightDownload>& state,
                      const DownloadOutcome& outcome);

  void EnsureDownloadWorkers(int workers);
  void DownloadWorkerLoop();
  void PostDownloadJob(std::function<void()> job);

  CacheStorageIndex* storage_ = nullptr;
  ProgressCallback emit_progress_;
  ConnectionPermitLimiter conn_limiter_{12};

  mutable std::mutex flight_mutex_;
  std::map<std::string, std::shared_ptr<DownloadControl>> active_controls_;
  std::map<std::string, std::shared_ptr<InFlightDownload>> in_flight_;

  std::mutex pool_mutex_;
  std::condition_variable pool_cv_;
  std::queue<std::function<void()>> download_jobs_;
  std::vector<std::thread> download_workers_;
  bool pool_stopping_ = false;
  int max_concurrent_downloads_ = 4;
  int active_download_slots_ = 0;
};

}  // namespace xue_hua_navite_cache_manager

#endif  // FLUTTER_PLUGIN_XUE_HUA_NAVITE_CACHE_MANAGER_CHUNKED_DOWNLOAD_ENGINE_H_
