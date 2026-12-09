#include "connection_semaphore.h"

#include <algorithm>
#include <chrono>

namespace xue_hua_cache {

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

}  // namespace xue_hua_cache
