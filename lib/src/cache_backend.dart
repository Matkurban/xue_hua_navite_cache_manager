import 'dart:async';
import 'dart:typed_data';

import 'cache_models.dart';
import 'pigeon_cache_backend.dart';

/// 内部后端抽象接口，用于解耦 `XueHuaNaviteCacheManager` 与 Pigeon 原生互操作/平台通道及 Web 浏览器实现。
///
/// Internal backend abstraction decoupling `XueHuaNaviteCacheManager` between
/// Pigeon native interop / platform channel hosts and the browser Web backend.
abstract interface class CacheBackend {
  static CacheBackend? _instance;

  /// 当前生效的 [CacheBackend] 实例，由 `XueHuaNaviteCacheManager` 委托调用。
  ///
  /// Active backend instance used by `XueHuaNaviteCacheManager`.
  ///
  /// 在 IO 平台上延迟默认创建 [PigeonCacheBackend]；在 Web 平台上由
  /// `XueHuaNaviteCacheManagerWeb.registerWith` 注册浏览器后端。
  ///
  /// Defaults lazily to [PigeonCacheBackend] on IO platforms; on Web,
  /// `XueHuaNaviteCacheManagerWeb.registerWith` installs the browser backend.
  ///
  /// 返回 / Returns:
  /// 当前活跃的 [CacheBackend] 实例 / The active [CacheBackend] instance.
  static CacheBackend get instance => _instance ??= PigeonCacheBackend();

  /// 替换当前活跃的后端实例（供 Web 插件注册与单元测试注入使用）。
  ///
  /// Replaces the active backend instance (used by Web registration and tests).
  ///
  /// 参数 / Parameters:
  /// - [value]: 新的后端实现实例 / The new backend implementation instance.
  static set instance(CacheBackend value) => _instance = value;

  /// 实时下载进度与缓存生命周期事件广播流。
  ///
  /// Stream of real-time download progress and cache lifecycle events.
  ///
  /// 返回 / Returns:
  /// [CacheProgressEvent] 广播事件流 / Broadcast stream of [CacheProgressEvent].
  Stream<CacheProgressEvent> get progressStream;

  /// 配置全局缓存配额、淘汰策略、超时、默认请求头以及分片/断点续传参数。
  ///
  /// Configures global cache quotas, eviction policy, timeouts, headers, and chunked/resumable download options.
  ///
  /// 参数 / Parameters:
  /// - [config]: 全局缓存配置对象 / Global cache configuration.
  ///
  /// 返回 / Returns:
  /// 配置生效后完成的 `Future<void>` / A `Future<void>` that completes once applied.
  Future<void> configure(CacheManagerConfig config);

  /// 按 [request] 参数拉取或命中本地缓存文件。
  ///
  /// Fetches or retrieves a file according to [request].
  ///
  /// 参数 / Parameters:
  /// - [request]: 下载与缓存请求参数 / Download and caching request options.
  ///
  /// 返回 / Returns:
  /// 包含缓存条目与下载统计的 [CacheFetchResult] / A [CacheFetchResult] containing the entry and transfer telemetry.
  Future<CacheFetchResult> downloadFile(CacheRequest request);

  /// 并发预取多个网络文件请求。
  ///
  /// Prefetches multiple [requests] concurrently.
  ///
  /// 参数 / Parameters:
  /// - [requests]: 待预取的请求列表 / List of requests to prefetch.
  ///
  /// 返回 / Returns:
  /// 成功解析的 [CacheEntry] 列表 / List of resolved [CacheEntry] records.
  Future<List<CacheEntry>> prefetchAll(List<CacheRequest> requests);

  /// 暂停指定 [keyOrUrl] 对应的进行中下载任务，并将已完成字节/分片断点持久化到磁盘。
  ///
  /// Pauses an active in-flight download identified by [keyOrUrl] while preserving
  /// completed bytes and chunk checkpoints on disk.
  ///
  /// 参数 / Parameters:
  /// - [keyOrUrl]: 缓存键或原始下载 URL / Cache key or original download URL.
  ///
  /// 返回 / Returns:
  /// 若找到活跃下载并触发暂停则返回 `true`，否则返回 `false` / `true` if an active download was paused; otherwise `false`.
  Future<bool> pauseDownload(String keyOrUrl);

  /// 取消指定 [keyOrUrl] 对应的活跃下载任务，并可选删除临时断点文件。
  ///
  /// Cancels an active download identified by [keyOrUrl] and optionally deletes partial checkpoint files.
  ///
  /// 参数 / Parameters:
  /// - [keyOrUrl]: 缓存键或原始下载 URL / Cache key or original download URL.
  /// - [deletePartial]: 为 `true`（默认）时同步删除 `.partial` 与 `.partial.meta` 临时文件 / When `true` (default), deletes partial checkpoint files.
  ///
  /// 返回 / Returns:
  /// 若找到活跃下载并触发取消则返回 `true`，否则返回 `false` / `true` if an active download was canceled; otherwise `false`.
  Future<bool> cancelDownload(String keyOrUrl, {bool deletePartial = true});

  /// 列出当前所有有效（未过期）的未完成断点下载记录，按 `updatedAtMs` 倒序排列。
  ///
  /// Lists all valid (non-expired) incomplete download checkpoints ordered by `updatedAtMs` descending.
  ///
  /// 返回 / Returns:
  /// 未完成断点下载列表 / List of [CacheIncompleteDownload] records.
  Future<List<CacheIncompleteDownload>> listIncompleteDownloads();

  /// 清理所有非进行中的未完成断点临时文件与元数据。
  ///
  /// Clears all non-active incomplete download temporary files and checkpoint metadata.
  ///
  /// 返回 / Returns:
  /// 本次清理的断点条目数量 / Number of incomplete download entries removed.
  Future<int> clearIncompleteDownloads();

  /// 仅在本地缓存中按 [keyOrUrl] 查询条目，不触发网络请求。
  ///
  /// Looks up a cached entry by [keyOrUrl] without making a network request.
  ///
  /// 参数 / Parameters:
  /// - [keyOrUrl]: 缓存键或原始下载 URL / Cache key or original download URL.
  /// - [ignoreExpired]: 为 `true` 时过滤已过期条目 / When `true`, returns `null` for expired entries.
  ///
  /// 返回 / Returns:
  /// 命中的 [CacheEntry] 或 `null` / The matching [CacheEntry], or `null` if missing/expired.
  Future<CacheEntry?> getFileFromCache(
    String keyOrUrl, {
    bool ignoreExpired = true,
  });

  /// 读取已缓存条目 [keyOrUrl] 的原始二进制字节内容。
  ///
  /// Reads raw bytes for a cached entry identified by [keyOrUrl].
  ///
  /// 参数 / Parameters:
  /// - [keyOrUrl]: 缓存键或原始下载 URL / Cache key or original download URL.
  /// - [ignoreExpired]: 为 `true` 时忽略已过期条目 / When `true`, ignores expired entries.
  ///
  /// 返回 / Returns:
  /// 缓存文件的字节数组，不存在时返回 `null` / Raw file bytes, or `null` if unavailable.
  Future<Uint8List?> readCacheBytes(
    String keyOrUrl, {
    bool ignoreExpired = true,
  });

  /// 检查 [keyOrUrl] 是否存在有效缓存条目。
  ///
  /// Checks whether a valid cached entry exists for [keyOrUrl].
  ///
  /// 参数 / Parameters:
  /// - [keyOrUrl]: 缓存键或原始下载 URL / Cache key or original download URL.
  /// - [ignoreExpired]: 为 `true` 时将过期条目视为不存在 / When `true`, treats expired entries as absent.
  ///
  /// 返回 / Returns:
  /// 若存在匹配缓存则返回 `true`，否则返回 `false` / `true` if present; otherwise `false`.
  Future<bool> containsKey(String keyOrUrl, {bool ignoreExpired = true});

  /// 将内存中的字节数组 [bytes] 直接写入缓存并绑定到 [key]。
  ///
  /// Stores in-memory [bytes] directly into the cache under [key].
  ///
  /// 参数 / Parameters:
  /// - [key]: 缓存键 / Cache key.
  /// - [bytes]: 要存储的二进制数据 / Binary payload to store.
  /// - [url]: 可选关联源 URL / Optional associated source URL.
  /// - [fileExtension]: 可选文件扩展名 / Optional file extension.
  /// - [mimeType]: 可选 MIME 类型 / Optional MIME type.
  /// - [tag]: 可选分组标签 / Optional category tag.
  /// - [ttlSeconds]: 可选 TTL（秒）/ Optional TTL in seconds.
  /// - [pinned]: 是否置顶防自动淘汰 / Whether to pin the entry.
  ///
  /// 返回 / Returns:
  /// 写入后的 [CacheEntry] 元数据 / The newly stored [CacheEntry].
  Future<CacheEntry> putBytes({
    required String key,
    required Uint8List bytes,
    String? url,
    String? fileExtension,
    String? mimeType,
    String? tag,
    int? ttlSeconds,
    bool pinned = false,
  });

  /// 将本地已有文件 [sourceFilePath] 复制到受管缓存目录并绑定到 [key]。
  ///
  /// Copies an existing local file at [sourceFilePath] into the cache under [key].
  ///
  /// 参数 / Parameters:
  /// - [key]: 缓存键 / Cache key.
  /// - [sourceFilePath]: 本地源文件路径 / Absolute path to the local source file.
  /// - [url]: 可选关联源 URL / Optional associated source URL.
  /// - [fileExtension]: 可选文件扩展名 / Optional file extension.
  /// - [mimeType]: 可选 MIME 类型 / Optional MIME type.
  /// - [tag]: 可选分组标签 / Optional category tag.
  /// - [ttlSeconds]: 可选 TTL（秒）/ Optional TTL in seconds.
  /// - [pinned]: 是否置顶防自动淘汰 / Whether to pin the entry.
  ///
  /// 返回 / Returns:
  /// 导入后的 [CacheEntry] 元数据 / The stored [CacheEntry].
  Future<CacheEntry> putFile({
    required String key,
    required String sourceFilePath,
    String? url,
    String? fileExtension,
    String? mimeType,
    String? tag,
    int? ttlSeconds,
    bool pinned = false,
  });

  /// 设置或取消 [keyOrUrl] 对应条目的置顶状态。
  ///
  /// Sets or clears the `pinned` flag on an existing entry identified by [keyOrUrl].
  ///
  /// 参数 / Parameters:
  /// - [keyOrUrl]: 缓存键或原始下载 URL / Cache key or original download URL.
  /// - [pinned]: 目标置顶状态 / Desired pinned state.
  ///
  /// 返回 / Returns:
  /// 更新成功返回 `true`，条目不存在返回 `false` / `true` if updated; `false` if not found.
  Future<bool> setPinned(String keyOrUrl, {required bool pinned});

  /// 删除单个缓存文件及其索引记录。
  ///
  /// Removes a single cached file and its metadata entry by [keyOrUrl].
  ///
  /// 参数 / Parameters:
  /// - [keyOrUrl]: 缓存键或原始下载 URL / Cache key or original download URL.
  ///
  /// 返回 / Returns:
  /// 删除成功返回 `true`，不存在返回 `false` / `true` if removed; `false` if not found.
  Future<bool> removeFile(String keyOrUrl);

  /// 按分组标签 [tag] 批量删除缓存条目。
  ///
  /// Removes all cached entries assigned to [tag].
  ///
  /// 参数 / Parameters:
  /// - [tag]: 分组标签名称 / Category tag name.
  ///
  /// 返回 / Returns:
  /// 实际删除的条目数量 / Number of removed entries.
  Future<int> removeByTag(String tag);

  /// 清理所有已过期的缓存条目及过期未完成断点。
  ///
  /// Purges all expired entries and expired incomplete checkpoints from the cache.
  ///
  /// 返回 / Returns:
  /// 实际清理的缓存条目数量 / Number of removed entries.
  Future<int> removeExpired();

  /// 按当前淘汰策略裁剪缓存，直至总占用不超过 [maxBytes]。
  ///
  /// Trims the cache until total size is at or below [maxBytes].
  ///
  /// 参数 / Parameters:
  /// - [maxBytes]: 目标最大占用字节数 / Target maximum cache size in bytes.
  ///
  /// 返回 / Returns:
  /// 被淘汰的条目数量 / Number of evicted entries.
  Future<int> trimToSize(int maxBytes);

  /// 清空缓存条目（可通过 [includePinned] 控制是否保留置顶条目）。
  ///
  /// Clears all entries in the cache (optionally keeping pinned entries).
  ///
  /// 参数 / Parameters:
  /// - [includePinned]: 为 `true` 时同时清除置顶条目 / When `true`, also removes pinned entries.
  ///
  /// 返回 / Returns:
  /// 实际清空的条目数量 / Number of removed entries.
  Future<int> clearAll({bool includePinned = true});

  /// 列出缓存索引中当前记录的所有条目。
  ///
  /// Lists entries tracked in the cache index.
  ///
  /// 参数 / Parameters:
  /// - [tag]: 可选按标签过滤 / Optional tag filter.
  /// - [includeExpired]: 是否包含已过期条目 / Whether to include expired entries.
  ///
  /// 返回 / Returns:
  /// 符合条件的 [CacheEntry] 列表 / Matching list of [CacheEntry] records.
  Future<List<CacheEntry>> listEntries({
    String? tag,
    bool includeExpired = true,
  });

  /// 获取实时缓存统计指标与按标签统计的字节分布。
  ///
  /// Retrieves live cache metrics and per-tag byte totals.
  ///
  /// 返回 / Returns:
  /// 当前缓存统计对象 [CacheStats] / Live [CacheStats] snapshot.
  Future<CacheStats> getStats();

  /// 查询当前宿主平台的缓存能力与底层存储详情。
  ///
  /// Queries platform-specific caching capabilities and storage details.
  ///
  /// 返回 / Returns:
  /// 宿主平台能力对象 [CachePlatformCapabilities] / Host [CachePlatformCapabilities].
  Future<CachePlatformCapabilities> getCapabilities();
}
