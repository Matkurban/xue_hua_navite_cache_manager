#ifndef XUE_HUA_NAVITE_CACHE_MANAGER_LINUX_SRC_MODEL_CONTENT_RANGE_INFO_H_
#define XUE_HUA_NAVITE_CACHE_MANAGER_LINUX_SRC_MODEL_CONTENT_RANGE_INFO_H_

#include <cstdint>

namespace xue_hua_cache {

/// 解析后的 HTTP `Content-Range` 字节范围信息。
/// Parsed HTTP `Content-Range` byte span and total resource size.
struct ContentRangeInfo {
  bool valid = false;
  bool is_unsatisfied = false;
  int64_t start = 0;
  int64_t end = 0;
  int64_t total = -1;
};

}  // namespace xue_hua_cache

#endif  // XUE_HUA_NAVITE_CACHE_MANAGER_LINUX_SRC_MODEL_CONTENT_RANGE_INFO_H_
