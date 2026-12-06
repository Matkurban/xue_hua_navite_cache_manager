#ifndef NOMINMAX
#define NOMINMAX
#endif
#include <windows.h>

#include <gtest/gtest.h>

#include <atomic>
#include <chrono>
#include <memory>
#include <string>
#include <thread>
#include <vector>

#include "src/cache_types.h"
#include "src/cache_utils.h"
#include "xue_hua_navite_cache_manager_plugin.h"

namespace xue_hua_navite_cache_manager {
namespace test {

TEST(XueHuaNaviteCacheManagerPlugin, GetCapabilitiesReturnsWindows) {
  XueHuaNaviteCacheManagerPlugin plugin;
  ErrorOr<WireCachePlatformCapabilities> result = plugin.GetCapabilities();
  ASSERT_FALSE(result.has_error());
  EXPECT_EQ(result.value().platform_name(), "windows");
  EXPECT_TRUE(result.value().supports_file_system_paths());
  EXPECT_TRUE(result.value().supports_conditional_http_revalidation());
  EXPECT_TRUE(result.value().supports_native_crypto_hash());
  EXPECT_FALSE(result.value().supports_low_disk_space_notifications());
  EXPECT_TRUE(result.value().supports_chunked_download());
  EXPECT_TRUE(result.value().supports_resumable_download());
}

TEST(XueHuaNaviteCacheManagerPlugin, CancelDownloadUnknownKeyReturnsFalse) {
  XueHuaNaviteCacheManagerPlugin plugin;
  ErrorOr<bool> result = plugin.CancelDownload("nonexistent-download-key", true);
  ASSERT_FALSE(result.has_error());
  EXPECT_FALSE(result.value());
}

TEST(XueHuaNaviteCacheManagerPlugin, PauseDownloadUnknownKeyReturnsFalse) {
  XueHuaNaviteCacheManagerPlugin plugin;
  ErrorOr<bool> result = plugin.PauseDownload("nonexistent-download-key");
  ASSERT_FALSE(result.has_error());
  EXPECT_FALSE(result.value());
}

TEST(XueHuaNaviteCacheManagerPlugin, ParseContentRangeCases) {
  auto valid = ParseContentRange("bytes 0-1023/4096");
  ASSERT_TRUE(valid.has_value());
  EXPECT_EQ(valid->start, 0);
  EXPECT_EQ(valid->end, 1023);
  EXPECT_EQ(valid->total, 4096);

  EXPECT_FALSE(ParseContentRange("bytes 0-1023/*").has_value());
  EXPECT_FALSE(ParseContentRange("invalid-header").has_value());
  EXPECT_FALSE(ParseContentRange("").has_value());
}

TEST(XueHuaNaviteCacheManagerPlugin, IsZeroLengthContentRangeCases) {
  EXPECT_TRUE(IsZeroLengthContentRange("bytes */0"));
  EXPECT_FALSE(IsZeroLengthContentRange("bytes */100"));
  EXPECT_FALSE(IsZeroLengthContentRange("bytes 0-99/100"));
}

TEST(XueHuaNaviteCacheManagerPlugin, StrongETagAndRecoverableHttpStatus) {
  EXPECT_TRUE(IsStrongETag("\"v1\""));
  EXPECT_FALSE(IsStrongETag("W/\"v1\""));
  EXPECT_FALSE(IsStrongETag("w/\"v1\""));
  EXPECT_FALSE(IsStrongETag(""));

  EXPECT_TRUE(IsRecoverableHttpStatus(503));
  EXPECT_TRUE(IsRecoverableHttpStatus(429));
  EXPECT_FALSE(IsRecoverableHttpStatus(404));
  EXPECT_FALSE(IsRecoverableHttpStatus(416));
}

TEST(XueHuaNaviteCacheManagerPlugin, PlanChunksCoversFullRangeWithoutGaps) {
  constexpr int64_t kTotalBytes = 1024 * 1024;
  constexpr int64_t kFirstEnd = 128 * 1024 - 1;
  constexpr int64_t kTargetChunk = 256 * 1024;
  std::vector<ChunkMeta> chunks =
      PlanChunks(kFirstEnd, kTotalBytes, 3, kTargetChunk);

  ASSERT_GE(chunks.size(), 2u);
  EXPECT_EQ(chunks.front().start, 0);
  EXPECT_EQ(chunks.front().end, kFirstEnd);
  EXPECT_EQ(chunks.back().end, kTotalBytes - 1);

  int64_t covered = 0;
  for (size_t i = 0; i < chunks.size(); ++i) {
    if (i > 0) {
      EXPECT_EQ(chunks[i].start, chunks[i - 1].end + 1);
    }
    EXPECT_GT(chunks[i].Length(), 0);
    covered += chunks[i].Length();
  }
  EXPECT_EQ(covered, kTotalBytes);
}

TEST(XueHuaNaviteCacheManagerPlugin, PartialDownloadMetaAndPermitLimiter) {
  PartialDownloadMeta meta;
  meta.key = "win_partial";
  meta.url = "https://example.com/win.bin";
  meta.total_bytes = 2000;
  ChunkMeta c0{0, 0, 999, 1000};
  ChunkMeta c1{1, 1000, 1999, 350};
  meta.chunks = {c0, c1};
  EXPECT_TRUE(c0.IsComplete());
  EXPECT_FALSE(c1.IsComplete());
  EXPECT_EQ(meta.DownloadedBytes(), 1350);
  EXPECT_EQ(meta.CompletedChunks(), 1);

  ConnectionPermitLimiter limiter(1);
  auto control1 = std::make_shared<DownloadControl>();
  EXPECT_TRUE(limiter.Acquire(control1));
  EXPECT_EQ(limiter.ActiveCount(), 1);

  auto control2 = std::make_shared<DownloadControl>();
  std::atomic<bool> acquired_second{true};
  std::thread waiter([&]() { acquired_second.store(limiter.Acquire(control2)); });
  std::this_thread::sleep_for(std::chrono::milliseconds(25));
  control2->paused.store(true, std::memory_order_release);
  limiter.NotifyAll();
  waiter.join();
  EXPECT_FALSE(acquired_second.load());
  EXPECT_EQ(limiter.ActiveCount(), 1);

  limiter.UpdateLimit(2);
  auto control3 = std::make_shared<DownloadControl>();
  EXPECT_TRUE(limiter.Acquire(control3));
  EXPECT_EQ(limiter.ActiveCount(), 2);

  limiter.Release();
  limiter.Release();
  EXPECT_EQ(limiter.ActiveCount(), 0);
}

TEST(XueHuaNaviteCacheManagerPlugin, SafeFileStemAndSubdirectorySanitization) {
  EXPECT_EQ(SafeFileStem("avatar_123-ok"), "avatar_123-ok");

  const std::string traversal = SafeFileStem("../../etc/passwd");
  EXPECT_EQ(traversal.rfind("k_", 0), 0u);
  EXPECT_EQ(traversal.size(), 66u);

  for (const std::string& reserved :
       {"cache_index_v1", "CON", "prn", "Aux", "nul", "COM1", "lpt9"}) {
    const std::string hashed = SafeFileStem(reserved);
    EXPECT_EQ(hashed.rfind("k_", 0), 0u);
    EXPECT_EQ(hashed.size(), 66u);
  }

  EXPECT_EQ(SanitizeCacheSubdirectory("custom_cache_dir"), "custom_cache_dir");
  for (const std::string& invalid :
       {"", " ", ".", "..", "../escape", "a/b", "a\\b", "C:drive"}) {
    EXPECT_EQ(SanitizeCacheSubdirectory(invalid), "xue_hua_network_cache");
  }
}

TEST(XueHuaNaviteCacheManagerPlugin,
     ExtensionRangeMaxAgeAndSiblingStopHardening) {
  EXPECT_EQ(InferExtension("https://example.com/a", "image/png", ".WEBP"),
            "webp");
  EXPECT_EQ(InferExtension("https://example.com/a.png", "image/jpeg", "../sh"),
            "png");
  EXPECT_EQ(InferExtension("https://example.com/noext", "", "bad/ext"), "bin");

  EXPECT_FALSE(ParseContentRange("bytes 0-100/100").has_value());
  EXPECT_FALSE(ParseContentRange("bytes 0-105/100").has_value());

  EXPECT_FALSE(ParseMaxAgeSeconds("public, s-maxage=999").has_value());
  auto max_age = ParseMaxAgeSeconds("public, s-maxage=999, max-age = 60");
  ASSERT_TRUE(max_age.has_value());
  EXPECT_EQ(*max_age, 60);

  ConnectionPermitLimiter limiter(1);
  auto holder = std::make_shared<DownloadControl>();
  EXPECT_TRUE(limiter.Acquire(holder));

  auto waiter_ctrl = std::make_shared<DownloadControl>();
  std::atomic<bool> sibling_failed{false};
  std::atomic<bool> acquired{true};
  std::thread waiter([&]() {
    acquired.store(limiter.Acquire(waiter_ctrl, [&]() {
      return sibling_failed.load(std::memory_order_acquire);
    }));
  });
  std::this_thread::sleep_for(std::chrono::milliseconds(25));
  sibling_failed.store(true, std::memory_order_release);
  limiter.NotifyAll();
  waiter.join();
  EXPECT_FALSE(acquired.load());
  limiter.Release();
  EXPECT_EQ(limiter.ActiveCount(), 0);
}

}  // namespace test
}  // namespace xue_hua_navite_cache_manager
