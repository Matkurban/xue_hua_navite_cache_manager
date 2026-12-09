#ifndef FLUTTER_PLUGIN_XUE_HUA_NAVITE_CACHE_MANAGER_SRC_MODEL_PARTIAL_DOWNLOAD_META_H_
#define FLUTTER_PLUGIN_XUE_HUA_NAVITE_CACHE_MANAGER_SRC_MODEL_PARTIAL_DOWNLOAD_META_H_

#include <cstdint>
#include <string>
#include <vector>

#include "../../messages.g.h"
#include "chunk_meta.h"

namespace xue_hua_navite_cache_manager {

/// 持久化在 `<key>.partial.meta` 中的未完成下载断点元数据。
///
/// Persistent partial download checkpoint metadata stored in `<key>.partial.meta`.
struct PartialDownloadMeta {
  std::string key;
  std::string url;
  int64_t total_bytes = 0;
  std::string content_type;
  std::string etag;
  std::string last_modified;
  std::string cache_control;
  int64_t updated_at_ms = 0;
  int64_t expires_at_ms = 0;
  std::vector<ChunkMeta> chunks;

  int64_t DownloadedBytes() const;
  int CompletedChunks() const;
  WireCacheIncompleteDownload ToWire() const;
};

}  // namespace xue_hua_navite_cache_manager

#endif  // FLUTTER_PLUGIN_XUE_HUA_NAVITE_CACHE_MANAGER_SRC_MODEL_PARTIAL_DOWNLOAD_META_H_
