#ifndef XUE_HUA_NAVITE_CACHE_MANAGER_LINUX_SRC_DOWNLOAD_CHUNKED_DOWNLOAD_ENGINE_H_
#define XUE_HUA_NAVITE_CACHE_MANAGER_LINUX_SRC_DOWNLOAD_CHUNKED_DOWNLOAD_ENGINE_H_

#include <functional>
#include <set>
#include <string>

#include "../model/download_outcome.h"
#include "../model/download_request.h"
#include "pending_download_request.h"

namespace xue_hua_cache {

std::set<std::string> GetActiveDownloadKeys();

void ScheduleDownload(const DownloadRequest& request,
                      ProgressEmitter progress_emitter,
                      std::function<void(const DownloadOutcome&)> callback);

bool CancelInFlightDownload(const std::string& key_or_url, bool delete_partial);

bool PauseInFlightDownload(const std::string& key_or_url);

void AbortAllInFlightDownloads();

}  // namespace xue_hua_cache

#endif  // XUE_HUA_NAVITE_CACHE_MANAGER_LINUX_SRC_DOWNLOAD_CHUNKED_DOWNLOAD_ENGINE_H_
