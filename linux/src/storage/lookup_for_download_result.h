#ifndef XUE_HUA_NAVITE_CACHE_MANAGER_LINUX_SRC_STORAGE_LOOKUP_FOR_DOWNLOAD_RESULT_H_
#define XUE_HUA_NAVITE_CACHE_MANAGER_LINUX_SRC_STORAGE_LOOKUP_FOR_DOWNLOAD_RESULT_H_

#include <optional>

#include "../model/download_outcome.h"
#include "../model/linux_cache_record.h"

namespace xue_hua_cache {

/// 查找已有缓存条目后的返回结果。
/// Lookup result returned when preparing a download request.
struct LookupForDownloadResult {
  bool has_existing = false;
  LinuxCacheRecord existing;
  std::optional<DownloadOutcome> fresh_hit;
};

}  // namespace xue_hua_cache

#endif  // XUE_HUA_NAVITE_CACHE_MANAGER_LINUX_SRC_STORAGE_LOOKUP_FOR_DOWNLOAD_RESULT_H_
