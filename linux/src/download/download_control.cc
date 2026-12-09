#include "download_control.h"

#include <signal.h>

#include <algorithm>
#include <chrono>

#include "connection_semaphore.h"

namespace xue_hua_cache {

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

}  // namespace xue_hua_cache
