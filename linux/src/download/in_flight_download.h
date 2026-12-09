#ifndef XUE_HUA_NAVITE_CACHE_MANAGER_LINUX_SRC_DOWNLOAD_IN_FLIGHT_DOWNLOAD_H_
#define XUE_HUA_NAVITE_CACHE_MANAGER_LINUX_SRC_DOWNLOAD_IN_FLIGHT_DOWNLOAD_H_

#include <functional>
#include <memory>
#include <vector>

#include "../model/download_outcome.h"
#include "download_control.h"
#include "pending_download_request.h"

namespace xue_hua_cache {

/// 单个正在进行中的去重下载任务状态（包含控制器、等待者与停止后排队请求列表）。
/// State for an in-flight deduplicated download.
struct InFlightDownload {
  std::shared_ptr<DownloadControl> control =
      std::make_shared<DownloadControl>();
  std::vector<std::function<void(const DownloadOutcome&)>> waiters;
  std::vector<PendingDownloadRequest> pending_after_stop;
};

}  // namespace xue_hua_cache

#endif  // XUE_HUA_NAVITE_CACHE_MANAGER_LINUX_SRC_DOWNLOAD_IN_FLIGHT_DOWNLOAD_H_
