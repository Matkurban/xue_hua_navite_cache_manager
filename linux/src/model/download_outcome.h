#ifndef XUE_HUA_NAVITE_CACHE_MANAGER_LINUX_SRC_MODEL_DOWNLOAD_OUTCOME_H_
#define XUE_HUA_NAVITE_CACHE_MANAGER_LINUX_SRC_MODEL_DOWNLOAD_OUTCOME_H_

#include <cstdint>
#include <string>

#include "../../messages.g.h"
#include "linux_cache_record.h"

namespace xue_hua_cache {

/// 单次下载任务的最终结果（成功缓存条目或结构化错误）。
/// Final outcome of a download request (cached entry or structured error).
struct DownloadOutcome {
  bool ok = false;
  std::string error_code;
  std::string error_message;
  LinuxCacheRecord entry;
  XueHuaCacheWireCacheResultSource source =
      XUE_HUA_NAVITE_CACHE_MANAGER_WIRE_CACHE_RESULT_SOURCE_NETWORK_DOWNLOAD;
  bool has_http_status = false;
  int64_t http_status = 0;
  int64_t elapsed_ms = 0;
  bool used_chunked_download = false;
  bool resumed_from_partial = false;
  int64_t chunk_count = 1;
  int64_t threads_used = 1;
};

/// 构造失败的 `DownloadOutcome`。
/// Constructs a failed `DownloadOutcome`.
DownloadOutcome MakeFailure(const std::string& code,
                            const std::string& message);

/// 构造成功的 `DownloadOutcome`。
/// Constructs a successful `DownloadOutcome`.
DownloadOutcome MakeSuccess(const LinuxCacheRecord& entry,
                            XueHuaCacheWireCacheResultSource source,
                            bool has_http_status,
                            int64_t http_status,
                            int64_t elapsed_ms,
                            bool used_chunked = false,
                            bool resumed_from_partial = false,
                            int64_t chunk_count = 1,
                            int64_t threads_used = 1);

/// 将 `DownloadOutcome` 转换为 Pigeon Wire 层的 `XueHuaCacheWireCacheFetchResult`。
/// Converts a `DownloadOutcome` into a Pigeon wire fetch result object.
XueHuaCacheWireCacheFetchResult* OutcomeToWireResult(
    const DownloadOutcome& outcome);

}  // namespace xue_hua_cache

#endif  // XUE_HUA_NAVITE_CACHE_MANAGER_LINUX_SRC_MODEL_DOWNLOAD_OUTCOME_H_
