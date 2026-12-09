#ifndef XUE_HUA_NAVITE_CACHE_MANAGER_LINUX_SRC_MODEL_DOWNLOAD_REQUEST_H_
#define XUE_HUA_NAVITE_CACHE_MANAGER_LINUX_SRC_MODEL_DOWNLOAD_REQUEST_H_

#include <cstdint>
#include <map>
#include <optional>
#include <string>

#include "../../messages.g.h"

namespace xue_hua_cache {

/// 解析后的单次下载请求参数（包含 v1.4.0 分片与断点续传覆盖项）。
/// Parsed per-request download parameters including v1.4.0 chunked and
/// resumable overrides.
struct DownloadRequest {
  std::string url;
  std::string custom_key;
  std::string tag;
  std::string file_ext;
  std::map<std::string, std::string> headers;
  bool has_ttl = false;
  int64_t ttl_sec = 0;
  bool force_refresh = false;
  bool fallback_on_error = true;
  bool pinned = false;
  XueHuaCacheWireCacheChecksumAlgorithm checksum_alg =
      XUE_HUA_NAVITE_CACHE_MANAGER_WIRE_CACHE_CHECKSUM_ALGORITHM_NONE;
  std::string expected_checksum;
  std::optional<bool> enable_chunked_download;
  std::optional<int> chunk_download_threads;
  std::optional<int64_t> chunk_size_bytes;
  std::optional<bool> enable_resumable_download;
};

/// 从 Pigeon Wire 请求对象解析 `DownloadRequest`。
/// Parses a `DownloadRequest` from a Pigeon wire request object.
DownloadRequest ParseDownloadRequest(XueHuaCacheWireCacheRequest* wire);

}  // namespace xue_hua_cache

#endif  // XUE_HUA_NAVITE_CACHE_MANAGER_LINUX_SRC_MODEL_DOWNLOAD_REQUEST_H_
