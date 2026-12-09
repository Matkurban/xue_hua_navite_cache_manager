#include "speed_tracker.h"

#include <algorithm>

#include "../util/cache_utils.h"

namespace xue_hua_cache {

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

}  // namespace xue_hua_cache
