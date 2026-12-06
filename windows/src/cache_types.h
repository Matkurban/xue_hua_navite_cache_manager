#ifndef FLUTTER_PLUGIN_XUE_HUA_NAVITE_CACHE_MANAGER_CACHE_TYPES_H_
#define FLUTTER_PLUGIN_XUE_HUA_NAVITE_CACHE_MANAGER_CACHE_TYPES_H_

#include <atomic>
#include <condition_variable>
#include <cstdint>
#include <functional>
#include <map>
#include <memory>
#include <mutex>
#include <optional>
#include <string>
#include <vector>

#include "../messages.g.h"

namespace xue_hua_navite_cache_manager {

/// Windows 端缓存与分片下载全局配置结构体。
///
/// Global cache, chunked download, and resumable checkpoint configuration for Windows.
struct CacheConfig {
  int64_t max_disk_cache_bytes = 500LL * 1024LL * 1024LL;
  int max_entries = 20000;
  int64_t default_ttl_seconds = 7LL * 24LL * 3600LL;
  std::string eviction_policy = "lru";
  std::string cache_subdirectory = "xue_hua_network_cache";
  int max_concurrent_downloads = 4;
  int connect_timeout_ms = 15000;
  int read_timeout_ms = 30000;
  std::map<std::string, std::string> default_headers;
  bool respect_http_cache_headers = true;
  bool auto_trim_on_write = true;

  bool enable_chunked_download = true;
  int chunk_download_threads = 3;
  int64_t min_chunked_download_bytes = 1LL * 1024LL * 1024LL;
  int64_t chunk_size_bytes = 2LL * 1024LL * 1024LL;
  bool enable_resumable_download = true;
  int max_chunk_retries = 3;
  int64_t chunk_retry_delay_ms = 500;
  int64_t incomplete_download_ttl_seconds = 24LL * 3600LL;
  int max_total_download_connections = 12;
};

/// 磁盘缓存条目元数据记录。
///
/// Metadata record for a committed cached file entry on Windows.
struct CacheRecord {
  std::string key;
  std::string url;
  std::string file_path;
  int64_t size_bytes = 0;
  int64_t created_at_ms = 0;
  int64_t last_accessed_at_ms = 0;
  int64_t expires_at_ms = 0;
  int64_t hit_count = 0;
  std::string tag;
  std::string mime_type;
  std::string etag;
  std::string last_modified;
  std::string checksum;
  std::string checksum_algorithm = "none";
  bool pinned = false;

  /// 判断条目在 [now_ms] 时刻是否已过期 / Returns whether the entry is expired at [now_ms].
  bool IsExpired(int64_t now_ms) const {
    return expires_at_ms > 0 && now_ms > expires_at_ms;
  }

  /// 转换为 Pigeon 传输层条目 / Converts to Pigeon wire entry.
  WireCacheEntry ToWireEntry() const;
};

/// 单个分片的断点状态记录（所有并发读写均由外层协调互斥锁保护）。
///
/// Checkpoint record for a single download chunk (synchronized via coordinator mutex).
struct ChunkMeta {
  int index = 0;
  int64_t start = 0;
  int64_t end = 0;
  int64_t downloaded = 0;

  int64_t Length() const { return end >= start ? (end - start + 1) : 0; }
  bool IsComplete() const { return downloaded >= Length(); }
};

/// 持久化在 `<key>.partial.meta` 中的未完成下载断点元数据。
///
/// Persistent partial download checkpoint metadata stored in `<key>.partial.meta`.
struct PartialDownloadMeta {
  std::string key;
  std::string url;
  int64_t total_bytes = 0;
  std::string content_type;
  std::string etag;
  std::string last_modified;
  std::string cache_control;
  int64_t updated_at_ms = 0;
  int64_t expires_at_ms = 0;
  std::vector<ChunkMeta> chunks;

  int64_t DownloadedBytes() const;
  int CompletedChunks() const;
  WireCacheIncompleteDownload ToWire() const;
};

/// HTTP `Content-Range` 响应头解析结果。
///
/// Parsed HTTP `Content-Range` header values.
struct ContentRangeInfo {
  int64_t start = 0;
  int64_t end = 0;
  int64_t total = 0;
};

/// 带归属权防重复关闭保护的活跃 WinHTTP 请求句柄包装器。
///
/// Ownership-guarded wrapper around an active WinHTTP `HINTERNET` request handle
/// that prevents double `WinHttpCloseHandle` across concurrent cancel/cleanup paths.
struct ActiveWinHttpHandle {
  std::mutex mu;
  void* request_handle = nullptr;
  bool closed = false;

  /// 线程安全地关闭底层请求句柄（最多执行一次）/ Thread-safely closes the handle at most once.
  void CloseOnce();
};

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

/// 滑动窗口 EWMA 下载速率平滑计算器。
///
/// Sliding-window EWMA real-time download speed tracker.
class SpeedTracker {
 public:
  explicit SpeedTracker(int64_t initial_bytes);
  int64_t Sample(int64_t current_bytes);

 private:
  std::mutex mu_;
  int64_t last_bytes_ = 0;
  int64_t last_sample_ms_ = 0;
  double ewma_speed_ = 0.0;
};

}  // namespace xue_hua_navite_cache_manager

#endif  // FLUTTER_PLUGIN_XUE_HUA_NAVITE_CACHE_MANAGER_CACHE_TYPES_H_
