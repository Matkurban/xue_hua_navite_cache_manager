#ifndef XUE_HUA_NAVITE_CACHE_MANAGER_LINUX_SRC_MODEL_CURL_STREAM_RESULT_H_
#define XUE_HUA_NAVITE_CACHE_MANAGER_LINUX_SRC_MODEL_CURL_STREAM_RESULT_H_

#include <cstdint>
#include <string>

#include "http_header_meta.h"

namespace xue_hua_cache {

/// 单次异步 `curl` 流式传输的执行结果。
/// Result of a single asynchronous `curl` streaming transfer.
struct CurlStreamResult {
  bool ok = false;
  bool aborted = false;
  HttpHeaderMeta headers;
  int64_t bytes_received = 0;
  std::string error;
};

}  // namespace xue_hua_cache

#endif  // XUE_HUA_NAVITE_CACHE_MANAGER_LINUX_SRC_MODEL_CURL_STREAM_RESULT_H_
