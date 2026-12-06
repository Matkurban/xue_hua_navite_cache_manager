#ifndef XUE_HUA_NAVITE_CACHE_MANAGER_LINUX_SRC_CACHE_TYPES_H_
#define XUE_HUA_NAVITE_CACHE_MANAGER_LINUX_SRC_CACHE_TYPES_H_

#include <flutter_linux/flutter_linux.h>
#include <glib.h>

#include <atomic>
#include <condition_variable>
#include <cstddef>
#include <cstdint>
#include <deque>
#include <functional>
#include <map>
#include <memory>
#include <mutex>
#include <optional>
#include <queue>
#include <string>
#include <thread>
#include <utility>
#include <vector>

#include "../messages.g.h"

namespace xue_hua_cache {

/// 单分片最小字节下限（64 KB）。
/// Minimum byte size for a single download chunk (64 KB).
constexpr int64_t kMinChunkBytes = 64LL * 1024LL;

/// 流式读写与哈希计算的缓冲区大小（64 KB）。
/// Buffer size used for streaming I/O and hash calculation (64 KB).
constexpr size_t kStreamBufferBytes = 64 * 1024;

/// 分片指数退避重试的最大延迟上限（10 秒）。
/// Maximum exponential backoff retry delay for chunk downloads (10 seconds).
constexpr int64_t kMaxRetryDelayMs = 10000;

/// 进度事件节流间隔（120 毫秒）。
/// Minimum interval between emitted progress events (120 ms).
constexpr int64_t kProgressThrottleMs = 120;

/// 将 Pigeon 校验算法枚举转换为规范小写字符串。
/// Converts a Pigeon checksum algorithm enum to its canonical lowercase string.
std::string ChecksumAlgToString(XueHuaCacheWireCacheChecksumAlgorithm alg);

/// 将规范小写字符串转换为 Pigeon 校验算法枚举。
/// Converts a canonical lowercase string to its Pigeon checksum algorithm enum.
XueHuaCacheWireCacheChecksumAlgorithm WireChecksumFromString(
    const std::string& raw);

/// 将 Pigeon 淘汰策略枚举转换为规范字符串。
/// Converts a Pigeon eviction policy enum to its canonical string name.
std::string EvictionPolicyToString(
    XueHuaCacheWireCacheEvictionPolicy policy);

/// 内存中维护的 Linux 磁盘缓存条目记录。
/// In-memory metadata record for a cached file on Linux.
struct LinuxCacheRecord {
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

  /// 判断当前缓存条目在指定时间戳是否已过期。
  /// Returns true if this cache record is expired at `now_ms`.
  bool IsExpired(int64_t now_ms) const {
    return expires_at_ms > 0 && now_ms > expires_at_ms;
  }

  /// 转换为 Pigeon Wire 层的 `XueHuaCacheWireCacheEntry` 对象。
  /// Converts this record to a newly allocated Pigeon wire cache entry.
  XueHuaCacheWireCacheEntry* ToWireEntry() const;
};

/// 解析后的 HTTP `Content-Range` 字节范围信息。
/// Parsed HTTP `Content-Range` byte span and total resource size.
struct ContentRangeInfo {
  bool valid = false;
  bool is_unsatisfied = false;
  int64_t start = 0;
  int64_t end = 0;
  int64_t total = -1;
};

/// 解析后的单次下载请求参数（包含 v1.4.0 分片与断点续传覆盖项）。
/// Parsed per-request download parameters including v1.4.0 chunked and
/// resumable overrides.
struct DownloadRequest {
  std::string url;
  std::string custom_key;
  std::string tag;
  std::string file_ext;
  std::map<std::string, std::string> headers;
  bool has_ttl = false;
  int64_t ttl_sec = 0;
  bool force_refresh = false;
  bool fallback_on_error = true;
  bool pinned = false;
  XueHuaCacheWireCacheChecksumAlgorithm checksum_alg =
      XUE_HUA_NAVITE_CACHE_MANAGER_WIRE_CACHE_CHECKSUM_ALGORITHM_NONE;
  std::string expected_checksum;
  std::optional<bool> enable_chunked_download;
  std::optional<int> chunk_download_threads;
  std::optional<int64_t> chunk_size_bytes;
  std::optional<bool> enable_resumable_download;
};

/// 从 Pigeon Wire 请求对象解析 `DownloadRequest`。
/// Parses a `DownloadRequest` from a Pigeon wire request object.
DownloadRequest ParseDownloadRequest(XueHuaCacheWireCacheRequest* wire);

/// 全局缓存管理器配置快照（线程安全只读副本）。
/// Thread-safe immutable snapshot of global cache manager configuration.
struct ConfigSnapshot {
  int64_t max_bytes = 500LL * 1024LL * 1024LL;
  int max_entries = 20000;
  int64_t default_ttl = 7LL * 24LL * 3600LL;
  std::string policy = "lru";
  int connect_timeout_ms = 15000;
  int read_timeout_ms = 30000;
  std::map<std::string, std::string> default_headers;
  bool respect_http = true;
  bool auto_trim = true;
  bool enable_chunked = true;
  int chunk_threads = 3;
  int64_t min_chunked_bytes = 1LL * 1024LL * 1024LL;
  int64_t chunk_size_bytes = 2LL * 1024LL * 1024LL;
  bool enable_resumable = true;
  int max_chunk_retries = 3;
  int chunk_retry_delay_ms = 500;
  int64_t incomplete_ttl_sec = 24LL * 3600LL;
  int max_total_connections = 12;
};

/// 单个分片的字节范围与已持久化写入进度。
/// Byte range and persisted progress state for a single download chunk.
struct ChunkSpec {
  int index = 0;
  int64_t start = 0;
  int64_t end = 0;
  int64_t written = 0;
  bool done = false;

  /// 返回该分片期望的总字节长度。
  /// Returns the expected byte length of this chunk.
  int64_t ExpectedLength() const { return end - start + 1; }
};

/// 磁盘断点元数据模型，对应 `<stem>.partial.meta` TSV 文件。
/// On-disk resumable checkpoint metadata stored in `<stem>.partial.meta`.
struct PartialCheckpoint {
  std::string key;
  std::string url;
  int64_t total_bytes = 0;
  std::string etag;
  std::string last_modified;
  std::string content_type;
  std::string cache_control;
  int64_t updated_at_ms = 0;
  int64_t expires_at_ms = 0;
  std::vector<ChunkSpec> chunks;

  /// 计算所有分片累计已下载的字节总数。
  /// Returns total downloaded bytes across all chunks.
  int64_t DownloadedBytes() const;

  /// 计算已完成的分片数量。
  /// Returns the count of completed chunks.
  int64_t CompletedChunks() const;

  /// 判断当前断点在指定时间戳是否已过期。
  /// Returns true if this checkpoint is expired at `now_ms`.
  bool IsExpired(int64_t now_ms) const {
    return expires_at_ms > 0 && now_ms > expires_at_ms;
  }
};

/// 解析后的 HTTP 响应头元数据（取自 `curl -D` 最终响应块）。
/// Parsed HTTP response headers from the final response block of `curl -D`.
struct HttpHeaderMeta {
  int status = 0;
  std::string etag;
  std::string last_modified;
  std::string content_type;
  std::string content_encoding;
  std::string cache_control;
  std::string content_range;
  int64_t content_length = -1;
  bool parsed = false;
};

/// 单次异步 `curl` 流式传输的执行结果。
/// Result of a single asynchronous `curl` streaming transfer.
struct CurlStreamResult {
  bool ok = false;
  bool aborted = false;
  HttpHeaderMeta headers;
  int64_t bytes_received = 0;
  std::string error;
};

/// 单次下载任务的最终结果（成功缓存条目或结构化错误）。
/// Final outcome of a download request (cached entry or structured error).
struct DownloadOutcome {
  bool ok = false;
  std::string error_code;
  std::string error_message;
  LinuxCacheRecord entry;
  XueHuaCacheWireCacheResultSource source =
      XUE_HUA_NAVITE_CACHE_MANAGER_WIRE_CACHE_RESULT_SOURCE_NETWORK_DOWNLOAD;
  bool has_http_status = false;
  int64_t http_status = 0;
  int64_t elapsed_ms = 0;
  bool used_chunked_download = false;
  bool resumed_from_partial = false;
  int64_t chunk_count = 1;
  int64_t threads_used = 1;
};

/// 构造失败的 `DownloadOutcome`。
/// Constructs a failed `DownloadOutcome`.
DownloadOutcome MakeFailure(const std::string& code,
                            const std::string& message);

/// 构造成功的 `DownloadOutcome`。
/// Constructs a successful `DownloadOutcome`.
DownloadOutcome MakeSuccess(const LinuxCacheRecord& entry,
                            XueHuaCacheWireCacheResultSource source,
                            bool has_http_status,
                            int64_t http_status,
                            int64_t elapsed_ms,
                            bool used_chunked = false,
                            bool resumed_from_partial = false,
                            int64_t chunk_count = 1,
                            int64_t threads_used = 1);

/// 将 `DownloadOutcome` 转换为 Pigeon Wire 层的 `XueHuaCacheWireCacheFetchResult`。
/// Converts a `DownloadOutcome` into a Pigeon wire fetch result object.
XueHuaCacheWireCacheFetchResult* OutcomeToWireResult(
    const DownloadOutcome& outcome);

/// 单个下载任务的无锁暂停/取消控制器与活跃 `curl` 子进程追踪器。
/// Lock-free pause/cancel controller tracking active child `curl` PIDs so
/// pause and cancel trigger immediate `SIGTERM` termination without PID reuse races.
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
  /// Interruptible backoff sleep waking immediately on pause, cancel, or [should_stop].
  void SleepInterruptible(int64_t ms,
                          const std::function<bool()>& should_stop = nullptr);
};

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
  /// Acquires a permit; returns `false` immediately if stopped or `should_stop()` is true.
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

/// 基于 2 秒滑动窗口的实时下载速率追踪器。
/// 2-second sliding-window transfer speed estimator.
class SpeedTracker {
 public:
  /// 记录新接收的字节数样本。
  /// Records newly received bytes in the sliding window.
  void AddBytes(int64_t bytes);

  /// 计算当前平滑下载速率（字节/秒）。
  /// Computes the smoothed transfer speed in bytes per second.
  int64_t BytesPerSecond();

 private:
  void PruneLocked(int64_t now);

  std::mutex mu_;
  std::deque<std::pair<int64_t, int64_t>> samples_;
  int64_t window_bytes_ = 0;
};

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

/// 进度事件派发回调签名（由插件层注入以切回 GLib 主线程通过 Pigeon 上报）。
/// Progress event emitter callback injected by the plugin to dispatch onto the
/// GLib main loop via Pigeon.
using ProgressEmitter = std::function<void(
    const std::string& key,
    const std::string& url,
    XueHuaCacheWireCacheTransferState state,
    int64_t bytes,
    int64_t total,
    const std::string& file_path,
    const std::string& error,
    int64_t speed_bps,
    int64_t active_threads,
    int64_t completed_chunks,
    int64_t total_chunks,
    bool is_chunked,
    bool is_resumed)>;

/// 等待旧任务停止后重新调度的排队请求项。
/// Queued request waiting for a stopping in-flight download to unwind.
struct PendingDownloadRequest {
  DownloadRequest request;
  ProgressEmitter progress_emitter;
  std::function<void(const DownloadOutcome&)> callback;
};

/// 单个正在进行中的去重下载任务状态（包含控制器、等待者与停止后排队请求列表）。
/// State for an in-flight deduplicated download.
struct InFlightDownload {
  std::shared_ptr<DownloadControl> control =
      std::make_shared<DownloadControl>();
  std::vector<std::function<void(const DownloadOutcome&)>> waiters;
  std::vector<PendingDownloadRequest> pending_after_stop;
};

}  // namespace xue_hua_cache

#endif  // XUE_HUA_NAVITE_CACHE_MANAGER_LINUX_SRC_CACHE_TYPES_H_
