#ifndef NOMINMAX
#define NOMINMAX
#endif

#include "cache_utils.h"

#include <windows.h>
#include <bcrypt.h>

#include <algorithm>
#include <atomic>
#include <cctype>
#include <chrono>
#include <cstdlib>
#include <fstream>
#include <iomanip>
#include <sstream>
#include <thread>

namespace xue_hua_navite_cache_manager {

int64_t CurrentTimeMs() {
  return std::chrono::duration_cast<std::chrono::milliseconds>(
             std::chrono::system_clock::now().time_since_epoch())
      .count();
}

std::wstring Utf8ToWide(const std::string& str) {
  if (str.empty()) return std::wstring();
  int size_needed = MultiByteToWideChar(
      CP_UTF8, 0, str.data(), static_cast<int>(str.size()), nullptr, 0);
  if (size_needed <= 0) return std::wstring();
  std::wstring out(static_cast<size_t>(size_needed), L'\0');
  MultiByteToWideChar(CP_UTF8, 0, str.data(), static_cast<int>(str.size()),
                      &out[0], size_needed);
  return out;
}

std::string WideToUtf8(const std::wstring& wstr) {
  if (wstr.empty()) return std::string();
  int size_needed = WideCharToMultiByte(CP_UTF8, 0, wstr.data(),
                                        static_cast<int>(wstr.size()), nullptr,
                                        0, nullptr, nullptr);
  if (size_needed <= 0) return std::string();
  std::string out(static_cast<size_t>(size_needed), '\0');
  WideCharToMultiByte(CP_UTF8, 0, wstr.data(), static_cast<int>(wstr.size()),
                      &out[0], size_needed, nullptr, nullptr);
  return out;
}

std::string AsciiLower(const std::string& input) {
  std::string out = input;
  for (char& ch : out) {
    ch = static_cast<char>(std::tolower(static_cast<unsigned char>(ch)));
  }
  return out;
}

std::string TrimAscii(const std::string& input) {
  size_t begin = 0;
  while (begin < input.size() &&
         std::isspace(static_cast<unsigned char>(input[begin]))) {
    begin++;
  }
  size_t end = input.size();
  while (end > begin &&
         std::isspace(static_cast<unsigned char>(input[end - 1]))) {
    end--;
  }
  return input.substr(begin, end - begin);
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

std::vector<std::string> SplitTabLine(const std::string& line) {
  std::vector<std::string> parts;
  std::stringstream ss(line);
  std::string item;
  while (std::getline(ss, item, '\t')) {
    parts.push_back(item);
  }
  if (!line.empty() && line.back() == '\t') {
    parts.emplace_back();
  }
  return parts;
}

std::string ComputeBCryptHash(const uint8_t* data,
                              size_t length,
                              const std::string& algorithm) {
  const std::string alg_lower = AsciiLower(algorithm);
  LPCWSTR alg_id = (alg_lower == "md5") ? BCRYPT_MD5_ALGORITHM
                                        : BCRYPT_SHA256_ALGORITHM;
  BCRYPT_ALG_HANDLE hAlg = nullptr;
  BCRYPT_HASH_HANDLE hHash = nullptr;
  DWORD cbData = 0;
  DWORD cbHash = 0;
  DWORD cbHashObject = 0;

  if (BCryptOpenAlgorithmProvider(&hAlg, alg_id, nullptr, 0) != 0) return "";
  if (BCryptGetProperty(hAlg, BCRYPT_OBJECT_LENGTH,
                        reinterpret_cast<PBYTE>(&cbHashObject), sizeof(DWORD),
                        &cbData, 0) != 0 ||
      BCryptGetProperty(hAlg, BCRYPT_HASH_LENGTH,
                        reinterpret_cast<PBYTE>(&cbHash), sizeof(DWORD),
                        &cbData, 0) != 0) {
    BCryptCloseAlgorithmProvider(hAlg, 0);
    return "";
  }

  std::vector<uint8_t> hashObject(cbHashObject);
  std::vector<uint8_t> hashBytes(cbHash);
  bool ok = false;
  if (BCryptCreateHash(hAlg, &hHash, hashObject.data(), cbHashObject, nullptr,
                       0, 0) == 0) {
    PUCHAR input_ptr =
        (length > 0 && data != nullptr) ? const_cast<PUCHAR>(data) : nullptr;
    if (BCryptHashData(hHash, input_ptr, static_cast<ULONG>(length), 0) == 0 &&
        BCryptFinishHash(hHash, hashBytes.data(), cbHash, 0) == 0) {
      ok = true;
    }
    BCryptDestroyHash(hHash);
  }
  BCryptCloseAlgorithmProvider(hAlg, 0);
  if (!ok) return "";

  std::ostringstream oss;
  for (uint8_t b : hashBytes) {
    oss << std::hex << std::setw(2) << std::setfill('0') << static_cast<int>(b);
  }
  return oss.str();
}

std::string ComputeBCryptFileHash(const std::filesystem::path& file_path,
                                  const std::string& algorithm) {
  const std::string alg_lower = AsciiLower(algorithm);
  LPCWSTR alg_id = (alg_lower == "md5") ? BCRYPT_MD5_ALGORITHM
                                        : BCRYPT_SHA256_ALGORITHM;
  BCRYPT_ALG_HANDLE hAlg = nullptr;
  BCRYPT_HASH_HANDLE hHash = nullptr;
  DWORD cbData = 0;
  DWORD cbHash = 0;
  DWORD cbHashObject = 0;

  if (BCryptOpenAlgorithmProvider(&hAlg, alg_id, nullptr, 0) != 0) return "";
  if (BCryptGetProperty(hAlg, BCRYPT_OBJECT_LENGTH,
                        reinterpret_cast<PBYTE>(&cbHashObject), sizeof(DWORD),
                        &cbData, 0) != 0 ||
      BCryptGetProperty(hAlg, BCRYPT_HASH_LENGTH,
                        reinterpret_cast<PBYTE>(&cbHash), sizeof(DWORD),
                        &cbData, 0) != 0) {
    BCryptCloseAlgorithmProvider(hAlg, 0);
    return "";
  }

  std::vector<uint8_t> hashObject(cbHashObject);
  std::vector<uint8_t> hashBytes(cbHash);
  bool ok = false;
  if (BCryptCreateHash(hAlg, &hHash, hashObject.data(), cbHashObject, nullptr,
                       0, 0) == 0) {
    std::ifstream ifs(file_path, std::ios::binary);
    if (ifs.is_open()) {
      std::vector<uint8_t> chunk(kStreamBufferBytes);
      bool hash_ok = true;
      while (ifs) {
        ifs.read(reinterpret_cast<char*>(chunk.data()),
                 static_cast<std::streamsize>(chunk.size()));
        const std::streamsize got = ifs.gcount();
        if (got > 0) {
          if (BCryptHashData(hHash, chunk.data(), static_cast<ULONG>(got), 0) !=
              0) {
            hash_ok = false;
            break;
          }
        }
      }
      if (hash_ok &&
          BCryptFinishHash(hHash, hashBytes.data(), cbHash, 0) == 0) {
        ok = true;
      }
    }
    BCryptDestroyHash(hHash);
  }
  BCryptCloseAlgorithmProvider(hAlg, 0);
  if (!ok) return "";

  std::ostringstream oss;
  for (uint8_t b : hashBytes) {
    oss << std::hex << std::setw(2) << std::setfill('0') << static_cast<int>(b);
  }
  return oss.str();
}

std::string ChecksumAlgToString(WireCacheChecksumAlgorithm alg) {
  switch (alg) {
    case WireCacheChecksumAlgorithm::kMd5:
      return "md5";
    case WireCacheChecksumAlgorithm::kSha256:
      return "sha256";
    case WireCacheChecksumAlgorithm::kNone:
    default:
      return "none";
  }
}

WireCacheChecksumAlgorithm WireChecksumFromString(const std::string& raw) {
  const std::string lower = AsciiLower(raw);
  if (lower == "md5") return WireCacheChecksumAlgorithm::kMd5;
  if (lower == "sha256") return WireCacheChecksumAlgorithm::kSha256;
  return WireCacheChecksumAlgorithm::kNone;
}

std::string EvictionPolicyToString(WireCacheEvictionPolicy policy) {
  switch (policy) {
    case WireCacheEvictionPolicy::kLfu:
      return "lfu";
    case WireCacheEvictionPolicy::kFifo:
      return "fifo";
    case WireCacheEvictionPolicy::kTtlOnly:
      return "ttlOnly";
    case WireCacheEvictionPolicy::kLru:
    default:
      return "lru";
  }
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
    } else if ((lower.size() == 4) &&
               (lower.rfind("com", 0) == 0 || lower.rfind("lpt", 0) == 0) &&
               lower[3] >= '1' && lower[3] <= '9') {
      safe = false;
    }
  }
  if (safe) return key;
  return "k_" + ComputeBCryptHash(reinterpret_cast<const uint8_t*>(key.data()),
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

std::string InferExtension(const std::string& url,
                           const std::string& mime_type,
                           const std::string& explicit_ext) {
  std::string trimmed_ext = TrimAscii(explicit_ext);
  while (!trimmed_ext.empty() && trimmed_ext.front() == '.') {
    trimmed_ext.erase(trimmed_ext.begin());
  }
  if (!trimmed_ext.empty() && trimmed_ext.size() <= 16) {
    const std::string lower_ext = AsciiLower(trimmed_ext);
    bool valid = true;
    for (char c : lower_ext) {
      if (!((c >= 'a' && c <= 'z') || (c >= '0' && c <= '9'))) {
        valid = false;
        break;
      }
    }
    if (valid) return lower_ext;
  }

  auto q_pos = url.find_first_of("?#");
  std::string path = (q_pos == std::string::npos) ? url : url.substr(0, q_pos);
  auto slash_pos = path.find_last_of('/');
  std::string filename =
      (slash_pos == std::string::npos) ? path : path.substr(slash_pos + 1);
  auto dot_pos = filename.find_last_of('.');
  if (dot_pos != std::string::npos && dot_pos + 1 < filename.size()) {
    std::string ext = filename.substr(dot_pos + 1);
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
  auto semi_pos = clean_mime.find(';');
  if (semi_pos != std::string::npos) {
    clean_mime = clean_mime.substr(0, semi_pos);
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

std::optional<ContentRangeInfo> ParseContentRange(const std::string& header) {
  const std::string trimmed = AsciiLower(TrimAscii(header));
  const size_t bytes_pos = trimmed.find("bytes");
  if (bytes_pos == std::string::npos) return std::nullopt;
  size_t i = bytes_pos + 5;
  while (i < trimmed.size() &&
         std::isspace(static_cast<unsigned char>(trimmed[i]))) {
    i++;
  }
  const size_t dash = trimmed.find('-', i);
  const size_t slash = trimmed.find('/', i);
  if (dash == std::string::npos || slash == std::string::npos || dash >= slash) {
    return std::nullopt;
  }
  const std::string s_start = TrimAscii(trimmed.substr(i, dash - i));
  const std::string s_end = TrimAscii(trimmed.substr(dash + 1, slash - dash - 1));
  const std::string s_total = TrimAscii(trimmed.substr(slash + 1));
  if (s_start.empty() || s_end.empty() || s_total.empty() || s_total == "*") {
    return std::nullopt;
  }
  try {
    ContentRangeInfo info;
    info.start = std::stoll(s_start);
    info.end = std::stoll(s_end);
    info.total = std::stoll(s_total);
    if (info.total <= 0 || info.start < 0 || info.end < info.start ||
        info.end >= info.total) {
      return std::nullopt;
    }
    return info;
  } catch (...) {
    return std::nullopt;
  }
}

bool IsZeroLengthContentRange(const std::string& header) {
  const std::string lower = AsciiLower(TrimAscii(header));
  return lower.find("*/0") != std::string::npos;
}

bool IsStrongETag(const std::string& etag) {
  const std::string t = TrimAscii(etag);
  return !t.empty() && t.rfind("W/", 0) != 0 && t.rfind("w/", 0) != 0;
}

bool IsRecoverableHttpStatus(unsigned long status) {
  return status == 408 || status == 429 || status == 500 || status == 502 ||
         status == 503 || status == 504;
}

std::vector<ChunkMeta> PlanChunks(int64_t first_end,
                                  int64_t total_bytes,
                                  int threads,
                                  int64_t target_chunk_size) {
  std::vector<ChunkMeta> chunks;
  ChunkMeta c0;
  c0.index = 0;
  c0.start = 0;
  c0.end = first_end;
  c0.downloaded = 0;
  chunks.push_back(c0);

  const int64_t rem_start = first_end + 1;
  const int64_t rem_bytes = total_bytes - rem_start;
  if (rem_bytes <= 0) return chunks;

  int64_t eff_size = std::max<int64_t>(64LL * 1024LL, target_chunk_size);
  const int rem_workers = std::max(1, threads - 1);
  const int64_t chunks_at_cfg = (rem_bytes + eff_size - 1) / eff_size;
  if (chunks_at_cfg < rem_workers) {
    eff_size = std::max<int64_t>(
        64LL * 1024LL, (rem_bytes + rem_workers - 1) / rem_workers);
  }

  int64_t cursor = rem_start;
  int idx = 1;
  while (cursor < total_bytes) {
    ChunkMeta c;
    c.index = idx++;
    c.start = cursor;
    c.end = std::min<int64_t>(total_bytes - 1, cursor + eff_size - 1);
    c.downloaded = 0;
    chunks.push_back(c);
    cursor = c.end + 1;
  }
  return chunks;
}

bool PreallocateFile(const std::wstring& path, int64_t total_bytes) {
  HANDLE h = CreateFileW(path.c_str(), GENERIC_WRITE,
                         FILE_SHARE_READ | FILE_SHARE_WRITE, nullptr,
                         CREATE_ALWAYS, FILE_ATTRIBUTE_NORMAL, nullptr);
  if (h == INVALID_HANDLE_VALUE) return false;
  LARGE_INTEGER li;
  li.QuadPart = total_bytes;
  bool ok = SetFilePointerEx(h, li, nullptr, FILE_BEGIN) && SetEndOfFile(h);
  CloseHandle(h);
  return ok;
}

void SleepInterruptible(int64_t delay_ms,
                        const std::shared_ptr<DownloadControl>& control,
                        const std::function<bool()>& should_stop) {
  int64_t remaining = delay_ms;
  while (remaining > 0 && (!control || !control->IsStopped()) &&
         (!should_stop || !should_stop())) {
    const int64_t slice = std::min<int64_t>(50, remaining);
    std::this_thread::sleep_for(std::chrono::milliseconds(slice));
    remaining -= slice;
  }
}

std::map<std::string, std::string> ExtractStringMap(
    const ::flutter::EncodableMap& encodable) {
  std::map<std::string, std::string> out;
  for (const auto& kv : encodable) {
    if (std::holds_alternative<std::string>(kv.first) &&
        std::holds_alternative<std::string>(kv.second)) {
      out[std::get<std::string>(kv.first)] = std::get<std::string>(kv.second);
    }
  }
  return out;
}

std::vector<WireCacheRequest> UnpackPrefetchRequests(
    const ::flutter::EncodableList& requests) {
  std::vector<WireCacheRequest> out;
  out.reserve(requests.size());
  for (const auto& item : requests) {
    if (const auto* custom =
            std::get_if<::flutter::CustomEncodableValue>(&item)) {
      if (custom->type() == typeid(WireCacheRequest)) {
        out.push_back(std::any_cast<const WireCacheRequest&>(*custom));
      }
    }
  }
  return out;
}

}  // namespace xue_hua_navite_cache_manager
