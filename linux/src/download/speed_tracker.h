#ifndef XUE_HUA_NAVITE_CACHE_MANAGER_LINUX_SRC_DOWNLOAD_SPEED_TRACKER_H_
#define XUE_HUA_NAVITE_CACHE_MANAGER_LINUX_SRC_DOWNLOAD_SPEED_TRACKER_H_

#include <cstdint>
#include <deque>
#include <mutex>
#include <utility>

namespace xue_hua_cache {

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

}  // namespace xue_hua_cache

#endif  // XUE_HUA_NAVITE_CACHE_MANAGER_LINUX_SRC_DOWNLOAD_SPEED_TRACKER_H_
