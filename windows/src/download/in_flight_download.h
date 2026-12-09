#ifndef FLUTTER_PLUGIN_XUE_HUA_NAVITE_CACHE_MANAGER_SRC_DOWNLOAD_IN_FLIGHT_DOWNLOAD_H_
#define FLUTTER_PLUGIN_XUE_HUA_NAVITE_CACHE_MANAGER_SRC_DOWNLOAD_IN_FLIGHT_DOWNLOAD_H_

#include <functional>
#include <memory>
#include <vector>

#include "download_control.h"
#include "download_outcome.h"
#include "pending_download_request.h"

namespace xue_hua_navite_cache_manager {

/// 活跃中的合并下载任务状态 / Coalesced in-flight download state.
struct InFlightDownload {
  std::shared_ptr<DownloadControl> control;
  std::vector<std::function<void(const DownloadOutcome&)>> waiters;
  std::vector<PendingDownloadRequest> pending_after_stop;
};

}  // namespace xue_hua_navite_cache_manager

#endif  // FLUTTER_PLUGIN_XUE_HUA_NAVITE_CACHE_MANAGER_SRC_DOWNLOAD_IN_FLIGHT_DOWNLOAD_H_
