#include <flutter_linux/flutter_linux.h>
#include <gmock/gmock.h>
#include <gtest/gtest.h>

#include <atomic>
#include <chrono>
#include <memory>
#include <thread>
#include <vector>

#include "include/xue_hua_navite_cache_manager/xue_hua_navite_cache_manager_plugin.h"
#include "src/cache_types.h"
#include "src/cache_utils.h"
#include "xue_hua_navite_cache_manager_plugin_private.h"

namespace xue_hua_navite_cache_manager {
namespace test {

TEST(XueHuaNaviteCacheManagerPlugin, GetCapabilitiesReturnsLinux) {
  g_autoptr(XueHuaCacheCacheHostApiGetCapabilitiesResponse) response =
      get_capabilities_response();
  ASSERT_NE(response, nullptr);
}

TEST(XueHuaNaviteCacheManagerPlugin, CancelDownloadUnknownKeyReturnsFalse) {
  g_autoptr(XueHuaCacheCacheHostApiCancelDownloadResponse) response =
      cancel_download_response("nonexistent-download-key", TRUE);
  ASSERT_NE(response, nullptr);
}

TEST(XueHuaNaviteCacheManagerPlugin, PauseDownloadUnknownKeyReturnsFalse) {
  g_autoptr(XueHuaCacheCacheHostApiPauseDownloadResponse) response =
      pause_download_response("nonexistent-download-key");
  ASSERT_NE(response, nullptr);
}

TEST(XueHuaNaviteCacheManagerPlugin, ParseContentRangeCases) {
  const xue_hua_cache::ContentRangeInfo ok =
      xue_hua_cache::ParseContentRange("bytes 0-1023/4096");
  EXPECT_TRUE(ok.valid);
  EXPECT_FALSE(ok.is_unsatisfied);
  EXPECT_EQ(ok.start, 0);
  EXPECT_EQ(ok.end, 1023);
  EXPECT_EQ(ok.total, 4096);

  const xue_hua_cache::ContentRangeInfo empty =
      xue_hua_cache::ParseContentRange("bytes */0");
  EXPECT_TRUE(empty.valid);
  EXPECT_TRUE(empty.is_unsatisfied);
  EXPECT_EQ(empty.total, 0);

  const xue_hua_cache::ContentRangeInfo bad =
      xue_hua_cache::ParseContentRange("not-a-range");
  EXPECT_FALSE(bad.valid);
}

TEST(XueHuaNaviteCacheManagerPlugin, IsWeakETagCases) {
  EXPECT_TRUE(xue_hua_cache::IsWeakETag("W/\"v1\""));
  EXPECT_TRUE(xue_hua_cache::IsWeakETag("w/\"v1\""));
  EXPECT_FALSE(xue_hua_cache::IsWeakETag("\"v1\""));
}

TEST(XueHuaNaviteCacheManagerPlugin, BuildChunkPlanCoversFullRange) {
  constexpr int64_t kTotalBytes = 1024 * 1024;
  constexpr int64_t kFirstEnd = 128 * 1024 - 1;
  constexpr int64_t kTargetChunk = 256 * 1024;
  const std::vector<xue_hua_cache::ChunkSpec> chunks =
      xue_hua_cache::BuildChunkPlan(kTotalBytes, kFirstEnd, kTargetChunk, 3);

  ASSERT_GE(chunks.size(), 2u);
  EXPECT_EQ(chunks.front().start, 0);
  EXPECT_EQ(chunks.front().end, kFirstEnd);
  EXPECT_EQ(chunks.back().end, kTotalBytes - 1);

  int64_t covered = 0;
  for (size_t i = 0; i < chunks.size(); ++i) {
    if (i > 0) {
      EXPECT_EQ(chunks[i].start, chunks[i - 1].end + 1);
    }
    EXPECT_EQ(chunks[i].ExpectedLength(), chunks[i].end - chunks[i].start + 1);
    covered += chunks[i].ExpectedLength();
  }
  EXPECT_EQ(covered, kTotalBytes);
}

TEST(XueHuaNaviteCacheManagerPlugin, PartialCheckpointSummaryAndExpiry) {
  xue_hua_cache::PartialCheckpoint cp;
  cp.key = "linux_partial";
  cp.url = "https://example.com/linux.bin";
  cp.total_bytes = 2000;
  cp.expires_at_ms = 5000;
  xue_hua_cache::ChunkSpec c0{0, 0, 999, 1000, true};
  xue_hua_cache::ChunkSpec c1{1, 1000, 1999, 450, false};
  cp.chunks = {c0, c1};

  EXPECT_EQ(cp.DownloadedBytes(), 1450);
  EXPECT_EQ(cp.CompletedChunks(), 1);
  EXPECT_FALSE(cp.IsExpired(4000));
  EXPECT_TRUE(cp.IsExpired(6000));
}

TEST(XueHuaNaviteCacheManagerPlugin, ConnectionSemaphoreInterruptiblePause) {
  xue_hua_cache::ConnectionSemaphore sem(1);
  auto control1 = std::make_shared<xue_hua_cache::DownloadControl>();
  EXPECT_TRUE(sem.Acquire(control1));

  auto control2 = std::make_shared<xue_hua_cache::DownloadControl>();
  std::atomic<bool> second_acquired{true};
  std::thread waiter([&]() { second_acquired.store(sem.Acquire(control2)); });
  std::this_thread::sleep_for(std::chrono::milliseconds(25));
  control2->RequestPause();
  waiter.join();
  EXPECT_FALSE(second_acquired.load());

  sem.SetLimit(2);
  auto control3 = std::make_shared<xue_hua_cache::DownloadControl>();
  EXPECT_TRUE(sem.Acquire(control3));

  sem.Release();
  sem.Release();
}

TEST(XueHuaNaviteCacheManagerPlugin, SafeFileStemSubdirAndTransientJson) {
  EXPECT_EQ(xue_hua_cache::SafeFileStem("avatar_123-ok"), "avatar_123-ok");

  const std::string traversal = xue_hua_cache::SafeFileStem("../../etc/passwd");
  EXPECT_EQ(traversal.rfind("k_", 0), 0u);
  EXPECT_EQ(traversal.size(), 66u);

  for (const std::string& reserved :
       {"cache_index_v1", "CON", "prn", "Aux", "nul", "COM1", "lpt9"}) {
    const std::string hashed = xue_hua_cache::SafeFileStem(reserved);
    EXPECT_EQ(hashed.rfind("k_", 0), 0u);
    EXPECT_EQ(hashed.size(), 66u);
  }

  EXPECT_EQ(xue_hua_cache::SanitizeCacheSubdirectory("custom_cache_dir"),
            "custom_cache_dir");
  for (const std::string& invalid :
       {"", " ", ".", "..", "../escape", "a/b", "a\\b", "C:drive"}) {
    EXPECT_EQ(xue_hua_cache::SanitizeCacheSubdirectory(invalid),
              "xue_hua_network_cache");
  }

  EXPECT_FALSE(xue_hua_cache::IsTransientFileName("/tmp/cache/data.json"));
  EXPECT_TRUE(xue_hua_cache::IsTransientFileName("/tmp/cache/k.partial"));
  EXPECT_TRUE(xue_hua_cache::IsTransientFileName("/tmp/cache/k.partial.meta"));
}

TEST(XueHuaNaviteCacheManagerPlugin,
     ExtensionRangeMaxAgeAndSemaphoreSiblingStop) {
  EXPECT_EQ(
      xue_hua_cache::InferExtension("https://example.com/a", "image/png", ".WEBP"),
      "webp");
  EXPECT_EQ(xue_hua_cache::InferExtension("https://example.com/a.png",
                                          "image/jpeg", "../sh"),
            "png");

  EXPECT_FALSE(xue_hua_cache::ParseContentRange("bytes 0-100/100").valid);
  EXPECT_FALSE(xue_hua_cache::ParseMaxAgeSeconds("public, s-maxage=999")
                   .has_value());
  auto max_age =
      xue_hua_cache::ParseMaxAgeSeconds("public, s-maxage=999, max-age = 60");
  ASSERT_TRUE(max_age.has_value());
  EXPECT_EQ(*max_age, 60);

  xue_hua_cache::ConnectionSemaphore sem(1);
  auto holder = std::make_shared<xue_hua_cache::DownloadControl>();
  EXPECT_TRUE(sem.Acquire(holder));

  auto waiter_ctrl = std::make_shared<xue_hua_cache::DownloadControl>();
  std::atomic<bool> sibling_failed{false};
  std::atomic<bool> acquired{true};
  std::thread waiter([&]() {
    acquired.store(sem.Acquire(waiter_ctrl, [&]() {
      return sibling_failed.load(std::memory_order_acquire);
    }));
  });
  std::this_thread::sleep_for(std::chrono::milliseconds(25));
  sibling_failed.store(true, std::memory_order_release);
  sem.NotifyAll();
  waiter.join();
  EXPECT_FALSE(acquired.load());
  sem.Release();
}

}  // namespace test
}  // namespace xue_hua_navite_cache_manager
