#ifndef FLUTTER_PLUGIN_XUE_HUA_NAVITE_CACHE_MANAGER_SRC_MODEL_CONTENT_RANGE_INFO_H_
#define FLUTTER_PLUGIN_XUE_HUA_NAVITE_CACHE_MANAGER_SRC_MODEL_CONTENT_RANGE_INFO_H_

#include <cstdint>

namespace xue_hua_navite_cache_manager {

/// HTTP `Content-Range` 响应头解析结果。
///
/// Parsed HTTP `Content-Range` header values.
struct ContentRangeInfo {
  int64_t start = 0;
  int64_t end = 0;
  int64_t total = 0;
};

}  // namespace xue_hua_navite_cache_manager

#endif  // FLUTTER_PLUGIN_XUE_HUA_NAVITE_CACHE_MANAGER_SRC_MODEL_CONTENT_RANGE_INFO_H_
