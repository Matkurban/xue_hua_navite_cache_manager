#include "persist_coordinator.h"

#include <utility>

namespace xue_hua_cache {

PersistCoordinator::PersistCoordinator(std::atomic<bool>& dirty_flag,
                                       FlushCallback flush_cb)
    : dirty_flag_(dirty_flag), flush_cb_(std::move(flush_cb)) {
  thread_ = std::thread([this]() { Loop(); });
}

PersistCoordinator::~PersistCoordinator() {
  {
    std::lock_guard<std::mutex> lock(mu_);
    stopping_ = true;
    scheduled_ = true;
    deadline_ = std::chrono::steady_clock::now();
  }
  cv_.notify_all();
  if (thread_.joinable()) {
    thread_.join();
  }
}

void PersistCoordinator::Schedule() {
  dirty_flag_.store(true, std::memory_order_release);
  {
    std::lock_guard<std::mutex> lock(mu_);
    deadline_ =
        std::chrono::steady_clock::now() + std::chrono::milliseconds(600);
    scheduled_ = true;
  }
  cv_.notify_one();
}

void PersistCoordinator::FlushNow(const std::string& override_subdir) {
  std::lock_guard<std::mutex> flush_lock(flush_mutex_);
  if (flush_cb_) {
    flush_cb_(override_subdir);
  }
}

void PersistCoordinator::Loop() {
  std::unique_lock<std::mutex> lock(mu_);
  while (!stopping_) {
    if (!scheduled_) {
      cv_.wait(lock, [this]() { return stopping_ || scheduled_; });
      continue;
    }
    const auto target = deadline_;
    cv_.wait_until(lock, target, [this, target]() {
      return stopping_ || deadline_ != target;
    });
    if (stopping_) break;
    if (std::chrono::steady_clock::now() < deadline_) continue;
    scheduled_ = false;
    lock.unlock();
    FlushNow();
    lock.lock();
  }
  lock.unlock();
  FlushNow();
}

}  // namespace xue_hua_cache
