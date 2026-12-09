#ifndef NOMINMAX
#define NOMINMAX
#endif

#include "connection_permit_limiter.h"

#include <algorithm>
#include <chrono>

namespace xue_hua_navite_cache_manager {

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

}  // namespace xue_hua_navite_cache_manager
