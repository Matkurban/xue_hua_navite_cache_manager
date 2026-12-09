import 'dart:async';
import 'dart:convert';
import 'dart:js_interop';
import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:flutter_web_plugins/flutter_web_plugins.dart';
import 'package:web/web.dart' as web;

import 'src/cache_backend.dart';
import 'src/cache_hash_utils.dart';
import 'src/cache_models.dart';
import 'src/web/web_cache_control_utils.dart';
import 'src/web/web_download_control.dart';
import 'src/web/web_http_utils.dart';
import 'src/web/web_partial_models.dart';

/// 基于浏览器 `CacheStorage` API（`window.caches`）、防抖 `localStorage` 索引、
/// 并发 `fetch()` Range 分片与 `Blob` 对象 URL 的 Web 端 [CacheBackend] 实现。
///
/// Web implementation of [CacheBackend] backed by the browser `CacheStorage` API
/// (`window.caches`), debounced `localStorage` metadata index, concurrent Range `fetch()`,
/// persistent partial-bucket checkpoints, and `Blob` object URLs.
class XueHuaNaviteCacheManagerWeb implements CacheBackend {
  /// 构造一个 [XueHuaNaviteCacheManagerWeb] 实例。
  ///
  /// Constructs a [XueHuaNaviteCacheManagerWeb] instance.
  XueHuaNaviteCacheManagerWeb();

  /// 将 [XueHuaNaviteCacheManagerWeb] 注册为当前活跃的 [CacheBackend] 实现。
  ///
  /// Registers [XueHuaNaviteCacheManagerWeb] as the active [CacheBackend].
  ///
  /// 参数 / Parameters:
  /// - [registrar]: Flutter Web 插件注册器 / Flutter Web plugin registrar.
  static void registerWith(Registrar registrar) {
    CacheBackend.instance = XueHuaNaviteCacheManagerWeb();
  }

  final StreamController<CacheProgressEvent> _progressController =
      StreamController<CacheProgressEvent>.broadcast();

  CacheManagerConfig _config = const CacheManagerConfig();
  final Map<String, CacheEntry> _index = <String, CacheEntry>{};
  final Map<String, Uint8List> _memoryBlobs = <String, Uint8List>{};
  final Map<String, String> _blobUrls = <String, String>{};
  final Map<String, WebDownloadControl> _activeControls =
      <String, WebDownloadControl>{};
  final Map<String, Future<CacheFetchResult>> _inFlightRequests =
      <String, Future<CacheFetchResult>>{};

  final Map<String, WebPartialMeta> _partialIndex = <String, WebPartialMeta>{};
  final Map<String, Map<int, Uint8List>> _partialMemoryChunks =
      <String, Map<int, Uint8List>>{};
  final Set<String> _hostsWithoutRangeSupport = <String>{};
  final WebAsyncSemaphore _connectionSemaphore = WebAsyncSemaphore(12);

  bool _initialized = false;
  int _totalCachedBytes = 0;
  int _hitCount = 0;
  int _missCount = 0;
  int _evictionCount = 0;
  Timer? _persistDebounceTimer;

  /// 返回 `localStorage` 中主缓存索引的存储键名。
  ///
  /// Returns the `localStorage` key used for the primary cache index.
  String get _storageKey => 'xue_hua_cache_index_${_config.cacheSubdirectory}';

  /// 返回 `localStorage` 中未完成断点索引的存储键名。
  ///
  /// Returns the `localStorage` key used for the incomplete download checkpoint index.
  String get _partialStorageKey =>
      'xue_hua_cache_partial_${_config.cacheSubdirectory}';

  /// 返回 `CacheStorage` 中用于暂存未完成分片的桶名称。
  ///
  /// Returns the `CacheStorage` bucket name used to store partial download chunks.
  String get _partialBucketName => '${_config.cacheSubdirectory}_partial';

  /// 实时下载进度与生命周期事件广播流。
  ///
  /// Broadcast stream of real-time download progress and lifecycle events.
  @override
  Stream<CacheProgressEvent> get progressStream => _progressController.stream;

  /// 构造指定缓存键的持久化逻辑路径（避免将易失效的会话级 `blob:` URL 写入 `localStorage`）。
  ///
  /// Builds the persistent logical file path for [key] so session-scoped `blob:` URLs
  /// are never persisted into `localStorage`.
  ///
  /// 参数 / Parameters:
  /// - [key]: 规范化缓存键 / Canonical cache key.
  ///
  /// 返回 / Returns:
  /// 编码后的逻辑路径 / Encoded logical cache path.
  String _logicalFilePath(String key) =>
      'web-cache://${_config.cacheSubdirectory}/${Uri.encodeComponent(key)}';

  /// 构造完整文件在 `CacheStorage` 中使用的编码虚拟 URL。
  ///
  /// Builds the percent-encoded synthetic `CacheStorage` URL for [key].
  ///
  /// 参数 / Parameters:
  /// - [key]: 规范化缓存键 / Canonical cache key.
  ///
  /// 返回 / Returns:
  /// 虚拟缓存请求 URL / Synthetic `CacheStorage` URL.
  String _browserCacheUrl(String key) =>
      'https://xuehua.cache.local/${Uri.encodeComponent(key)}';

  /// 确保当前会话内存在指向 [bytes] 的有效 `blob:` 对象 URL。
  ///
  /// Ensures a live session-scoped `blob:` object URL exists for [key].
  ///
  /// 参数 / Parameters:
  /// - [key]: 规范化缓存键 / Canonical cache key.
  /// - [bytes]: 完整文件字节 / File bytes.
  /// - [mimeType]: 文件 MIME 类型 / File MIME type.
  ///
  /// 返回 / Returns:
  /// 当前会话有效的 `blob:` URL（创建失败时回退逻辑路径）/ Live `blob:` URL or logical fallback path.
  String _ensureBlobUrl(String key, Uint8List bytes, String mimeType) {
    final String? existing = _blobUrls[key];
    if (existing != null && existing.isNotEmpty) {
      return existing;
    }
    try {
      final web.Blob blob = web.Blob(
        <JSAny>[bytes.toJS].toJS,
        web.BlobPropertyBag(type: mimeType),
      );
      final String created = web.URL.createObjectURL(blob);
      _blobUrls[key] = created;
      return created;
    } catch (_) {
      return _logicalFilePath(key);
    }
  }

  /// 惰性初始化内存索引与断点元数据，并触发一次异步过期断点清理。
  ///
  /// Lazily loads the main cache index and partial checkpoint metadata from
  /// `localStorage`, then schedules an asynchronous purge of expired partials.
  void _ensureInitialized() {
    if (_initialized) return;
    _initialized = true;
    _totalCachedBytes = 0;
    try {
      final String? raw = web.window.localStorage.getItem(_storageKey);
      if (raw != null && raw.isNotEmpty) {
        final Object? decoded = jsonDecode(raw);
        if (decoded is Map) {
          final Object? entriesList = decoded['entries'];
          if (entriesList is List) {
            for (final Object? item in entriesList) {
              if (item is Map) {
                final CacheEntry parsed = CacheEntry.fromMap(
                  item.cast<Object?, Object?>(),
                );
                final String safePath = parsed.filePath.startsWith('blob:')
                    ? _logicalFilePath(parsed.key)
                    : parsed.filePath;
                final CacheEntry entry = CacheEntry(
                  key: parsed.key,
                  url: parsed.url,
                  filePath: safePath,
                  sizeBytes: parsed.sizeBytes,
                  createdAtMs: parsed.createdAtMs,
                  lastAccessedAtMs: parsed.lastAccessedAtMs,
                  expiresAtMs: parsed.expiresAtMs,
                  hitCount: parsed.hitCount,
                  tag: parsed.tag,
                  mimeType: parsed.mimeType,
                  eTag: parsed.eTag,
                  lastModified: parsed.lastModified,
                  checksum: parsed.checksum,
                  checksumAlgorithm: parsed.checksumAlgorithm,
                  pinned: parsed.pinned,
                );
                _index[entry.key] = entry;
                _totalCachedBytes += entry.sizeBytes;
              }
            }
          }
          _hitCount = (decoded['hitCount'] as num?)?.toInt() ?? 0;
          _missCount = (decoded['missCount'] as num?)?.toInt() ?? 0;
          _evictionCount = (decoded['evictionCount'] as num?)?.toInt() ?? 0;
        }
      }
    } catch (_) {}

    try {
      final String? rawPartial = web.window.localStorage.getItem(
        _partialStorageKey,
      );
      if (rawPartial != null && rawPartial.isNotEmpty) {
        final Object? decoded = jsonDecode(rawPartial);
        if (decoded is Map) {
          for (final MapEntry<Object?, Object?> entry in decoded.entries) {
            if (entry.value is Map) {
              final WebPartialMeta meta = WebPartialMeta.fromMap(
                (entry.value as Map).cast<Object?, Object?>(),
              );
              if (meta.key.isNotEmpty) {
                _partialIndex[meta.key] = meta;
              }
            }
          }
        }
      }
    } catch (_) {}

    unawaited(_purgeExpiredPartials());
  }

  /// 调度主缓存索引持久化，默认防抖 600ms，[immediate] 为 `true` 时立即落盘。
  ///
  /// Schedules persisting the main cache index with a 600ms debounce, or flushes
  /// immediately when [immediate] is `true`.
  ///
  /// 参数 / Parameters:
  /// - [immediate]: 是否跳过防抖立即写入 / Whether to flush immediately.
  void _schedulePersistIndex({bool immediate = false}) {
    _persistDebounceTimer?.cancel();
    if (immediate) {
      _flushIndexToStorage();
      return;
    }
    _persistDebounceTimer = Timer(
      const Duration(milliseconds: 600),
      _flushIndexToStorage,
    );
  }

  /// 将主缓存索引与统计计数序列化并写入 `localStorage`（仅持久化逻辑路径而非会话 `blob:` URL）。
  ///
  /// Serializes and writes the primary cache index and stats counters to `localStorage`,
  /// storing logical paths instead of ephemeral session `blob:` URLs.
  void _flushIndexToStorage() {
    try {
      final List<Map<String, Object?>> serializedEntries = _index.values
          .map((CacheEntry e) {
            final Map<String, Object?> map = e.toMap();
            map['filePath'] = _logicalFilePath(e.key);
            return map;
          })
          .toList(growable: false);
      final String payload = jsonEncode(<String, Object?>{
        'hitCount': _hitCount,
        'missCount': _missCount,
        'evictionCount': _evictionCount,
        'entries': serializedEntries,
      });
      web.window.localStorage.setItem(_storageKey, payload);
    } catch (_) {}
  }

  /// 将当前未完成断点元数据表序列化并写入 `localStorage`。
  ///
  /// Serializes and writes all incomplete download checkpoint metadata to `localStorage`.
  void _flushPartialIndexToStorage() {
    try {
      final Map<String, Object?> map = <String, Object?>{
        for (final MapEntry<String, WebPartialMeta> e in _partialIndex.entries)
          e.key: e.value.toMap(),
      };
      web.window.localStorage.setItem(_partialStorageKey, jsonEncode(map));
    } catch (_) {}
  }

  /// 将输入缓存键或 URL 解析为稳定的规范化缓存键（优先使用 [customKey] 或已有键，否则取 SHA-256）。
  ///
  /// Resolves [keyOrUrl] into a canonical cache key (preferring [customKey] or an
  /// existing key, otherwise hashing via SHA-256).
  ///
  /// 参数 / Parameters:
  /// - [keyOrUrl]: 原始缓存键或 URL / Raw cache key or URL.
  /// - [customKey]: 可选自定义缓存键 / Optional custom cache key override.
  ///
  /// 返回 / Returns:
  /// 规范化后的缓存键 / Canonical cache key string.
  String _resolveKey(String keyOrUrl, {String? customKey}) {
    if (customKey != null && customKey.trim().isNotEmpty) {
      return customKey.trim();
    }
    if (_index.containsKey(keyOrUrl) ||
        _partialIndex.containsKey(keyOrUrl) ||
        _activeControls.containsKey(keyOrUrl)) {
      return keyOrUrl;
    }
    return CacheHashUtils.sha256String(keyOrUrl);
  }

  /// 构造指定缓存键与分片序号在 `CacheStorage` 中的编码虚拟 URL 键。
  ///
  /// Builds the percent-encoded synthetic `CacheStorage` URL key for chunk [index] of [key].
  ///
  /// 参数 / Parameters:
  /// - [key]: 缓存键 / Cache key.
  /// - [index]: 分片序号 / Zero-based chunk index.
  ///
  /// 返回 / Returns:
  /// 虚拟分片请求 URL / Synthetic chunk URL string.
  String _partialChunkCacheUrl(String key, int index) =>
      'https://xuehua.cache.partial/${Uri.encodeComponent(key)}/chunk_$index';

  /// 将已下载的分片字节写入内存映射与 `CacheStorage` 断点桶。
  ///
  /// Stores downloaded chunk [bytes] in memory and in the partial `CacheStorage` bucket.
  ///
  /// 参数 / Parameters:
  /// - [key]: 缓存键 / Cache key.
  /// - [index]: 分片序号 / Zero-based chunk index.
  /// - [bytes]: 分片原始字节 / Raw chunk bytes.
  Future<void> _putPartialChunkBytes(
    String key,
    int index,
    Uint8List bytes,
  ) async {
    _partialMemoryChunks.putIfAbsent(key, () => <int, Uint8List>{})[index] =
        bytes;
    try {
      final web.Cache cache = await web.window.caches
          .open(_partialBucketName)
          .toDart;
      final web.Blob blob = web.Blob(
        <JSAny>[bytes.toJS].toJS,
        web.BlobPropertyBag(type: 'application/octet-stream'),
      );
      final web.Response response = web.Response(
        blob,
        web.ResponseInit(
          status: 200,
          headers:
              (<String, String>{'Content-Type': 'application/octet-stream'})
                      .jsify()
                  as web.HeadersInit,
        ),
      );
      await cache.put(_partialChunkCacheUrl(key, index).toJS, response).toDart;
    } catch (_) {}
  }

  /// 从内存或 `CacheStorage` 断点桶读取指定分片的字节数据。
  ///
  /// Reads persisted bytes for chunk [index] of [key] from memory or `CacheStorage`.
  ///
  /// 参数 / Parameters:
  /// - [key]: 缓存键 / Cache key.
  /// - [index]: 分片序号 / Zero-based chunk index.
  ///
  /// 返回 / Returns:
  /// 命中时返回分片字节数组，否则返回 `null` / Chunk bytes if found, otherwise `null`.
  Future<Uint8List?> _readPartialChunkBytes(String key, int index) async {
    final Uint8List? mem = _partialMemoryChunks[key]?[index];
    if (mem != null) return mem;
    try {
      final web.Cache cache = await web.window.caches
          .open(_partialBucketName)
          .toDart;
      final web.Response? response = await cache
          .match(_partialChunkCacheUrl(key, index).toJS)
          .toDart;
      if (response != null) {
        final JSArrayBuffer buffer = await response.arrayBuffer().toDart;
        final Uint8List data = buffer.toDart.asUint8List();
        _partialMemoryChunks.putIfAbsent(key, () => <int, Uint8List>{})[index] =
            data;
        return data;
      }
    } catch (_) {}
    return null;
  }

  /// 删除指定缓存键对应的断点元数据、内存分片与 `CacheStorage` 分片缓存。
  ///
  /// Deletes checkpoint metadata, in-memory chunks, and `CacheStorage` entries for [key].
  ///
  /// 参数 / Parameters:
  /// - [key]: 缓存键 / Cache key.
  Future<void> _deletePartialData(String key) async {
    final WebPartialMeta? meta = _partialIndex.remove(key);
    _partialMemoryChunks.remove(key);
    _flushPartialIndexToStorage();
    if (meta != null) {
      try {
        final web.Cache cache = await web.window.caches
            .open(_partialBucketName)
            .toDart;
        for (final WebChunkMeta chunk in meta.chunks) {
          await cache
              .delete(_partialChunkCacheUrl(key, chunk.index).toJS)
              .toDart;
        }
      } catch (_) {}
    }
  }

  /// 清理所有已过期且非活跃的未完成断点记录及其分片数据。
  ///
  /// Purges all expired, non-active incomplete download checkpoints and chunk data.
  ///
  /// 返回 / Returns:
  /// 被清理的过期断点数量 / Number of purged expired checkpoints.
  Future<int> _purgeExpiredPartials() async {
    final int now = DateTime.now().millisecondsSinceEpoch;
    final int ttlMs = _config.incompleteDownloadTtlSeconds * 1000;
    final List<String> expiredKeys = <String>[];
    for (final MapEntry<String, WebPartialMeta> entry
        in _partialIndex.entries) {
      if (_activeControls.containsKey(entry.key) ||
          _inFlightRequests.containsKey(entry.key)) {
        continue;
      }
      final WebPartialMeta meta = entry.value;
      final bool expiredByExpiresAt =
          meta.expiresAtMs > 0 && now > meta.expiresAtMs;
      final bool expiredByTtl = ttlMs >= 0 && (now - meta.updatedAtMs) > ttlMs;
      if (expiredByExpiresAt || expiredByTtl) {
        expiredKeys.add(entry.key);
      }
    }
    for (final String key in expiredKeys) {
      await _deletePartialData(key);
    }
    return expiredKeys.length;
  }

  /// 将完整文件字节写入内存缓存、创建 `Blob` 对象 URL 并持久化至浏览器 `CacheStorage`。
  ///
  /// Stores complete file [bytes] in memory, creates a `Blob` object URL, and persists
  /// the response in browser `CacheStorage`.
  ///
  /// 参数 / Parameters:
  /// - [key]: 缓存键 / Cache key.
  /// - [bytes]: 完整文件字节 / Complete file bytes.
  /// - [mimeType]: 文件 MIME 类型 / File MIME type.
  Future<void> _putBrowserCacheBytes(
    String key,
    Uint8List bytes,
    String mimeType,
  ) async {
    _memoryBlobs[key] = bytes;
    try {
      final web.Cache cache = await web.window.caches
          .open(_config.cacheSubdirectory)
          .toDart;
      final web.Blob blob = web.Blob(
        <JSAny>[bytes.toJS].toJS,
        web.BlobPropertyBag(type: mimeType),
      );
      final String? oldUrl = _blobUrls[key];
      if (oldUrl != null) {
        web.URL.revokeObjectURL(oldUrl);
      }
      _blobUrls[key] = web.URL.createObjectURL(blob);
      final web.Response response = web.Response(
        blob,
        web.ResponseInit(
          status: 200,
          headers:
              (<String, String>{'Content-Type': mimeType}).jsify()
                  as web.HeadersInit,
        ),
      );
      await cache.put(_browserCacheUrl(key).toJS, response).toDart;
    } catch (_) {}
  }

  /// 从内存或浏览器 `CacheStorage` 读取完整缓存文件字节，并按需确保当前会话有效的 `blob:` URL。
  ///
  /// Reads cached file bytes for [key] from memory or browser `CacheStorage`,
  /// lazily creating a live session `blob:` URL when bytes are found.
  ///
  /// 参数 / Parameters:
  /// - [key]: 缓存键 / Cache key.
  /// - [mimeType]: 可选 MIME 类型 / Optional MIME type for `Blob` creation.
  ///
  /// 返回 / Returns:
  /// 命中时返回字节数组，否则返回 `null` / Cached bytes if found, otherwise `null`.
  Future<Uint8List?> _readBrowserCacheBytes(
    String key, {
    String? mimeType,
  }) async {
    final Uint8List? mem = _memoryBlobs[key];
    if (mem != null) {
      _ensureBlobUrl(key, mem, mimeType ?? 'application/octet-stream');
      return mem;
    }
    try {
      final web.Cache cache = await web.window.caches
          .open(_config.cacheSubdirectory)
          .toDart;
      final web.Response? response = await cache
          .match(_browserCacheUrl(key).toJS)
          .toDart;
      if (response != null) {
        final JSArrayBuffer buffer = await response.arrayBuffer().toDart;
        final Uint8List data = buffer.toDart.asUint8List();
        _memoryBlobs[key] = data;
        final String resolvedMime =
            mimeType ??
            response.headers.get('content-type')?.split(';').first.trim() ??
            'application/octet-stream';
        _ensureBlobUrl(key, data, resolvedMime);
        return data;
      }
    } catch (_) {}
    return null;
  }

  /// 从内存、对象 URL 映射与浏览器 `CacheStorage` 中彻底删除指定条目。
  ///
  /// Deletes cached bytes, revokes any `Blob` object URL, and removes [key] from `CacheStorage`.
  ///
  /// 参数 / Parameters:
  /// - [key]: 缓存键 / Cache key.
  Future<void> _deleteBrowserCacheEntry(String key) async {
    _memoryBlobs.remove(key);
    final String? blobUrl = _blobUrls.remove(key);
    if (blobUrl != null) {
      try {
        web.URL.revokeObjectURL(blobUrl);
      } catch (_) {}
    }
    try {
      final web.Cache cache = await web.window.caches
          .open(_config.cacheSubdirectory)
          .toDart;
      await cache.delete(_browserCacheUrl(key).toJS).toDart;
    } catch (_) {}
  }

  /// 应用全局缓存管理器配置，在子目录变更时安全刷盘并切换索引存储，并更新连接信号量上限。
  ///
  /// Applies global cache manager configuration, safely switching subdirectories
  /// before initializing the new index, and updates the connection semaphore limit.
  ///
  /// 参数 / Parameters:
  /// - [config]: 新的全局配置对象 / New global configuration.
  @override
  Future<void> configure(CacheManagerConfig config) async {
    final String previousSubdir = _config.cacheSubdirectory;
    final bool wasInitialized = _initialized;
    if (wasInitialized && previousSubdir != config.cacheSubdirectory) {
      _persistDebounceTimer?.cancel();
      _persistDebounceTimer = null;
      _flushIndexToStorage();
      for (final String url in _blobUrls.values) {
        try {
          web.URL.revokeObjectURL(url);
        } catch (_) {}
      }
      _blobUrls.clear();
      _index.clear();
      _partialIndex.clear();
      _memoryBlobs.clear();
      _partialMemoryChunks.clear();
      _totalCachedBytes = 0;
      _hitCount = 0;
      _missCount = 0;
      _evictionCount = 0;
      _initialized = false;
    }

    _config = config;
    _ensureInitialized();
    _connectionSemaphore.updateLimit(config.maxTotalDownloadConnections);
    await _purgeExpiredPartials();
    if (_config.autoTrimOnWrite) {
      await _enforceQuota();
    }
  }

  /// 下载并缓存指定网络文件，支持并发去重、停止态等待隔离、分片拉取与断点续传。
  ///
  /// Downloads and caches a remote file with request coalescing, stopping-task isolation,
  /// concurrent Range chunking, and checkpoint resumption.
  ///
  /// 参数 / Parameters:
  /// - [request]: 下载请求参数 / Download request parameters.
  ///
  /// 返回 / Returns:
  /// 包含缓存条目与传输统计的 [CacheFetchResult] / Resolved [CacheFetchResult].
  @override
  Future<CacheFetchResult> downloadFile(CacheRequest request) async {
    _ensureInitialized();
    final String key = _resolveKey(request.url, customKey: request.customKey);

    while (true) {
      final Future<CacheFetchResult>? inFlight = _inFlightRequests[key];
      if (inFlight == null) {
        break;
      }
      if (_activeControls[key]?.isStopped == true) {
        try {
          await inFlight;
        } catch (_) {}
        continue;
      }
      return inFlight;
    }

    final Future<CacheFetchResult> future = _executeDownload(key, request);
    _inFlightRequests[key] = future;
    try {
      return await future;
    } finally {
      if (identical(_inFlightRequests[key], future)) {
        _inFlightRequests.remove(key);
      }
    }
  }

  /// 执行单个去重后的下载任务生命周期：缓存命中检查、幽灵条目清理、暂停/取消处理、远端变更自愈与失败回退。
  ///
  /// Executes the full deduplicated download lifecycle including cache hit check,
  /// ghost-entry cleanup, pause/cancel handling, remote mutation recovery, and stale-cache fallback.
  ///
  /// 参数 / Parameters:
  /// - [key]: 规范化缓存键 / Canonical cache key.
  /// - [request]: 下载请求参数 / Download request parameters.
  ///
  /// 返回 / Returns:
  /// 解析后的 [CacheFetchResult] / Resolved [CacheFetchResult].
  Future<CacheFetchResult> _executeDownload(
    String key,
    CacheRequest request,
  ) async {
    final int startTime = DateTime.now().millisecondsSinceEpoch;
    CacheEntry? effectiveExisting = _index[key];

    if (effectiveExisting != null) {
      final Uint8List? existingBytes = await _readBrowserCacheBytes(
        key,
        mimeType: effectiveExisting.mimeType,
      );
      if (existingBytes == null) {
        // Purge ghost index entry whose CacheStorage payload is missing.
        if (identical(_index[key], effectiveExisting)) {
          _index.remove(key);
          _totalCachedBytes = math.max(
            0,
            _totalCachedBytes - effectiveExisting.sizeBytes,
          );
          _schedulePersistIndex();
        }
        effectiveExisting = null;
      } else if (!request.forceRefresh && !effectiveExisting.isExpired) {
        _hitCount++;
        final int now = DateTime.now().millisecondsSinceEpoch;
        final String livePath = _ensureBlobUrl(
          key,
          existingBytes,
          effectiveExisting.mimeType ?? 'application/octet-stream',
        );
        final CacheEntry updated = CacheEntry(
          key: effectiveExisting.key,
          url: effectiveExisting.url,
          filePath: livePath,
          sizeBytes: effectiveExisting.sizeBytes,
          createdAtMs: effectiveExisting.createdAtMs,
          lastAccessedAtMs: now,
          expiresAtMs: effectiveExisting.expiresAtMs,
          hitCount: effectiveExisting.hitCount + 1,
          tag: request.tag ?? effectiveExisting.tag,
          mimeType: effectiveExisting.mimeType,
          eTag: effectiveExisting.eTag,
          lastModified: effectiveExisting.lastModified,
          checksum: effectiveExisting.checksum,
          checksumAlgorithm: effectiveExisting.checksumAlgorithm,
          pinned: request.pinned || effectiveExisting.pinned,
        );
        _index[key] = updated;
        _schedulePersistIndex();
        _progressController.add(
          CacheProgressEvent(
            key: key,
            url: request.url,
            state: CacheTransferState.cacheHit,
            bytesReceived: updated.sizeBytes,
            totalBytes: updated.sizeBytes,
            filePath: updated.filePath,
            completedChunks: 1,
            totalChunks: 1,
          ),
        );
        return CacheFetchResult(
          entry: updated,
          source: CacheResultSource.cacheHit,
          elapsedMs: DateTime.now().millisecondsSinceEpoch - startTime,
        );
      }
    }

    _missCount++;
    final WebDownloadControl control = WebDownloadControl();
    _activeControls[key] = control;

    final bool effectiveEnableChunked =
        request.enableChunkedDownload ?? _config.enableChunkedDownload;
    final bool effectiveEnableResumable =
        request.enableResumableDownload ?? _config.enableResumableDownload;
    final int configuredThreads =
        request.chunkDownloadThreads ?? _config.chunkDownloadThreads;
    final int effectiveThreads = math.max(
      1,
      math.min(configuredThreads, _config.maxTotalDownloadConnections),
    );
    final int effectiveChunkSize = math.max(
      64 * 1024,
      request.chunkSizeBytes ?? _config.chunkSizeBytes,
    );

    _progressController.add(
      CacheProgressEvent(
        key: key,
        url: request.url,
        state: CacheTransferState.started,
        bytesReceived: 0,
        totalBytes: -1,
      ),
    );

    bool hasRestartedAfterMutation = false;

    try {
      while (true) {
        try {
          return await _performDownloadAttempt(
            key: key,
            request: request,
            existing: effectiveExisting,
            control: control,
            startTime: startTime,
            enableChunked: effectiveEnableChunked,
            enableResumable: effectiveEnableResumable,
            threads: effectiveThreads,
            chunkSizeBytes: effectiveChunkSize,
          );
        } on WebRemoteMutationException {
          if (control.isStopped) {
            rethrow;
          }
          await _deletePartialData(key);
          if (hasRestartedAfterMutation) {
            throw PlatformException(
              code: 'REMOTE_FILE_MUTATED',
              message:
                  'Remote file changed repeatedly during chunked download for ${request.url}',
            );
          }
          control.failed = false;
          hasRestartedAfterMutation = true;
        }
      }
    } catch (error) {
      if (control.canceled) {
        if (control.deletePartialOnCancel) {
          await _deletePartialData(key);
        }
        _progressController.add(
          CacheProgressEvent(
            key: key,
            url: request.url,
            state: CacheTransferState.canceled,
            bytesReceived: 0,
            totalBytes: -1,
          ),
        );
        throw PlatformException(
          code: 'CANCELED',
          message: 'Download canceled for ${request.url}',
        );
      }
      if (control.paused) {
        final WebPartialMeta? partial = _partialIndex[key];
        _progressController.add(
          CacheProgressEvent(
            key: key,
            url: request.url,
            state: CacheTransferState.paused,
            bytesReceived: partial?.downloadedBytes ?? 0,
            totalBytes: partial?.totalBytes ?? -1,
            completedChunks: partial?.completedChunks ?? 0,
            totalChunks: partial?.chunks.length ?? 0,
            isChunked: (partial?.chunks.length ?? 0) > 1,
          ),
        );
        throw PlatformException(
          code: 'PAUSED',
          message: 'Download paused for ${request.url}',
        );
      }
      if (!effectiveEnableResumable) {
        await _deletePartialData(key);
      }
      final bool isChecksumMismatch =
          error is PlatformException && error.code == 'CHECKSUM_MISMATCH';
      if (!isChecksumMismatch &&
          request.fallbackToCacheOnError &&
          effectiveExisting != null) {
        final Uint8List? fallbackBytes = await _readBrowserCacheBytes(
          key,
          mimeType: effectiveExisting.mimeType,
        );
        if (fallbackBytes != null) {
          final String livePath = _ensureBlobUrl(
            key,
            fallbackBytes,
            effectiveExisting.mimeType ?? 'application/octet-stream',
          );
          final CacheEntry fallbackEntry = CacheEntry(
            key: effectiveExisting.key,
            url: effectiveExisting.url,
            filePath: livePath,
            sizeBytes: effectiveExisting.sizeBytes,
            createdAtMs: effectiveExisting.createdAtMs,
            lastAccessedAtMs: effectiveExisting.lastAccessedAtMs,
            expiresAtMs: effectiveExisting.expiresAtMs,
            hitCount: effectiveExisting.hitCount,
            tag: effectiveExisting.tag,
            mimeType: effectiveExisting.mimeType,
            eTag: effectiveExisting.eTag,
            lastModified: effectiveExisting.lastModified,
            checksum: effectiveExisting.checksum,
            checksumAlgorithm: effectiveExisting.checksumAlgorithm,
            pinned: effectiveExisting.pinned,
          );
          return CacheFetchResult(
            entry: fallbackEntry,
            source: CacheResultSource.staleCacheFallback,
            elapsedMs: DateTime.now().millisecondsSinceEpoch - startTime,
          );
        }
      }
      _progressController.add(
        CacheProgressEvent(
          key: key,
          url: request.url,
          state: CacheTransferState.failed,
          bytesReceived: 0,
          totalBytes: -1,
          errorMessage: error.toString(),
        ),
      );
      rethrow;
    } finally {
      if (identical(_activeControls[key], control)) {
        _activeControls.remove(key);
      }
    }
  }

  /// 执行单次下载尝试：优先从有效断点续传，否则发起首片 Range 探测并在不支持 Range 时回退单流拉取。
  ///
  /// Executes one download attempt: resumes from a valid checkpoint if present,
  /// otherwise issues a zero-extra-RTT first-chunk Range probe with single-stream fallback.
  ///
  /// 参数 / Parameters:
  /// - [key]: 规范化缓存键 / Canonical cache key.
  /// - [request]: 下载请求参数 / Download request parameters.
  /// - [existing]: 已有缓存条目（用于 304 条件重校验）/ Existing cache entry for conditional revalidation.
  /// - [control]: 取消与暂停控制句柄 / Cancellation and pause control handle.
  /// - [startTime]: 请求起始毫秒时间戳 / Request start timestamp in milliseconds.
  /// - [enableChunked]: 是否启用分片下载 / Whether chunked download is enabled.
  /// - [enableResumable]: 是否启用断点续传 / Whether resumable checkpoints are enabled.
  /// - [threads]: 分片并发数 / Effective worker concurrency.
  /// - [chunkSizeBytes]: 目标分片字节大小 / Target chunk size in bytes.
  ///
  /// 返回 / Returns:
  /// 解析后的 [CacheFetchResult] / Resolved [CacheFetchResult].
  Future<CacheFetchResult> _performDownloadAttempt({
    required String key,
    required CacheRequest request,
    required CacheEntry? existing,
    required WebDownloadControl control,
    required int startTime,
    required bool enableChunked,
    required bool enableResumable,
    required int threads,
    required int chunkSizeBytes,
  }) async {
    final String? host = Uri.tryParse(request.url)?.host;

    if (enableChunked && enableResumable) {
      final WebPartialMeta? saved = _partialIndex[key];
      final int now = DateTime.now().millisecondsSinceEpoch;
      final int ttlMs = _config.incompleteDownloadTtlSeconds * 1000;
      final bool notExpired =
          saved != null &&
          (saved.expiresAtMs <= 0 || now <= saved.expiresAtMs) &&
          (ttlMs < 0 || (now - saved.updatedAtMs) <= ttlMs);
      if (saved != null &&
          notExpired &&
          saved.url == request.url &&
          saved.totalBytes > 0 &&
          saved.chunks.isNotEmpty) {
        return _executeChunkedWorkers(
          key: key,
          request: request,
          meta: saved,
          control: control,
          startTime: startTime,
          threads: threads,
          isResumed: true,
        );
      }
    }

    if (!enableChunked ||
        (host != null && _hostsWithoutRangeSupport.contains(host))) {
      return _executeSingleStreamFetch(
        key: key,
        request: request,
        existing: existing,
        control: control,
        startTime: startTime,
      );
    }

    final Map<String, String> headersMap = <String, String>{
      ..._config.defaultHeaders,
      ...request.headers,
    };
    final bool hasUserRange = headersMap.keys.any(
      (k) => k.toLowerCase() == 'range',
    );
    if (!hasUserRange) {
      headersMap['Range'] = 'bytes=0-${_config.minChunkedDownloadBytes - 1}';
    }
    if (_config.respectHttpCacheHeaders && existing != null) {
      if (existing.eTag != null && existing.eTag!.isNotEmpty) {
        headersMap['If-None-Match'] = existing.eTag!;
      }
      if (existing.lastModified != null && existing.lastModified!.isNotEmpty) {
        headersMap['If-Modified-Since'] = existing.lastModified!;
      }
    }

    final bool acquired = await _connectionSemaphore.acquire(control);
    if (!acquired || control.isAborted) {
      if (acquired) {
        _connectionSemaphore.release();
      }
      throw StateError(control.canceled ? 'CANCELED' : 'PAUSED');
    }

    bool permitHeld = true;
    void releasePermit() {
      if (permitHeld) {
        permitHeld = false;
        _connectionSemaphore.release();
      }
    }

    final web.AbortController probeAbort = web.AbortController();
    control.controllers.add(probeAbort);

    web.Response response;
    try {
      response = await web.window
          .fetch(
            request.url.toJS,
            web.RequestInit(
              method: 'GET',
              headers: headersMap.jsify() as web.HeadersInit,
              signal: probeAbort.signal,
            ),
          )
          .toDart;
    } catch (_) {
      control.controllers.remove(probeAbort);
      releasePermit();
      if (control.isAborted) rethrow;
      final CacheFetchResult fallbackResult = await _executeSingleStreamFetch(
        key: key,
        request: request,
        existing: existing,
        control: control,
        startTime: startTime,
      );
      if (host != null && host.isNotEmpty) {
        _hostsWithoutRangeSupport.add(host);
      }
      return fallbackResult;
    }

    try {
      if (control.isAborted) {
        throw StateError(control.canceled ? 'CANCELED' : 'PAUSED');
      }
      final int status = response.status;
      if (status == 304 && existing != null) {
        return _handle304Revalidated(
          key: key,
          request: request,
          existing: existing,
          response: response,
          startTime: startTime,
        );
      }

      if (status == 416) {
        final String? cr = response.headers.get('content-range');
        if (WebHttpUtils.isZeroLengthRangeHeader(cr)) {
          return await _commitBytes(
            key: key,
            request: request,
            bytes: Uint8List(0),
            status: 200,
            mimeType:
                response.headers.get('content-type')?.split(';').first.trim() ??
                'application/octet-stream',
            eTag: response.headers.get('etag'),
            lastModified: response.headers.get('last-modified'),
            cacheControl: response.headers.get('cache-control'),
            startTime: startTime,
            usedChunked: false,
            resumedFromPartial: false,
            chunkCount: 1,
            threadsUsed: 1,
          );
        }
        control.controllers.remove(probeAbort);
        releasePermit();
        return await _executeSingleStreamFetch(
          key: key,
          request: request,
          existing: existing,
          control: control,
          startTime: startTime,
        );
      }

      if (status == 200) {
        final Uint8List bytes = (await response.arrayBuffer().toDart).toDart
            .asUint8List();
        if (control.isAborted) {
          throw StateError(control.canceled ? 'CANCELED' : 'PAUSED');
        }
        return await _commitBytes(
          key: key,
          request: request,
          bytes: bytes,
          status: 200,
          mimeType:
              response.headers.get('content-type')?.split(';').first.trim() ??
              'application/octet-stream',
          eTag: response.headers.get('etag'),
          lastModified: response.headers.get('last-modified'),
          cacheControl: response.headers.get('cache-control'),
          startTime: startTime,
          usedChunked: false,
          resumedFromPartial: false,
          chunkCount: 1,
          threadsUsed: 1,
        );
      }

      if (status == 206) {
        final ({int start, int end, int total})? parsed =
            WebHttpUtils.parseContentRange(
              response.headers.get('content-range'),
            );
        if (parsed == null || parsed.start != 0 || parsed.end >= parsed.total) {
          control.controllers.remove(probeAbort);
          releasePermit();
          return await _executeSingleStreamFetch(
            key: key,
            request: request,
            existing: existing,
            control: control,
            startTime: startTime,
          );
        }

        final Uint8List firstBytes = (await response.arrayBuffer().toDart)
            .toDart
            .asUint8List();
        if (control.isAborted) {
          throw StateError(control.canceled ? 'CANCELED' : 'PAUSED');
        }
        final int expectedFirstLen = parsed.end - parsed.start + 1;
        if (firstBytes.length != expectedFirstLen) {
          control.controllers.remove(probeAbort);
          releasePermit();
          return await _executeSingleStreamFetch(
            key: key,
            request: request,
            existing: existing,
            control: control,
            startTime: startTime,
          );
        }

        final String mimeType =
            response.headers.get('content-type')?.split(';').first.trim() ??
            'application/octet-stream';
        final String? eTag = response.headers.get('etag');
        final String? lastModified = response.headers.get('last-modified');
        final String? cacheControl = response.headers.get('cache-control');

        if (parsed.end + 1 >= parsed.total) {
          return await _commitBytes(
            key: key,
            request: request,
            bytes: firstBytes,
            status: 206,
            mimeType: mimeType,
            eTag: eTag,
            lastModified: lastModified,
            cacheControl: cacheControl,
            startTime: startTime,
            usedChunked: false,
            resumedFromPartial: false,
            chunkCount: 1,
            threadsUsed: 1,
          );
        }

        final int now = DateTime.now().millisecondsSinceEpoch;
        final List<WebChunkMeta> chunks = WebHttpUtils.planChunks(
          firstEnd: parsed.end,
          totalBytes: parsed.total,
          threads: threads,
          chunkSizeBytes: chunkSizeBytes,
        );
        await _putPartialChunkBytes(key, 0, firstBytes);
        final WebPartialMeta meta = WebPartialMeta(
          key: key,
          url: request.url,
          totalBytes: parsed.total,
          contentType: mimeType,
          eTag: eTag,
          lastModified: lastModified,
          cacheControl: cacheControl,
          updatedAtMs: now,
          expiresAtMs: now + _config.incompleteDownloadTtlSeconds * 1000,
          chunks: chunks,
        );
        _partialIndex[key] = meta;
        _flushPartialIndexToStorage();

        control.controllers.remove(probeAbort);
        releasePermit();

        return await _executeChunkedWorkers(
          key: key,
          request: request,
          meta: meta,
          control: control,
          startTime: startTime,
          threads: threads,
          isResumed: false,
        );
      }

      throw PlatformException(
        code: 'HTTP_ERROR',
        message: 'HTTP request failed with status $status for ${request.url}',
        details: status,
      );
    } finally {
      control.controllers.remove(probeAbort);
      releasePermit();
    }
  }

  /// 启动并发分片工作协程下载所有未完成分片，并在全部完成后按序组装提交至浏览器缓存。
  ///
  /// Runs concurrent chunk workers for all pending chunks, persists checkpoint
  /// progress, and assembles/commits the complete file once all chunks finish.
  ///
  /// 参数 / Parameters:
  /// - [key]: 规范化缓存键 / Canonical cache key.
  /// - [request]: 下载请求参数 / Download request parameters.
  /// - [meta]: 当前分片断点元数据 / Active partial download metadata.
  /// - [control]: 取消与暂停控制句柄 / Cancellation and pause control handle.
  /// - [startTime]: 请求起始毫秒时间戳 / Request start timestamp in milliseconds.
  /// - [threads]: 最大并发工作协程数 / Maximum concurrent worker count.
  /// - [isResumed]: 是否从既有断点恢复 / Whether this execution resumed from a saved checkpoint.
  ///
  /// 返回 / Returns:
  /// 解析后的 [CacheFetchResult] / Resolved [CacheFetchResult].
  Future<CacheFetchResult> _executeChunkedWorkers({
    required String key,
    required CacheRequest request,
    required WebPartialMeta meta,
    required WebDownloadControl control,
    required int startTime,
    required int threads,
    required bool isResumed,
  }) async {
    final List<WebChunkMeta> pending = meta.chunks
        .where((c) => !c.completed)
        .toList();
    int bytesReceived = meta.downloadedBytes;
    int completedCount = meta.completedChunks;
    final int totalChunks = meta.chunks.length;
    final WebSpeedTracker speedTracker = WebSpeedTracker(bytesReceived);
    int lastProgressMs = 0;
    int activeWorkers = 0;
    int peakWorkers = 1;
    Object? fatalError;

    void emitProgress({bool force = false}) {
      final int now = DateTime.now().millisecondsSinceEpoch;
      if (!force && now - lastProgressMs < 50) return;
      lastProgressMs = now;
      _progressController.add(
        CacheProgressEvent(
          key: key,
          url: request.url,
          state: CacheTransferState.inProgress,
          bytesReceived: bytesReceived,
          totalBytes: meta.totalBytes,
          speedBytesPerSecond: speedTracker.sample(bytesReceived),
          activeThreads: activeWorkers,
          completedChunks: completedCount,
          totalChunks: totalChunks,
          isChunked: totalChunks > 1,
          isResumed: isResumed,
        ),
      );
    }

    emitProgress(force: true);

    int cursor = 0;
    final int workerCount = math.max(
      1,
      math.min(threads, math.max(1, pending.length)),
    );

    Future<void> worker() async {
      while (!control.isAborted && fatalError == null) {
        if (cursor >= pending.length) return;
        final WebChunkMeta chunk = pending[cursor++];
        activeWorkers++;
        if (activeWorkers > peakWorkers) peakWorkers = activeWorkers;
        try {
          await _fetchSingleChunkWithRetry(
            key: key,
            request: request,
            meta: meta,
            chunk: chunk,
            control: control,
          );
          if (!control.isAborted && fatalError == null) {
            chunk.completed = true;
            bytesReceived += chunk.length;
            completedCount++;
            final int now = DateTime.now().millisecondsSinceEpoch;
            meta.updatedAtMs = now;
            meta.expiresAtMs =
                now + _config.incompleteDownloadTtlSeconds * 1000;
            _flushPartialIndexToStorage();
            emitProgress();
          }
        } catch (err) {
          fatalError ??= err;
          control.markFailed();
          return;
        } finally {
          activeWorkers = math.max(0, activeWorkers - 1);
        }
      }
    }

    if (pending.isNotEmpty) {
      await Future.wait<void>(
        List<Future<void>>.generate(workerCount, (_) => worker()),
      );
    }

    if (control.isStopped) {
      throw StateError(control.canceled ? 'CANCELED' : 'PAUSED');
    }
    if (fatalError != null) {
      throw fatalError!;
    }

    final Uint8List assembled = Uint8List(meta.totalBytes);
    int offset = 0;
    for (final WebChunkMeta chunk in meta.chunks) {
      final Uint8List? part = await _readPartialChunkBytes(key, chunk.index);
      if (part == null || part.length != chunk.length) {
        throw const WebRemoteMutationException(
          'Missing or truncated chunk part',
        );
      }
      assembled.setRange(offset, offset + part.length, part);
      offset += part.length;
    }

    await _deletePartialData(key);
    return _commitBytes(
      key: key,
      request: request,
      bytes: assembled,
      status: 206,
      mimeType: meta.contentType,
      eTag: meta.eTag,
      lastModified: meta.lastModified,
      cacheControl: meta.cacheControl,
      startTime: startTime,
      usedChunked: totalChunks > 1,
      resumedFromPartial: isResumed,
      chunkCount: totalChunks,
      threadsUsed: peakWorkers,
    );
  }

  /// 拉取单个 Range 分片并执行强 ETag/`If-Range` 变更校验与指数退避重试。
  ///
  /// Fetches a single byte-range chunk with `If-Range` / strong-ETag mutation checks
  /// and exponential backoff retries on recoverable errors.
  ///
  /// 参数 / Parameters:
  /// - [key]: 规范化缓存键 / Canonical cache key.
  /// - [request]: 下载请求参数 / Download request parameters.
  /// - [meta]: 当前分片断点元数据 / Active partial download metadata.
  /// - [chunk]: 目标分片描述符 / Target chunk descriptor.
  /// - [control]: 取消与暂停控制句柄 / Cancellation and pause control handle.
  Future<void> _fetchSingleChunkWithRetry({
    required String key,
    required CacheRequest request,
    required WebPartialMeta meta,
    required WebChunkMeta chunk,
    required WebDownloadControl control,
  }) async {
    int attempt = 0;
    while (true) {
      if (control.isAborted) return;
      final bool acquired = await _connectionSemaphore.acquire(control);
      if (!acquired || control.isAborted) {
        if (acquired) {
          _connectionSemaphore.release();
        }
        return;
      }

      bool permitHeld = true;
      void releasePermit() {
        if (permitHeld) {
          permitHeld = false;
          _connectionSemaphore.release();
        }
      }

      final web.AbortController abort = web.AbortController();
      control.controllers.add(abort);
      try {
        final Map<String, String> headers = <String, String>{
          ..._config.defaultHeaders,
          ...request.headers,
          'Range': 'bytes=${chunk.start}-${chunk.end}',
        };
        if (WebHttpUtils.isStrongETag(meta.eTag)) {
          headers['If-Range'] = meta.eTag!;
        } else if (meta.lastModified != null && meta.lastModified!.isNotEmpty) {
          headers['If-Range'] = meta.lastModified!;
        }

        final web.Response response = await web.window
            .fetch(
              request.url.toJS,
              web.RequestInit(
                method: 'GET',
                headers: headers.jsify() as web.HeadersInit,
                signal: abort.signal,
              ),
            )
            .toDart;
        if (control.isAborted) return;
        final int status = response.status;

        if (status == 200 || status == 412 || status == 416) {
          throw WebRemoteMutationException('Chunk ${chunk.index} got $status');
        }
        if (status == 206) {
          final ({int start, int end, int total})? parsed =
              WebHttpUtils.parseContentRange(
                response.headers.get('content-range'),
              );
          if (parsed == null ||
              parsed.start != chunk.start ||
              parsed.end >= parsed.total ||
              parsed.total != meta.totalBytes) {
            throw const WebRemoteMutationException(
              'Content-Range mismatch or total byte length changed',
            );
          }
          final String? respETag = response.headers.get('etag');
          if (meta.eTag != null &&
              meta.eTag!.isNotEmpty &&
              respETag != null &&
              respETag.isNotEmpty &&
              respETag != meta.eTag) {
            throw const WebRemoteMutationException('ETag changed');
          }
          final String? respLastModified = response.headers.get(
            'last-modified',
          );
          if (meta.lastModified != null &&
              meta.lastModified!.isNotEmpty &&
              respLastModified != null &&
              respLastModified.isNotEmpty &&
              respLastModified != meta.lastModified) {
            throw const WebRemoteMutationException('Last-Modified changed');
          }
          final Uint8List bytes = (await response.arrayBuffer().toDart).toDart
              .asUint8List();
          if (control.isAborted) return;
          if (bytes.length != chunk.length) {
            throw PlatformException(
              code: 'CHUNK_INCOMPLETE',
              message:
                  'Chunk ${chunk.index} expected ${chunk.length} bytes, got ${bytes.length}',
            );
          }
          await _putPartialChunkBytes(key, chunk.index, bytes);
          return;
        }

        if (WebHttpUtils.isRecoverableHttpStatus(status) &&
            attempt < _config.maxChunkRetries) {
          final int delay = math.min(
            10000,
            _config.chunkRetryDelayMs * (1 << attempt),
          );
          attempt++;
          control.controllers.remove(abort);
          releasePermit();
          await WebHttpUtils.sleepInterruptible(delay, control);
          continue;
        }

        throw PlatformException(
          code: 'HTTP_ERROR',
          message:
              'Chunk ${chunk.index} failed with status $status for ${request.url}',
          details: status,
        );
      } on WebRemoteMutationException {
        rethrow;
      } on PlatformException catch (pe) {
        if (pe.code == 'HTTP_ERROR') {
          rethrow;
        }
        if (control.isAborted) rethrow;
        if (attempt < _config.maxChunkRetries) {
          final int delay = math.min(
            10000,
            _config.chunkRetryDelayMs * (1 << attempt),
          );
          attempt++;
          control.controllers.remove(abort);
          releasePermit();
          await WebHttpUtils.sleepInterruptible(delay, control);
          continue;
        }
        rethrow;
      } catch (_) {
        if (control.isAborted) rethrow;
        if (attempt < _config.maxChunkRetries) {
          final int delay = math.min(
            10000,
            _config.chunkRetryDelayMs * (1 << attempt),
          );
          attempt++;
          control.controllers.remove(abort);
          releasePermit();
          await WebHttpUtils.sleepInterruptible(delay, control);
          continue;
        }
        rethrow;
      } finally {
        control.controllers.remove(abort);
        releasePermit();
      }
    }
  }

  /// 执行单连接整包 `fetch()` 下载（支持 HTTP 304 条件重校验）。
  ///
  /// Performs a single-stream `fetch()` download with optional HTTP 304 revalidation.
  ///
  /// 参数 / Parameters:
  /// - [key]: 规范化缓存键 / Canonical cache key.
  /// - [request]: 下载请求参数 / Download request parameters.
  /// - [existing]: 已有缓存条目 / Existing cache entry if present.
  /// - [control]: 取消与暂停控制句柄 / Cancellation and pause control handle.
  /// - [startTime]: 请求起始毫秒时间戳 / Request start timestamp in milliseconds.
  ///
  /// 返回 / Returns:
  /// 解析后的 [CacheFetchResult] / Resolved [CacheFetchResult].
  Future<CacheFetchResult> _executeSingleStreamFetch({
    required String key,
    required CacheRequest request,
    required CacheEntry? existing,
    required WebDownloadControl control,
    required int startTime,
  }) async {
    final bool acquired = await _connectionSemaphore.acquire(control);
    if (!acquired || control.isAborted) {
      if (acquired) {
        _connectionSemaphore.release();
      }
      throw StateError(control.canceled ? 'CANCELED' : 'PAUSED');
    }

    bool permitHeld = true;
    void releasePermit() {
      if (permitHeld) {
        permitHeld = false;
        _connectionSemaphore.release();
      }
    }

    final web.AbortController abort = web.AbortController();
    control.controllers.add(abort);
    try {
      final Map<String, String> headersMap = <String, String>{
        ..._config.defaultHeaders,
        ...request.headers,
      };
      if (_config.respectHttpCacheHeaders && existing != null) {
        if (existing.eTag != null && existing.eTag!.isNotEmpty) {
          headersMap['If-None-Match'] = existing.eTag!;
        }
        if (existing.lastModified != null &&
            existing.lastModified!.isNotEmpty) {
          headersMap['If-Modified-Since'] = existing.lastModified!;
        }
      }

      final web.Response response = await web.window
          .fetch(
            request.url.toJS,
            web.RequestInit(
              method: 'GET',
              headers: headersMap.jsify() as web.HeadersInit,
              signal: abort.signal,
            ),
          )
          .toDart;
      if (control.isAborted) {
        throw StateError(control.canceled ? 'CANCELED' : 'PAUSED');
      }
      final int status = response.status;

      if (status == 304 && existing != null) {
        return _handle304Revalidated(
          key: key,
          request: request,
          existing: existing,
          response: response,
          startTime: startTime,
        );
      }

      if (status < 200 || status >= 300) {
        throw PlatformException(
          code: 'HTTP_ERROR',
          message: 'HTTP request failed with status $status for ${request.url}',
          details: status,
        );
      }

      final Uint8List bytes = (await response.arrayBuffer().toDart).toDart
          .asUint8List();
      if (control.isAborted) {
        throw StateError(control.canceled ? 'CANCELED' : 'PAUSED');
      }
      _progressController.add(
        CacheProgressEvent(
          key: key,
          url: request.url,
          state: CacheTransferState.inProgress,
          bytesReceived: bytes.length,
          totalBytes: bytes.length,
          activeThreads: 1,
          completedChunks: 1,
          totalChunks: 1,
        ),
      );

      return await _commitBytes(
        key: key,
        request: request,
        bytes: bytes,
        status: status,
        mimeType:
            response.headers.get('content-type')?.split(';').first.trim() ??
            'application/octet-stream',
        eTag: response.headers.get('etag'),
        lastModified: response.headers.get('last-modified'),
        cacheControl: response.headers.get('cache-control'),
        startTime: startTime,
        usedChunked: false,
        resumedFromPartial: false,
        chunkCount: 1,
        threadsUsed: 1,
      );
    } finally {
      control.controllers.remove(abort);
      releasePermit();
    }
  }

  /// 处理 HTTP 304 Not Modified 响应，刷新本地缓存条目的过期时间与校验头。
  ///
  /// Handles an HTTP 304 Not Modified response by extending TTL and updating validators.
  ///
  /// 参数 / Parameters:
  /// - [key]: 规范化缓存键 / Canonical cache key.
  /// - [request]: 下载请求参数 / Download request parameters.
  /// - [existing]: 原有缓存条目 / Existing cached entry.
  /// - [response]: 浏览器 304 响应对象 / Browser 304 [web.Response].
  /// - [startTime]: 请求起始毫秒时间戳 / Request start timestamp in milliseconds.
  ///
  /// 返回 / Returns:
  /// 标记为 [CacheResultSource.revalidated] 的结果 / Revalidated [CacheFetchResult].
  CacheFetchResult _handle304Revalidated({
    required String key,
    required CacheRequest request,
    required CacheEntry existing,
    required web.Response response,
    required int startTime,
  }) {
    final int now = DateTime.now().millisecondsSinceEpoch;
    final int ttlSec = WebCacheControlUtils.resolveTtlSeconds(
      requestTtlSeconds: request.ttlSeconds,
      defaultTtlSeconds: _config.defaultTtlSeconds,
      respectHttpCacheHeaders: _config.respectHttpCacheHeaders,
      cacheControl: response.headers.get('cache-control'),
    );
    final Uint8List? cachedBytes = _memoryBlobs[key];
    final String livePath = cachedBytes != null
        ? _ensureBlobUrl(
            key,
            cachedBytes,
            existing.mimeType ?? 'application/octet-stream',
          )
        : (_blobUrls[key] ?? _logicalFilePath(key));
    final CacheEntry refreshed = CacheEntry(
      key: existing.key,
      url: existing.url,
      filePath: livePath,
      sizeBytes: existing.sizeBytes,
      createdAtMs: existing.createdAtMs,
      lastAccessedAtMs: now,
      expiresAtMs: now + ttlSec * 1000,
      hitCount: existing.hitCount + 1,
      tag: request.tag ?? existing.tag,
      mimeType: existing.mimeType,
      eTag: response.headers.get('etag') ?? existing.eTag,
      lastModified:
          response.headers.get('last-modified') ?? existing.lastModified,
      checksum: existing.checksum,
      checksumAlgorithm: existing.checksumAlgorithm,
      pinned: request.pinned || existing.pinned,
    );
    _index[key] = refreshed;
    _schedulePersistIndex();
    _progressController.add(
      CacheProgressEvent(
        key: key,
        url: request.url,
        state: CacheTransferState.cacheHit,
        bytesReceived: refreshed.sizeBytes,
        totalBytes: refreshed.sizeBytes,
        filePath: refreshed.filePath,
        completedChunks: 1,
        totalChunks: 1,
      ),
    );
    return CacheFetchResult(
      entry: refreshed,
      source: CacheResultSource.revalidated,
      httpStatusCode: 304,
      elapsedMs: DateTime.now().millisecondsSinceEpoch - startTime,
    );
  }

  /// 校验完整性摘要、解析 `Cache-Control` TTL、将字节提交至 `CacheStorage` 并触发配额裁剪与完成事件。
  ///
  /// Verifies optional checksums, resolves `Cache-Control` TTL, commits bytes to
  /// `CacheStorage`, enforces cache quotas, and emits the completion progress event.
  ///
  /// 参数 / Parameters:
  /// - [key]: 规范化缓存键 / Canonical cache key.
  /// - [request]: 下载请求参数 / Download request parameters.
  /// - [bytes]: 完整文件字节 / Complete file bytes.
  /// - [status]: HTTP 状态码 / HTTP status code.
  /// - [mimeType]: 文件 MIME 类型 / File MIME type.
  /// - [eTag]: 响应 ETag 头 / Response ETag header.
  /// - [lastModified]: 响应 Last-Modified 头 / Response Last-Modified header.
  /// - [cacheControl]: 响应 Cache-Control 头 / Response Cache-Control header.
  /// - [startTime]: 请求起始毫秒时间戳 / Request start timestamp in milliseconds.
  /// - [usedChunked]: 是否经过多线程分片下载 / Whether chunked download was used.
  /// - [resumedFromPartial]: 是否从断点续传恢复 / Whether download resumed from partial data.
  /// - [chunkCount]: 实际分片总数 / Total number of chunks.
  /// - [threadsUsed]: 峰值并发工作数 / Peak concurrent worker count.
  ///
  /// 返回 / Returns:
  /// 包含新条目与统计信息的 [CacheFetchResult] / Committed [CacheFetchResult].
  Future<CacheFetchResult> _commitBytes({
    required String key,
    required CacheRequest request,
    required Uint8List bytes,
    required int status,
    required String mimeType,
    required String? eTag,
    required String? lastModified,
    required String? cacheControl,
    required int startTime,
    required bool usedChunked,
    required bool resumedFromPartial,
    required int chunkCount,
    required int threadsUsed,
  }) async {
    String? computedChecksum;
    if (request.checksumAlgorithm != CacheChecksumAlgorithm.none) {
      computedChecksum = request.checksumAlgorithm == CacheChecksumAlgorithm.md5
          ? CacheHashUtils.md5Hex(bytes)
          : CacheHashUtils.sha256Hex(bytes);
      if (request.expectedChecksum != null &&
          request.expectedChecksum!.isNotEmpty &&
          computedChecksum.toLowerCase() !=
              request.expectedChecksum!.trim().toLowerCase()) {
        throw PlatformException(
          code: 'CHECKSUM_MISMATCH',
          message:
              'Checksum mismatch for ${request.url}: expected ${request.expectedChecksum}, got $computedChecksum',
        );
      }
    }

    final int ttlSeconds = WebCacheControlUtils.resolveTtlSeconds(
      requestTtlSeconds: request.ttlSeconds,
      defaultTtlSeconds: _config.defaultTtlSeconds,
      respectHttpCacheHeaders: _config.respectHttpCacheHeaders,
      cacheControl: cacheControl,
    );

    await _putBrowserCacheBytes(key, bytes, mimeType);
    final int now = DateTime.now().millisecondsSinceEpoch;
    final CacheEntry entry = CacheEntry(
      key: key,
      url: request.url,
      filePath: _blobUrls[key] ?? _logicalFilePath(key),
      sizeBytes: bytes.length,
      createdAtMs: now,
      lastAccessedAtMs: now,
      expiresAtMs: now + ttlSeconds * 1000,
      hitCount: 1,
      tag: request.tag,
      mimeType: mimeType,
      eTag: eTag,
      lastModified: lastModified,
      checksum: computedChecksum,
      checksumAlgorithm: request.checksumAlgorithm,
      pinned: request.pinned,
    );

    final CacheEntry? previous = _index[key];
    if (previous != null) {
      _totalCachedBytes -= previous.sizeBytes;
    }
    _index[key] = entry;
    _totalCachedBytes += entry.sizeBytes;

    if (_config.autoTrimOnWrite) {
      await _enforceQuota(protectedKey: key);
    }
    _schedulePersistIndex();

    _progressController.add(
      CacheProgressEvent(
        key: key,
        url: request.url,
        state: CacheTransferState.completed,
        bytesReceived: bytes.length,
        totalBytes: bytes.length,
        filePath: entry.filePath,
        completedChunks: chunkCount,
        totalChunks: chunkCount,
        isChunked: usedChunked,
        isResumed: resumedFromPartial,
      ),
    );

    return CacheFetchResult(
      entry: entry,
      source: CacheResultSource.networkDownload,
      httpStatusCode: status,
      elapsedMs: DateTime.now().millisecondsSinceEpoch - startTime,
      usedChunkedDownload: usedChunked,
      resumedFromPartial: resumedFromPartial,
      chunkCount: chunkCount,
      threadsUsed: threadsUsed,
    );
  }

  /// 按 `maxConcurrentDownloads` 并发批量预取多个网络文件。
  ///
  /// Batch prefetches multiple remote files respecting `maxConcurrentDownloads`.
  ///
  /// 参数 / Parameters:
  /// - [requests]: 待预取的请求列表 / List of requests to prefetch.
  ///
  /// 返回 / Returns:
  /// 成功缓存的条目列表 / List of successfully cached [CacheEntry] objects.
  @override
  Future<List<CacheEntry>> prefetchAll(List<CacheRequest> requests) async {
    if (requests.isEmpty) {
      return const <CacheEntry>[];
    }
    final int configured = _config.maxConcurrentDownloads;
    final int limit = configured < 1 ? 1 : configured;
    final int workers = requests.length < limit ? requests.length : limit;
    final List<CacheEntry?> slots = List<CacheEntry?>.filled(
      requests.length,
      null,
    );
    int cursor = 0;
    Future<void> worker() async {
      while (true) {
        final int index = cursor;
        cursor += 1;
        if (index >= requests.length) {
          return;
        }
        try {
          final CacheFetchResult result = await downloadFile(requests[index]);
          slots[index] = result.entry;
        } catch (_) {}
      }
    }

    await Future.wait<void>(
      List<Future<void>>.generate(workers, (_) => worker()),
    );
    return slots.whereType<CacheEntry>().toList(growable: false);
  }

  /// 暂停进行中的下载任务并保留已落盘的分片断点。
  ///
  /// Pauses an active download task while preserving persisted chunk checkpoints.
  ///
  /// 参数 / Parameters:
  /// - [keyOrUrl]: 缓存键或原始 URL / Cache key or original URL.
  ///
  /// 返回 / Returns:
  /// 若找到活跃任务并触发暂停返回 `true`，否则返回 `false` / `true` if paused.
  @override
  Future<bool> pauseDownload(String keyOrUrl) async {
    _ensureInitialized();
    final String key = _resolveKey(keyOrUrl);
    final WebDownloadControl? control =
        _activeControls[key] ?? _activeControls[keyOrUrl];
    if (control == null || control.canceled) {
      return false;
    }
    control.paused = true;
    control.abortAll();
    return true;
  }

  /// 取消进行中的下载任务，并根据 [deletePartial] 决定是否清理临时断点。
  ///
  /// Cancels an active download task and optionally deletes partial checkpoints.
  ///
  /// 参数 / Parameters:
  /// - [keyOrUrl]: 缓存键或原始 URL / Cache key or original URL.
  /// - [deletePartial]: 是否删除未完成断点数据 / Whether to delete partial checkpoint data.
  ///
  /// 返回 / Returns:
  /// 若找到活跃任务并取消返回 `true`，否则返回 `false` / `true` if an active task was canceled.
  @override
  Future<bool> cancelDownload(
    String keyOrUrl, {
    bool deletePartial = true,
  }) async {
    _ensureInitialized();
    final String key = _resolveKey(keyOrUrl);
    final WebDownloadControl? control =
        _activeControls[key] ?? _activeControls[keyOrUrl];
    if (control != null) {
      control.canceled = true;
      control.paused = false;
      control.deletePartialOnCancel = deletePartial;
      control.abortAll();
      return true;
    }
    if (deletePartial && _partialIndex.containsKey(key)) {
      await _deletePartialData(key);
    }
    return false;
  }

  /// 列出所有未过期的未完成断点下载记录（按更新时间倒序）。
  ///
  /// Lists all non-expired incomplete download checkpoints sorted by `updatedAtMs` descending.
  ///
  /// 返回 / Returns:
  /// 未完成下载记录列表 / List of [CacheIncompleteDownload] records.
  @override
  Future<List<CacheIncompleteDownload>> listIncompleteDownloads() async {
    _ensureInitialized();
    await _purgeExpiredPartials();
    final List<CacheIncompleteDownload> list = _partialIndex.values
        .map((m) => m.toPublic())
        .toList();
    list.sort((a, b) => b.updatedAtMs.compareTo(a.updatedAtMs));
    return list;
  }

  /// 清理所有非进行中的未完成断点数据。
  ///
  /// Clears all non-active incomplete download checkpoints and chunk storage.
  ///
  /// 返回 / Returns:
  /// 已清理的断点条目数量 / Number of removed incomplete checkpoints.
  @override
  Future<int> clearIncompleteDownloads() async {
    _ensureInitialized();
    final List<String> removable = _partialIndex.keys
        .where(
          (k) =>
              !_activeControls.containsKey(k) &&
              !_inFlightRequests.containsKey(k),
        )
        .toList();
    for (final String key in removable) {
      if (!_activeControls.containsKey(key) &&
          !_inFlightRequests.containsKey(key)) {
        await _deletePartialData(key);
      }
    }
    return removable.length;
  }

  /// 离线查询缓存条目元数据而不触发网络请求，并按需刷新会话级 `blob:` URL。
  ///
  /// Queries cached entry metadata offline without issuing network requests,
  /// verifying backing bytes and ensuring a live session `blob:` URL.
  ///
  /// 参数 / Parameters:
  /// - [keyOrUrl]: 缓存键或原始 URL / Cache key or original URL.
  /// - [ignoreExpired]: 是否忽略已过期条目 / Whether to ignore expired entries.
  ///
  /// 返回 / Returns:
  /// 命中时返回 [CacheEntry]，否则返回 `null` / Matching [CacheEntry] or `null`.
  @override
  Future<CacheEntry?> getFileFromCache(
    String keyOrUrl, {
    bool ignoreExpired = true,
  }) async {
    _ensureInitialized();
    final String key = _resolveKey(keyOrUrl);
    final CacheEntry? entry = _index[key];
    if (entry == null) {
      _missCount++;
      return null;
    }
    if (ignoreExpired && entry.isExpired) {
      _missCount++;
      return null;
    }
    final Uint8List? bytes = await _readBrowserCacheBytes(
      key,
      mimeType: entry.mimeType,
    );
    if (bytes == null) {
      if (identical(_index[key], entry)) {
        _index.remove(key);
        _totalCachedBytes = math.max(0, _totalCachedBytes - entry.sizeBytes);
        _schedulePersistIndex();
      }
      _missCount++;
      return null;
    }
    final int now = DateTime.now().millisecondsSinceEpoch;
    final String livePath = _ensureBlobUrl(
      key,
      bytes,
      entry.mimeType ?? 'application/octet-stream',
    );
    final CacheEntry updated = CacheEntry(
      key: entry.key,
      url: entry.url,
      filePath: livePath,
      sizeBytes: entry.sizeBytes,
      createdAtMs: entry.createdAtMs,
      lastAccessedAtMs: now,
      expiresAtMs: entry.expiresAtMs,
      hitCount: entry.hitCount + 1,
      tag: entry.tag,
      mimeType: entry.mimeType,
      eTag: entry.eTag,
      lastModified: entry.lastModified,
      checksum: entry.checksum,
      checksumAlgorithm: entry.checksumAlgorithm,
      pinned: entry.pinned,
    );
    _index[key] = updated;
    _hitCount++;
    _schedulePersistIndex();
    return updated;
  }

  /// 读取已缓存文件的原始字节数据。
  ///
  /// Reads raw cached bytes for [keyOrUrl] from memory or `CacheStorage`.
  ///
  /// 参数 / Parameters:
  /// - [keyOrUrl]: 缓存键或原始 URL / Cache key or original URL.
  /// - [ignoreExpired]: 是否忽略已过期条目 / Whether to ignore expired entries.
  ///
  /// 返回 / Returns:
  /// 命中时返回 [Uint8List]，否则返回 `null` / Cached bytes or `null`.
  @override
  Future<Uint8List?> readCacheBytes(
    String keyOrUrl, {
    bool ignoreExpired = true,
  }) async {
    final CacheEntry? entry = await getFileFromCache(
      keyOrUrl,
      ignoreExpired: ignoreExpired,
    );
    if (entry == null) return null;
    return _readBrowserCacheBytes(entry.key, mimeType: entry.mimeType);
  }

  /// 检查指定键或 URL 是否存在于缓存中。
  ///
  /// Checks whether [keyOrUrl] exists in the cache index.
  ///
  /// 参数 / Parameters:
  /// - [keyOrUrl]: 缓存键或原始 URL / Cache key or original URL.
  /// - [ignoreExpired]: 是否忽略已过期条目 / Whether to treat expired entries as absent.
  ///
  /// 返回 / Returns:
  /// 存在且有效时返回 `true` / `true` if present and valid.
  @override
  Future<bool> containsKey(String keyOrUrl, {bool ignoreExpired = true}) async {
    _ensureInitialized();
    final String key = _resolveKey(keyOrUrl);
    final CacheEntry? entry = _index[key];
    if (entry == null) return false;
    if (ignoreExpired && entry.isExpired) return false;
    return true;
  }

  /// 将内存字节直接写入浏览器受管缓存。
  ///
  /// Stores in-memory [bytes] directly into the managed browser cache.
  ///
  /// 参数 / Parameters:
  /// - [key]: 唯一缓存键 / Unique cache key.
  /// - [bytes]: 文件字节数据 / Raw file bytes.
  /// - [url]: 可选关联 URL / Optional source URL.
  /// - [fileExtension]: 可选文件扩展名 / Optional file extension.
  /// - [mimeType]: 可选 MIME 类型 / Optional MIME type.
  /// - [tag]: 可选分组标签 / Optional category tag.
  /// - [ttlSeconds]: 可选自定义 TTL（秒）/ Optional custom TTL in seconds.
  /// - [pinned]: 是否置顶保护 / Whether to pin the entry.
  ///
  /// 返回 / Returns:
  /// 写入后的 [CacheEntry] / Stored [CacheEntry].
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
    _ensureInitialized();
    final String resolvedMime = mimeType ?? 'application/octet-stream';
    await _putBrowserCacheBytes(key, bytes, resolvedMime);
    final int now = DateTime.now().millisecondsSinceEpoch;
    final int ttl = ttlSeconds ?? _config.defaultTtlSeconds;
    final String checksum = CacheHashUtils.sha256Hex(bytes);

    final CacheEntry entry = CacheEntry(
      key: key,
      url: url ?? 'local://$key',
      filePath: _blobUrls[key] ?? _logicalFilePath(key),
      sizeBytes: bytes.length,
      createdAtMs: now,
      lastAccessedAtMs: now,
      expiresAtMs: now + ttl * 1000,
      hitCount: 1,
      tag: tag,
      mimeType: resolvedMime,
      checksum: checksum,
      checksumAlgorithm: CacheChecksumAlgorithm.sha256,
      pinned: pinned,
    );
    final CacheEntry? previous = _index[key];
    if (previous != null) {
      _totalCachedBytes -= previous.sizeBytes;
    }
    _index[key] = entry;
    _totalCachedBytes += entry.sizeBytes;

    if (_config.autoTrimOnWrite) {
      await _enforceQuota(protectedKey: key);
    }
    _schedulePersistIndex();
    return entry;
  }

  /// 从指定 Web URI 读取字节并写入受管缓存（校验 HTTP 2xx 状态码）。
  ///
  /// Fetches bytes from [sourceFilePath], verifies an HTTP 2xx status, and stores
  /// them into the managed cache.
  ///
  /// 参数 / Parameters:
  /// - [key]: 唯一缓存键 / Unique cache key.
  /// - [sourceFilePath]: 源文件 URI 或 Blob URL / Source URI or Blob URL.
  /// - [url]: 可选关联 URL / Optional source URL.
  /// - [fileExtension]: 可选文件扩展名 / Optional file extension.
  /// - [mimeType]: 可选 MIME 类型 / Optional MIME type.
  /// - [tag]: 可选分组标签 / Optional category tag.
  /// - [ttlSeconds]: 可选自定义 TTL（秒）/ Optional custom TTL in seconds.
  /// - [pinned]: 是否置顶保护 / Whether to pin the entry.
  ///
  /// 返回 / Returns:
  /// 写入后的 [CacheEntry] / Stored [CacheEntry].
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
    final web.Response response = await web.window
        .fetch(sourceFilePath.toJS)
        .toDart;
    final int status = response.status;
    if (status < 200 || status >= 300) {
      throw PlatformException(
        code: 'HTTP_ERROR',
        message: 'Failed to fetch $sourceFilePath: HTTP $status',
        details: status,
      );
    }
    final JSArrayBuffer buffer = await response.arrayBuffer().toDart;
    final Uint8List bytes = buffer.toDart.asUint8List();
    return putBytes(
      key: key,
      bytes: bytes,
      url: url ?? sourceFilePath,
      fileExtension: fileExtension,
      mimeType: mimeType,
      tag: tag,
      ttlSeconds: ttlSeconds,
      pinned: pinned,
    );
  }

  /// 更新指定缓存条目的置顶保护状态。
  ///
  /// Updates the pinned status of [keyOrUrl].
  ///
  /// 参数 / Parameters:
  /// - [keyOrUrl]: 缓存键或原始 URL / Cache key or original URL.
  /// - [pinned]: 目标置顶状态 / Target pinned state.
  ///
  /// 返回 / Returns:
  /// 若条目存在并更新成功返回 `true` / `true` if updated.
  @override
  Future<bool> setPinned(String keyOrUrl, {required bool pinned}) async {
    _ensureInitialized();
    final String key = _resolveKey(keyOrUrl);
    final CacheEntry? existing = _index[key];
    if (existing == null) return false;
    _index[key] = CacheEntry(
      key: existing.key,
      url: existing.url,
      filePath: existing.filePath,
      sizeBytes: existing.sizeBytes,
      createdAtMs: existing.createdAtMs,
      lastAccessedAtMs: existing.lastAccessedAtMs,
      expiresAtMs: existing.expiresAtMs,
      hitCount: existing.hitCount,
      tag: existing.tag,
      mimeType: existing.mimeType,
      eTag: existing.eTag,
      lastModified: existing.lastModified,
      checksum: existing.checksum,
      checksumAlgorithm: existing.checksumAlgorithm,
      pinned: pinned,
    );
    _schedulePersistIndex();
    return true;
  }

  /// 从缓存中移除单个条目及其浏览器存储数据。
  ///
  /// Removes a single cache entry and its underlying browser storage data.
  ///
  /// 参数 / Parameters:
  /// - [keyOrUrl]: 缓存键或原始 URL / Cache key or original URL.
  ///
  /// 返回 / Returns:
  /// 若条目存在并成功移除返回 `true` / `true` if removed.
  @override
  Future<bool> removeFile(String keyOrUrl) async {
    _ensureInitialized();
    final String key = _resolveKey(keyOrUrl);
    final CacheEntry? removed = _index.remove(key);
    if (removed == null) return false;
    _totalCachedBytes = math.max(0, _totalCachedBytes - removed.sizeBytes);
    await _deleteBrowserCacheEntry(key);
    _schedulePersistIndex();
    return true;
  }

  /// 按分组标签批量删除缓存条目（先同步移除索引避免异步重入误删新写入条目）。
  ///
  /// Removes all cached entries matching [tag] with async-reentrancy protection.
  ///
  /// 参数 / Parameters:
  /// - [tag]: 分组标签 / Category tag to purge.
  ///
  /// 返回 / Returns:
  /// 已删除的条目数量 / Number of removed entries.
  @override
  Future<int> removeByTag(String tag) async {
    _ensureInitialized();
    final List<String> removedKeys = <String>[];
    for (final CacheEntry entry in List<CacheEntry>.from(_index.values)) {
      if (entry.tag == tag && identical(_index[entry.key], entry)) {
        _index.remove(entry.key);
        _totalCachedBytes -= entry.sizeBytes;
        removedKeys.add(entry.key);
      }
    }
    if (_totalCachedBytes < 0) _totalCachedBytes = 0;
    if (removedKeys.isNotEmpty) {
      _schedulePersistIndex();
    }
    for (final String key in removedKeys) {
      if (!_index.containsKey(key)) {
        await _deleteBrowserCacheEntry(key);
      }
    }
    return removedKeys.length;
  }

  /// 清理所有已过期的非置顶缓存条目与过期断点。
  ///
  /// Removes all expired unpinned cache entries and expired checkpoints.
  ///
  /// 返回 / Returns:
  /// 已删除的过期缓存条目数 / Number of removed expired entries.
  @override
  Future<int> removeExpired() async {
    _ensureInitialized();
    await _purgeExpiredPartials();
    final List<String> removedKeys = <String>[];
    for (final CacheEntry entry in List<CacheEntry>.from(_index.values)) {
      if (!entry.pinned &&
          entry.isExpired &&
          identical(_index[entry.key], entry)) {
        _index.remove(entry.key);
        _totalCachedBytes -= entry.sizeBytes;
        removedKeys.add(entry.key);
      }
    }
    if (_totalCachedBytes < 0) _totalCachedBytes = 0;
    if (removedKeys.isNotEmpty) {
      _evictionCount += removedKeys.length;
      _schedulePersistIndex();
    }
    for (final String key in removedKeys) {
      if (!_index.containsKey(key)) {
        await _deleteBrowserCacheEntry(key);
      }
    }
    return removedKeys.length;
  }

  /// 将缓存裁剪至不超过 [maxBytes] 字节。
  ///
  /// Trims the cache down to at most [maxBytes] bytes using the configured policy.
  ///
  /// 参数 / Parameters:
  /// - [maxBytes]: 目标最大字节数 / Target maximum byte budget.
  ///
  /// 返回 / Returns:
  /// 被淘汰的条目数量 / Number of evicted entries.
  @override
  Future<int> trimToSize(int maxBytes) async {
    _ensureInitialized();
    return _enforceQuota(targetMaxBytes: maxBytes);
  }

  /// 按当前配置的淘汰策略（LRU/LFU/FIFO/TTL）裁剪缓存，确保总大小与条目数不超过配额。
  ///
  /// Enforces disk-size and entry-count quotas using the configured eviction policy
  /// (LRU/LFU/FIFO/TTL), while protecting pinned entries and [protectedKey].
  ///
  /// 参数 / Parameters:
  /// - [targetMaxBytes]: 可选目标最大字节数，默认取配置值 / Optional byte budget override.
  /// - [protectedKey]: 本次刚写入需豁免淘汰的缓存键 / Newly written key protected from eviction.
  ///
  /// 返回 / Returns:
  /// 被淘汰的条目总数 / Total number of evicted entries.
  Future<int> _enforceQuota({int? targetMaxBytes, String? protectedKey}) async {
    final int maxAllowedBytes = targetMaxBytes ?? _config.maxDiskCacheBytes;
    final int maxAllowedEntries = _config.maxEntries;

    if (targetMaxBytes == null &&
        _totalCachedBytes <= maxAllowedBytes &&
        _index.length <= maxAllowedEntries) {
      return 0;
    }

    int evicted = await removeExpired();
    if (_config.evictionPolicy == CacheEvictionPolicy.ttlOnly) {
      return evicted;
    }

    if (_totalCachedBytes <= maxAllowedBytes &&
        _index.length <= maxAllowedEntries) {
      return evicted;
    }

    final List<CacheEntry> candidates = _index.values
        .where((e) => !e.pinned && e.key != protectedKey)
        .toList();

    candidates.sort((a, b) {
      switch (_config.evictionPolicy) {
        case CacheEvictionPolicy.lru:
          return a.lastAccessedAtMs.compareTo(b.lastAccessedAtMs);
        case CacheEvictionPolicy.lfu:
          final int cmp = a.hitCount.compareTo(b.hitCount);
          return cmp != 0
              ? cmp
              : a.lastAccessedAtMs.compareTo(b.lastAccessedAtMs);
        case CacheEvictionPolicy.fifo:
          return a.createdAtMs.compareTo(b.createdAtMs);
        case CacheEvictionPolicy.ttlOnly:
          return a.expiresAtMs.compareTo(b.expiresAtMs);
      }
    });

    final List<String> evictedKeys = <String>[];
    for (final CacheEntry candidate in candidates) {
      if (_totalCachedBytes <= maxAllowedBytes &&
          _index.length <= maxAllowedEntries) {
        break;
      }
      if (!identical(_index[candidate.key], candidate)) {
        continue;
      }
      _index.remove(candidate.key);
      _totalCachedBytes -= candidate.sizeBytes;
      evictedKeys.add(candidate.key);
      evicted++;
      _evictionCount++;
    }

    if (_totalCachedBytes < 0) _totalCachedBytes = 0;
    if (evictedKeys.isNotEmpty) {
      _schedulePersistIndex();
    }
    for (final String key in evictedKeys) {
      if (!_index.containsKey(key)) {
        await _deleteBrowserCacheEntry(key);
      }
    }
    return evicted;
  }

  /// 清空缓存条目，可通过 [includePinned] 控制是否保留置顶条目。
  ///
  /// Clears cached entries, optionally preserving pinned entries when [includePinned] is `false`.
  ///
  /// 参数 / Parameters:
  /// - [includePinned]: 是否同时清除置顶条目 / Whether to include pinned entries.
  ///
  /// 返回 / Returns:
  /// 已清除的条目数量 / Number of removed entries.
  @override
  Future<int> clearAll({bool includePinned = true}) async {
    _ensureInitialized();
    final List<String> removedKeys = <String>[];
    for (final CacheEntry entry in List<CacheEntry>.from(_index.values)) {
      if ((includePinned || !entry.pinned) &&
          identical(_index[entry.key], entry)) {
        _index.remove(entry.key);
        _totalCachedBytes -= entry.sizeBytes;
        removedKeys.add(entry.key);
      }
    }
    if (_totalCachedBytes < 0) _totalCachedBytes = 0;
    _schedulePersistIndex(immediate: true);
    for (final String key in removedKeys) {
      if (!_index.containsKey(key)) {
        await _deleteBrowserCacheEntry(key);
      }
    }
    return removedKeys.length;
  }

  /// 列出符合筛选条件的缓存条目，按最近访问时间倒序排列。
  ///
  /// Lists cached entries matching [tag] and [includeExpired], sorted by `lastAccessedAtMs` descending.
  ///
  /// 参数 / Parameters:
  /// - [tag]: 可选标签过滤 / Optional tag filter.
  /// - [includeExpired]: 是否包含已过期条目 / Whether to include expired entries.
  ///
  /// 返回 / Returns:
  /// 缓存条目列表 / List of matching [CacheEntry] objects.
  @override
  Future<List<CacheEntry>> listEntries({
    String? tag,
    bool includeExpired = true,
  }) async {
    _ensureInitialized();
    final List<CacheEntry> list = _index.values.where((entry) {
      if (tag != null && entry.tag != tag) return false;
      if (!includeExpired && entry.isExpired) return false;
      return true;
    }).toList();
    list.sort((a, b) => b.lastAccessedAtMs.compareTo(a.lastAccessedAtMs));
    return list;
  }

  /// 获取当前 Web 缓存存储的聚合统计信息。
  ///
  /// Returns aggregated statistics for the Web cache store.
  ///
  /// 返回 / Returns:
  /// 缓存统计对象 [CacheStats] / Aggregated [CacheStats].
  @override
  Future<CacheStats> getStats() async {
    _ensureInitialized();
    int totalBytes = 0;
    int expiredCount = 0;
    int pinnedCount = 0;
    final Map<String, int> bytesByTag = <String, int>{};

    for (final CacheEntry entry in _index.values) {
      totalBytes += entry.sizeBytes;
      if (entry.isExpired) expiredCount++;
      if (entry.pinned) pinnedCount++;
      final String tagKey = (entry.tag == null || entry.tag!.isEmpty)
          ? 'untagged'
          : entry.tag!;
      bytesByTag[tagKey] = (bytesByTag[tagKey] ?? 0) + entry.sizeBytes;
    }

    return CacheStats(
      totalEntries: _index.length,
      totalBytes: totalBytes,
      expiredEntries: expiredCount,
      pinnedEntries: pinnedCount,
      maxDiskCacheBytes: _config.maxDiskCacheBytes,
      cacheDirectoryPath: 'CacheStorage://${_config.cacheSubdirectory}',
      hitCount: _hitCount,
      missCount: _missCount,
      evictionCount: _evictionCount,
      bytesByTag: bytesByTag,
    );
  }

  /// 返回 Web 宿主平台的缓存能力描述。
  ///
  /// Returns capability metadata describing the Web platform backend.
  ///
  /// 返回 / Returns:
  /// 平台能力对象 [CachePlatformCapabilities] / Platform capabilities descriptor.
  @override
  Future<CachePlatformCapabilities> getCapabilities() async {
    return CachePlatformCapabilities(
      platformName: 'web',
      supportsFileSystemPaths: false,
      supportsConditionalHttpRevalidation: true,
      supportsNativeCryptoHash: true,
      supportsLowDiskSpaceNotifications: false,
      storageMechanism: 'Browser CacheStorage API (window.caches) + Concurrent Range Fetch + Partial Bucket Checkpoints + Object URLs',
      defaultCacheRootPath: 'CacheStorage://${_config.cacheSubdirectory}',
      supportsChunkedDownload: true,
      supportsResumableDownload: true,
    );
  }
}
