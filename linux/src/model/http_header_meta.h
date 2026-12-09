#ifndef XUE_HUA_NAVITE_CACHE_MANAGER_LINUX_SRC_MODEL_HTTP_HEADER_META_H_
#define XUE_HUA_NAVITE_CACHE_MANAGER_LINUX_SRC_MODEL_HTTP_HEADER_META_H_

#include <cstdint>
#include <string>

namespace xue_hua_cache {

/// 解析后的 HTTP 响应头元数据（取自 `curl -D` 最终响应块）。
/// Parsed HTTP response headers from the final response block of `curl -D`.
struct HttpHeaderMeta {
  int status = 0;
  std::string etag;
  std::string last_modified;
  std::string content_type;
  std::string content_encoding;
  std::string cache_control;
  std::string content_range;
  int64_t content_length = -1;
  bool parsed = false;
};

}  // namespace xue_hua_cache

#endif  // XUE_HUA_NAVITE_CACHE_MANAGER_LINUX_SRC_MODEL_HTTP_HEADER_META_H_
