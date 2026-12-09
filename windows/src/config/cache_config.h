#ifndef FLUTTER_PLUGIN_XUE_HUA_NAVITE_CACHE_MANAGER_SRC_CONFIG_CACHE_CONFIG_H_
#define FLUTTER_PLUGIN_XUE_HUA_NAVITE_CACHE_MANAGER_SRC_CONFIG_CACHE_CONFIG_H_

#include <cstdint>
#include <map>
#include <string>

namespace xue_hua_navite_cache_manager {

/// Windows 端缓存与分片下载全局配置结构体。
///
/// Global cache, chunked download, and resumable checkpoint configuration for Windows.
struct CacheConfig {
  int64_t max_disk_cache_bytes = 500LL * 1024LL * 1024LL;
  int max_entries = 20000;
  int64_t default_ttl_seconds = 7LL * 24LL * 3600LL;
  std::string eviction_policy = "lru";
  std::string cache_subdirectory = "xue_hua_network_cache";
  int max_concurrent_downloads = 4;
  int connect_timeout_ms = 15000;
  int read_timeout_ms = 30000;
  std::map<std::string, std::string> default_headers;
  bool respect_http_cache_headers = true;
  bool auto_trim_on_write = true;

  bool enable_chunked_download = true;
  int chunk_download_threads = 3;
  int64_t min_chunked_download_bytes = 1LL * 1024LL * 1024LL;
  int64_t chunk_size_bytes = 2LL * 1024LL * 1024LL;
  bool enable_resumable_download = true;
  int max_chunk_retries = 3;
  int64_t chunk_retry_delay_ms = 500;
  int64_t incomplete_download_ttl_seconds = 24LL * 3600LL;
  int max_total_download_connections = 12;
};

}  // namespace xue_hua_navite_cache_manager

#endif  // FLUTTER_PLUGIN_XUE_HUA_NAVITE_CACHE_MANAGER_SRC_CONFIG_CACHE_CONFIG_H_
