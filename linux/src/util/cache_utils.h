#ifndef XUE_HUA_NAVITE_CACHE_MANAGER_LINUX_SRC_UTIL_CACHE_UTILS_H_
#define XUE_HUA_NAVITE_CACHE_MANAGER_LINUX_SRC_UTIL_CACHE_UTILS_H_

#include <flutter_linux/flutter_linux.h>

#include <cstddef>
#include <cstdint>
#include <map>
#include <optional>
#include <string>
#include <utility>
#include <vector>

#include "../../messages.g.h"
#include "../model/chunk_spec.h"
#include "../model/content_range_info.h"
#include "../model/http_header_meta.h"

namespace xue_hua_cache {

/// 单分片最小字节下限（64 KB）。
constexpr int64_t kMinChunkBytes = 64LL * 1024LL;

/// 流式读写与哈希计算的缓冲区大小（64 KB）。
constexpr size_t kStreamBufferBytes = 64 * 1024;

/// 分片指数退避重试的最大延迟上限（10 秒）。
constexpr int64_t kMaxRetryDelayMs = 10000;

/// 进度事件节流间隔（120 毫秒）。
constexpr int64_t kProgressThrottleMs = 120;

std::string ChecksumAlgToString(XueHuaCacheWireCacheChecksumAlgorithm alg);

XueHuaCacheWireCacheChecksumAlgorithm WireChecksumFromString(
    const std::string& raw);

std::string EvictionPolicyToString(
    XueHuaCacheWireCacheEvictionPolicy policy);

int64_t CurrentTimeMs();

std::string AsciiLower(const std::string& in);

std::string TrimAscii(const std::string& in);

std::string SanitizeTsvField(const std::string& value);

std::string SanitizeHeaderValue(const std::string& value);

std::string SanitizeHeaderName(const std::string& name);

std::string SafeFileStem(const std::string& key);

std::string SanitizeCacheSubdirectory(const std::string& raw);

std::string UniqueTempSuffix();

bool EndsWith(const std::string& value, const std::string& suffix);

bool IsTransientFileName(const std::string& name);

bool IsWeakETag(const std::string& etag);

std::string ComputeGLibHash(const uint8_t* data,
                            size_t length,
                            const std::string& algorithm);

std::string ComputeFileHashStreaming(const std::string& file_path,
                                     const std::string& algorithm,
                                     int64_t* out_size = nullptr);

int64_t GetFileSizeBytes(const std::string& path);

bool WriteAllAtOffset(int fd,
                      const uint8_t* data,
                      size_t length,
                      int64_t offset);

std::string InferExtension(const std::string& url,
                           const std::string& mime_type,
                           const std::string& explicit_ext);

std::optional<int64_t> ParseMaxAgeSeconds(const std::string& cache_control);

ContentRangeInfo ParseContentRange(const std::string& raw);

std::map<std::string, std::string> ExtractFlStringMap(FlValue* map);

HttpHeaderMeta ParseHeaderFile(const std::string& header_path);

std::vector<ChunkSpec> BuildChunkPlan(int64_t total_bytes,
                                      int64_t first_chunk_end,
                                      int64_t target_chunk_bytes,
                                      int threads);

void UpsertHeader(std::vector<std::pair<std::string, std::string>>& headers,
                  const std::string& name,
                  const std::string& value);

}  // namespace xue_hua_cache

#endif  // XUE_HUA_NAVITE_CACHE_MANAGER_LINUX_SRC_UTIL_CACHE_UTILS_H_
