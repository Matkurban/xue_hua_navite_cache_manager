#ifndef FLUTTER_PLUGIN_XUE_HUA_NAVITE_CACHE_MANAGER_SRC_DOWNLOAD_SPEED_TRACKER_H_
#define FLUTTER_PLUGIN_XUE_HUA_NAVITE_CACHE_MANAGER_SRC_DOWNLOAD_SPEED_TRACKER_H_

#include <cstdint>
#include <mutex>

namespace xue_hua_navite_cache_manager {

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

#endif  // FLUTTER_PLUGIN_XUE_HUA_NAVITE_CACHE_MANAGER_SRC_DOWNLOAD_SPEED_TRACKER_H_
