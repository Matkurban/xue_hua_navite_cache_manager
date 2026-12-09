#include "cache_utils.h"

#include <errno.h>
#include <fcntl.h>
#include <glib.h>
#include <sys/stat.h>
#include <unistd.h>

#include <algorithm>
#include <atomic>
#include <cctype>
#include <chrono>
#include <climits>
#include <cstdlib>
#include <sstream>

namespace xue_hua_cache {

std::string ChecksumAlgToString(XueHuaCacheWireCacheChecksumAlgorithm alg) {
  switch (alg) {
    case XUE_HUA_NAVITE_CACHE_MANAGER_WIRE_CACHE_CHECKSUM_ALGORITHM_MD5:
      return "md5";
    case XUE_HUA_NAVITE_CACHE_MANAGER_WIRE_CACHE_CHECKSUM_ALGORITHM_SHA256:
      return "sha256";
    case XUE_HUA_NAVITE_CACHE_MANAGER_WIRE_CACHE_CHECKSUM_ALGORITHM_NONE:
    default:
      return "none";
  }
}

XueHuaCacheWireCacheChecksumAlgorithm WireChecksumFromString(
    const std::string& raw) {
  const std::string lower = AsciiLower(raw);
  if (lower == "md5") {
    return XUE_HUA_NAVITE_CACHE_MANAGER_WIRE_CACHE_CHECKSUM_ALGORITHM_MD5;
  }
  if (lower == "sha256") {
    return XUE_HUA_NAVITE_CACHE_MANAGER_WIRE_CACHE_CHECKSUM_ALGORITHM_SHA256;
  }
  return XUE_HUA_NAVITE_CACHE_MANAGER_WIRE_CACHE_CHECKSUM_ALGORITHM_NONE;
}

std::string EvictionPolicyToString(
    XueHuaCacheWireCacheEvictionPolicy policy) {
  switch (policy) {
    case XUE_HUA_NAVITE_CACHE_MANAGER_WIRE_CACHE_EVICTION_POLICY_LFU:
      return "lfu";
    case XUE_HUA_NAVITE_CACHE_MANAGER_WIRE_CACHE_EVICTION_POLICY_FIFO:
      return "fifo";
    case XUE_HUA_NAVITE_CACHE_MANAGER_WIRE_CACHE_EVICTION_POLICY_TTL_ONLY:
      return "ttlOnly";
    case XUE_HUA_NAVITE_CACHE_MANAGER_WIRE_CACHE_EVICTION_POLICY_LRU:
    default:
      return "lru";
  }
}

int64_t CurrentTimeMs() {
  return std::chrono::duration_cast<std::chrono::milliseconds>(
             std::chrono::system_clock::now().time_since_epoch())
      .count();
}

std::string AsciiLower(const std::string& in) {
  std::string out = in;
  for (char& c : out) {
    c = static_cast<char>(g_ascii_tolower(static_cast<gchar>(c)));
  }
  return out;
}

std::string TrimAscii(const std::string& in) {
  size_t begin = 0;
  while (begin < in.size() &&
         (in[begin] == ' ' || in[begin] == '\t' || in[begin] == '\r' ||
          in[begin] == '\n')) {
    begin++;
  }
  size_t end = in.size();
  while (end > begin &&
         (in[end - 1] == ' ' || in[end - 1] == '\t' || in[end - 1] == '\r' ||
          in[end - 1] == '\n')) {
    end--;
  }
  return in.substr(begin, end - begin);
}

std::string SanitizeTsvField(const std::string& value) {
  std::string out;
  out.reserve(value.size());
  for (char ch : value) {
    if (ch == '\t' || ch == '\r' || ch == '\n') {
      out.push_back(' ');
    } else {
      out.push_back(ch);
    }
  }
  return out;
}

std::string SanitizeHeaderValue(const std::string& value) {
  std::string out;
  out.reserve(value.size());
  for (char ch : value) {
    if (ch != '\r' && ch != '\n' && ch != '\0') {
      out.push_back(ch);
    }
  }
  return out;
}

std::string SanitizeHeaderName(const std::string& name) {
  std::string out;
  out.reserve(name.size());
  for (char ch : name) {
    if (ch == ':' || ch == '\r' || ch == '\n' || ch == '\0' ||
        std::isspace(static_cast<unsigned char>(ch))) {
      continue;
    }
    out.push_back(ch);
  }
  return out;
}

std::string SafeFileStem(const std::string& key) {
  bool safe = !key.empty() && key.size() <= 120;
  if (safe) {
    for (char ch : key) {
      const unsigned char c = static_cast<unsigned char>(ch);
      if (!(std::isalnum(c) || ch == '_' || ch == '-')) {
        safe = false;
        break;
      }
    }
  }
  if (safe) {
    const std::string lower = AsciiLower(key);
    if (lower == "cache_index_v1" || lower == "con" || lower == "prn" ||
        lower == "aux" || lower == "nul") {
      safe = false;
    } else if (lower.size() == 4 &&
               (lower.rfind("com", 0) == 0 || lower.rfind("lpt", 0) == 0) &&
               lower[3] >= '1' && lower[3] <= '9') {
      safe = false;
    }
  }
  if (safe) return key;
  return "k_" + ComputeGLibHash(reinterpret_cast<const uint8_t*>(key.data()),
                                key.size(), "sha256");
}

std::string SanitizeCacheSubdirectory(const std::string& raw) {
  static constexpr const char* kDefaultSubdir = "xue_hua_network_cache";
  const std::string trimmed = TrimAscii(raw);
  if (trimmed.empty() || trimmed == "." || trimmed == "..") {
    return kDefaultSubdir;
  }
  if (trimmed.find("..") != std::string::npos) {
    return kDefaultSubdir;
  }
  for (char ch : trimmed) {
    const unsigned char c = static_cast<unsigned char>(ch);
    if (c < 0x20 || c == 0x7F || ch == '/' || ch == '\\' || ch == ':') {
      return kDefaultSubdir;
    }
  }
  return trimmed;
}

std::string UniqueTempSuffix() {
  static std::atomic<uint64_t> counter{0};
  const uint64_t seq = counter.fetch_add(1, std::memory_order_relaxed);
  return std::to_string(CurrentTimeMs()) + "_" + std::to_string(seq);
}

bool EndsWith(const std::string& value, const std::string& suffix) {
  return value.size() >= suffix.size() &&
         value.compare(value.size() - suffix.size(), suffix.size(), suffix) ==
             0;
}

bool IsTransientFileName(const std::string& name) {
  const auto slash = name.find_last_of('/');
  const std::string base =
      (slash == std::string::npos) ? name : name.substr(slash + 1);
  return EndsWith(base, ".partial") || EndsWith(base, ".partial.meta") ||
         EndsWith(base, ".partial.meta.tmp") || EndsWith(base, ".part") ||
         EndsWith(base, ".meta") || EndsWith(base, ".tmp") ||
         EndsWith(base, ".hdr") || base == "cache_index_v1.tsv";
}

bool IsWeakETag(const std::string& etag) {
  const std::string trimmed = TrimAscii(etag);
  return trimmed.size() >= 2 && (trimmed[0] == 'W' || trimmed[0] == 'w') &&
         trimmed[1] == '/';
}

std::string ComputeGLibHash(const uint8_t* data,
                            size_t length,
                            const std::string& algorithm) {
  GChecksumType type = (AsciiLower(algorithm) == "md5") ? G_CHECKSUM_MD5
                                                        : G_CHECKSUM_SHA256;
  const uint8_t empty_byte = 0;
  const uint8_t* ptr = (length > 0 && data != nullptr) ? data : &empty_byte;
  gchar* hex = g_compute_checksum_for_data(type, ptr, length);
  if (!hex) return "";
  std::string out(hex);
  g_free(hex);
  return out;
}

std::string ComputeFileHashStreaming(const std::string& file_path,
                                     const std::string& algorithm,
                                     int64_t* out_size) {
  const int fd = ::open(file_path.c_str(), O_RDONLY);
  if (fd < 0) return "";
  GChecksumType type = (AsciiLower(algorithm) == "md5") ? G_CHECKSUM_MD5
                                                        : G_CHECKSUM_SHA256;
  GChecksum* checksum = g_checksum_new(type);
  if (!checksum) {
    ::close(fd);
    return "";
  }
  std::vector<uint8_t> buf(kStreamBufferBytes);
  int64_t total_read = 0;
  bool read_ok = true;
  for (;;) {
    const ssize_t n = ::read(fd, buf.data(), buf.size());
    if (n > 0) {
      g_checksum_update(checksum, buf.data(), static_cast<gssize>(n));
      total_read += n;
    } else if (n == 0) {
      break;
    } else if (errno == EINTR) {
      continue;
    } else {
      read_ok = false;
      break;
    }
  }
  ::close(fd);
  std::string hex;
  if (read_ok) {
    const gchar* digest = g_checksum_get_string(checksum);
    if (digest) hex = digest;
    if (out_size) *out_size = total_read;
  }
  g_checksum_free(checksum);
  return hex;
}

int64_t GetFileSizeBytes(const std::string& path) {
  struct stat st {};
  if (::stat(path.c_str(), &st) != 0) return -1;
  return static_cast<int64_t>(st.st_size);
}

bool WriteAllAtOffset(int fd,
                      const uint8_t* data,
                      size_t length,
                      int64_t offset) {
  size_t written_total = 0;
  while (written_total < length) {
    const ssize_t n = ::pwrite(
        fd, data + written_total, length - written_total,
        static_cast<off_t>(offset + static_cast<int64_t>(written_total)));
    if (n > 0) {
      written_total += static_cast<size_t>(n);
    } else if (n < 0 && errno == EINTR) {
      continue;
    } else {
      return false;
    }
  }
  return true;
}

std::string InferExtension(const std::string& url,
                           const std::string& mime_type,
                           const std::string& explicit_ext) {
  std::string clean_ext = TrimAscii(explicit_ext);
  while (!clean_ext.empty() && clean_ext.front() == '.') {
    clean_ext.erase(clean_ext.begin());
  }
  if (!clean_ext.empty() && clean_ext.size() <= 16) {
    const std::string lower_ext = AsciiLower(clean_ext);
    bool valid = true;
    for (char c : lower_ext) {
      if (!((c >= 'a' && c <= 'z') || (c >= '0' && c <= '9'))) {
        valid = false;
        break;
      }
    }
    if (valid) return lower_ext;
  }
  const auto q_pos = url.find_first_of("?#");
  const std::string path =
      (q_pos == std::string::npos) ? url : url.substr(0, q_pos);
  const auto slash_pos = path.find_last_of('/');
  const std::string filename =
      (slash_pos == std::string::npos) ? path : path.substr(slash_pos + 1);
  const auto dot_pos = filename.find_last_of('.');
  if (dot_pos != std::string::npos && dot_pos + 1 < filename.size()) {
    const std::string ext = filename.substr(dot_pos + 1);
    bool alnum = !ext.empty() && ext.size() <= 8;
    for (char c : ext) {
      if (!std::isalnum(static_cast<unsigned char>(c))) {
        alnum = false;
        break;
      }
    }
    if (alnum) return AsciiLower(ext);
  }
  std::string clean_mime = mime_type;
  const auto semi = clean_mime.find(';');
  if (semi != std::string::npos) {
    clean_mime = clean_mime.substr(0, semi);
  }
  clean_mime = AsciiLower(TrimAscii(clean_mime));
  if (clean_mime == "image/png") return "png";
  if (clean_mime == "image/jpeg" || clean_mime == "image/jpg") return "jpg";
  if (clean_mime == "image/webp") return "webp";
  if (clean_mime == "image/gif") return "gif";
  if (clean_mime == "image/svg+xml") return "svg";
  if (clean_mime == "application/pdf") return "pdf";
  if (clean_mime == "application/json") return "json";
  if (clean_mime == "audio/mpeg" || clean_mime == "audio/mp3") return "mp3";
  if (clean_mime == "video/mp4") return "mp4";
  if (clean_mime == "text/plain") return "txt";
  return "bin";
}

std::optional<int64_t> ParseMaxAgeSeconds(const std::string& cache_control) {
  if (cache_control.empty()) return std::nullopt;
  const std::string lower = AsciiLower(cache_control);
  size_t search_from = 0;
  while (search_from < lower.size()) {
    const size_t pos = lower.find("max-age", search_from);
    if (pos == std::string::npos) return std::nullopt;
    const bool boundary_ok =
        (pos == 0) || lower[pos - 1] == ',' ||
        std::isspace(static_cast<unsigned char>(lower[pos - 1]));
    size_t idx = pos + 7;
    while (idx < lower.size() &&
           std::isspace(static_cast<unsigned char>(lower[idx]))) {
      idx++;
    }
    if (boundary_ok && idx < lower.size() && lower[idx] == '=') {
      idx++;
      while (idx < lower.size() &&
             std::isspace(static_cast<unsigned char>(lower[idx]))) {
        idx++;
      }
      if (idx < lower.size() &&
          std::isdigit(static_cast<unsigned char>(lower[idx]))) {
        int64_t val = 0;
        while (idx < lower.size() &&
               std::isdigit(static_cast<unsigned char>(lower[idx]))) {
          const int digit = lower[idx] - '0';
          if (val <= (INT64_MAX - digit) / 10) {
            val = val * 10 + digit;
          } else {
            val = INT64_MAX;
          }
          idx++;
        }
        return val;
      }
    }
    search_from = pos + 7;
  }
  return std::nullopt;
}

ContentRangeInfo ParseContentRange(const std::string& raw) {
  ContentRangeInfo info;
  const std::string trimmed = TrimAscii(raw);
  if (trimmed.size() < 6) return info;
  if (AsciiLower(trimmed.substr(0, 6)) != "bytes ") return info;
  const std::string rest = TrimAscii(trimmed.substr(6));
  const size_t slash = rest.find('/');
  if (slash == std::string::npos) return info;
  const std::string span = TrimAscii(rest.substr(0, slash));
  const std::string total_str = TrimAscii(rest.substr(slash + 1));

  if (total_str != "*") {
    try {
      info.total = std::stoll(total_str);
      if (info.total < 0) return info;
    } catch (...) {
      return info;
    }
  }
  if (span == "*") {
    info.valid = true;
    info.is_unsatisfied = true;
    return info;
  }
  const size_t dash = span.find('-');
  if (dash == std::string::npos) return info;
  try {
    info.start = std::stoll(TrimAscii(span.substr(0, dash)));
    info.end = std::stoll(TrimAscii(span.substr(dash + 1)));
    if (info.start >= 0 && info.end >= info.start &&
        (info.total < 0 || info.end < info.total)) {
      info.valid = true;
    }
  } catch (...) {
  }
  return info;
}

std::map<std::string, std::string> ExtractFlStringMap(FlValue* map) {
  std::map<std::string, std::string> out;
  if (!map || fl_value_get_type(map) != FL_VALUE_TYPE_MAP) return out;
  const size_t len = fl_value_get_length(map);
  for (size_t i = 0; i < len; ++i) {
    FlValue* k = fl_value_get_map_key(map, i);
    FlValue* v = fl_value_get_map_value(map, i);
    if (k && v && fl_value_get_type(k) == FL_VALUE_TYPE_STRING &&
        fl_value_get_type(v) == FL_VALUE_TYPE_STRING) {
      out[fl_value_get_string(k)] = fl_value_get_string(v);
    }
  }
  return out;
}

HttpHeaderMeta ParseHeaderFile(const std::string& header_path) {
  HttpHeaderMeta meta;
  gchar* raw_text = nullptr;
  gsize raw_len = 0;
  if (!g_file_get_contents(header_path.c_str(), &raw_text, &raw_len, nullptr) ||
      !raw_text) {
    return meta;
  }
  const std::string raw(raw_text, raw_len);
  g_free(raw_text);

  std::map<std::string, std::string> headers;
  int current_status = 0;
  std::istringstream in(raw);
  std::string line;
  while (std::getline(in, line)) {
    if (!line.empty() && line.back() == '\r') line.pop_back();
    if (line.compare(0, 5, "HTTP/") == 0) {
      headers.clear();
      current_status = 0;
      const size_t sp1 = line.find(' ');
      if (sp1 != std::string::npos) {
        size_t idx = sp1 + 1;
        while (idx < line.size() && line[idx] == ' ') idx++;
        current_status = std::atoi(line.c_str() + idx);
      }
      meta.parsed = (current_status > 0);
      continue;
    }
    const auto colon = line.find(':');
    if (colon == std::string::npos) continue;
    const std::string name = AsciiLower(TrimAscii(line.substr(0, colon)));
    headers[name] = TrimAscii(line.substr(colon + 1));
  }

  meta.status = current_status;
  if (auto it = headers.find("etag"); it != headers.end()) {
    meta.etag = it->second;
  }
  if (auto it = headers.find("last-modified"); it != headers.end()) {
    meta.last_modified = it->second;
  }
  if (auto it = headers.find("cache-control"); it != headers.end()) {
    meta.cache_control = it->second;
  }
  if (auto it = headers.find("content-range"); it != headers.end()) {
    meta.content_range = it->second;
  }
  if (auto it = headers.find("content-encoding"); it != headers.end()) {
    meta.content_encoding = it->second;
  }
  if (auto it = headers.find("content-length"); it != headers.end()) {
    try {
      meta.content_length = std::stoll(it->second);
    } catch (...) {
    }
  }
  if (auto it = headers.find("content-type"); it != headers.end()) {
    const auto semi = it->second.find(';');
    meta.content_type = TrimAscii(semi == std::string::npos
                                      ? it->second
                                      : it->second.substr(0, semi));
  }
  return meta;
}

std::vector<ChunkSpec> BuildChunkPlan(int64_t total_bytes,
                                      int64_t first_chunk_end,
                                      int64_t target_chunk_bytes,
                                      int threads) {
  std::vector<ChunkSpec> chunks;
  ChunkSpec c0;
  c0.index = 0;
  c0.start = 0;
  c0.end = std::min(first_chunk_end, total_bytes - 1);
  chunks.push_back(c0);

  const int64_t remaining_start = c0.end + 1;
  if (remaining_start >= total_bytes) return chunks;
  const int64_t remaining_bytes = total_bytes - remaining_start;
  const int extra_threads = std::max(1, threads - 1);

  int64_t step = std::max(kMinChunkBytes, target_chunk_bytes);
  if (remaining_bytes < step * extra_threads) {
    step = std::max(kMinChunkBytes,
                    (remaining_bytes + extra_threads - 1) / extra_threads);
  }

  int64_t cursor = remaining_start;
  int idx = 1;
  while (cursor < total_bytes) {
    ChunkSpec spec;
    spec.index = idx++;
    spec.start = cursor;
    spec.end = std::min(total_bytes - 1, cursor + step - 1);
    chunks.push_back(spec);
    cursor = spec.end + 1;
  }
  return chunks;
}

void UpsertHeader(std::vector<std::pair<std::string, std::string>>& headers,
                  const std::string& name,
                  const std::string& value) {
  const std::string lower = AsciiLower(name);
  for (auto& kv : headers) {
    if (AsciiLower(kv.first) == lower) {
      kv.second = value;
      return;
    }
  }
  headers.emplace_back(name, value);
}

}  // namespace xue_hua_cache
