#include "cache_types.h"

#include <signal.h>

#include <algorithm>
#include <chrono>
#include <climits>

#include "cache_utils.h"

namespace xue_hua_cache {

std::string ChecksumAlgToString(XueHuaCacheWireCacheChecksumAlgorithm alg) {
  switch (alg) {
    case XUE_HUA_NAVITE_CACHE_MANAGER_WIRE_CACHE_CHECKSUM_ALGORITHM_MD5:
      return "md5";
    case XUE_HUA_NAVITE_CACHE_MANAGER_WIRE_CACHE_CHECKSUM_ALGORITHM_SHA256:
      return "sha256";
    case XUE_HUA_NAVITE_CACHE_MANAGER_WIRE_CACHE_CHECKSUM_ALGORITHM_NONE:
    default:
      return "none";
  }
}

XueHuaCacheWireCacheChecksumAlgorithm WireChecksumFromString(
    const std::string& raw) {
  const std::string lower = AsciiLower(raw);
  if (lower == "md5") {
    return XUE_HUA_NAVITE_CACHE_MANAGER_WIRE_CACHE_CHECKSUM_ALGORITHM_MD5;
  }
  if (lower == "sha256") {
    return XUE_HUA_NAVITE_CACHE_MANAGER_WIRE_CACHE_CHECKSUM_ALGORITHM_SHA256;
  }
  return XUE_HUA_NAVITE_CACHE_MANAGER_WIRE_CACHE_CHECKSUM_ALGORITHM_NONE;
}

std::string EvictionPolicyToString(
    XueHuaCacheWireCacheEvictionPolicy policy) {
  switch (policy) {
    case XUE_HUA_NAVITE_CACHE_MANAGER_WIRE_CACHE_EVICTION_POLICY_LFU:
      return "lfu";
    case XUE_HUA_NAVITE_CACHE_MANAGER_WIRE_CACHE_EVICTION_POLICY_FIFO:
      return "fifo";
    case XUE_HUA_NAVITE_CACHE_MANAGER_WIRE_CACHE_EVICTION_POLICY_TTL_ONLY:
      return "ttlOnly";
    case XUE_HUA_NAVITE_CACHE_MANAGER_WIRE_CACHE_EVICTION_POLICY_LRU:
    default:
      return "lru";
  }
}

XueHuaCacheWireCacheEntry* LinuxCacheRecord::ToWireEntry() const {
  return xue_hua_cache_wire_cache_entry_new(
      key.c_str(), url.c_str(), file_path.c_str(), size_bytes, created_at_ms,
      last_accessed_at_ms, expires_at_ms, hit_count,
      tag.empty() ? nullptr : tag.c_str(),
      mime_type.empty() ? nullptr : mime_type.c_str(),
      etag.empty() ? nullptr : etag.c_str(),
      last_modified.empty() ? nullptr : last_modified.c_str(),
      checksum.empty() ? nullptr : checksum.c_str(),
      WireChecksumFromString(checksum_algorithm), pinned ? TRUE : FALSE);
}

DownloadRequest ParseDownloadRequest(XueHuaCacheWireCacheRequest* wire) {
  DownloadRequest request;
  if (!wire) return request;
  const gchar* raw_url = xue_hua_cache_wire_cache_request_get_url(wire);
  request.url = TrimAscii(raw_url ? raw_url : "");
  const gchar* raw_custom =
      xue_hua_cache_wire_cache_request_get_custom_key(wire);
  if (raw_custom) request.custom_key = raw_custom;
  const gchar* raw_tag = xue_hua_cache_wire_cache_request_get_tag(wire);
  if (raw_tag) request.tag = raw_tag;
  const gchar* raw_ext =
      xue_hua_cache_wire_cache_request_get_file_extension(wire);
  if (raw_ext) request.file_ext = raw_ext;
  request.headers =
      ExtractFlStringMap(xue_hua_cache_wire_cache_request_get_headers(wire));
  int64_t* ttl_ptr = xue_hua_cache_wire_cache_request_get_ttl_seconds(wire);
  if (ttl_ptr != nullptr) {
    request.has_ttl = true;
    request.ttl_sec = *ttl_ptr;
  }
  request.force_refresh =
      xue_hua_cache_wire_cache_request_get_force_refresh(wire) != FALSE;
  request.fallback_on_error =
      xue_hua_cache_wire_cache_request_get_fallback_to_cache_on_error(wire) !=
      FALSE;
  request.pinned = xue_hua_cache_wire_cache_request_get_pinned(wire) != FALSE;
  request.checksum_alg =
      xue_hua_cache_wire_cache_request_get_checksum_algorithm(wire);
  const gchar* raw_checksum =
      xue_hua_cache_wire_cache_request_get_expected_checksum(wire);
  if (raw_checksum) {
    request.expected_checksum = AsciiLower(TrimAscii(raw_checksum));
  }
  if (gboolean* chunked_ptr =
          xue_hua_cache_wire_cache_request_get_enable_chunked_download(wire)) {
    request.enable_chunked_download = (*chunked_ptr != FALSE);
  }
  if (int64_t* threads_ptr =
          xue_hua_cache_wire_cache_request_get_chunk_download_threads(wire)) {
    const int64_t clamped = std::min<int64_t>(
        std::max<int64_t>(1, *threads_ptr), static_cast<int64_t>(INT_MAX));
    request.chunk_download_threads = static_cast<int>(clamped);
  }
  if (int64_t* chunk_size_ptr =
          xue_hua_cache_wire_cache_request_get_chunk_size_bytes(wire)) {
    request.chunk_size_bytes = std::max(kMinChunkBytes, *chunk_size_ptr);
  }
  if (gboolean* resumable_ptr =
          xue_hua_cache_wire_cache_request_get_enable_resumable_download(
              wire)) {
    request.enable_resumable_download = (*resumable_ptr != FALSE);
  }
  return request;
}

int64_t PartialCheckpoint::DownloadedBytes() const {
  int64_t sum = 0;
  for (const auto& c : chunks) {
    sum +=
        c.done ? c.ExpectedLength() : std::min(c.written, c.ExpectedLength());
  }
  return sum;
}

int64_t PartialCheckpoint::CompletedChunks() const {
  int64_t count = 0;
  for (const auto& c : chunks) {
    if (c.done) count++;
  }
  return count;
}

DownloadOutcome MakeFailure(const std::string& code,
                            const std::string& message) {
  DownloadOutcome out;
  out.ok = false;
  out.error_code = code;
  out.error_message = message;
  return out;
}

DownloadOutcome MakeSuccess(const LinuxCacheRecord& entry,
                            XueHuaCacheWireCacheResultSource source,
                            bool has_http_status,
                            int64_t http_status,
                            int64_t elapsed_ms,
                            bool used_chunked,
                            bool resumed_from_partial,
                            int64_t chunk_count,
                            int64_t threads_used) {
  DownloadOutcome out;
  out.ok = true;
  out.entry = entry;
  out.source = source;
  out.has_http_status = has_http_status;
  out.http_status = http_status;
  out.elapsed_ms = elapsed_ms;
  out.used_chunked_download = used_chunked;
  out.resumed_from_partial = resumed_from_partial;
  out.chunk_count = chunk_count;
  out.threads_used = threads_used;
  return out;
}

XueHuaCacheWireCacheFetchResult* OutcomeToWireResult(
    const DownloadOutcome& outcome) {
  g_autoptr(XueHuaCacheWireCacheEntry) wire_entry = outcome.entry.ToWireEntry();
  int64_t status_val = outcome.http_status;
  return xue_hua_cache_wire_cache_fetch_result_new(
      wire_entry, outcome.source,
      outcome.has_http_status ? &status_val : nullptr, outcome.elapsed_ms,
      outcome.used_chunked_download ? TRUE : FALSE,
      outcome.resumed_from_partial ? TRUE : FALSE, outcome.chunk_count,
      outcome.threads_used);
}

void DownloadControl::RegisterPid(GPid pid) {
  std::lock_guard<std::mutex> lock(pid_mutex);
  active_pids.push_back(pid);
  if (IsStopped()) {
    ::kill(static_cast<pid_t>(pid), SIGTERM);
  }
}

void DownloadControl::UnregisterPid(GPid pid) {
  std::lock_guard<std::mutex> lock(pid_mutex);
  active_pids.erase(std::remove(active_pids.begin(), active_pids.end(), pid),
                    active_pids.end());
}

void DownloadControl::AbortAll() {
  {
    std::lock_guard<std::mutex> lock(pid_mutex);
    for (GPid pid : active_pids) {
      ::kill(static_cast<pid_t>(pid), SIGTERM);
    }
  }
  sleep_cv.notify_all();
  GetConnectionSemaphore().NotifyAll();
}

void DownloadControl::RequestPause() {
  paused.store(true, std::memory_order_release);
  AbortAll();
}

void DownloadControl::RequestCancel(bool remove_partial) {
  delete_partial.store(remove_partial, std::memory_order_release);
  canceled.store(true, std::memory_order_release);
  AbortAll();
}

void DownloadControl::SleepInterruptible(
    int64_t ms,
    const std::function<bool()>& should_stop) {
  if (ms <= 0 || IsStopped() || (should_stop && should_stop())) return;
  const auto deadline =
      std::chrono::steady_clock::now() + std::chrono::milliseconds(ms);
  std::unique_lock<std::mutex> lock(sleep_mutex);
  while (std::chrono::steady_clock::now() < deadline) {
    if (IsStopped() || (should_stop && should_stop())) return;
    const auto slice = std::min(
        deadline,
        std::chrono::steady_clock::now() + std::chrono::milliseconds(50));
    sleep_cv.wait_until(lock, slice, [this, &should_stop]() {
      return IsStopped() || (should_stop && should_stop());
    });
  }
}

ConnectionSemaphore::ConnectionSemaphore(int limit)
    : limit_(std::max(1, limit)) {}

void ConnectionSemaphore::SetLimit(int limit) {
  {
    std::lock_guard<std::mutex> lock(mu_);
    limit_ = std::max(1, limit);
  }
  cv_.notify_all();
}

void ConnectionSemaphore::NotifyAll() { cv_.notify_all(); }

bool ConnectionSemaphore::Acquire(
    const std::shared_ptr<DownloadControl>& control,
    const std::function<bool()>& should_stop) {
  std::unique_lock<std::mutex> lock(mu_);
  while (active_ >= limit_) {
    if ((control && control->IsStopped()) || (should_stop && should_stop())) {
      return false;
    }
    cv_.wait_for(lock, std::chrono::milliseconds(50));
  }
  if ((control && control->IsStopped()) || (should_stop && should_stop())) {
    return false;
  }
  active_++;
  return true;
}

void ConnectionSemaphore::Release() {
  {
    std::lock_guard<std::mutex> lock(mu_);
    if (active_ > 0) active_--;
  }
  cv_.notify_all();
}

ConnectionSemaphore& GetConnectionSemaphore() {
  static ConnectionSemaphore* sem = new ConnectionSemaphore(12);
  return *sem;
}

void SpeedTracker::AddBytes(int64_t bytes) {
  if (bytes <= 0) return;
  const int64_t now = CurrentTimeMs();
  std::lock_guard<std::mutex> lock(mu_);
  samples_.emplace_back(now, bytes);
  window_bytes_ += bytes;
  PruneLocked(now);
}

int64_t SpeedTracker::BytesPerSecond() {
  const int64_t now = CurrentTimeMs();
  std::lock_guard<std::mutex> lock(mu_);
  PruneLocked(now);
  if (samples_.empty() || window_bytes_ <= 0) return 0;
  const int64_t span_ms = std::max<int64_t>(250, now - samples_.front().first);
  return (window_bytes_ * 1000LL) / span_ms;
}

void SpeedTracker::PruneLocked(int64_t now) {
  while (!samples_.empty() && now - samples_.front().first > 2000) {
    window_bytes_ -= samples_.front().second;
    samples_.pop_front();
  }
}

WorkerPool::WorkerPool(int limit) : limit_(std::max(1, limit)) {}

WorkerPool::~WorkerPool() { Shutdown(); }

void WorkerPool::Shutdown() {
  std::vector<std::thread> to_join;
  {
    std::lock_guard<std::mutex> lock(mu_);
    stopping_ = true;
    to_join.swap(workers_);
  }
  cv_.notify_all();
  for (auto& worker : to_join) {
    if (worker.joinable()) worker.join();
  }
}

void WorkerPool::SetLimit(int limit) {
  if (limit < 1) limit = 1;
  std::lock_guard<std::mutex> lock(mu_);
  if (stopping_) return;
  limit_ = limit;
  EnsureWorkersLocked();
  cv_.notify_all();
}

bool WorkerPool::Post(std::function<void()> job) {
  {
    std::lock_guard<std::mutex> lock(mu_);
    if (stopping_) return false;
    EnsureWorkersLocked();
    jobs_.push(std::move(job));
  }
  cv_.notify_one();
  return true;
}

void WorkerPool::EnsureWorkersLocked() {
  while (static_cast<int>(workers_.size()) < limit_) {
    workers_.emplace_back([this]() { Loop(); });
  }
}

void WorkerPool::Loop() {
  for (;;) {
    std::function<void()> job;
    {
      std::unique_lock<std::mutex> lock(mu_);
      cv_.wait(lock, [this]() {
        return stopping_ || (!jobs_.empty() && active_ < limit_);
      });
      if (stopping_ || jobs_.empty()) return;
      job = std::move(jobs_.front());
      jobs_.pop();
      active_ += 1;
    }
    try {
      job();
    } catch (...) {
    }
    {
      std::lock_guard<std::mutex> lock(mu_);
      active_ -= 1;
    }
    cv_.notify_all();
  }
}

WorkerPool& GetDownloadPool() {
  static WorkerPool pool(4);
  return pool;
}

WorkerPool& GetIoPool() {
  static WorkerPool pool(4);
  return pool;
}

}  // namespace xue_hua_cache
