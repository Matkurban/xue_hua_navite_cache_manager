#ifndef XUE_HUA_NAVITE_CACHE_MANAGER_LINUX_SRC_CACHE_UTILS_H_
#define XUE_HUA_NAVITE_CACHE_MANAGER_LINUX_SRC_CACHE_UTILS_H_

#include <flutter_linux/flutter_linux.h>

#include <cstddef>
#include <cstdint>
#include <map>
#include <optional>
#include <string>
#include <utility>
#include <vector>

#include "cache_types.h"

namespace xue_hua_cache {

/// 返回当前系统时钟的 Unix 毫秒时间戳。
/// Returns the current system clock Unix timestamp in milliseconds.
int64_t CurrentTimeMs();

/// 将字符串中的 ASCII 字母全部转为小写。
/// Converts ASCII letters in `in` to lowercase.
std::string AsciiLower(const std::string& in);

/// 去除字符串首尾的 ASCII 空白字符（空格、制表符、回车、换行）。
/// Trims leading and trailing ASCII whitespace characters.
std::string TrimAscii(const std::string& in);

/// 清洗 TSV 持久化字段，将制表符与换行符替换为空格。
/// Sanitizes a TSV field by replacing tabs and newlines with spaces.
std::string SanitizeTsvField(const std::string& value);

/// 清洗 HTTP 请求头值，过滤 CR/LF/NUL 防止头注入。
/// Sanitizes an HTTP header value by stripping CR, LF, and NUL bytes.
std::string SanitizeHeaderValue(const std::string& value);

/// 清洗 HTTP 请求头名称，移除冒号、空白与控制字符。
/// Sanitizes an HTTP header name by stripping colons, whitespace, and control
/// characters.
std::string SanitizeHeaderName(const std::string& name);

/// 将逻辑缓存键映射为安全的磁盘文件名主干（防路径穿越与跨平台保留名冲突）。
/// Maps a logical cache key to a safe on-disk file stem preventing path traversal
/// and reserved filename collisions.
std::string SafeFileStem(const std::string& key);

/// 校验并清理缓存子目录名称，若含非法字符或路径穿越片段则回退默认值。
/// Sanitizes a cache subdirectory name, falling back to `"xue_hua_network_cache"` if invalid.
std::string SanitizeCacheSubdirectory(const std::string& raw);

/// 生成进程内唯一的临时文件后缀，避免并发写入冲突 / Generates a unique temp file suffix.
std::string UniqueTempSuffix();

/// 判断字符串是否以指定后缀结尾。
/// Returns true if `value` ends with `suffix`.
bool EndsWith(const std::string& value, const std::string& suffix);

/// 判断文件名是否为缓存内部临时/索引/断点文件（允许 `.json` 作为正常缓存文件）。
/// Returns true if `name` is an internal transient, index, or checkpoint file.
bool IsTransientFileName(const std::string& name);

/// 判断 ETag 是否为弱校验器（`W/` 前缀）。
/// Returns true if `etag` is a weak validator (`W/` prefix).
bool IsWeakETag(const std::string& etag);

/// 计算内存缓冲区的 MD5 或 SHA-256 十六进制摘要。
/// Computes a lowercase MD5 or SHA-256 hex digest for an in-memory buffer.
std::string ComputeGLibHash(const uint8_t* data,
                            size_t length,
                            const std::string& algorithm);

/// 以 64 KB 流式分块读取磁盘文件并计算 MD5 或 SHA-256 摘要，避免大文件整块读入内存。
/// Streams a file in 64 KB blocks to compute its MD5 or SHA-256 hex digest
/// without loading the entire file into RAM.
std::string ComputeFileHashStreaming(const std::string& file_path,
                                     const std::string& algorithm,
                                     int64_t* out_size = nullptr);

/// 返回指定路径的磁盘文件字节大小，失败时返回 `-1`。
/// Returns the on-disk file size in bytes, or `-1` on error.
int64_t GetFileSizeBytes(const std::string& path);

/// 完整执行 POSIX `pwrite`，自动处理短写与 `EINTR` 重试。
/// Reliably writes a full buffer at a given file offset via POSIX `pwrite`,
/// handling short writes and `EINTR` retries.
bool WriteAllAtOffset(int fd,
                      const uint8_t* data,
                      size_t length,
                      int64_t offset);

/// 结合显式扩展名、URL 路径与 MIME 类型推断文件扩展名。
/// Infers a lowercase file extension from explicit override, URL path, or MIME
/// type.
std::string InferExtension(const std::string& url,
                           const std::string& mime_type,
                           const std::string& explicit_ext);

/// 从 HTTP `Cache-Control` 头中解析 `max-age` 秒数。
/// Parses `max-age=<seconds>` from an HTTP `Cache-Control` header.
std::optional<int64_t> ParseMaxAgeSeconds(const std::string& cache_control);

/// 解析标准 HTTP `Content-Range` 头（支持 `bytes start-end/total` 与 `bytes */total`）。
/// Parses an HTTP `Content-Range` header supporting both `bytes start-end/total`
/// and `bytes */total` forms.
ContentRangeInfo ParseContentRange(const std::string& raw);

/// 从 Flutter `FlValue` Map 中提取字符串键值对。
/// Extracts string key-value pairs from a Flutter `FlValue` map.
std::map<std::string, std::string> ExtractFlStringMap(FlValue* map);

/// 解析 `curl -D` 输出的响应头文件，提取最终响应块的状态码与关键头字段。
/// Parses a `curl -D` header dump file and extracts the final response block.
HttpHeaderMeta ParseHeaderFile(const std::string& header_path);

/// 规划分片区间：首片覆盖 `[0, first_chunk_end]`，剩余字节按目标分片大小或线程数均分（单块下限 64 KB）。
/// Computes byte chunk plans starting after `[0, first_chunk_end]` using either
/// the target chunk size or balanced per-thread splitting with a 64 KB floor.
std::vector<ChunkSpec> BuildChunkPlan(int64_t total_bytes,
                                      int64_t first_chunk_end,
                                      int64_t target_chunk_bytes,
                                      int threads);

/// 在请求头列表中按大小写不敏感方式插入或覆盖指定请求头。
/// Inserts or updates an HTTP header in `headers` case-insensitively.
void UpsertHeader(std::vector<std::pair<std::string, std::string>>& headers,
                  const std::string& name,
                  const std::string& value);

}  // namespace xue_hua_cache

#endif  // XUE_HUA_NAVITE_CACHE_MANAGER_LINUX_SRC_CACHE_UTILS_H_
