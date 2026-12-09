#ifndef XUE_HUA_NAVITE_CACHE_MANAGER_LINUX_SRC_DOWNLOAD_CHUNKED_RUN_RESULT_H_
#define XUE_HUA_NAVITE_CACHE_MANAGER_LINUX_SRC_DOWNLOAD_CHUNKED_RUN_RESULT_H_

#include <cstdint>
#include <string>

namespace xue_hua_cache {

/// 并发分片工作组执行结果。
/// Result summary returned by a parallel chunk worker group.
struct ChunkedRunResult {
  bool ok = false;
  bool mutated = false;
  bool paused = false;
  bool canceled = false;
  int http_status = 0;
  std::string error_code;
  std::string error_message;
  int64_t max_threads_used = 1;
};

}  // namespace xue_hua_cache

#endif  // XUE_HUA_NAVITE_CACHE_MANAGER_LINUX_SRC_DOWNLOAD_CHUNKED_RUN_RESULT_H_
