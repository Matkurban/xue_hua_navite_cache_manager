import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';

import '../../xue_hua_navite_cache_manager.dart';
import 'image_file_loader_stub.dart'
    if (dart.library.io) 'image_file_loader_io.dart';

/// 基于 [XueHuaNaviteCacheManager] 获取、缓存并解码网络图片的 [ImageProvider]。
///
/// An [ImageProvider] that fetches, caches, and decodes network images using
/// [XueHuaNaviteCacheManager].
///
/// 与 Flutter [ImageCache] 深度集成，支持 0ms 同步内存命中、原生零拷贝
/// `ui.ImmutableBuffer.fromFilePath` 解码以及目标尺寸降采样（[maxWidth]、[maxHeight]）。
///
/// Integrates directly with Flutter's [ImageCache] (`PaintingBinding.instance.imageCache`)
/// for instant 0ms synchronous memory hits, uses zero-copy `ui.ImmutableBuffer.fromFilePath`
/// decoding on native platforms to avoid copying large byte arrays across FFI/JNI/channels,
/// and supports target-size downsampling ([maxWidth], [maxHeight]) to eliminate UI jank.
@immutable
class CachedNetworkImageProvider
    extends ImageProvider<CachedNetworkImageProvider> {
  /// 创建一个针对 [url] 的 [CachedNetworkImageProvider]。
  ///
  /// Creates a [CachedNetworkImageProvider] for the given [url].
  ///
  /// 参数 / Parameters:
  /// - [url]: 远程 HTTP/HTTPS 图片地址 / Remote HTTP or HTTPS URL of the image.
  /// - [scale]: 解码图片缩放倍率，默认 `1.0` / Scale factor applied to the decoded image (default `1.0`).
  /// - [cacheKey]: 可选自定义缓存键 / Optional custom cache key override.
  /// - [tag]: 可选分组标签 / Optional logical category tag for batch eviction.
  /// - [headers]: 请求级自定义 HTTP 头 / Optional HTTP request headers.
  /// - [ttlSeconds]: 可选 TTL（秒）/ Optional TTL override in seconds.
  /// - [forceRefresh]: 是否强制刷新 / Whether to force conditional refresh or re-download.
  /// - [fallbackToCacheOnError]: 网络失败时是否回退过期缓存 / Whether to fall back to expired cache on error.
  /// - [pinned]: 是否置顶防止淘汰 / Whether to pin this cached image.
  /// - [checksumAlgorithm]: 可选校验算法 / Optional checksum verification algorithm.
  /// - [expectedChecksum]: 期望校验摘要 / Expected hex digest when [checksumAlgorithm] is enabled.
  /// - [enableChunkedDownload]: 可选单请求级分片下载开关（默认 `null` 继承全局配置）/ Optional per-request chunked download override (`null` inherits global config).
  /// - [chunkDownloadThreads]: 可选单请求级分片并发线程数（默认 `null` 继承全局配置）/ Optional per-request chunk download thread count (`null` inherits global config).
  /// - [maxWidth]: 可选原生解码最大宽度（像素）/ Optional maximum decode width in pixels.
  /// - [maxHeight]: 可选原生解码最大高度（像素）/ Optional maximum decode height in pixels.
  /// - [cacheManager]: 可选自定义缓存管理器实例 / Optional custom [XueHuaNaviteCacheManager] instance.
  /// - [errorListener]: 加载或解码失败回调 / Optional callback invoked on load/decode failure.
  const CachedNetworkImageProvider(
    this.url, {
    this.scale = 1.0,
    this.cacheKey,
    this.tag,
    this.headers = const <String, String>{},
    this.ttlSeconds,
    this.forceRefresh = false,
    this.fallbackToCacheOnError = true,
    this.pinned = false,
    this.checksumAlgorithm = CacheChecksumAlgorithm.none,
    this.expectedChecksum,
    this.enableChunkedDownload,
    this.chunkDownloadThreads,
    this.maxWidth,
    this.maxHeight,
    this.cacheManager,
    this.errorListener,
  });

  /// 当前由挂载组件持有的活跃 completer 映射。
  ///
  /// Active completers currently held by mounted widgets (e.g. when both
  /// [CachedNetworkImage] and an `imageBuilder` [DecorationImage] resolve the
  /// same provider simultaneously).
  static final Map<CachedNetworkImageProvider, ImageStreamCompleter>
  _activeCompleters = <CachedNetworkImageProvider, ImageStreamCompleter>{};

  /// 图片远程 HTTP 或 HTTPS 地址 / Remote HTTP or HTTPS URL of the image.
  final String url;

  /// 解码图片缩放系数 / Scale factor applied to the decoded image.
  final double scale;

  /// 可选自定义缓存键 / Optional custom cache key override.
  final String? cacheKey;

  /// 可选分组标签（用于批量清理）/ Optional logical category tag (e.g. `'avatars'`, `'banners'`) for batch eviction.
  final String? tag;

  /// 请求级 HTTP 头 / Optional HTTP request headers merged on top of `CacheManagerConfig.defaultHeaders`.
  final Map<String, String> headers;

  /// 可选 TTL 覆盖（秒）/ Optional TTL override in seconds.
  final int? ttlSeconds;

  /// 是否强制重校验或重新下载 / When `true`, forces a conditional refresh or full network re-download.
  final bool forceRefresh;

  /// 网络失败时是否回退至过期缓存 / When `true` (default), falls back to an expired cached file if the network fails.
  final bool fallbackToCacheOnError;

  /// 是否置顶防自动淘汰 / When `true`, marks the cached image as pinned so quota eviction skips it.
  final bool pinned;

  /// 可选完整性校验算法 / Optional checksum algorithm to verify the downloaded image file.
  final CacheChecksumAlgorithm checksumAlgorithm;

  /// 期望的十六进制摘要值 / Expected hex digest when [checksumAlgorithm] is enabled.
  final String? expectedChecksum;

  /// 可选单请求级多线程分片下载开关（默认 `null` 继承全局配置）/ Optional per-request chunked download override (`null` inherits global config).
  final bool? enableChunkedDownload;

  /// 可选单请求级分片并发线程数（默认 `null` 继承全局配置）/ Optional per-request chunk download thread count (`null` inherits global config).
  final int? chunkDownloadThreads;

  /// 可选 C++ 原生解码最大宽度（像素）/ Optional maximum decode width in pixels (downsamples in native C++ codec to save GPU/RAM).
  final int? maxWidth;

  /// 可选 C++ 原生解码最大高度（像素）/ Optional maximum decode height in pixels (downsamples in native C++ codec to save GPU/RAM).
  final int? maxHeight;

  /// 可选自定义缓存管理器实例 / Optional custom [XueHuaNaviteCacheManager] instance; defaults to [XueHuaNaviteCacheManager.instance].
  final XueHuaNaviteCacheManager? cacheManager;

  /// 可选加载或解码错误回调 / Optional callback invoked if image loading or decoding fails.
  final void Function(Object error)? errorListener;

  /// 返回自身作为 [ImageCache] 的同步键对象。
  ///
  /// Returns `this` synchronously as the cache key for [ImageCache].
  ///
  /// 参数 / Parameters:
  /// - [configuration]: 图像解析配置 / Image configuration.
  ///
  /// 返回 / Returns:
  /// 同步完成的键对象 / Synchronous future resolving to `this`.
  @override
  Future<CachedNetworkImageProvider> obtainKey(
    ImageConfiguration configuration,
  ) {
    return SynchronousFuture<CachedNetworkImageProvider>(this);
  }

  /// 当 [key.forceRefresh] 为 `true` 时先驱逐内存 `ImageCache` 与活跃 completer，再解析图像流。
  ///
  /// Evicts any cached or live completer before resolving when [key.forceRefresh] is `true`.
  ///
  /// 参数 / Parameters:
  /// - [configuration]: 图像解析配置 / Image resolution configuration.
  /// - [stream]: 目标图像流 / Target [ImageStream].
  /// - [key]: 图像提供者键 / Resolved [CachedNetworkImageProvider] key.
  /// - [handleError]: 图像错误回调 / Error listener callback.
  @override
  void resolveStreamForKey(
    ImageConfiguration configuration,
    ImageStream stream,
    CachedNetworkImageProvider key,
    ImageErrorListener handleError,
  ) {
    if (key.forceRefresh) {
      PaintingBinding.instance.imageCache.evict(key, includeLive: true);
      _activeCompleters.remove(key);
    }
    super.resolveStreamForKey(configuration, stream, key, handleError);
  }

  /// 创建或复用 [ImageStreamCompleter] 以异步加载并解码缓存图像。
  ///
  /// Creates or reuses an [ImageStreamCompleter] to load and decode the cached image.
  ///
  /// 参数 / Parameters:
  /// - [key]: 图像提供者键 / Resolved provider key.
  /// - [decode]: 引擎图像解码回调 / Engine image decoder callback.
  ///
  /// 返回 / Returns:
  /// 多帧图像流完成器 / [ImageStreamCompleter] streaming decoded frames and chunk progress.
  @override
  ImageStreamCompleter loadImage(
    CachedNetworkImageProvider key,
    ImageDecoderCallback decode,
  ) {
    if (!key.forceRefresh) {
      final ImageStreamCompleter? existing = _activeCompleters[key];
      if (existing != null) {
        return existing;
      }
    }

    final StreamController<ImageChunkEvent> chunkEvents =
        StreamController<ImageChunkEvent>();

    late final MultiFrameImageStreamCompleter completer;
    completer = MultiFrameImageStreamCompleter(
      codec: _loadAsync(key, chunkEvents, decode, () => completer),
      chunkEvents: chunkEvents.stream,
      scale: key.scale,
      debugLabel: key.url,
      informationCollector: () => <DiagnosticsNode>[
        DiagnosticsProperty<ImageProvider>('Image provider', this),
        DiagnosticsProperty<CachedNetworkImageProvider>('Image key', key),
      ],
    );

    _activeCompleters[key] = completer;
    completer.addOnLastListenerRemovedCallback(() {
      if (identical(_activeCompleters[key], completer)) {
        _activeCompleters.remove(key);
      }
    });

    return completer;
  }

  /// 异步执行缓存查询、网络下载与原生零拷贝解码流程。
  ///
  /// Asynchronously performs local cache lookup, network download, and native zero-copy decoding.
  ///
  /// 参数 / Parameters:
  /// - [key]: 图像提供者键 / Resolved [CachedNetworkImageProvider] key.
  /// - [chunkEvents]: 用于推送下载块进度的流控制器 / Stream controller receiving download chunk progress events.
  /// - [decode]: Flutter 引擎图像解码回调 / Engine image decoder callback.
  /// - [getCompleter]: 获取当前加载对应完成器的闭包，避免失败回调误驱逐新加载 / Closure returning this load's completer to avoid evicting newer loads on error.
  ///
  /// 返回 / Returns:
  /// 解码完成后的 [ui.Codec] 实例 / Decoded [ui.Codec] instance.
  Future<ui.Codec> _loadAsync(
    CachedNetworkImageProvider key,
    StreamController<ImageChunkEvent> chunkEvents,
    ImageDecoderCallback decode,
    ImageStreamCompleter Function() getCompleter,
  ) async {
    final manager = key.cacheManager ?? XueHuaNaviteCacheManager.instance;
    StreamSubscription<CacheProgressEvent>? progressSub;
    bool isDecodingStarted = false;

    try {
      if (!key.forceRefresh) {
        final lookupKey = key.cacheKey ?? key.url;
        final cached = await manager.getFileFromCache(lookupKey);
        if (cached != null) {
          isDecodingStarted = true;
          if (!kIsWeb && cached.filePath.isNotEmpty) {
            try {
              return await loadFileImageCodec(
                cached.filePath,
                decode,
                maxWidth: key.maxWidth,
                maxHeight: key.maxHeight,
              );
            } catch (_) {}
          }
          final cachedBytes = await manager.readCacheBytes(cached.key);
          if (cachedBytes != null && cachedBytes.isNotEmpty) {
            return await decodeImageBytes(
              cachedBytes,
              decode,
              maxWidth: key.maxWidth,
              maxHeight: key.maxHeight,
            );
          }
          isDecodingStarted = false;
        }
      }

      progressSub = manager.watchProgress(key.cacheKey ?? key.url).listen((
        event,
      ) {
        if (!isDecodingStarted &&
            !chunkEvents.isClosed &&
            (event.state == CacheTransferState.started ||
                event.state == CacheTransferState.inProgress) &&
            event.bytesReceived >= 0) {
          chunkEvents.add(
            ImageChunkEvent(
              cumulativeBytesLoaded: event.bytesReceived,
              expectedTotalBytes: event.totalBytes > 0
                  ? event.totalBytes
                  : null,
            ),
          );
        }
      });

      final result = await manager.downloadFile(
        CacheRequest(
          url: key.url,
          customKey: key.cacheKey,
          tag: key.tag,
          headers: key.headers,
          ttlSeconds: key.ttlSeconds,
          forceRefresh: key.forceRefresh,
          fallbackToCacheOnError: key.fallbackToCacheOnError,
          pinned: key.pinned,
          checksumAlgorithm: key.checksumAlgorithm,
          expectedChecksum: key.expectedChecksum,
          enableChunkedDownload: key.enableChunkedDownload,
          chunkDownloadThreads: key.chunkDownloadThreads,
        ),
      );

      isDecodingStarted = true;
      await progressSub.cancel();
      progressSub = null;

      if (!kIsWeb && result.filePath.isNotEmpty) {
        try {
          return await loadFileImageCodec(
            result.filePath,
            decode,
            maxWidth: key.maxWidth,
            maxHeight: key.maxHeight,
          );
        } catch (_) {}
      }

      final bytes = await manager.readCacheBytes(result.entry.key);
      if (bytes == null || bytes.isEmpty) {
        throw StateError('Failed to load cached image bytes for ${key.url}');
      }

      return await decodeImageBytes(
        bytes,
        decode,
        maxWidth: key.maxWidth,
        maxHeight: key.maxHeight,
      );
    } catch (error) {
      final ImageStreamCompleter currentCompleter = getCompleter();
      if (identical(_activeCompleters[key], currentCompleter)) {
        _activeCompleters.remove(key);
        scheduleMicrotask(() {
          PaintingBinding.instance.imageCache.evict(key);
        });
      }
      key.errorListener?.call(error);
      rethrow;
    } finally {
      await progressSub?.cancel();
      await chunkEvents.close();
    }
  }

  /// 从 Flutter 内存 [ImageCache] 中驱逐当前图片，并可选删除 [XueHuaNaviteCacheManager] 中的磁盘缓存文件。
  ///
  /// Evicts this image provider from Flutter's in-memory [ImageCache] and optionally
  /// removes the underlying file from [XueHuaNaviteCacheManager].
  ///
  /// 参数 / Parameters:
  /// - [removeDiskCache]: 是否同时删除本地磁盘缓存文件，默认 `false` / Whether to also delete the disk cache file (default `false`).
  ///
  /// 返回 / Returns:
  /// 若从内存缓存成功移除返回 `true` / `true` if evicted from memory cache.
  Future<bool> evictFromCache({bool removeDiskCache = false}) async {
    _activeCompleters.remove(this);
    final memoryEvicted = await super.evict();
    if (removeDiskCache) {
      final manager = cacheManager ?? XueHuaNaviteCacheManager.instance;
      await manager.removeFile(cacheKey ?? url);
    }
    return memoryEvicted;
  }

  /// 比较两个 [CachedNetworkImageProvider] 是否指向相同的缓存图像、刷新策略、管理器实例与解码尺寸。
  ///
  /// Compares two [CachedNetworkImageProvider] instances by URL, scale, key,
  /// decode bounds, [cacheManager], and [forceRefresh].
  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is CachedNetworkImageProvider &&
        other.url == url &&
        other.scale == scale &&
        other.cacheKey == cacheKey &&
        other.maxWidth == maxWidth &&
        other.maxHeight == maxHeight &&
        other.cacheManager == cacheManager &&
        other.forceRefresh == forceRefresh;
  }

  /// 计算当前提供者的哈希值 / Computes the hash code for this provider.
  @override
  int get hashCode => Object.hash(
    url,
    scale,
    cacheKey,
    maxWidth,
    maxHeight,
    cacheManager,
    forceRefresh,
  );

  /// 返回用于调试日志的可读字符串表示。
  ///
  /// Returns a human-readable debug representation of this provider.
  @override
  String toString() =>
      '${objectRuntimeType(this, 'CachedNetworkImageProvider')}("$url", scale: $scale, cacheKey: $cacheKey, maxWidth: $maxWidth, maxHeight: $maxHeight)';
}
