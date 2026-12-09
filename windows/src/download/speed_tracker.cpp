#ifndef NOMINMAX
#define NOMINMAX
#endif

#include "speed_tracker.h"
#include "../util/cache_utils.h"

#include <algorithm>

namespace xue_hua_navite_cache_manager {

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
