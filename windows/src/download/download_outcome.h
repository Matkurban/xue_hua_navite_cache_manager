#ifndef FLUTTER_PLUGIN_XUE_HUA_NAVITE_CACHE_MANAGER_SRC_DOWNLOAD_DOWNLOAD_OUTCOME_H_
#define FLUTTER_PLUGIN_XUE_HUA_NAVITE_CACHE_MANAGER_SRC_DOWNLOAD_DOWNLOAD_OUTCOME_H_

#include <cstdint>
#include <functional>
#include <optional>
#include <string>

#include "../../messages.g.h"

namespace xue_hua_navite_cache_manager {

/// 单次下载请求的最终执行结果 / Outcome of a scheduled download request.
struct DownloadOutcome {
  bool ok = false;
  std::optional<WireCacheFetchResult> result;
  std::string error_code;
  std::string error_msg;
};

/// 进度事件发送回调 / Progress event emitter callback.
using ProgressCallback = std::function<void(const std::string& key,
                                            const std::string& url,
                                            WireCacheTransferState state,
                                            int64_t bytes_received,
                                            int64_t total_bytes,
                                            const std::string& file_path,
                                            const std::string& error_message,
                                            int64_t speed_bytes_per_second,
                                            int64_t active_threads,
                                            int64_t completed_chunks,
                                            int64_t total_chunks,
                                            bool is_chunked,
                                            bool is_resumed)>;

}  // namespace xue_hua_navite_cache_manager

#endif  // FLUTTER_PLUGIN_XUE_HUA_NAVITE_CACHE_MANAGER_SRC_DOWNLOAD_DOWNLOAD_OUTCOME_H_
