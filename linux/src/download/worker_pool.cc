#include "worker_pool.h"

#include <algorithm>
#include <utility>

namespace xue_hua_cache {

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
