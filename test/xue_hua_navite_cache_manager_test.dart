import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:xue_hua_navite_cache_manager/src/cache_backend.dart';
import 'package:xue_hua_navite_cache_manager/src/cache_hash_utils.dart';
import 'package:xue_hua_navite_cache_manager/src/pigeon/cache_messages.g.dart';
import 'package:xue_hua_navite_cache_manager/src/pigeon_cache_backend.dart';
import 'package:xue_hua_navite_cache_manager/src/web/web_cache_control_utils.dart';
import 'package:xue_hua_navite_cache_manager/xue_hua_navite_cache_manager.dart';

/// 1x1 transparent PNG image bytes for testing [CachedNetworkImageProvider] and [CachedNetworkImage].
final Uint8List kTransparentPngBytes = Uint8List.fromList(<int>[
  0x89,
  0x50,
  0x4E,
  0x47,
  0x0D,
  0x0A,
  0x1A,
  0x0A,
  0x00,
  0x00,
  0x00,
  0x0D,
  0x49,
  0x48,
  0x44,
  0x52,
  0x00,
  0x00,
  0x00,
  0x01,
  0x00,
  0x00,
  0x00,
  0x01,
  0x08,
  0x06,
  0x00,
  0x00,
  0x00,
  0x1F,
  0x15,
  0xC4,
  0x89,
  0x00,
  0x00,
  0x00,
  0x0A,
  0x49,
  0x44,
  0x41,
  0x54,
  0x78,
  0x9C,
  0x63,
  0x00,
  0x01,
  0x00,
  0x00,
  0x05,
  0x00,
  0x01,
  0x0D,
  0x0A,
  0x2D,
  0xB4,
  0x00,
  0x00,
  0x00,
  0x00,
  0x49,
  0x45,
  0x4E,
  0x44,
  0xAE,
  0x42,
  0x60,
  0x82,
]);

class FullMockCacheBackend implements CacheBackend {
  CacheManagerConfig config = const CacheManagerConfig();
  final Map<String, CacheEntry> entries = <String, CacheEntry>{};
  final Map<String, Uint8List> bytesStore = <String, Uint8List>{};
  int totalCachedBytes = 0;
  int hitCount = 0;
  int missCount = 0;
  int evictionCount = 0;

  @override
  Stream<CacheProgressEvent> get progressStream =>
      Stream<CacheProgressEvent>.fromIterable(<CacheProgressEvent>[
        const CacheProgressEvent(
          key: 'k1',
          url: 'https://example.com/a.png',
          state: CacheTransferState.started,
          bytesReceived: 0,
          totalBytes: 100,
        ),
        const CacheProgressEvent(
          key: 'k1',
          url: 'https://example.com/a.png',
          state: CacheTransferState.inProgress,
          bytesReceived: 50,
          totalBytes: 100,
        ),
        const CacheProgressEvent(
          key: 'k1',
          url: 'https://example.com/a.png',
          state: CacheTransferState.completed,
          bytesReceived: 100,
          totalBytes: 100,
          filePath: '/tmp/k1.png',
        ),
      ]);

  @override
  Future<void> configure(CacheManagerConfig newConfig) async {
    config = newConfig;
  }

  @override
  Future<CacheFetchResult> downloadFile(CacheRequest request) async {
    if (request.url.contains('broken_url')) {
      throw PlatformException(code: 'HTTP_ERROR', message: 'HTTP 404');
    }
    final key = request.customKey ?? CacheHashUtils.sha256String(request.url);
    final existing = entries[key];
    final now = DateTime.now().millisecondsSinceEpoch;

    if (!request.forceRefresh && existing != null && !existing.isExpired) {
      hitCount++;
      final updated = CacheEntry(
        key: existing.key,
        url: existing.url,
        filePath: existing.filePath,
        sizeBytes: existing.sizeBytes,
        createdAtMs: existing.createdAtMs,
        lastAccessedAtMs: now,
        expiresAtMs: existing.expiresAtMs,
        hitCount: existing.hitCount + 1,
        tag: request.tag ?? existing.tag,
        mimeType: existing.mimeType,
        eTag: existing.eTag,
        lastModified: existing.lastModified,
        checksum: existing.checksum,
        checksumAlgorithm: existing.checksumAlgorithm,
        pinned: request.pinned || existing.pinned,
      );
      entries[key] = updated;
      return CacheFetchResult(
        entry: updated,
        source: CacheResultSource.cacheHit,
        elapsedMs: 1,
      );
    }

    if (request.forceRefresh && existing != null && existing.eTag != null) {
      hitCount++;
      final revalidated = CacheEntry(
        key: existing.key,
        url: existing.url,
        filePath: existing.filePath,
        sizeBytes: existing.sizeBytes,
        createdAtMs: existing.createdAtMs,
        lastAccessedAtMs: now,
        expiresAtMs:
            now + (request.ttlSeconds ?? config.defaultTtlSeconds) * 1000,
        hitCount: existing.hitCount + 1,
        tag: request.tag ?? existing.tag,
        mimeType: existing.mimeType,
        eTag: existing.eTag,
        lastModified: existing.lastModified,
        checksum: existing.checksum,
        checksumAlgorithm: existing.checksumAlgorithm,
        pinned: request.pinned || existing.pinned,
      );
      entries[key] = revalidated;
      return CacheFetchResult(
        entry: revalidated,
        source: CacheResultSource.revalidated,
        httpStatusCode: 304,
        elapsedMs: 4,
      );
    }

    missCount++;
    final payload = request.url.endsWith('.png')
        ? kTransparentPngBytes
        : Uint8List.fromList(request.url.codeUnits);
    String? checksum;
    if (request.checksumAlgorithm != CacheChecksumAlgorithm.none) {
      checksum = request.checksumAlgorithm == CacheChecksumAlgorithm.md5
          ? CacheHashUtils.md5Hex(payload)
          : CacheHashUtils.sha256Hex(payload);
      if (request.expectedChecksum != null &&
          request.expectedChecksum!.isNotEmpty &&
          checksum != request.expectedChecksum!.toLowerCase()) {
        throw PlatformException(
          code: 'CHECKSUM_MISMATCH',
          message: 'Checksum mismatch',
        );
      }
    }

    bytesStore[key] = payload;
    final entry = CacheEntry(
      key: key,
      url: request.url,
      filePath: '/tmp/virtual_$key.${request.fileExtension ?? "bin"}',
      sizeBytes: payload.length,
      createdAtMs: now,
      lastAccessedAtMs: now,
      expiresAtMs:
          now + (request.ttlSeconds ?? config.defaultTtlSeconds) * 1000,
      hitCount: 1,
      tag: request.tag,
      mimeType: request.url.endsWith('.png')
          ? 'image/png'
          : 'application/octet-stream',
      eTag: '"etag-$key"',
      checksum: checksum,
      checksumAlgorithm: request.checksumAlgorithm,
      pinned: request.pinned,
    );
    if (existing != null) {
      totalCachedBytes -= existing.sizeBytes;
    }
    entries[key] = entry;
    totalCachedBytes += entry.sizeBytes;
    return CacheFetchResult(
      entry: entry,
      source: CacheResultSource.networkDownload,
      httpStatusCode: 200,
      elapsedMs: 10,
    );
  }

  @override
  Future<List<CacheEntry>> prefetchAll(List<CacheRequest> requests) async {
    final list = <CacheEntry>[];
    for (final req in requests) {
      final res = await downloadFile(req);
      list.add(res.entry);
    }
    return list;
  }

  final Map<String, CacheIncompleteDownload> incompleteStore =
      <String, CacheIncompleteDownload>{};
  bool lastDeletePartial = true;

  @override
  Future<bool> cancelDownload(
    String keyOrUrl, {
    bool deletePartial = true,
  }) async {
    lastDeletePartial = deletePartial;
    if (deletePartial) {
      incompleteStore.remove(keyOrUrl);
    }
    return true;
  }

  @override
  Future<bool> pauseDownload(String keyOrUrl) async => true;

  @override
  Future<List<CacheIncompleteDownload>> listIncompleteDownloads() async =>
      incompleteStore.values.toList();

  @override
  Future<int> clearIncompleteDownloads() async {
    final count = incompleteStore.length;
    incompleteStore.clear();
    return count;
  }

  @override
  Future<CacheEntry?> getFileFromCache(
    String keyOrUrl, {
    bool ignoreExpired = true,
  }) async {
    final e =
        entries[keyOrUrl] ?? entries[CacheHashUtils.sha256String(keyOrUrl)];
    if (e == null) return null;
    if (ignoreExpired && e.isExpired) return null;
    return e;
  }

  @override
  Future<Uint8List?> readCacheBytes(
    String keyOrUrl, {
    bool ignoreExpired = true,
  }) async {
    final e = await getFileFromCache(keyOrUrl, ignoreExpired: ignoreExpired);
    if (e == null) return null;
    return bytesStore[e.key];
  }

  @override
  Future<bool> containsKey(String keyOrUrl, {bool ignoreExpired = true}) async {
    final e =
        entries[keyOrUrl] ?? entries[CacheHashUtils.sha256String(keyOrUrl)];
    if (e == null) return false;
    if (ignoreExpired && e.isExpired) return false;
    return true;
  }

  @override
  Future<CacheEntry> putBytes({
    required String key,
    required Uint8List bytes,
    String? url,
    String? fileExtension,
    String? mimeType,
    String? tag,
    int? ttlSeconds,
    bool pinned = false,
  }) async {
    final now = DateTime.now().millisecondsSinceEpoch;
    final ttl = ttlSeconds ?? config.defaultTtlSeconds;
    bytesStore[key] = bytes;
    final entry = CacheEntry(
      key: key,
      url: url ?? 'local://$key',
      filePath: '/tmp/virtual_$key.${fileExtension ?? "bin"}',
      sizeBytes: bytes.length,
      createdAtMs: now,
      lastAccessedAtMs: now,
      expiresAtMs: now + ttl * 1000,
      hitCount: 1,
      tag: tag,
      mimeType: mimeType ?? 'application/octet-stream',
      checksum: CacheHashUtils.sha256Hex(bytes),
      checksumAlgorithm: CacheChecksumAlgorithm.sha256,
      pinned: pinned,
    );
    final prev = entries[key];
    if (prev != null) {
      totalCachedBytes -= prev.sizeBytes;
    }
    entries[key] = entry;
    totalCachedBytes += entry.sizeBytes;

    // O(1) quota check
    if (config.autoTrimOnWrite &&
        (totalCachedBytes > config.maxDiskCacheBytes ||
            entries.length > config.maxEntries)) {
      await trimToSize(config.maxDiskCacheBytes);
    }
    return entry;
  }

  @override
  Future<CacheEntry> putFile({
    required String key,
    required String sourceFilePath,
    String? url,
    String? fileExtension,
    String? mimeType,
    String? tag,
    int? ttlSeconds,
    bool pinned = false,
  }) async {
    final payload = Uint8List.fromList(sourceFilePath.codeUnits);
    return putBytes(
      key: key,
      bytes: payload,
      url: url ?? 'file://$sourceFilePath',
      fileExtension: fileExtension,
      mimeType: mimeType,
      tag: tag,
      ttlSeconds: ttlSeconds,
      pinned: pinned,
    );
  }

  @override
  Future<bool> setPinned(String keyOrUrl, {required bool pinned}) async {
    final e = entries[keyOrUrl];
    if (e == null) return false;
    entries[keyOrUrl] = CacheEntry(
      key: e.key,
      url: e.url,
      filePath: e.filePath,
      sizeBytes: e.sizeBytes,
      createdAtMs: e.createdAtMs,
      lastAccessedAtMs: e.lastAccessedAtMs,
      expiresAtMs: e.expiresAtMs,
      hitCount: e.hitCount,
      tag: e.tag,
      mimeType: e.mimeType,
      eTag: e.eTag,
      lastModified: e.lastModified,
      checksum: e.checksum,
      checksumAlgorithm: e.checksumAlgorithm,
      pinned: pinned,
    );
    return true;
  }

  @override
  Future<bool> removeFile(String keyOrUrl) async {
    bytesStore.remove(keyOrUrl);
    final removed = entries.remove(keyOrUrl);
    if (removed != null) {
      totalCachedBytes -= removed.sizeBytes;
      return true;
    }
    return false;
  }

  @override
  Future<int> removeByTag(String tag) async {
    final keys = entries.values
        .where((e) => e.tag == tag)
        .map((e) => e.key)
        .toList();
    for (final k in keys) {
      final removed = entries.remove(k);
      if (removed != null) totalCachedBytes -= removed.sizeBytes;
      bytesStore.remove(k);
    }
    return keys.length;
  }

  @override
  Future<int> removeExpired() async {
    final keys = entries.values
        .where((e) => !e.pinned && e.isExpired)
        .map((e) => e.key)
        .toList();
    for (final k in keys) {
      final removed = entries.remove(k);
      if (removed != null) totalCachedBytes -= removed.sizeBytes;
      bytesStore.remove(k);
      evictionCount++;
    }
    return keys.length;
  }

  @override
  Future<int> trimToSize(int maxBytes) async {
    var evicted = 0;
    final candidates = entries.values.where((e) => !e.pinned).toList()
      ..sort((a, b) => a.lastAccessedAtMs.compareTo(b.lastAccessedAtMs));
    for (final e in candidates) {
      if (totalCachedBytes <= maxBytes && entries.length <= config.maxEntries) {
        break;
      }
      entries.remove(e.key);
      bytesStore.remove(e.key);
      totalCachedBytes -= e.sizeBytes;
      evicted++;
      evictionCount++;
    }
    return evicted;
  }

  @override
  Future<int> clearAll({bool includePinned = true}) async {
    final keys = entries.values
        .where((e) => includePinned || !e.pinned)
        .map((e) => e.key)
        .toList();
    for (final k in keys) {
      final removed = entries.remove(k);
      if (removed != null) totalCachedBytes -= removed.sizeBytes;
      bytesStore.remove(k);
    }
    return keys.length;
  }

  @override
  Future<List<CacheEntry>> listEntries({
    String? tag,
    bool includeExpired = true,
  }) async {
    return entries.values.where((e) {
      if (tag != null && e.tag != tag) return false;
      if (!includeExpired && e.isExpired) return false;
      return true;
    }).toList();
  }

  @override
  Future<CacheStats> getStats() async {
    final byTag = <String, int>{};
    for (final e in entries.values) {
      final t = e.tag ?? 'untagged';
      byTag[t] = (byTag[t] ?? 0) + e.sizeBytes;
    }
    return CacheStats(
      totalEntries: entries.length,
      totalBytes: totalCachedBytes,
      expiredEntries: entries.values.where((e) => e.isExpired).length,
      pinnedEntries: entries.values.where((e) => e.pinned).length,
      maxDiskCacheBytes: config.maxDiskCacheBytes,
      cacheDirectoryPath: '/tmp/xue_hua_cache',
      hitCount: hitCount,
      missCount: missCount,
      evictionCount: evictionCount,
      bytesByTag: byTag,
    );
  }

  @override
  Future<CachePlatformCapabilities> getCapabilities() async {
    return const CachePlatformCapabilities(
      platformName: 'macos',
      supportsFileSystemPaths: true,
      supportsConditionalHttpRevalidation: true,
      supportsNativeCryptoHash: true,
      supportsLowDiskSpaceNotifications: false,
      storageMechanism: '~/Library/Caches + URLSession + CryptoKit',
      defaultCacheRootPath: '/tmp/xue_hua_cache',
    );
  }
}

class _CountingDelayBackend extends FullMockCacheBackend {
  int downloadCalls = 0;

  @override
  Future<CacheFetchResult> downloadFile(CacheRequest request) async {
    downloadCalls += 1;
    await Future<void>.delayed(const Duration(milliseconds: 40));
    return super.downloadFile(request);
  }
}

class _FakePigeonHostApi implements CacheHostApi {
  WireCacheManagerConfig? lastConfig;
  WireCacheRequest? lastRequest;
  String? lastCanceled;
  bool lastIncludePinned = true;

  WireCacheEntry _sampleEntry({String key = 'pigeon_key'}) => WireCacheEntry(
    key: key,
    url: 'https://example.com/item.bin',
    filePath: '/tmp/$key.bin',
    sizeBytes: 128,
    createdAtMs: 1000,
    lastAccessedAtMs: 2000,
    expiresAtMs: 9000,
    hitCount: 3,
    tag: 'wire_tag',
    mimeType: 'application/octet-stream',
    eTag: '"v1"',
    lastModified: 'Mon, 01 Jan 2024 00:00:00 GMT',
    checksum: 'abcd',
    checksumAlgorithm: WireCacheChecksumAlgorithm.sha256,
    pinned: true,
  );

  @override
  // ignore: non_constant_identifier_names
  BinaryMessenger? get pigeonVar_binaryMessenger => null;

  @override
  // ignore: non_constant_identifier_names
  String get pigeonVar_messageChannelSuffix => '';

  @override
  Future<void> configure(WireCacheManagerConfig config) async {
    lastConfig = config;
  }

  @override
  Future<WireCacheFetchResult> downloadFile(WireCacheRequest request) async {
    lastRequest = request;
    return WireCacheFetchResult(
      entry: _sampleEntry(key: request.customKey ?? 'dl_key'),
      source: WireCacheResultSource.revalidated,
      httpStatusCode: 304,
      elapsedMs: 12,
      usedChunkedDownload: true,
      resumedFromPartial: false,
      chunkCount: 4,
      threadsUsed: 3,
    );
  }

  @override
  Future<List<WireCacheEntry>> prefetchAll(
    List<WireCacheRequest> requests,
  ) async {
    return requests
        .map((r) => _sampleEntry(key: r.customKey ?? 'batch_key'))
        .toList();
  }

  @override
  Future<bool> cancelDownload(String keyOrUrl, bool deletePartial) async {
    lastCanceled = keyOrUrl;
    return true;
  }

  @override
  Future<bool> pauseDownload(String keyOrUrl) async => true;

  @override
  Future<List<WireCacheIncompleteDownload>> listIncompleteDownloads() async =>
      const <WireCacheIncompleteDownload>[];

  @override
  Future<int> clearIncompleteDownloads() async => 0;

  @override
  Future<WireCacheEntry?> getFileFromCache(
    String keyOrUrl,
    bool ignoreExpired,
  ) async {
    return _sampleEntry(key: keyOrUrl);
  }

  @override
  Future<Uint8List?> readCacheBytes(String keyOrUrl, bool ignoreExpired) async {
    return Uint8List.fromList(<int>[7, 8, 9]);
  }

  @override
  Future<bool> containsKey(String keyOrUrl, bool ignoreExpired) async => true;

  @override
  Future<WireCacheEntry> putBytes(
    String key,
    Uint8List bytes,
    String? url,
    String? fileExtension,
    String? mimeType,
    String? tag,
    int? ttlSeconds,
    bool pinned,
  ) async {
    return _sampleEntry(key: key);
  }

  @override
  Future<WireCacheEntry> putFile(
    String key,
    String sourceFilePath,
    String? url,
    String? fileExtension,
    String? mimeType,
    String? tag,
    int? ttlSeconds,
    bool pinned,
  ) async {
    return _sampleEntry(key: key);
  }

  @override
  Future<bool> setPinned(String keyOrUrl, bool pinned) async => true;

  @override
  Future<bool> removeFile(String keyOrUrl) async => true;

  @override
  Future<int> removeByTag(String tag) async => 4;

  @override
  Future<int> removeExpired() async => 2;

  @override
  Future<int> trimToSize(int maxBytes) async => 5;

  @override
  Future<int> clearAll(bool includePinned) async {
    lastIncludePinned = includePinned;
    return 6;
  }

  @override
  Future<List<WireCacheEntry>> listEntries(
    String? tag,
    bool includeExpired,
  ) async {
    return <WireCacheEntry>[_sampleEntry()];
  }

  @override
  Future<WireCacheStats> getStats() async {
    return WireCacheStats(
      totalEntries: 10,
      totalBytes: 2048,
      expiredEntries: 1,
      pinnedEntries: 2,
      maxDiskCacheBytes: 4096,
      cacheDirectoryPath: '/tmp/cache',
      hitCount: 7,
      missCount: 3,
      evictionCount: 1,
      bytesByTag: <String, int>{'wire_tag': 2048},
    );
  }

  @override
  Future<WireCachePlatformCapabilities> getCapabilities() async {
    return WireCachePlatformCapabilities(
      platformName: 'windows',
      supportsFileSystemPaths: true,
      supportsConditionalHttpRevalidation: true,
      supportsNativeCryptoHash: true,
      supportsLowDiskSpaceNotifications: false,
      storageMechanism: 'Pigeon Host',
      defaultCacheRootPath: 'C:/cache',
      supportsChunkedDownload: true,
      supportsResumableDownload: true,
    );
  }
}

void main() {
  final CacheBackend initialBackend = CacheBackend.instance;

  test('PigeonCacheBackend is the default CacheBackend instance', () {
    expect(initialBackend, isInstanceOf<PigeonCacheBackend>());
  });

  test('PigeonCacheBackend round-trips DTOs and progress events', () async {
    final fakeHost = _FakePigeonHostApi();
    final backend = PigeonCacheBackend(
      hostApi: fakeHost,
      registerFlutterApi: false,
    );

    await backend.configure(
      const CacheManagerConfig(
        maxDiskCacheBytes: 123456,
        maxEntries: 500,
        defaultTtlSeconds: 90,
        evictionPolicy: CacheEvictionPolicy.fifo,
        cacheSubdirectory: 'pigeon_dir',
        maxConcurrentDownloads: 6,
        connectTimeoutMs: 2500,
        readTimeoutMs: 7500,
        defaultHeaders: <String, String>{'X-Test': '1'},
        respectHttpCacheHeaders: false,
        autoTrimOnWrite: false,
      ),
    );
    expect(fakeHost.lastConfig?.maxDiskCacheBytes, 123456);
    expect(fakeHost.lastConfig?.evictionPolicy, WireCacheEvictionPolicy.fifo);
    expect(fakeHost.lastConfig?.defaultHeaders['X-Test'], '1');

    final fetchResult = await backend.downloadFile(
      const CacheRequest(
        url: 'https://example.com/item.bin',
        customKey: 'custom_wire',
        tag: 'wire_tag',
        fileExtension: 'bin',
        headers: <String, String>{'Accept': '*/*'},
        ttlSeconds: 300,
        forceRefresh: true,
        fallbackToCacheOnError: false,
        pinned: true,
        checksumAlgorithm: CacheChecksumAlgorithm.md5,
        expectedChecksum: 'deadbeef',
      ),
    );
    expect(
      fakeHost.lastRequest?.checksumAlgorithm,
      WireCacheChecksumAlgorithm.md5,
    );
    expect(fetchResult.source, CacheResultSource.revalidated);
    expect(fetchResult.httpStatusCode, 304);
    expect(fetchResult.entry.key, 'custom_wire');
    expect(fetchResult.entry.checksumAlgorithm, CacheChecksumAlgorithm.sha256);

    final stats = await backend.getStats();
    expect(stats.totalEntries, 10);
    expect(stats.bytesByTag['wire_tag'], 2048);

    final caps = await backend.getCapabilities();
    expect(caps.platformName, 'windows');
    expect(caps.storageMechanism, 'Pigeon Host');

    expect(await backend.cancelDownload('custom_wire'), isTrue);
    expect(fakeHost.lastCanceled, 'custom_wire');
    expect(await backend.clearAll(includePinned: false), 6);
    expect(fakeHost.lastIncludePinned, isFalse);

    expect(await backend.pauseDownload('custom_wire'), isTrue);
    expect(await backend.listIncompleteDownloads(), isEmpty);
    expect(await backend.clearIncompleteDownloads(), 0);

    final progress = PigeonCacheBackend.fromWireProgressEvent(
      WireCacheProgressEvent(
        key: 'k1',
        url: 'https://example.com/item.bin',
        state: WireCacheTransferState.inProgress,
        bytesReceived: 50,
        totalBytes: 200,
        filePath: null,
        errorMessage: null,
        speedBytesPerSecond: 102400,
        activeThreads: 3,
        completedChunks: 1,
        totalChunks: 4,
        isChunked: true,
        isResumed: false,
      ),
    );
    expect(progress.state, CacheTransferState.inProgress);
    expect(progress.progress, closeTo(0.25, 0.0001));
  });

  test(
    'All XueHuaNaviteCacheManager APIs and models work end-to-end',
    () async {
      final mock = FullMockCacheBackend();
      CacheBackend.instance = mock;
      final manager = XueHuaNaviteCacheManager.instance;

      // 1. Configure & copyWith
      const baseConfig = CacheManagerConfig();
      expect(baseConfig.maxEntries, 20000);
      final customConfig = baseConfig.copyWith(
        maxDiskCacheBytes: 64 * 1024 * 1024,
        evictionPolicy: CacheEvictionPolicy.lfu,
        cacheSubdirectory: 'test_subdir',
      );
      await manager.configure(customConfig);
      expect(mock.config.evictionPolicy, CacheEvictionPolicy.lfu);
      expect(mock.config.cacheSubdirectory, 'test_subdir');

      // 2. Download, Cache Hit, and HTTP 304 Revalidation
      const url = 'https://example.com/resource.dat';
      final expectedSha256 = CacheHashUtils.sha256String(url);

      final first = await manager.downloadFile(
        CacheRequest(
          url: url,
          customKey: 'res_1',
          tag: 'media',
          checksumAlgorithm: CacheChecksumAlgorithm.sha256,
          expectedChecksum: expectedSha256,
        ),
      );
      expect(first.source, CacheResultSource.networkDownload);
      expect(first.httpStatusCode, 200);
      expect(first.entry.checksum, expectedSha256);

      final second = await manager.downloadFile(
        const CacheRequest(url: url, customKey: 'res_1'),
      );
      expect(second.source, CacheResultSource.cacheHit);
      expect(second.entry.hitCount, 2);

      final third = await manager.downloadFile(
        const CacheRequest(url: url, customKey: 'res_1', forceRefresh: true),
      );
      expect(third.source, CacheResultSource.revalidated);
      expect(third.httpStatusCode, 304);

      // 3. Checksum mismatch throws PlatformException
      expect(
        () => manager.downloadFile(
          const CacheRequest(
            url: 'https://example.com/corrupt.dat',
            checksumAlgorithm: CacheChecksumAlgorithm.md5,
            expectedChecksum: '00000000000000000000000000000000',
          ),
        ),
        throwsA(isA<PlatformException>()),
      );

      // 4. Prefetch & PrefetchAll
      final singlePrefetch = await manager.prefetch(
        const CacheRequest(
          url: 'https://example.com/p1.png',
          customKey: 'p1',
          tag: 'prefetch_group',
        ),
      );
      expect(singlePrefetch.key, 'p1');

      final batchPrefetch = await manager.prefetchAll(const <CacheRequest>[
        CacheRequest(
          url: 'https://example.com/p2.png',
          customKey: 'p2',
          tag: 'prefetch_group',
        ),
        CacheRequest(
          url: 'https://example.com/p3.png',
          customKey: 'p3',
          tag: 'prefetch_group',
        ),
      ]);
      expect(batchPrefetch.length, 2);

      // 5. putBytes, putFile, readCacheBytes, containsKey
      final raw = Uint8List.fromList(<int>[10, 20, 30, 40, 50]);
      final manualBytesEntry = await manager.putBytes(
        key: 'manual_bytes',
        bytes: raw,
        tag: 'manual',
        pinned: true,
      );
      expect(manualBytesEntry.pinned, isTrue);
      expect(await manager.readCacheBytes('manual_bytes'), equals(raw));

      final manualFileEntry = await manager.putFile(
        key: 'manual_file',
        sourceFilePath: '/var/tmp/input.txt',
        tag: 'manual',
      );
      expect(manualFileEntry.key, 'manual_file');
      expect(await manager.containsKey('manual_file'), isTrue);

      // 6. Progress stream & watchProgress
      final watchedEvents = await manager.watchProgress('k1').toList();
      expect(watchedEvents.length, 3);
      expect(watchedEvents[1].progress, closeTo(0.5, 0.001));
      expect(watchedEvents.last.progress, 1.0);

      // 7. Stats, Pinning, Eviction, and ClearAll
      final stats = await manager.getStats();
      expect(stats.totalEntries, 6);
      expect(stats.pinnedEntries, 1);
      expect(stats.hitRate, greaterThan(0.0));

      expect(await manager.removeByTag('prefetch_group'), 3);
      expect(await manager.trimToSize(10), greaterThanOrEqualTo(1));

      // Clear unpinned preserves 'manual_bytes'
      await manager.clearAll(includePinned: false);
      expect(await manager.containsKey('manual_bytes'), isTrue);

      await manager.setPinned('manual_bytes', pinned: false);
      expect(await manager.removeFile('manual_bytes'), isTrue);
      expect((await manager.listEntries()).isEmpty, isTrue);
    },
  );

  test(
    'High-volume 12,000+ cache entries stress and performance benchmark',
    () async {
      final mock = FullMockCacheBackend();
      CacheBackend.instance = mock;
      final manager = XueHuaNaviteCacheManager.instance;

      await manager.configure(
        const CacheManagerConfig(
          maxDiskCacheBytes: 500 * 1024 * 1024,
          maxEntries: 15000,
          evictionPolicy: CacheEvictionPolicy.lru,
          autoTrimOnWrite: true,
        ),
      );

      const totalItems = 12000;
      final payload = Uint8List.fromList(<int>[1, 2, 3, 4, 5, 6, 7, 8]);

      // 1. Insert 12,000 entries and verify O(1) quota check keeps insertion fast (< 2500ms)
      final writeSw = Stopwatch()..start();
      for (int i = 0; i < totalItems; i++) {
        await manager.putBytes(
          key: 'bulk_key_$i',
          bytes: payload,
          tag: i.isEven ? 'even_tag' : 'odd_tag',
          pinned: i < 50,
        );
      }
      writeSw.stop();
      expect(writeSw.elapsedMilliseconds, lessThan(2500));

      final statsAfterWrite = await manager.getStats();
      expect(statsAfterWrite.totalEntries, totalItems);
      expect(statsAfterWrite.pinnedEntries, 50);
      expect(statsAfterWrite.totalBytes, totalItems * payload.length);

      // 2. Perform 12,000 O(1) lookups and verify sub-500ms throughput
      final lookupSw = Stopwatch()..start();
      int hitCounter = 0;
      for (int i = 0; i < totalItems; i++) {
        if (await manager.containsKey('bulk_key_$i')) {
          hitCounter++;
        }
      }
      lookupSw.stop();
      expect(hitCounter, totalItems);
      expect(lookupSw.elapsedMilliseconds, lessThan(500));

      // 3. Remove 6,000 entries by tag ('odd_tag')
      final tagRemoveSw = Stopwatch()..start();
      final removedOdd = await manager.removeByTag('odd_tag');
      tagRemoveSw.stop();
      expect(removedOdd, 6000);
      expect(tagRemoveSw.elapsedMilliseconds, lessThan(500));

      // 4. Trim remaining 6,000 entries down to 1,000 entries (8,000 bytes)
      final evictedCount = await manager.trimToSize(1000 * payload.length);
      expect(evictedCount, 5000);
      final statsAfterTrim = await manager.getStats();
      expect(statsAfterTrim.totalEntries, 1000);
      // Ensure all 25 pinned 'even_tag' entries survived LRU eviction
      for (int i = 0; i < 50; i += 2) {
        expect(await manager.containsKey('bulk_key_$i'), isTrue);
      }

      await manager.clearAll(includePinned: true);
    },
  );

  testWidgets(
    'CachedNetworkImage and CachedNetworkImageProvider render image, borderRadius, custom imageBuilder (Container + DecorationImage), and errorBuilder cleanly',
    (WidgetTester tester) async {
      final mock = FullMockCacheBackend();
      CacheBackend.instance = mock;

      const testImageUrl = 'https://example.com/avatar.png';
      const roundedImageUrl = 'https://example.com/rounded.png';
      const builderImageUrl = 'https://example.com/builder_deco.png';
      const brokenUrl = 'https://example.com/broken_url.png';

      // Verify provider equality and hashCode
      const p1 = CachedNetworkImageProvider(
        testImageUrl,
        cacheKey: 'avatar_1',
        maxWidth: 120,
        maxHeight: 120,
      );
      const p2 = CachedNetworkImageProvider(
        testImageUrl,
        cacheKey: 'avatar_1',
        maxWidth: 120,
        maxHeight: 120,
      );
      expect(p1, equals(p2));
      expect(p1.hashCode, equals(p2.hashCode));

      final GlobalKey decoWithSizeKey = GlobalKey();
      final GlobalKey decoUnboundedKey = GlobalKey();
      final GlobalKey roundedKey = GlobalKey();

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: Column(
                children: <Widget>[
                  CachedNetworkImage(
                    imageUrl: testImageUrl,
                    cacheKey: 'avatar_1',
                    tag: 'avatars',
                    width: 100,
                    height: 100,
                    memCacheWidth: 100,
                    memCacheHeight: 100,
                    placeholder: (context, url) =>
                        const Text('Loading Placeholder'),
                  ),
                  CachedNetworkImage(
                    key: roundedKey,
                    imageUrl: roundedImageUrl,
                    cacheKey: 'rounded_1',
                    width: 96,
                    height: 96,
                    borderRadius: BorderRadius.circular(16),
                    fit: BoxFit.cover,
                  ),
                  CachedNetworkImage(
                    key: decoWithSizeKey,
                    imageUrl: builderImageUrl,
                    cacheKey: 'builder_1',
                    width: 120,
                    height: 80,
                    imageBuilder: (context, imageProvider) => Container(
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(12),
                        image: DecorationImage(
                          image: imageProvider,
                          fit: BoxFit.cover,
                        ),
                      ),
                    ),
                  ),
                  CachedNetworkImage(
                    key: decoUnboundedKey,
                    imageUrl: builderImageUrl,
                    cacheKey: 'builder_1',
                    imageBuilder: (context, imageProvider) => Container(
                      decoration: BoxDecoration(
                        image: DecorationImage(
                          image: imageProvider,
                          fit: BoxFit.cover,
                        ),
                      ),
                    ),
                  ),
                  CachedNetworkImage(
                    imageUrl: brokenUrl,
                    width: 100,
                    height: 100,
                    errorBuilder: (context, url, error, stack) =>
                        const Text('Custom Error Fallback'),
                  ),
                ],
              ),
            ),
          ),
        ),
      );

      // Codec resolution touches real file IO and root-zone futures, which
      // pumpAndSettle's fake async clock does not flush on its own.
      await tester.pump();
      for (int i = 0; i < 15; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)),
        );
        await tester.pump(const Duration(milliseconds: 50));
      }
      await tester.pumpAndSettle();

      expect(find.byType(CachedNetworkImage), findsNWidgets(5));
      expect(find.text('Custom Error Fallback'), findsOneWidget);

      // Verify borderRadius renders without inflating a ClipRRect widget
      expect(
        find.descendant(
          of: find.byKey(roundedKey),
          matching: find.byType(ClipRRect),
        ),
        findsNothing,
      );
      expect(tester.getSize(find.byKey(roundedKey)), const Size(96, 96));

      // Verify imageBuilder returning Container(decoration: BoxDecoration(image: DecorationImage(...)))
      // retains non-zero layout dimensions and resolves its DecorationImage
      expect(tester.getSize(find.byKey(decoWithSizeKey)), const Size(120, 80));
      final Size unboundedSize = tester.getSize(find.byKey(decoUnboundedKey));
      expect(unboundedSize.width, greaterThan(0));
      expect(unboundedSize.height, greaterThan(0));

      expect(
        await XueHuaNaviteCacheManager.instance.containsKey('avatar_1'),
        isTrue,
      );

      // Test evictFromCache
      await p1.evictFromCache(removeDiskCache: true);
      expect(
        await XueHuaNaviteCacheManager.instance.containsKey('avatar_1'),
        isFalse,
      );
    },
  );

  test(
    'downloadFile coalesces concurrent requests that share a cache key',
    () async {
      final mock = _CountingDelayBackend();
      CacheBackend.instance = mock;
      final manager = XueHuaNaviteCacheManager.instance;
      const CacheRequest shared = CacheRequest(
        url: 'https://example.com/same.png',
        customKey: 'same-key',
      );
      final List<CacheFetchResult> results =
          await Future.wait<CacheFetchResult>(
            List<CacheRequest>.generate(
              8,
              (_) => shared,
            ).map(manager.downloadFile),
          );
      expect(mock.downloadCalls, 1);
      expect(results.map((result) => result.entry.key).toSet(), <String>{
        'same-key',
      });

      final CacheFetchResult again = await manager.downloadFile(shared);
      expect(mock.downloadCalls, 2);
      expect(again.source, CacheResultSource.cacheHit);

      final List<CacheFetchResult>
      distinct = await Future.wait<CacheFetchResult>(<Future<CacheFetchResult>>[
        manager.downloadFile(
          const CacheRequest(url: 'https://example.com/a.png', customKey: 'a'),
        ),
        manager.downloadFile(
          const CacheRequest(url: 'https://example.com/b.png', customKey: 'b'),
        ),
        manager.downloadFile(
          const CacheRequest(url: 'https://example.com/c.png', customKey: 'c'),
        ),
      ]);
      expect(mock.downloadCalls, 5);
      expect(distinct, hasLength(3));
    },
  );

  test('CacheHashUtils computes standard RFC 1321 MD5 and FIPS 180-4 SHA-256 vectors', () {
    final emptyBytes = Uint8List(0);
    expect(
      CacheHashUtils.md5Hex(emptyBytes),
      'd41d8cd98f00b204e9800998ecf8427e',
    );
    expect(
      CacheHashUtils.sha256Hex(emptyBytes),
      'e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855',
    );

    final abcBytes = Uint8List.fromList('abc'.codeUnits);
    expect(CacheHashUtils.md5Hex(abcBytes), '900150983cd24fb0d6963f7d28e17f72');
    expect(
      CacheHashUtils.sha256Hex(abcBytes),
      'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad',
    );
  });

  test('WebCacheControlUtils resolves Cache-Control max-age for 304 and 200 responses', () {
    expect(
      WebCacheControlUtils.parseMaxAgeSeconds('public, max-age=3600'),
      3600,
    );
    expect(WebCacheControlUtils.parseMaxAgeSeconds('MAX-AGE = 0'), 0);
    expect(
      WebCacheControlUtils.parseMaxAgeSeconds('s-maxage=120, max-age=60'),
      60,
    );
    expect(WebCacheControlUtils.parseMaxAgeSeconds('no-cache'), isNull);
    expect(WebCacheControlUtils.parseMaxAgeSeconds(null), isNull);

    // Uses Cache-Control max-age when requestTtlSeconds is null and respectHttpCacheHeaders is true
    expect(
      WebCacheControlUtils.resolveTtlSeconds(
        requestTtlSeconds: null,
        defaultTtlSeconds: 86400,
        respectHttpCacheHeaders: true,
        cacheControl: 'public, max-age=1800',
      ),
      1800,
    );

    // Ignores Cache-Control max-age when respectHttpCacheHeaders is false
    expect(
      WebCacheControlUtils.resolveTtlSeconds(
        requestTtlSeconds: null,
        defaultTtlSeconds: 86400,
        respectHttpCacheHeaders: false,
        cacheControl: 'public, max-age=1800',
      ),
      86400,
    );

    // Explicit requestTtlSeconds takes precedence over Cache-Control max-age
    expect(
      WebCacheControlUtils.resolveTtlSeconds(
        requestTtlSeconds: 300,
        defaultTtlSeconds: 86400,
        respectHttpCacheHeaders: true,
        cacheControl: 'public, max-age=1800',
      ),
      300,
    );
  });
}
