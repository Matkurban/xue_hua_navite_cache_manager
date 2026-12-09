#ifndef FLUTTER_PLUGIN_XUE_HUA_NAVITE_CACHE_MANAGER_SRC_PLUGIN_PREFETCH_STATE_H_
#define FLUTTER_PLUGIN_XUE_HUA_NAVITE_CACHE_MANAGER_SRC_PLUGIN_PREFETCH_STATE_H_

#include <cstddef>
#include <mutex>
#include <optional>
#include <vector>

#include "../../messages.g.h"

namespace xue_hua_navite_cache_manager {

/// `PrefetchAll` 并发结果汇聚状态 / Aggregator state for concurrent `PrefetchAll` downloads.
struct PrefetchState {
  std::mutex mu;
  size_t remaining = 0;
  std::vector<std::optional<WireCacheEntry>> slots;
};

}  // namespace xue_hua_navite_cache_manager

#endif  // FLUTTER_PLUGIN_XUE_HUA_NAVITE_CACHE_MANAGER_SRC_PLUGIN_PREFETCH_STATE_H_
