#ifndef NOMINMAX
#define NOMINMAX
#endif

#include "cache_types.h"
#include "cache_utils.h"

#include <windows.h>
#include <winhttp.h>

#include <algorithm>
#include <chrono>

namespace xue_hua_navite_cache_manager {

WireCacheEntry CacheRecord::ToWireEntry() const {
  return WireCacheEntry(
      key, url, file_path, size_bytes, created_at_ms, last_accessed_at_ms,
      expires_at_ms, hit_count, tag.empty() ? nullptr : &tag,
      mime_type.empty() ? nullptr : &mime_type, etag.empty() ? nullptr : &etag,
      last_modified.empty() ? nullptr : &last_modified,
      checksum.empty() ? nullptr : &checksum,
      WireChecksumFromString(checksum_algorithm), pinned);
}

int64_t PartialDownloadMeta::DownloadedBytes() const {
  int64_t sum = 0;
  for (const auto& c : chunks) {
    sum += std::min<int64_t>(c.downloaded, c.Length());
  }
  return sum;
}

int PartialDownloadMeta::CompletedChunks() const {
  int count = 0;
  for (const auto& c : chunks) {
    if (c.IsComplete()) count++;
  }
  return count;
}

WireCacheIncompleteDownload PartialDownloadMeta::ToWire() const {
  return WireCacheIncompleteDownload(
      key, url, total_bytes, DownloadedBytes(),
      static_cast<int64_t>(chunks.size()),
      static_cast<int64_t>(CompletedChunks()), etag.empty() ? nullptr : &etag,
      last_modified.empty() ? nullptr : &last_modified, updated_at_ms,
      expires_at_ms);
}

void ActiveWinHttpHandle::CloseOnce() {
  HINTERNET to_close = nullptr;
  {
    std::lock_guard<std::mutex> lock(mu);
    if (!closed && request_handle != nullptr) {
      to_close = static_cast<HINTERNET>(request_handle);
      request_handle = nullptr;
      closed = true;
    } else {
      closed = true;
    }
  }
  if (to_close != nullptr) {
    WinHttpCloseHandle(to_close);
  }
}

void DownloadControl::RegisterHandle(
    const std::shared_ptr<ActiveWinHttpHandle>& handle) {
  if (!handle) return;
  {
    std::lock_guard<std::mutex> lock(handles_mu_);
    active_handles_.push_back(handle);
  }
  if (IsStopped()) {
    handle->CloseOnce();
  }
}

void DownloadControl::UnregisterHandle(
    const std::shared_ptr<ActiveWinHttpHandle>& handle) {
  if (!handle) return;
  std::lock_guard<std::mutex> lock(handles_mu_);
  active_handles_.erase(
      std::remove(active_handles_.begin(), active_handles_.end(), handle),
      active_handles_.end());
}

void DownloadControl::AbortAllHandles() {
  std::vector<std::shared_ptr<ActiveWinHttpHandle>> snapshot;
  {
    std::lock_guard<std::mutex> lock(handles_mu_);
    snapshot = active_handles_;
  }
  for (const auto& h : snapshot) {
    if (h) h->CloseOnce();
  }
}

ConnectionPermitLimiter::ConnectionPermitLimiter(int initial_limit)
    : max_limit_(std::max(1, initial_limit)) {}

void ConnectionPermitLimiter::UpdateLimit(int new_limit) {
  {
    std::lock_guard<std::mutex> lock(mu_);
    max_limit_ = std::max(1, new_limit);
  }
  cv_.notify_all();
}

void ConnectionPermitLimiter::NotifyAll() { cv_.notify_all(); }

bool ConnectionPermitLimiter::Acquire(
    const std::shared_ptr<DownloadControl>& control,
    const std::function<bool()>& should_stop) {
  std::unique_lock<std::mutex> lock(mu_);
  while ((!control || !control->IsStopped()) &&
         (!should_stop || !should_stop())) {
    if (active_ < max_limit_) {
      active_++;
      return true;
    }
    cv_.wait_for(lock, std::chrono::milliseconds(50));
  }
  return false;
}

void ConnectionPermitLimiter::Release() {
  {
    std::lock_guard<std::mutex> lock(mu_);
    if (active_ > 0) active_--;
  }
  cv_.notify_all();
}

int ConnectionPermitLimiter::ActiveCount() const {
  std::lock_guard<std::mutex> lock(mu_);
  return active_;
}

SpeedTracker::SpeedTracker(int64_t initial_bytes)
    : last_bytes_(initial_bytes), last_sample_ms_(CurrentTimeMs()) {}

int64_t SpeedTracker::Sample(int64_t current_bytes) {
  std::lock_guard<std::mutex> lock(mu_);
  const int64_t now = CurrentTimeMs();
  const int64_t dt = now - last_sample_ms_;
  if (dt >= 250) {
    const int64_t delta = std::max<int64_t>(0, current_bytes - last_bytes_);
    const double instant = static_cast<double>(delta) * 1000.0 / dt;
    ewma_speed_ =
        (ewma_speed_ <= 0.0) ? instant : (ewma_speed_ * 0.65 + instant * 0.35);
    last_bytes_ = current_bytes;
    last_sample_ms_ = now;
  }
  return std::max<int64_t>(0, static_cast<int64_t>(ewma_speed_));
}

}  // namespace xue_hua_navite_cache_manager
