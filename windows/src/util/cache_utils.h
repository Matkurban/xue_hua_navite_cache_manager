#ifndef FLUTTER_PLUGIN_XUE_HUA_NAVITE_CACHE_MANAGER_SRC_UTIL_CACHE_UTILS_H_
#define FLUTTER_PLUGIN_XUE_HUA_NAVITE_CACHE_MANAGER_SRC_UTIL_CACHE_UTILS_H_

#include <cstdint>
#include <filesystem>
#include <functional>
#include <map>
#include <memory>
#include <optional>
#include <string>
#include <vector>

#include "../../messages.g.h"
#include "../download/download_control.h"
#include "../model/chunk_meta.h"
#include "../model/content_range_info.h"

namespace xue_hua_navite_cache_manager {

constexpr size_t kStreamBufferBytes = 64 * 1024;

/// 获取当前 Unix 毫秒时间戳 / Returns the current Unix timestamp in milliseconds.
int64_t CurrentTimeMs();

/// UTF-8 字符串转 UTF-16 宽字符串 / Converts UTF-8 to UTF-16 wide string.
std::wstring Utf8ToWide(const std::string& str);

/// UTF-16 宽字符串转 UTF-8 字符串 / Converts UTF-16 wide string to UTF-8.
std::string WideToUtf8(const std::wstring& wstr);

/// ASCII 转小写 / Converts ASCII characters to lowercase.
std::string AsciiLower(const std::string& input);

/// 去除首尾 ASCII 空白 / Trims leading and trailing ASCII whitespace.
std::string TrimAscii(const std::string& input);

/// 清理 TSV 字段中的制表符与换行符 / Sanitizes tabs and newlines for TSV storage.
std::string SanitizeTsvField(const std::string& value);

/// 清理 HTTP 请求头值中的控制字符 / Sanitizes CRLF/NUL from HTTP header values.
std::string SanitizeHeaderValue(const std::string& value);

/// 清理 HTTP 请求头名称中的非法字符 / Sanitizes HTTP header names.
std::string SanitizeHeaderName(const std::string& name);

/// 按制表符切分一行 TSV 文本 / Splits a tab-separated line into fields.
std::vector<std::string> SplitTabLine(const std::string& line);

/// 使用 Windows BCrypt 计算内存数据的 MD5 或 SHA-256 哈希 / Computes BCrypt MD5/SHA-256 hash of a buffer.
std::string ComputeBCryptHash(const uint8_t* data,
                              size_t length,
                              const std::string& algorithm);

/// 以 64 KB 流式分块计算磁盘文件的 MD5 或 SHA-256 哈希，避免大文件 OOM。
///
/// Computes MD5 or SHA-256 hash of a file on disk in streaming 64 KB chunks.
std::string ComputeBCryptFileHash(const std::filesystem::path& file_path,
                                  const std::string& algorithm);

std::string ChecksumAlgToString(WireCacheChecksumAlgorithm alg);
WireCacheChecksumAlgorithm WireChecksumFromString(const std::string& raw);
std::string EvictionPolicyToString(WireCacheEvictionPolicy policy);

/// 将逻辑缓存键映射为安全的磁盘文件名主干（防路径穿越与 Windows 保留设备名冲突）。
///
/// Maps a logical cache key to a safe disk file stem preventing path traversal
/// and Windows reserved device name collisions.
std::string SafeFileStem(const std::string& key);

/// 校验并清理缓存子目录名称，若含非法路径字符或穿越片段则回退默认值。
///
/// Sanitizes a cache subdirectory name, falling back to `"xue_hua_network_cache"` if invalid.
std::string SanitizeCacheSubdirectory(const std::string& raw);

/// 生成进程内唯一的临时文件后缀，避免并发写入冲突 / Generates a unique temp suffix.
std::string UniqueTempSuffix();

/// 根据显式扩展名、URL 路径或 MIME 类型推断文件扩展名 / Infers file extension.
std::string InferExtension(const std::string& url,
                           const std::string& mime_type,
                           const std::string& explicit_ext);

/// 解析 `Cache-Control` 中的 `max-age` 秒数 / Parses `max-age` seconds from `Cache-Control`.
std::optional<int64_t> ParseMaxAgeSeconds(const std::string& cache_control);

/// 解析 HTTP `Content-Range: bytes start-end/total` / Parses HTTP `Content-Range`.
std::optional<ContentRangeInfo> ParseContentRange(const std::string& header);

/// 判断是否为 0 字节资源（`bytes */0`）/ Returns whether `header` denotes a 0-byte resource.
bool IsZeroLengthContentRange(const std::string& header);

/// 判断是否为强 ETag（非 `W/` 弱 ETag）/ Returns whether `etag` is a strong validator.
bool IsStrongETag(const std::string& etag);

/// 判断 HTTP 状态码是否可重试 / Returns whether HTTP status code is transiently recoverable.
bool IsRecoverableHttpStatus(unsigned long status);

/// 基于首片结束偏移与文件总字节数规划全部分片区间 / Plans all chunk ranges including Chunk 0.
std::vector<ChunkMeta> PlanChunks(int64_t first_end,
                                  int64_t total_bytes,
                                  int threads,
                                  int64_t target_chunk_size);

/// 预分配指定大小的磁盘文件 / Preallocates a file on disk to [total_bytes].
bool PreallocateFile(const std::wstring& path, int64_t total_bytes);

/// 可中断休眠，响应 [control] 的暂停/取消标志及可选 [should_stop] 谓词。
///
/// Interruptible sleep respecting [control] and an optional [should_stop] predicate.
void SleepInterruptible(int64_t delay_ms,
                        const std::shared_ptr<DownloadControl>& control,
                        const std::function<bool()>& should_stop = nullptr);

std::map<std::string, std::string> ExtractStringMap(
    const ::flutter::EncodableMap& encodable);

std::vector<WireCacheRequest> UnpackPrefetchRequests(
    const ::flutter::EncodableList& requests);

}  // namespace xue_hua_navite_cache_manager

#endif  // FLUTTER_PLUGIN_XUE_HUA_NAVITE_CACHE_MANAGER_SRC_UTIL_CACHE_UTILS_H_
