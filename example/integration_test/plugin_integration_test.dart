import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
// Hash helper is not on the public barrel. The digest is derived from the
// payload bytes, then checked against the known SHA-256 so it cannot drift.
// ignore: implementation_imports
import 'package:xue_hua_navite_cache_manager/src/cache_hash_utils.dart';
import 'package:xue_hua_navite_cache_manager/xue_hua_navite_cache_manager.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
    'Full end-to-end functional & 10,000+ entries performance test of XueHuaNaviteCacheManager',
    (WidgetTester tester) async {
      final cache = XueHuaNaviteCacheManager.instance;
      final events = <CacheProgressEvent>[];
      final sub = cache.progressStream.listen(events.add);

      // 1. Verify platform capabilities
      final caps = await cache.getCapabilities();
      expect(caps.platformName.isNotEmpty, isTrue);
      expect(caps.supportsConditionalHttpRevalidation, isTrue);
      expect(caps.supportsNativeCryptoHash, isTrue);
      expect(caps.supportsChunkedDownload, isTrue);
      expect(caps.supportsResumableDownload, isTrue);

      // 2. Configure global cache manager for 20,000 maxEntries
      await cache.configure(
        const CacheManagerConfig(
          maxDiskCacheBytes: 200 * 1024 * 1024,
          maxEntries: 20000,
          defaultTtlSeconds: 3600,
          evictionPolicy: CacheEvictionPolicy.lru,
          cacheSubdirectory: 'xue_hua_e2e_test_cache',
          respectHttpCacheHeaders: true,
          autoTrimOnWrite: true,
        ),
      );

      // Clear any previous state
      await cache.clearAll(includePinned: true);

      // 3. Test putBytes & offline cache queries (containsKey, getFileFromCache, readCacheBytes)
      final rawPayload = Uint8List.fromList(
        '{"status":"ok","items":[1,2,3]}'.codeUnits,
      );
      final putEntry = await cache.putBytes(
        key: 'e2e_json_config',
        bytes: rawPayload,
        fileExtension: 'json',
        mimeType: 'application/json',
        tag: 'config',
        pinned: true,
      );
      expect(putEntry.key, 'e2e_json_config');
      expect(putEntry.sizeBytes, rawPayload.length);
      expect(putEntry.pinned, isTrue);
      expect(putEntry.checksum?.isNotEmpty, isTrue);

      expect(await cache.containsKey('e2e_json_config'), isTrue);
      final cachedConfig = await cache.getFileFromCache('e2e_json_config');
      expect(cachedConfig, isNotNull);
      expect(cachedConfig!.hitCount, greaterThanOrEqualTo(2));

      final readBytes = await cache.readCacheBytes('e2e_json_config');
      expect(readBytes, equals(rawPayload));

      // 4. Test putFile on native platforms supporting file system paths
      if (caps.supportsFileSystemPaths) {
        final tempSource = File(
          '${Directory.systemTemp.path}/xue_hua_source_test.txt',
        );
        await tempSource.writeAsString('Hello from local file test');
        final fileEntry = await cache.putFile(
          key: 'e2e_local_file',
          sourceFilePath: tempSource.path,
          fileExtension: 'txt',
          mimeType: 'text/plain',
          tag: 'files',
        );
        expect(fileEntry.sizeBytes, 26);
        expect(await cache.containsKey('e2e_local_file'), isTrue);
        if (await tempSource.exists()) {
          await tempSource.delete();
        }
      }

      // 5. Test local loopback HTTP server download, cacheHit, HTTP 304 revalidation, and SHA-256 verification
      if (caps.supportsFileSystemPaths) {
        int requestCount = 0;
        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        final serverBody = Uint8List.fromList(
          'Native Cache Manager Loopback Payload'.codeUnits,
        );
        // SHA-256 of the ASCII payload above (OpenSSL / hashlib).
        // The previous constant did not hash this string.
        final expectedSha256 = CacheHashUtils.sha256Hex(serverBody);
        expect(
          expectedSha256,
          'bd2708ce19a7937efd2adf4b93e336d9303166a4d3f1610705dcccfce7916bc4',
        );

        server.listen((HttpRequest req) async {
          requestCount++;
          final ifNoneMatch = req.headers.value(HttpHeaders.ifNoneMatchHeader);
          if (ifNoneMatch == '"v1-etag"') {
            req.response.statusCode = HttpStatus.notModified;
            req.response.headers.set(HttpHeaders.etagHeader, '"v1-etag"');
            await req.response.close();
            return;
          }
          req.response.statusCode = HttpStatus.ok;
          req.response.headers.contentType = ContentType.text;
          req.response.headers.set(HttpHeaders.etagHeader, '"v1-etag"');
          req.response.add(serverBody);
          await req.response.close();
        });

        final testUrl = 'http://127.0.0.1:${server.port}/payload.txt';

        // 5a. First download -> networkDownload
        final firstFetch = await cache.downloadFile(
          CacheRequest(
            url: testUrl,
            tag: 'network',
            checksumAlgorithm: CacheChecksumAlgorithm.sha256,
            expectedChecksum: expectedSha256,
          ),
        );
        expect(firstFetch.source, CacheResultSource.networkDownload);
        expect(firstFetch.httpStatusCode, 200);
        expect(firstFetch.entry.sizeBytes, serverBody.length);
        expect(firstFetch.entry.checksum, expectedSha256);

        // 5b. Second download without forceRefresh -> cacheHit (no HTTP call)
        final secondFetch = await cache.downloadFile(
          CacheRequest(url: testUrl, tag: 'network'),
        );
        expect(secondFetch.source, CacheResultSource.cacheHit);
        expect(requestCount, 1);

        // 5c. Third download with forceRefresh: true -> HTTP 304 revalidated
        final thirdFetch = await cache.downloadFile(
          CacheRequest(url: testUrl, tag: 'network', forceRefresh: true),
        );
        expect(thirdFetch.source, CacheResultSource.revalidated);
        expect(thirdFetch.httpStatusCode, 304);
        expect(requestCount, 2);

        await server.close(force: true);
      }

      // 6. High-volume 10,000 entries stress test with debounced index flushing
      const bulkCount = 10000;
      final tinyBytes = Uint8List.fromList(<int>[1, 2, 3, 4]);
      for (int i = 0; i < bulkCount; i++) {
        await cache.putBytes(
          key: 'e2e_bulk_$i',
          bytes: tinyBytes,
          tag: 'bulk_10k',
        );
      }
      final stats10k = await cache.getStats();
      expect(stats10k.totalEntries, greaterThanOrEqualTo(bulkCount));
      final purged10k = await cache.removeByTag('bulk_10k');
      expect(purged10k, bulkCount);

      // 7. Test setPinned, removeByTag, and clearAll
      final removedByTag = await cache.removeByTag('files');
      expect(removedByTag, caps.supportsFileSystemPaths ? 1 : 0);

      // Clear unpinned only -> pinned 'e2e_json_config' must survive
      await cache.clearAll(includePinned: false);
      expect(await cache.containsKey('e2e_json_config'), isTrue);

      // Unpin and remove
      expect(await cache.setPinned('e2e_json_config', pinned: false), isTrue);
      expect(await cache.removeFile('e2e_json_config'), isTrue);
      expect(await cache.containsKey('e2e_json_config'), isFalse);

      await sub.cancel();
    },
  );

  testWidgets(
    'Uncovered API surface: getSingleFile, prefetch*, cancel, TTL, trim, list, progress',
    (WidgetTester tester) async {
      final cache = XueHuaNaviteCacheManager.instance;
      final caps = await cache.getCapabilities();

      await cache.configure(
        const CacheManagerConfig(
          maxDiskCacheBytes: 50 * 1024 * 1024,
          maxEntries: 5000,
          defaultTtlSeconds: 3600,
          evictionPolicy: CacheEvictionPolicy.lru,
          cacheSubdirectory: 'xue_hua_e2e_api_gaps',
          respectHttpCacheHeaders: true,
          autoTrimOnWrite: true,
        ),
      );
      await cache.clearAll(includePinned: true);

      // putBytes + listEntries + getSingleFile path via download after local HTTP
      final seed = Uint8List.fromList('gap-seed'.codeUnits);
      await cache.putBytes(
        key: 'gap_seed',
        bytes: seed,
        tag: 'gap',
        ttlSeconds: 3600,
      );
      final listed = await cache.listEntries(tag: 'gap');
      expect(listed.any((e) => e.key == 'gap_seed'), isTrue);

      // removeExpired: short TTL entry should be purged after expiry
      await cache.putBytes(
        key: 'gap_ttl',
        bytes: Uint8List.fromList(<int>[9]),
        tag: 'gap_ttl',
        ttlSeconds: 1,
      );
      await Future<void>.delayed(const Duration(seconds: 2));
      final expiredRemoved = await cache.removeExpired();
      expect(expiredRemoved, greaterThanOrEqualTo(1));
      expect(await cache.containsKey('gap_ttl'), isFalse);

      // trimToSize: fill then trim hard
      for (int i = 0; i < 20; i++) {
        await cache.putBytes(
          key: 'gap_trim_$i',
          bytes: Uint8List(2048),
          tag: 'gap_trim',
        );
      }
      final trimmed = await cache.trimToSize(8 * 1024);
      expect(trimmed, greaterThanOrEqualTo(1));
      await cache.removeByTag('gap_trim');

      if (caps.supportsFileSystemPaths) {
        int hits = 0;
        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        final body = Uint8List.fromList('gap-http-body'.codeUnits);
        server.listen((HttpRequest req) async {
          hits++;
          // Slow path for cancel coverage
          if (req.uri.path.contains('slow')) {
            await Future<void>.delayed(const Duration(seconds: 8));
          }
          req.response.statusCode = HttpStatus.ok;
          req.response.add(body);
          await req.response.close();
        });

        final base = 'http://127.0.0.1:${server.port}';

        // getSingleFile + prefetch
        final single = await cache.getSingleFile(
          '$base/one.txt',
          tag: 'gap_net',
          checksumAlgorithm: CacheChecksumAlgorithm.md5,
        );
        expect(single.sizeBytes, body.length);

        final prefetched = await cache.prefetch(
          CacheRequest(url: '$base/two.txt', tag: 'gap_net'),
        );
        expect(prefetched.sizeBytes, body.length);

        final many = await cache.prefetchAll(<CacheRequest>[
          CacheRequest(url: '$base/a.txt', tag: 'gap_net'),
          CacheRequest(url: '$base/b.txt', tag: 'gap_net'),
        ]);
        expect(many.length, 2);

        // watchProgress should see at least one event during a fresh download
        final progressEvents = <CacheProgressEvent>[];
        final watchSub = cache
            .watchProgress('$base/prog.txt')
            .listen(progressEvents.add);
        await cache.downloadFile(
          CacheRequest(
            url: '$base/prog.txt',
            tag: 'gap_net',
            forceRefresh: true,
          ),
        );
        await Future<void>.delayed(const Duration(milliseconds: 300));
        await watchSub.cancel();
        expect(progressEvents, isNotEmpty);

        // cancelDownload: start slow download then cancel
        final slowUrl = '$base/slow.bin';
        final slowFuture = cache.downloadFile(
          CacheRequest(url: slowUrl, tag: 'gap_cancel', forceRefresh: true),
        );
        await Future<void>.delayed(const Duration(milliseconds: 200));
        final canceled = await cache.cancelDownload(slowUrl);
        expect(canceled, isTrue);
        try {
          await slowFuture;
        } catch (_) {
          // Cancellation may surface as an error; that is acceptable.
        }

        await server.close(force: true);
        expect(hits, greaterThanOrEqualTo(1));
        await cache.removeByTag('gap_net');
        await cache.removeByTag('gap_cancel');
      }

      await cache.clearAll(includePinned: true);
    },
  );

  testWidgets(
    'v1.4.0 Multi-threaded HTTP Range chunked download, pause/resume & ETag mutation',
    (WidgetTester tester) async {
      final cache = XueHuaNaviteCacheManager.instance;
      final caps = await cache.getCapabilities();
      if (!caps.supportsFileSystemPaths) return;

      await cache.configure(
        const CacheManagerConfig(
          maxDiskCacheBytes: 100 * 1024 * 1024,
          maxEntries: 5000,
          defaultTtlSeconds: 3600,
          cacheSubdirectory: 'xue_hua_e2e_chunked_v14',
          enableChunkedDownload: true,
          chunkDownloadThreads: 3,
          minChunkedDownloadBytes: 128 * 1024,
          chunkSizeBytes: 128 * 1024,
          enableResumableDownload: true,
          maxChunkRetries: 3,
          chunkRetryDelayMs: 50,
          maxTotalDownloadConnections: 8,
        ),
      );
      await cache.clearAll(includePinned: true);
      await cache.clearIncompleteDownloads();

      // Build deterministic 512 KB payload (> 128 KB threshold -> 4 chunks)
      final Uint8List payloadV1 = Uint8List(512 * 1024);
      for (int i = 0; i < payloadV1.length; i++) {
        payloadV1[i] = (i * 31 + 17) & 0xFF;
      }
      final String shaV1 = CacheHashUtils.sha256Hex(payloadV1);

      final Uint8List payloadV2 = Uint8List(512 * 1024);
      for (int i = 0; i < payloadV2.length; i++) {
        payloadV2[i] = (i * 73 + 9) & 0xFF;
      }
      final String shaV2 = CacheHashUtils.sha256Hex(payloadV2);

      bool throttleRange = false;
      bool mutateVersion = false;
      int rangeRequests = 0;

      final HttpServer server = await HttpServer.bind(
        InternetAddress.loopbackIPv4,
        0,
      );
      server.listen((HttpRequest req) async {
        final String path = req.uri.path;
        if (path == '/no-range.bin') {
          req.response.statusCode = HttpStatus.ok;
          req.response.headers.contentLength = payloadV1.length;
          req.response.add(payloadV1);
          await req.response.close();
          return;
        }
        if (path == '/empty.bin') {
          final String? rangeHeader = req.headers.value(
            HttpHeaders.rangeHeader,
          );
          if (rangeHeader != null) {
            req.response.statusCode = HttpStatus.requestedRangeNotSatisfiable;
            req.response.headers.set(
              HttpHeaders.contentRangeHeader,
              'bytes */0',
            );
            await req.response.close();
            return;
          }
          req.response.statusCode = HttpStatus.ok;
          req.response.headers.contentLength = 0;
          await req.response.close();
          return;
        }

        final Uint8List activePayload = mutateVersion ? payloadV2 : payloadV1;
        final String activeEtag = mutateVersion ? '"etag-v2"' : '"etag-v1"';
        final String? rangeHeader = req.headers.value(HttpHeaders.rangeHeader);
        final String? ifRange = req.headers.value(HttpHeaders.ifRangeHeader);

        if (rangeHeader != null &&
            rangeHeader.startsWith('bytes=') &&
            (ifRange == null || ifRange == activeEtag)) {
          rangeRequests++;
          final List<String> parts = rangeHeader.substring(6).split('-');
          final int start = int.parse(parts[0]);
          final int end = parts[1].isEmpty
              ? activePayload.length - 1
              : int.parse(parts[1]).clamp(0, activePayload.length - 1);
          final Uint8List slice = Uint8List.sublistView(
            activePayload,
            start,
            end + 1,
          );
          req.response.statusCode = HttpStatus.partialContent;
          req.response.headers.set(HttpHeaders.acceptRangesHeader, 'bytes');
          req.response.headers.set(HttpHeaders.etagHeader, activeEtag);
          req.response.headers.set(
            HttpHeaders.contentRangeHeader,
            'bytes $start-$end/${activePayload.length}',
          );
          req.response.headers.contentLength = slice.length;
          if (throttleRange) {
            const int step = 16 * 1024;
            for (int off = 0; off < slice.length; off += step) {
              final int endOff = (off + step).clamp(0, slice.length);
              req.response.add(Uint8List.sublistView(slice, off, endOff));
              await req.response.flush();
              await Future<void>.delayed(const Duration(milliseconds: 60));
            }
          } else {
            req.response.add(slice);
          }
          await req.response.close();
          return;
        }

        // If-Range mismatch or no Range -> 200 OK full payload
        req.response.statusCode = HttpStatus.ok;
        req.response.headers.set(HttpHeaders.etagHeader, activeEtag);
        req.response.headers.contentLength = activePayload.length;
        req.response.add(activePayload);
        await req.response.close();
      });

      final String base = 'http://127.0.0.1:${server.port}';

      // 1. Multi-threaded chunked download
      final CacheFetchResult chunkedRes = await cache.downloadFile(
        CacheRequest(
          url: '$base/chunked.bin',
          tag: 'v14_chunked',
          checksumAlgorithm: CacheChecksumAlgorithm.sha256,
          expectedChecksum: shaV1,
        ),
      );
      expect(chunkedRes.usedChunkedDownload, isTrue);
      expect(chunkedRes.chunkCount, greaterThanOrEqualTo(2));
      expect(chunkedRes.entry.sizeBytes, payloadV1.length);
      expect(chunkedRes.entry.checksum, shaV1);
      expect(rangeRequests, greaterThanOrEqualTo(2));

      // 2. Pause mid-download -> verify checkpoint -> resume to completion
      throttleRange = true;
      final String resumableUrl = '$base/resumable.bin';
      final Future<CacheFetchResult> pausedFuture = cache.downloadFile(
        CacheRequest(
          url: resumableUrl,
          tag: 'v14_resume',
          checksumAlgorithm: CacheChecksumAlgorithm.sha256,
          expectedChecksum: shaV1,
        ),
      );
      await Future<void>.delayed(const Duration(milliseconds: 250));
      final bool didPause = await cache.pauseDownload(resumableUrl);
      expect(didPause, isTrue);
      try {
        await pausedFuture;
      } catch (_) {
        // Expected PAUSED exception
      }

      final List<CacheIncompleteDownload> incomplete = await cache
          .listIncompleteDownloads();
      expect(incomplete.any((e) => e.url == resumableUrl), isTrue);

      throttleRange = false;
      final CacheFetchResult resumedRes = await cache.resumeDownload(
        CacheRequest(
          url: resumableUrl,
          tag: 'v14_resume',
          checksumAlgorithm: CacheChecksumAlgorithm.sha256,
          expectedChecksum: shaV1,
        ),
      );
      expect(resumedRes.resumedFromPartial, isTrue);
      expect(resumedRes.entry.sizeBytes, payloadV1.length);
      expect(resumedRes.entry.checksum, shaV1);

      // 3. Pause -> remote ETag mutates -> resume automatically restarts and validates v2
      throttleRange = true;
      final String mutatedUrl = '$base/mutated.bin';
      final Future<CacheFetchResult> mutatedPausedFuture = cache.downloadFile(
        CacheRequest(url: mutatedUrl, tag: 'v14_mutate'),
      );
      await Future<void>.delayed(const Duration(milliseconds: 250));
      await cache.pauseDownload(mutatedUrl);
      try {
        await mutatedPausedFuture;
      } catch (_) {}

      mutateVersion = true;
      throttleRange = false;
      final CacheFetchResult mutatedRes = await cache.resumeDownload(
        CacheRequest(
          url: mutatedUrl,
          tag: 'v14_mutate',
          checksumAlgorithm: CacheChecksumAlgorithm.sha256,
          expectedChecksum: shaV2,
        ),
      );
      expect(mutatedRes.entry.sizeBytes, payloadV2.length);
      expect(mutatedRes.entry.checksum, shaV2);

      // 4. Server ignoring Range (200 OK) & 0-byte 416 handling
      final CacheFetchResult noRangeRes = await cache.downloadFile(
        CacheRequest(
          url: '$base/no-range.bin',
          tag: 'v14_fallback',
          checksumAlgorithm: CacheChecksumAlgorithm.sha256,
          expectedChecksum: shaV1,
        ),
      );
      expect(noRangeRes.usedChunkedDownload, isFalse);
      expect(noRangeRes.entry.checksum, shaV1);

      final CacheFetchResult emptyRes = await cache.downloadFile(
        CacheRequest(url: '$base/empty.bin', tag: 'v14_empty'),
      );
      expect(emptyRes.entry.sizeBytes, 0);

      await server.close(force: true);
      await cache.clearIncompleteDownloads();
      await cache.clearAll(includePinned: true);
    },
  );

  testWidgets(
    'v1.4.0 Loopback Range edge cases: 1-RTT small file, 503 retry, forceRefresh resume, 304/416 & pause/cancel no stale fallback',
    (WidgetTester tester) async {
      final cache = XueHuaNaviteCacheManager.instance;
      final caps = await cache.getCapabilities();
      if (!caps.supportsFileSystemPaths) return;

      await cache.configure(
        const CacheManagerConfig(
          maxDiskCacheBytes: 100 * 1024 * 1024,
          maxEntries: 5000,
          defaultTtlSeconds: 3600,
          cacheSubdirectory: 'xue_hua_e2e_chunked_v14_edges',
          enableChunkedDownload: true,
          chunkDownloadThreads: 3,
          minChunkedDownloadBytes: 128 * 1024,
          chunkSizeBytes: 128 * 1024,
          enableResumableDownload: true,
          maxChunkRetries: 3,
          chunkRetryDelayMs: 50,
          maxTotalDownloadConnections: 8,
        ),
      );
      await cache.clearAll(includePinned: true);
      await cache.clearIncompleteDownloads();

      final Uint8List small32k = Uint8List(32 * 1024);
      for (int i = 0; i < small32k.length; i++) {
        small32k[i] = (i * 13 + 5) & 0xFF;
      }
      final String shaSmall32k = CacheHashUtils.sha256Hex(small32k);

      final Uint8List retry512k = Uint8List(512 * 1024);
      for (int i = 0; i < retry512k.length; i++) {
        retry512k[i] = (i * 29 + 3) & 0xFF;
      }
      final String shaRetry512k = CacheHashUtils.sha256Hex(retry512k);

      final Uint8List forceOld512k = Uint8List(512 * 1024);
      final Uint8List forceNew512k = Uint8List(512 * 1024);
      for (int i = 0; i < forceNew512k.length; i++) {
        forceOld512k[i] = (i * 11 + 1) & 0xFF;
        forceNew512k[i] = (i * 47 + 7) & 0xFF;
      }
      final String shaForceNew = CacheHashUtils.sha256Hex(forceNew512k);

      final Uint8List revalPayload = Uint8List.fromList(
        'v1.4.0-304-revalidation-payload'.codeUnits,
      );
      final Uint8List range416Payload = Uint8List(64 * 1024);
      for (int i = 0; i < range416Payload.length; i++) {
        range416Payload[i] = (i * 19 + 2) & 0xFF;
      }
      final String sha416 = CacheHashUtils.sha256Hex(range416Payload);

      int smallGetCount = 0;
      int smallHeadCount = 0;
      int secondChunk503Failures = 0;
      bool serveForceNew = false;
      bool throttleForceRefresh = false;
      bool throttleStaleTest = false;

      final HttpServer server = await HttpServer.bind(
        InternetAddress.loopbackIPv4,
        0,
      );
      server.listen((HttpRequest req) async {
        final String path = req.uri.path;

        // Scenario 1: Small file (< minChunkedDownloadBytes)
        if (path == '/small-32k.bin') {
          if (req.method == 'HEAD') {
            smallHeadCount++;
            req.response.statusCode = HttpStatus.ok;
            req.response.headers.contentLength = small32k.length;
            await req.response.close();
            return;
          }
          smallGetCount++;
          final String? rangeHeader = req.headers.value(
            HttpHeaders.rangeHeader,
          );
          if (rangeHeader != null && rangeHeader.startsWith('bytes=')) {
            req.response.statusCode = HttpStatus.partialContent;
            req.response.headers.set(
              HttpHeaders.contentRangeHeader,
              'bytes 0-${small32k.length - 1}/${small32k.length}',
            );
            req.response.headers.contentLength = small32k.length;
            req.response.add(small32k);
            await req.response.close();
            return;
          }
          req.response.statusCode = HttpStatus.ok;
          req.response.headers.contentLength = small32k.length;
          req.response.add(small32k);
          await req.response.close();
          return;
        }

        // Scenario 2: Transient 503 on second chunk (start > 0) for first 2 attempts
        if (path == '/retry-503.bin') {
          final String? rangeHeader = req.headers.value(
            HttpHeaders.rangeHeader,
          );
          if (rangeHeader != null && rangeHeader.startsWith('bytes=')) {
            final List<String> parts = rangeHeader.substring(6).split('-');
            final int start = int.parse(parts[0]);
            final int end = parts[1].isEmpty
                ? retry512k.length - 1
                : int.parse(parts[1]).clamp(0, retry512k.length - 1);
            if (start > 0 && secondChunk503Failures < 2) {
              secondChunk503Failures++;
              req.response.statusCode = HttpStatus.serviceUnavailable;
              await req.response.close();
              return;
            }
            final Uint8List slice = Uint8List.sublistView(
              retry512k,
              start,
              end + 1,
            );
            req.response.statusCode = HttpStatus.partialContent;
            req.response.headers.set(HttpHeaders.acceptRangesHeader, 'bytes');
            req.response.headers.set(HttpHeaders.etagHeader, '"etag-retry"');
            req.response.headers.set(
              HttpHeaders.contentRangeHeader,
              'bytes $start-$end/${retry512k.length}',
            );
            req.response.headers.contentLength = slice.length;
            req.response.add(slice);
            await req.response.close();
            return;
          }
          req.response.statusCode = HttpStatus.ok;
          req.response.headers.contentLength = retry512k.length;
          req.response.add(retry512k);
          await req.response.close();
          return;
        }

        // Scenario 3: forceRefresh pause + resumeDownload
        if (path == '/force-refresh.bin') {
          final Uint8List active = serveForceNew ? forceNew512k : forceOld512k;
          final String etag = serveForceNew
              ? '"etag-force-new"'
              : '"etag-force-old"';
          final String? rangeHeader = req.headers.value(
            HttpHeaders.rangeHeader,
          );
          if (rangeHeader != null && rangeHeader.startsWith('bytes=')) {
            final List<String> parts = rangeHeader.substring(6).split('-');
            final int start = int.parse(parts[0]);
            final int end = parts[1].isEmpty
                ? active.length - 1
                : int.parse(parts[1]).clamp(0, active.length - 1);
            final Uint8List slice = Uint8List.sublistView(
              active,
              start,
              end + 1,
            );
            req.response.statusCode = HttpStatus.partialContent;
            req.response.headers.set(HttpHeaders.acceptRangesHeader, 'bytes');
            req.response.headers.set(HttpHeaders.etagHeader, etag);
            req.response.headers.set(
              HttpHeaders.contentRangeHeader,
              'bytes $start-$end/${active.length}',
            );
            req.response.headers.contentLength = slice.length;
            if (throttleForceRefresh) {
              const int step = 16 * 1024;
              for (int off = 0; off < slice.length; off += step) {
                final int endOff = (off + step).clamp(0, slice.length);
                req.response.add(Uint8List.sublistView(slice, off, endOff));
                await req.response.flush();
                await Future<void>.delayed(const Duration(milliseconds: 60));
              }
            } else {
              req.response.add(slice);
            }
            await req.response.close();
            return;
          }
          req.response.statusCode = HttpStatus.ok;
          req.response.headers.set(HttpHeaders.etagHeader, etag);
          req.response.headers.contentLength = active.length;
          req.response.add(active);
          await req.response.close();
          return;
        }

        // Scenario 4a: 304 Not Modified
        if (path == '/reval-304.txt') {
          final String? inm = req.headers.value(HttpHeaders.ifNoneMatchHeader);
          if (inm == '"etag-304"') {
            req.response.statusCode = HttpStatus.notModified;
            req.response.headers.set(HttpHeaders.etagHeader, '"etag-304"');
            await req.response.close();
            return;
          }
          req.response.statusCode = HttpStatus.ok;
          req.response.headers.set(HttpHeaders.etagHeader, '"etag-304"');
          req.response.headers.contentLength = revalPayload.length;
          req.response.add(revalPayload);
          await req.response.close();
          return;
        }

        // Scenario 4b: Non-zero 416 fallback to plain 200 GET
        if (path == '/range-416-fallback.bin') {
          final String? rangeHeader = req.headers.value(
            HttpHeaders.rangeHeader,
          );
          if (rangeHeader != null) {
            req.response.statusCode = HttpStatus.requestedRangeNotSatisfiable;
            req.response.headers.set(
              HttpHeaders.contentRangeHeader,
              'bytes */${range416Payload.length}',
            );
            await req.response.close();
            return;
          }
          req.response.statusCode = HttpStatus.ok;
          req.response.headers.contentLength = range416Payload.length;
          req.response.add(range416Payload);
          await req.response.close();
          return;
        }

        // Scenario 4c: PAUSED / CANCELED must NOT fall back to stale cache
        if (path == '/stale-no-fallback.bin') {
          final String? rangeHeader = req.headers.value(
            HttpHeaders.rangeHeader,
          );
          if (rangeHeader != null && rangeHeader.startsWith('bytes=')) {
            final List<String> parts = rangeHeader.substring(6).split('-');
            final int start = int.parse(parts[0]);
            final int end = parts[1].isEmpty
                ? forceOld512k.length - 1
                : int.parse(parts[1]).clamp(0, forceOld512k.length - 1);
            final Uint8List slice = Uint8List.sublistView(
              forceOld512k,
              start,
              end + 1,
            );
            req.response.statusCode = HttpStatus.partialContent;
            req.response.headers.set(HttpHeaders.acceptRangesHeader, 'bytes');
            req.response.headers.set(HttpHeaders.etagHeader, '"etag-stale"');
            req.response.headers.set(
              HttpHeaders.contentRangeHeader,
              'bytes $start-$end/${forceOld512k.length}',
            );
            req.response.headers.contentLength = slice.length;
            if (throttleStaleTest) {
              const int step = 16 * 1024;
              for (int off = 0; off < slice.length; off += step) {
                final int endOff = (off + step).clamp(0, slice.length);
                req.response.add(Uint8List.sublistView(slice, off, endOff));
                await req.response.flush();
                await Future<void>.delayed(const Duration(milliseconds: 60));
              }
            } else {
              req.response.add(slice);
            }
            await req.response.close();
            return;
          }
          req.response.statusCode = HttpStatus.ok;
          req.response.headers.contentLength = forceOld512k.length;
          req.response.add(forceOld512k);
          await req.response.close();
          return;
        }

        req.response.statusCode = HttpStatus.notFound;
        await req.response.close();
      });

      final String base = 'http://127.0.0.1:${server.port}';

      // 1. Small file (< minChunkedDownloadBytes): 1 GET, 0 HEAD, usedChunkedDownload == false
      final CacheFetchResult smallRes = await cache.downloadFile(
        CacheRequest(
          url: '$base/small-32k.bin',
          tag: 'v14_edge_small',
          checksumAlgorithm: CacheChecksumAlgorithm.sha256,
          expectedChecksum: shaSmall32k,
        ),
      );
      expect(smallRes.usedChunkedDownload, isFalse);
      expect(smallRes.entry.sizeBytes, small32k.length);
      expect(smallRes.entry.checksum, shaSmall32k);
      expect(smallGetCount, 1);
      expect(smallHeadCount, 0);

      // 2. Single chunk transient 503 auto backoff retry
      final CacheFetchResult retryRes = await cache.downloadFile(
        CacheRequest(
          url: '$base/retry-503.bin',
          tag: 'v14_edge_retry',
          checksumAlgorithm: CacheChecksumAlgorithm.sha256,
          expectedChecksum: shaRetry512k,
        ),
      );
      expect(retryRes.usedChunkedDownload, isTrue);
      expect(retryRes.entry.sizeBytes, retry512k.length);
      expect(retryRes.entry.checksum, shaRetry512k);
      expect(secondChunk503Failures, 2);

      // 3. forceRefresh: true pause -> verify checkpoint -> resumeDownload
      final String forceUrl = '$base/force-refresh.bin';
      await cache.downloadFile(CacheRequest(url: forceUrl, tag: 'v14_force'));
      serveForceNew = true;
      throttleForceRefresh = true;
      final Future<CacheFetchResult> forcePausedFuture = cache.downloadFile(
        CacheRequest(url: forceUrl, tag: 'v14_force', forceRefresh: true),
      );
      await Future<void>.delayed(const Duration(milliseconds: 250));
      expect(await cache.pauseDownload(forceUrl), isTrue);
      try {
        await forcePausedFuture;
      } catch (_) {}

      final List<CacheIncompleteDownload> forcePartials = await cache
          .listIncompleteDownloads();
      expect(forcePartials.any((e) => e.url == forceUrl), isTrue);

      throttleForceRefresh = false;
      final CacheFetchResult forceResumed = await cache.resumeDownload(
        CacheRequest(
          url: forceUrl,
          tag: 'v14_force',
          forceRefresh: true,
          checksumAlgorithm: CacheChecksumAlgorithm.sha256,
          expectedChecksum: shaForceNew,
        ),
      );
      expect(forceResumed.resumedFromPartial, isTrue);
      expect(forceResumed.entry.checksum, shaForceNew);

      // 4a. 304 Not Modified after short TTL expiry
      final String revalUrl = '$base/reval-304.txt';
      await cache.downloadFile(
        CacheRequest(url: revalUrl, tag: 'v14_304', ttlSeconds: 1),
      );
      await Future<void>.delayed(const Duration(seconds: 2));
      final CacheFetchResult revalRes = await cache.downloadFile(
        CacheRequest(url: revalUrl, tag: 'v14_304'),
      );
      expect(revalRes.source, CacheResultSource.revalidated);
      expect(await cache.readCacheBytes(revalUrl), equals(revalPayload));

      // 4b. Non-zero 416 fallback to plain 200 GET
      final CacheFetchResult fallback416Res = await cache.downloadFile(
        CacheRequest(
          url: '$base/range-416-fallback.bin',
          tag: 'v14_416',
          checksumAlgorithm: CacheChecksumAlgorithm.sha256,
          expectedChecksum: sha416,
        ),
      );
      expect(fallback416Res.entry.sizeBytes, range416Payload.length);
      expect(fallback416Res.entry.checksum, sha416);

      // 4c. PAUSED / CANCELED must NOT fall back to expired cache
      final String staleUrl = '$base/stale-no-fallback.bin';
      await cache.downloadFile(
        CacheRequest(url: staleUrl, tag: 'v14_stale', ttlSeconds: 1),
      );
      await Future<void>.delayed(const Duration(seconds: 2));

      throttleStaleTest = true;
      bool pauseThrew = false;
      final Future<CacheFetchResult> stalePauseFuture = cache.downloadFile(
        CacheRequest(
          url: staleUrl,
          tag: 'v14_stale',
          fallbackToCacheOnError: true,
        ),
      );
      await Future<void>.delayed(const Duration(milliseconds: 250));
      await cache.pauseDownload(staleUrl);
      try {
        await stalePauseFuture;
      } catch (_) {
        pauseThrew = true;
      }
      expect(pauseThrew, isTrue);

      bool cancelThrew = false;
      final Future<CacheFetchResult> staleCancelFuture = cache.downloadFile(
        CacheRequest(
          url: staleUrl,
          tag: 'v14_stale',
          fallbackToCacheOnError: true,
        ),
      );
      await Future<void>.delayed(const Duration(milliseconds: 250));
      await cache.cancelDownload(staleUrl, deletePartial: true);
      try {
        await staleCancelFuture;
      } catch (_) {
        cancelThrew = true;
      }
      expect(cancelThrew, isTrue);
      final List<CacheIncompleteDownload> afterCancel = await cache
          .listIncompleteDownloads();
      expect(afterCancel.any((e) => e.url == staleUrl), isFalse);

      await server.close(force: true);
      await cache.clearIncompleteDownloads();
      await cache.clearAll(includePinned: true);
    },
  );
}
