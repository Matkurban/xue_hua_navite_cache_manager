#ifndef XUE_HUA_NAVITE_CACHE_MANAGER_LINUX_SRC_PLUGIN_PREFETCH_STATE_H_
#define XUE_HUA_NAVITE_CACHE_MANAGER_LINUX_SRC_PLUGIN_PREFETCH_STATE_H_

#include <cstddef>
#include <mutex>
#include <vector>

#include "../model/download_outcome.h"

namespace xue_hua_cache {

/// 批量预取任务的聚合完成状态。
/// Aggregated completion state for a `prefetchAll` batch request.
struct PrefetchState {
  std::mutex mu;
  size_t remaining = 0;
  std::vector<DownloadOutcome> slots;
  bool posted = false;
};

}  // namespace xue_hua_cache

#endif  // XUE_HUA_NAVITE_CACHE_MANAGER_LINUX_SRC_PLUGIN_PREFETCH_STATE_H_
