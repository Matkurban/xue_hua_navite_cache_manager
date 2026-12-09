#ifndef FLUTTER_PLUGIN_XUE_HUA_NAVITE_CACHE_MANAGER_SRC_DOWNLOAD_PENDING_DOWNLOAD_REQUEST_H_
#define FLUTTER_PLUGIN_XUE_HUA_NAVITE_CACHE_MANAGER_SRC_DOWNLOAD_PENDING_DOWNLOAD_REQUEST_H_

#include <functional>

#include "../../messages.g.h"
#include "download_outcome.h"

namespace xue_hua_navite_cache_manager {

/// 停止中同键下载完成后自动重调度的排队请求 / Queued request to re-schedule after a stopping download finishes.
struct PendingDownloadRequest {
  WireCacheRequest request;
  std::function<void(const DownloadOutcome&)> callback;
};

}  // namespace xue_hua_navite_cache_manager

#endif  // FLUTTER_PLUGIN_XUE_HUA_NAVITE_CACHE_MANAGER_SRC_DOWNLOAD_PENDING_DOWNLOAD_REQUEST_H_
