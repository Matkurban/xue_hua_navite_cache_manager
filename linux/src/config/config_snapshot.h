#ifndef XUE_HUA_NAVITE_CACHE_MANAGER_LINUX_SRC_CONFIG_CONFIG_SNAPSHOT_H_
#define XUE_HUA_NAVITE_CACHE_MANAGER_LINUX_SRC_CONFIG_CONFIG_SNAPSHOT_H_

#include <cstdint>
#include <map>
#include <string>

namespace xue_hua_cache {

/// 全局缓存管理器配置快照（线程安全只读副本）。
/// Thread-safe immutable snapshot of global cache manager configuration.
struct ConfigSnapshot {
  int64_t max_bytes = 500LL * 1024LL * 1024LL;
  int max_entries = 20000;
  int64_t default_ttl = 7LL * 24LL * 3600LL;
  std::string policy = "lru";
  int connect_timeout_ms = 15000;
  int read_timeout_ms = 30000;
  std::map<std::string, std::string> default_headers;
  bool respect_http = true;
  bool auto_trim = true;
  bool enable_chunked = true;
  int chunk_threads = 3;
  int64_t min_chunked_bytes = 1LL * 1024LL * 1024LL;
  int64_t chunk_size_bytes = 2LL * 1024LL * 1024LL;
  bool enable_resumable = true;
  int max_chunk_retries = 3;
  int chunk_retry_delay_ms = 500;
  int64_t incomplete_ttl_sec = 24LL * 3600LL;
  int max_total_connections = 12;
};

}  // namespace xue_hua_cache

#endif  // XUE_HUA_NAVITE_CACHE_MANAGER_LINUX_SRC_CONFIG_CONFIG_SNAPSHOT_H_
