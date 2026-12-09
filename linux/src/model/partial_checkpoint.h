#ifndef XUE_HUA_NAVITE_CACHE_MANAGER_LINUX_SRC_MODEL_PARTIAL_CHECKPOINT_H_
#define XUE_HUA_NAVITE_CACHE_MANAGER_LINUX_SRC_MODEL_PARTIAL_CHECKPOINT_H_

#include <cstdint>
#include <string>
#include <vector>

#include "chunk_spec.h"

namespace xue_hua_cache {

/// 磁盘断点元数据模型，对应 `<stem>.partial.meta` TSV 文件。
/// On-disk resumable checkpoint metadata stored in `<stem>.partial.meta`.
struct PartialCheckpoint {
  std::string key;
  std::string url;
  int64_t total_bytes = 0;
  std::string etag;
  std::string last_modified;
  std::string content_type;
  std::string cache_control;
  int64_t updated_at_ms = 0;
  int64_t expires_at_ms = 0;
  std::vector<ChunkSpec> chunks;

  /// 计算所有分片累计已下载的字节总数。
  /// Returns total downloaded bytes across all chunks.
  int64_t DownloadedBytes() const;

  /// 计算已完成的分片数量。
  /// Returns the count of completed chunks.
  int64_t CompletedChunks() const;

  /// 判断当前断点在指定时间戳是否已过期。
  /// Returns true if this checkpoint is expired at `now_ms`.
  bool IsExpired(int64_t now_ms) const {
    return expires_at_ms > 0 && now_ms > expires_at_ms;
  }
};

}  // namespace xue_hua_cache

#endif  // XUE_HUA_NAVITE_CACHE_MANAGER_LINUX_SRC_MODEL_PARTIAL_CHECKPOINT_H_
