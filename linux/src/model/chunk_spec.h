#ifndef XUE_HUA_NAVITE_CACHE_MANAGER_LINUX_SRC_MODEL_CHUNK_SPEC_H_
#define XUE_HUA_NAVITE_CACHE_MANAGER_LINUX_SRC_MODEL_CHUNK_SPEC_H_

#include <cstdint>

namespace xue_hua_cache {

/// 单个分片的字节范围与已持久化写入进度。
/// Byte range and persisted progress state for a single download chunk.
struct ChunkSpec {
  int index = 0;
  int64_t start = 0;
  int64_t end = 0;
  int64_t written = 0;
  bool done = false;

  /// 返回该分片期望的总字节长度。
  /// Returns the expected byte length of this chunk.
  int64_t ExpectedLength() const { return end - start + 1; }
};

}  // namespace xue_hua_cache

#endif  // XUE_HUA_NAVITE_CACHE_MANAGER_LINUX_SRC_MODEL_CHUNK_SPEC_H_
