#ifndef NOMINMAX
#define NOMINMAX
#endif

#include "download_control.h"

#include <algorithm>

namespace xue_hua_navite_cache_manager {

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

}  // namespace xue_hua_navite_cache_manager
