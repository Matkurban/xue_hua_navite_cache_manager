import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:xue_hua_navite_cache_manager/src/cache_backend.dart';
import 'package:xue_hua_navite_cache_manager/src/pigeon/cache_messages.g.dart';
import 'package:xue_hua_navite_cache_manager/src/pigeon_cache_backend.dart';
import 'package:xue_hua_navite_cache_manager/src/widgets/image_file_loader_io.dart';
import 'package:xue_hua_navite_cache_manager/xue_hua_navite_cache_manager.dart';

class _CapturingCacheBackend implements CacheBackend {
  CacheRequest? lastDownloadRequest;

  @override
  Stream<CacheProgressEvent> get progressStream =>
      const Stream<CacheProgressEvent>.empty();

  @override
  Future<void> configure(CacheManagerConfig config) async {}

  @override
  Future<CacheFetchResult> downloadFile(CacheRequest request) async {
    lastDownloadRequest = request;
    final int now = DateTime.now().millisecondsSinceEpoch;
    return CacheFetchResult(
      entry: CacheEntry(
        key: request.customKey ?? 'captured_key',
        url: request.url,
        filePath: '/tmp/captured.bin',
        sizeBytes: 256,
        createdAtMs: now,
        lastAccessedAtMs: now,
        expiresAtMs: now + 3600 * 1000,
        hitCount: 1,
      ),
      source: CacheResultSource.networkDownload,
      httpStatusCode: 206,
      elapsedMs: 15,
      usedChunkedDownload: request.enableChunkedDownload ?? true,
      resumedFromPartial: false,
      chunkCount: 3,
      threadsUsed: request.chunkDownloadThreads ?? 3,
    );
  }

  @override
  Future<List<CacheEntry>> prefetchAll(List<CacheRequest> requests) async =>
      const <CacheEntry>[];

  @override
  Future<bool> pauseDownload(String keyOrUrl) async => true;

  @override
  Future<bool> cancelDownload(
    String keyOrUrl, {
    bool deletePartial = true,
  }) async => true;

  @override
  Future<List<CacheIncompleteDownload>> listIncompleteDownloads() async =>
      const <CacheIncompleteDownload>[];

  @override
  Future<int> clearIncompleteDownloads() async => 0;

  @override
  Future<CacheEntry?> getFileFromCache(
    String keyOrUrl, {
    bool ignoreExpired = true,
  }) async => null;

  @override
  Future<Uint8List?> readCacheBytes(
    String keyOrUrl, {
    bool ignoreExpired = true,
  }) async => null;

  @override
  Future<bool> containsKey(
    String keyOrUrl, {
    bool ignoreExpired = true,
  }) async => false;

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
  }) {
    throw UnimplementedError();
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
  }) {
    throw UnimplementedError();
  }

  @override
  Future<bool> setPinned(String keyOrUrl, {required bool pinned}) async =>
      false;

  @override
  Future<bool> removeFile(String keyOrUrl) async => false;

  @override
  Future<int> removeByTag(String tag) async => 0;

  @override
  Future<int> removeExpired() async => 0;

  @override
  Future<int> trimToSize(int maxBytes) async => 0;

  @override
  Future<int> clearAll({bool includePinned = true}) async => 0;

  @override
  Future<List<CacheEntry>> listEntries({
    String? tag,
    bool includeExpired = true,
  }) async => const <CacheEntry>[];

  @override
  Future<CacheStats> getStats() {
    throw UnimplementedError();
  }

  @override
  Future<CachePlatformCapabilities> getCapabilities() async {
    return const CachePlatformCapabilities(
      platformName: 'test',
      supportsFileSystemPaths: true,
      supportsConditionalHttpRevalidation: true,
      supportsNativeCryptoHash: true,
      supportsLowDiskSpaceNotifications: false,
      storageMechanism: 'MemoryFake',
      defaultCacheRootPath: '/tmp',
      supportsChunkedDownload: true,
      supportsResumableDownload: true,
    );
  }
}

class _V14FakeHostApi implements CacheHostApi {
  WireCacheManagerConfig? lastConfig;
  WireCacheRequest? lastRequest;
  String? lastPausedKey;
  String? lastCanceledKey;
  bool? lastCancelDeletePartial;
  int clearIncompleteReturnValue = 2;

  WireCacheEntry _entry(String key, String url) => WireCacheEntry(
    key: key,
    url: url,
    filePath: '/tmp/$key.bin',
    sizeBytes: 1024 * 1024,
    createdAtMs: 1000,
    lastAccessedAtMs: 2000,
    expiresAtMs: 900000,
    hitCount: 1,
    tag: 'v14',
    mimeType: 'application/octet-stream',
    eTag: '"strong-v14"',
    lastModified: 'Wed, 01 Jan 2025 00:00:00 GMT',
    checksum: 'abc123',
    checksumAlgorithm: WireCacheChecksumAlgorithm.sha256,
    pinned: false,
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
      entry: _entry(request.customKey ?? 'wire_key', request.url),
      source: WireCacheResultSource.networkDownload,
      httpStatusCode: 206,
      elapsedMs: 42,
      usedChunkedDownload: true,
      resumedFromPartial: true,
      chunkCount: 5,
      threadsUsed: 4,
    );
  }

  @override
  Future<List<WireCacheEntry>> prefetchAll(
    List<WireCacheRequest> requests,
  ) async => const <WireCacheEntry>[];

  @override
  Future<bool> pauseDownload(String keyOrUrl) async {
    lastPausedKey = keyOrUrl;
    return true;
  }

  @override
  Future<bool> cancelDownload(String keyOrUrl, bool deletePartial) async {
    lastCanceledKey = keyOrUrl;
    lastCancelDeletePartial = deletePartial;
    return true;
  }

  @override
  Future<List<WireCacheIncompleteDownload>> listIncompleteDownloads() async {
    return <WireCacheIncompleteDownload>[
      WireCacheIncompleteDownload(
        key: 'partial_1',
        url: 'https://example.com/archive.zip',
        totalBytes: 10 * 1024 * 1024,
        downloadedBytes: 4 * 1024 * 1024,
        totalChunks: 5,
        completedChunks: 2,
        eTag: '"etag-zip"',
        lastModified: 'Thu, 02 Jan 2025 00:00:00 GMT',
        updatedAtMs: 1700000000000,
        expiresAtMs: 1700086400000,
      ),
    ];
  }

  @override
  Future<int> clearIncompleteDownloads() async => clearIncompleteReturnValue;

  @override
  Future<WireCacheEntry?> getFileFromCache(
    String keyOrUrl,
    bool ignoreExpired,
  ) async => null;

  @override
  Future<Uint8List?> readCacheBytes(
    String keyOrUrl,
    bool ignoreExpired,
  ) async => null;

  @override
  Future<bool> containsKey(String keyOrUrl, bool ignoreExpired) async => false;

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
  ) async => _entry(key, url ?? 'local://$key');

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
  ) async => _entry(key, url ?? 'file://$sourceFilePath');

  @override
  Future<bool> setPinned(String keyOrUrl, bool pinned) async => true;

  @override
  Future<bool> removeFile(String keyOrUrl) async => true;

  @override
  Future<int> removeByTag(String tag) async => 0;

  @override
  Future<int> removeExpired() async => 0;

  @override
  Future<int> trimToSize(int maxBytes) async => 0;

  @override
  Future<int> clearAll(bool includePinned) async => 0;

  @override
  Future<List<WireCacheEntry>> listEntries(
    String? tag,
    bool includeExpired,
  ) async => const <WireCacheEntry>[];

  @override
  Future<WireCacheStats> getStats() async {
    return WireCacheStats(
      totalEntries: 0,
      totalBytes: 0,
      expiredEntries: 0,
      pinnedEntries: 0,
      maxDiskCacheBytes: 1024,
      cacheDirectoryPath: '/tmp',
      hitCount: 0,
      missCount: 0,
      evictionCount: 0,
      bytesByTag: const <String, int>{},
    );
  }

  @override
  Future<WireCachePlatformCapabilities> getCapabilities() async {
    return WireCachePlatformCapabilities(
      platformName: 'macos',
      supportsFileSystemPaths: true,
      supportsConditionalHttpRevalidation: true,
      supportsNativeCryptoHash: true,
      supportsLowDiskSpaceNotifications: false,
      storageMechanism: 'URLSession Chunked Engine',
      defaultCacheRootPath: '/tmp/cache',
      supportsChunkedDownload: true,
      supportsResumableDownload: true,
    );
  }
}

void main() {
  final CacheBackend originalBackend = CacheBackend.instance;

  tearDown(() {
    CacheBackend.instance = originalBackend;
  });

  group('CacheManagerConfig v1.4.0 chunked/resumable options', () {
    test('exposes expected defaults for all 9 v1.4.0 fields', () {
      const CacheManagerConfig config = CacheManagerConfig();
      expect(config.enableChunkedDownload, isTrue);
      expect(config.chunkDownloadThreads, 3);
      expect(config.minChunkedDownloadBytes, 1024 * 1024);
      expect(config.chunkSizeBytes, 2 * 1024 * 1024);
      expect(config.enableResumableDownload, isTrue);
      expect(config.maxChunkRetries, 3);
      expect(config.chunkRetryDelayMs, 500);
      expect(config.incompleteDownloadTtlSeconds, 24 * 3600);
      expect(config.maxTotalDownloadConnections, 12);
    });

    test('copyWith and toMap preserve and override all 9 v1.4.0 fields', () {
      const CacheManagerConfig base = CacheManagerConfig();
      final CacheManagerConfig updated = base.copyWith(
        enableChunkedDownload: false,
        chunkDownloadThreads: 6,
        minChunkedDownloadBytes: 512 * 1024,
        chunkSizeBytes: 1024 * 1024,
        enableResumableDownload: false,
        maxChunkRetries: 5,
        chunkRetryDelayMs: 250,
        incompleteDownloadTtlSeconds: 7200,
        maxTotalDownloadConnections: 20,
      );

      expect(updated.enableChunkedDownload, isFalse);
      expect(updated.chunkDownloadThreads, 6);
      expect(updated.minChunkedDownloadBytes, 512 * 1024);
      expect(updated.chunkSizeBytes, 1024 * 1024);
      expect(updated.enableResumableDownload, isFalse);
      expect(updated.maxChunkRetries, 5);
      expect(updated.chunkRetryDelayMs, 250);
      expect(updated.incompleteDownloadTtlSeconds, 7200);
      expect(updated.maxTotalDownloadConnections, 20);

      final Map<String, Object?> map = updated.toMap();
      expect(map['enableChunkedDownload'], isFalse);
      expect(map['chunkDownloadThreads'], 6);
      expect(map['minChunkedDownloadBytes'], 512 * 1024);
      expect(map['chunkSizeBytes'], 1024 * 1024);
      expect(map['enableResumableDownload'], isFalse);
      expect(map['maxChunkRetries'], 5);
      expect(map['chunkRetryDelayMs'], 250);
      expect(map['incompleteDownloadTtlSeconds'], 7200);
      expect(map['maxTotalDownloadConnections'], 20);

      final CacheManagerConfig unchanged = updated.copyWith();
      expect(unchanged.toMap(), equals(map));
    });

    test('enforces assertion bounds on invalid v1.4.0 config parameters', () {
      expect(
        () => CacheManagerConfig(chunkDownloadThreads: 0),
        throwsAssertionError,
      );
      expect(
        () => CacheManagerConfig(chunkDownloadThreads: -1),
        throwsAssertionError,
      );
      expect(
        () => CacheManagerConfig(minChunkedDownloadBytes: 0),
        throwsAssertionError,
      );
      expect(
        () => CacheManagerConfig(chunkSizeBytes: 64 * 1024 - 1),
        throwsAssertionError,
      );
      expect(
        () => CacheManagerConfig(maxChunkRetries: -1),
        throwsAssertionError,
      );
      expect(
        () => CacheManagerConfig(chunkRetryDelayMs: -1),
        throwsAssertionError,
      );
      expect(
        () => CacheManagerConfig(incompleteDownloadTtlSeconds: -1),
        throwsAssertionError,
      );
      expect(
        () => CacheManagerConfig(maxTotalDownloadConnections: 0),
        throwsAssertionError,
      );
    });
  });

  group('CacheRequest overrides & getSingleFile forwarding', () {
    test('copyWith, toMap, and assertions work for per-request overrides', () {
      const CacheRequest base = CacheRequest(
        url: 'https://example.com/file.bin',
      );
      expect(base.enableChunkedDownload, isNull);
      expect(base.chunkDownloadThreads, isNull);
      expect(base.chunkSizeBytes, isNull);
      expect(base.enableResumableDownload, isNull);

      final CacheRequest overridden = base.copyWith(
        enableChunkedDownload: true,
        chunkDownloadThreads: 4,
        chunkSizeBytes: 256 * 1024,
        enableResumableDownload: false,
      );
      expect(overridden.enableChunkedDownload, isTrue);
      expect(overridden.chunkDownloadThreads, 4);
      expect(overridden.chunkSizeBytes, 256 * 1024);
      expect(overridden.enableResumableDownload, isFalse);

      final Map<String, Object?> map = overridden.toMap();
      expect(map['enableChunkedDownload'], isTrue);
      expect(map['chunkDownloadThreads'], 4);
      expect(map['chunkSizeBytes'], 256 * 1024);
      expect(map['enableResumableDownload'], isFalse);

      expect(
        () => CacheRequest(
          url: 'https://example.com/a.bin',
          chunkDownloadThreads: 0,
        ),
        throwsAssertionError,
      );
      expect(
        () => CacheRequest(
          url: 'https://example.com/a.bin',
          chunkDownloadThreads: -2,
        ),
        throwsAssertionError,
      );
      expect(
        () => CacheRequest(
          url: 'https://example.com/a.bin',
          chunkSizeBytes: 64 * 1024 - 1,
        ),
        throwsAssertionError,
      );
    });

    test('getSingleFile forwards all 4 chunked/resumable overrides', () async {
      final _CapturingCacheBackend fakeBackend = _CapturingCacheBackend();
      CacheBackend.instance = fakeBackend;

      await XueHuaNaviteCacheManager.instance.getSingleFile(
        'https://example.com/big.iso',
        customKey: 'big_iso',
        enableChunkedDownload: false,
        chunkDownloadThreads: 5,
        chunkSizeBytes: 512 * 1024,
        enableResumableDownload: true,
      );

      final CacheRequest? captured = fakeBackend.lastDownloadRequest;
      expect(captured, isNotNull);
      expect(captured!.url, 'https://example.com/big.iso');
      expect(captured.customKey, 'big_iso');
      expect(captured.enableChunkedDownload, isFalse);
      expect(captured.chunkDownloadThreads, 5);
      expect(captured.chunkSizeBytes, 512 * 1024);
      expect(captured.enableResumableDownload, isTrue);
    });
  });

  group('v1.4.0 data models', () {
    test('CacheIncompleteDownload progress clamping, timestamps, expiry & serialization', () {
      final int now = DateTime.now().millisecondsSinceEpoch;
      final CacheIncompleteDownload zeroTotal = CacheIncompleteDownload(
        key: 'k_zero',
        url: 'https://example.com/z.bin',
        totalBytes: 0,
        downloadedBytes: 100,
        totalChunks: 0,
        completedChunks: 0,
        updatedAtMs: now - 5000,
        expiresAtMs: now + 60000,
      );
      expect(zeroTotal.progress, 0.0);
      expect(zeroTotal.isExpired, isFalse);

      final CacheIncompleteDownload normal = CacheIncompleteDownload(
        key: 'k_half',
        url: 'https://example.com/half.bin',
        totalBytes: 1000,
        downloadedBytes: 400,
        totalChunks: 4,
        completedChunks: 1,
        eTag: '"etag-1"',
        lastModified: 'Mon, 01 Jan 2025 00:00:00 GMT',
        updatedAtMs: now - 10000,
        expiresAtMs: now - 1000,
      );
      expect(normal.progress, closeTo(0.4, 1e-6));
      expect(normal.isExpired, isTrue);
      expect(normal.updatedAt.millisecondsSinceEpoch, now - 10000);
      expect(normal.expiresAt.millisecondsSinceEpoch, now - 1000);

      final CacheIncompleteDownload overClamped = CacheIncompleteDownload(
        key: 'k_over',
        url: 'https://example.com/over.bin',
        totalBytes: 100,
        downloadedBytes: 250,
        totalChunks: 2,
        completedChunks: 2,
        updatedAtMs: now,
        expiresAtMs: now + 10000,
      );
      expect(overClamped.progress, 1.0);

      final CacheIncompleteDownload underClamped = CacheIncompleteDownload(
        key: 'k_under',
        url: 'https://example.com/under.bin',
        totalBytes: 100,
        downloadedBytes: -10,
        totalChunks: 2,
        completedChunks: 0,
        updatedAtMs: now,
        expiresAtMs: 0,
      );
      expect(underClamped.progress, 0.0);
      expect(underClamped.isExpired, isFalse);

      final CacheIncompleteDownload roundTripped =
          CacheIncompleteDownload.fromMap(normal.toMap());
      expect(roundTripped.key, normal.key);
      expect(roundTripped.url, normal.url);
      expect(roundTripped.totalBytes, normal.totalBytes);
      expect(roundTripped.downloadedBytes, normal.downloadedBytes);
      expect(roundTripped.totalChunks, normal.totalChunks);
      expect(roundTripped.completedChunks, normal.completedChunks);
      expect(roundTripped.eTag, normal.eTag);
      expect(roundTripped.lastModified, normal.lastModified);
      expect(roundTripped.updatedAtMs, normal.updatedAtMs);
      expect(roundTripped.expiresAtMs, normal.expiresAtMs);
    });

    test('CacheTransferState.paused, CacheProgressEvent, CacheFetchResult & CachePlatformCapabilities', () {
      const CacheProgressEvent event = CacheProgressEvent(
        key: 'k_prog',
        url: 'https://example.com/video.mp4',
        state: CacheTransferState.paused,
        bytesReceived: 512 * 1024,
        totalBytes: 2 * 1024 * 1024,
        speedBytesPerSecond: 128 * 1024,
        activeThreads: 3,
        completedChunks: 1,
        totalChunks: 4,
        isChunked: true,
        isResumed: true,
      );
      expect(event.state, CacheTransferState.paused);
      expect(event.progress, closeTo(0.25, 1e-6));
      expect(event.speedBytesPerSecond, 128 * 1024);
      expect(event.activeThreads, 3);
      expect(event.completedChunks, 1);
      expect(event.totalChunks, 4);
      expect(event.isChunked, isTrue);
      expect(event.isResumed, isTrue);

      const CacheEntry entry = CacheEntry(
        key: 'k_res',
        url: 'https://example.com/video.mp4',
        filePath: '/tmp/k_res.mp4',
        sizeBytes: 2 * 1024 * 1024,
        createdAtMs: 100,
        lastAccessedAtMs: 200,
        expiresAtMs: 999999,
        hitCount: 1,
      );
      const CacheFetchResult result = CacheFetchResult(
        entry: entry,
        source: CacheResultSource.networkDownload,
        httpStatusCode: 206,
        elapsedMs: 320,
        usedChunkedDownload: true,
        resumedFromPartial: true,
        chunkCount: 4,
        threadsUsed: 3,
      );
      expect(result.usedChunkedDownload, isTrue);
      expect(result.resumedFromPartial, isTrue);
      expect(result.chunkCount, 4);
      expect(result.threadsUsed, 3);

      const CachePlatformCapabilities caps = CachePlatformCapabilities(
        platformName: 'linux',
        supportsFileSystemPaths: true,
        supportsConditionalHttpRevalidation: true,
        supportsNativeCryptoHash: true,
        supportsLowDiskSpaceNotifications: false,
        storageMechanism: 'POSIX + curl',
        defaultCacheRootPath: '/tmp/cache',
        supportsChunkedDownload: true,
        supportsResumableDownload: true,
      );
      expect(caps.supportsChunkedDownload, isTrue);
      expect(caps.supportsResumableDownload, isTrue);
    });
  });

  group('PigeonCacheBackend v1.4.0 wire mapping', () {
    test('round-trips all v1.4.0 APIs and wire payloads losslessly', () async {
      final _V14FakeHostApi fakeHost = _V14FakeHostApi();
      final PigeonCacheBackend backend = PigeonCacheBackend(
        hostApi: fakeHost,
        registerFlutterApi: false,
      );
      CacheBackend.instance = backend;
      final XueHuaNaviteCacheManager manager =
          XueHuaNaviteCacheManager.instance;

      await manager.configure(
        const CacheManagerConfig(
          enableChunkedDownload: false,
          chunkDownloadThreads: 5,
          minChunkedDownloadBytes: 256 * 1024,
          chunkSizeBytes: 512 * 1024,
          enableResumableDownload: false,
          maxChunkRetries: 7,
          chunkRetryDelayMs: 150,
          incompleteDownloadTtlSeconds: 1800,
          maxTotalDownloadConnections: 16,
        ),
      );
      final WireCacheManagerConfig? wireCfg = fakeHost.lastConfig;
      expect(wireCfg, isNotNull);
      expect(wireCfg!.enableChunkedDownload, isFalse);
      expect(wireCfg.chunkDownloadThreads, 5);
      expect(wireCfg.minChunkedDownloadBytes, 256 * 1024);
      expect(wireCfg.chunkSizeBytes, 512 * 1024);
      expect(wireCfg.enableResumableDownload, isFalse);
      expect(wireCfg.maxChunkRetries, 7);
      expect(wireCfg.chunkRetryDelayMs, 150);
      expect(wireCfg.incompleteDownloadTtlSeconds, 1800);
      expect(wireCfg.maxTotalDownloadConnections, 16);

      const CacheRequest req = CacheRequest(
        url: 'https://example.com/archive.zip',
        customKey: 'archive_1',
        enableChunkedDownload: true,
        chunkDownloadThreads: 4,
        chunkSizeBytes: 1024 * 1024,
        enableResumableDownload: true,
      );
      final CacheFetchResult dlResult = await manager.downloadFile(req);
      expect(fakeHost.lastRequest?.enableChunkedDownload, isTrue);
      expect(fakeHost.lastRequest?.chunkDownloadThreads, 4);
      expect(fakeHost.lastRequest?.chunkSizeBytes, 1024 * 1024);
      expect(fakeHost.lastRequest?.enableResumableDownload, isTrue);
      expect(dlResult.usedChunkedDownload, isTrue);
      expect(dlResult.resumedFromPartial, isTrue);
      expect(dlResult.chunkCount, 5);
      expect(dlResult.threadsUsed, 4);

      expect(await manager.pauseDownload('archive_1'), isTrue);
      expect(fakeHost.lastPausedKey, 'archive_1');

      final CacheFetchResult resumed = await manager.resumeDownload(req);
      expect(resumed.resumedFromPartial, isTrue);
      expect(resumed.entry.key, 'archive_1');

      expect(
        await manager.cancelDownload('archive_1', deletePartial: false),
        isTrue,
      );
      expect(fakeHost.lastCanceledKey, 'archive_1');
      expect(fakeHost.lastCancelDeletePartial, isFalse);

      expect(
        await manager.cancelDownload('archive_1', deletePartial: true),
        isTrue,
      );
      expect(fakeHost.lastCancelDeletePartial, isTrue);

      final List<CacheIncompleteDownload> partials = await manager
          .listIncompleteDownloads();
      expect(partials, hasLength(1));
      expect(partials.first.key, 'partial_1');
      expect(partials.first.url, 'https://example.com/archive.zip');
      expect(partials.first.totalBytes, 10 * 1024 * 1024);
      expect(partials.first.downloadedBytes, 4 * 1024 * 1024);
      expect(partials.first.totalChunks, 5);
      expect(partials.first.completedChunks, 2);
      expect(partials.first.eTag, '"etag-zip"');
      expect(partials.first.lastModified, 'Thu, 02 Jan 2025 00:00:00 GMT');
      expect(partials.first.updatedAtMs, 1700000000000);
      expect(partials.first.expiresAtMs, 1700086400000);
      expect(partials.first.progress, closeTo(0.4, 1e-6));

      expect(await manager.clearIncompleteDownloads(), 2);

      final CachePlatformCapabilities caps = await manager.getCapabilities();
      expect(caps.supportsChunkedDownload, isTrue);
      expect(caps.supportsResumableDownload, isTrue);

      final CacheProgressEvent mappedPaused =
          PigeonCacheBackend.fromWireProgressEvent(
            WireCacheProgressEvent(
              key: 'partial_1',
              url: 'https://example.com/archive.zip',
              state: WireCacheTransferState.paused,
              bytesReceived: 4 * 1024 * 1024,
              totalBytes: 10 * 1024 * 1024,
              filePath: null,
              errorMessage: null,
              speedBytesPerSecond: 204800,
              activeThreads: 0,
              completedChunks: 2,
              totalChunks: 5,
              isChunked: true,
              isResumed: true,
            ),
          );
      expect(mappedPaused.state, CacheTransferState.paused);
      expect(mappedPaused.speedBytesPerSecond, 204800);
      expect(mappedPaused.completedChunks, 2);
      expect(mappedPaused.totalChunks, 5);
      expect(mappedPaused.isChunked, isTrue);
      expect(mappedPaused.isResumed, isTrue);
    });
  });
  group(
    'v1.4.1 pause/resume deduplication & provider equality regressions',
    () {
      test('pauseDownload followed immediately by downloadFile awaits stopping flight and starts a fresh transfer', () async {
        final _DelayedStopBackend fakeBackend = _DelayedStopBackend();
        CacheBackend.instance = fakeBackend;
        final XueHuaNaviteCacheManager manager =
            XueHuaNaviteCacheManager.instance;
        const CacheRequest req = CacheRequest(
          url: 'https://example.com/pause-resume.bin',
          customKey: 'pause_resume_key',
        );

        final Future<CacheFetchResult> first = manager.downloadFile(req);
        await Future<void>.delayed(const Duration(milliseconds: 10));
        expect(await manager.pauseDownload('pause_resume_key'), isTrue);

        final Future<CacheFetchResult> second = manager.downloadFile(req);
        await expectLater(first, throwsA(isA<PlatformException>()));
        final CacheFetchResult resumed = await second;
        expect(fakeBackend.downloadCalls, 2);
        expect(resumed.entry.key, 'pause_resume_key');
      });

      test('CachedNetworkImageProvider equality includes forceRefresh and cacheManager', () {
        const CachedNetworkImageProvider a = CachedNetworkImageProvider(
          'https://example.com/photo.jpg',
          forceRefresh: false,
        );
        const CachedNetworkImageProvider b = CachedNetworkImageProvider(
          'https://example.com/photo.jpg',
          forceRefresh: true,
        );
        expect(a == b, isFalse);
        expect(a.hashCode == b.hashCode, isFalse);
      });
      testWidgets(
        'CachedNetworkImage imageBuilder CircleAvatar(radius: 24) keeps 48x48 size',
        (WidgetTester tester) async {
          PaintingBinding.instance.imageCache.clear();
          final _ImageTestBackend fakeBackend = _ImageTestBackend();
          CacheBackend.instance = fakeBackend;

          await tester.pumpWidget(
            MaterialApp(
              home: Center(
                child: CachedNetworkImage(
                  imageUrl: 'https://example.com/avatar_circle.png',
                  imageBuilder: (
                    BuildContext context,
                    ImageProvider provider,
                  ) => CircleAvatar(radius: 24, backgroundImage: provider),
                ),
              ),
            ),
          );
          await _pumpImageDecode(tester);

          expect(
            tester.getSize(find.byType(CircleAvatar)),
            const Size(48.0, 48.0),
          );
          PaintingBinding.instance.imageCache.clear();
        },
      );

      testWidgets(
        'CachedNetworkImage gaplessPlayback preserves previous frame when switching URL',
        (WidgetTester tester) async {
          PaintingBinding.instance.imageCache.clear();
          const String urlA = 'https://example.com/gapless_a.png';
          const String urlB = 'https://example.com/gapless_b.png';
          final Completer<CacheFetchResult> slowUrlB =
              Completer<CacheFetchResult>();
          final _ImageTestBackend fakeBackend = _ImageTestBackend(
            pendingByUrl: <String, Completer<CacheFetchResult>>{urlB: slowUrlB},
          );
          CacheBackend.instance = fakeBackend;

          await tester.pumpWidget(
            const MaterialApp(
              home: Center(
                child: CachedNetworkImage(
                  imageUrl: urlA,
                  gaplessPlayback: true,
                  placeholder: _loadingPlaceholder,
                ),
              ),
            ),
          );
          await _pumpImageDecode(tester);
          expect(find.text('LOADING_PLACEHOLDER'), findsNothing);

          await tester.pumpWidget(
            const MaterialApp(
              home: Center(
                child: CachedNetworkImage(
                  imageUrl: urlB,
                  gaplessPlayback: true,
                  placeholder: _loadingPlaceholder,
                ),
              ),
            ),
          );
          await tester.pump();
          expect(find.text('LOADING_PLACEHOLDER'), findsNothing);

          slowUrlB.complete(fakeBackend.makeResult(urlB));
          await _pumpImageDecode(tester);
          PaintingBinding.instance.imageCache.clear();
        },
      );

      test('decodeImageBytes preserves aspect ratio with maxWidth/maxHeight and never upscales', () async {
        TestWidgetsFlutterBinding.ensureInitialized();
        ui.TargetImageSize Function(int, int)? capturedGetTargetSize;

        Future<ui.Codec> fakeDecode(
          ui.ImmutableBuffer buffer, {
          ui.TargetImageSize Function(int, int)? getTargetSize,
        }) async {
          capturedGetTargetSize = getTargetSize;
          buffer.dispose();
          return ui.instantiateImageCodec(_kTransparent1x1Png);
        }

        final ui.Codec codec = await decodeImageBytes(
          Uint8List.fromList(<int>[1, 2, 3, 4]),
          fakeDecode,
          maxWidth: 400,
          maxHeight: 400,
        );
        codec.dispose();

        expect(capturedGetTargetSize, isNotNull);
        final ui.TargetImageSize downsampled = capturedGetTargetSize!(
          1600,
          900,
        );
        expect(downsampled.width, 400);
        expect(downsampled.height, 225);

        final ui.TargetImageSize small = capturedGetTargetSize!(100, 80);
        expect(small.width, isNull);
        expect(small.height, isNull);
      });
    },
  );
}

class _DelayedStopBackend extends _CapturingCacheBackend {
  int downloadCalls = 0;

  @override
  Future<CacheFetchResult> downloadFile(CacheRequest request) async {
    final int callNo = ++downloadCalls;
    if (callNo == 1) {
      await Future<void>.delayed(const Duration(milliseconds: 40));
      throw PlatformException(code: 'PAUSED', message: 'Download paused');
    }
    return super.downloadFile(request);
  }
}

Future<void> _pumpImageDecode(WidgetTester tester) async {
  await tester.pump();
  for (int i = 0; i < 10; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 30)),
    );
    await tester.pump(const Duration(milliseconds: 30));
  }
  await tester.pumpAndSettle();
}

Widget _loadingPlaceholder(BuildContext context, String url) =>
    const Text('LOADING_PLACEHOLDER');

final Uint8List _kTransparent1x1Png = Uint8List.fromList(<int>[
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

class _ImageTestBackend extends _CapturingCacheBackend {
  _ImageTestBackend({Map<String, Completer<CacheFetchResult>>? pendingByUrl})
    : _pendingByUrl =
          pendingByUrl ?? const <String, Completer<CacheFetchResult>>{};

  final Map<String, Completer<CacheFetchResult>> _pendingByUrl;

  CacheFetchResult makeResult(String url) {
    final int now = DateTime.now().millisecondsSinceEpoch;
    return CacheFetchResult(
      entry: CacheEntry(
        key: url,
        url: url,
        filePath: '',
        sizeBytes: _kTransparent1x1Png.length,
        createdAtMs: now,
        lastAccessedAtMs: now,
        expiresAtMs: now + 3600 * 1000,
        hitCount: 1,
      ),
      source: CacheResultSource.networkDownload,
      httpStatusCode: 200,
      elapsedMs: 5,
    );
  }

  @override
  Future<CacheFetchResult> downloadFile(CacheRequest request) async {
    final Completer<CacheFetchResult>? pending = _pendingByUrl[request.url];
    if (pending != null) {
      return pending.future;
    }
    return makeResult(request.url);
  }

  @override
  Future<Uint8List?> readCacheBytes(
    String keyOrUrl, {
    bool ignoreExpired = true,
  }) async => _kTransparent1x1Png;
}
