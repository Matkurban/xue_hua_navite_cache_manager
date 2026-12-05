import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';

import '../../xue_hua_navite_cache_manager.dart';

/// 图片解析完成后的自定义构建回调签名。
///
/// Signature for building a custom widget once the [ImageProvider] has resolved.
///
/// 参数 / Parameters:
/// - [context]: 构建上下文 / Build context.
/// - [imageProvider]: 已解析的图片提供者 / Resolved [ImageProvider].
///
/// 返回 / Returns:
/// 自定义渲染组件 / Custom rendered [Widget].
typedef CachedImageWidgetBuilder = Widget Function(
  BuildContext context,
  ImageProvider imageProvider,
);

/// 图片加载期间的静态占位组件构建回调签名。
///
/// Signature for building a static placeholder widget while the image is loading.
///
/// 参数 / Parameters:
/// - [context]: 构建上下文 / Build context.
/// - [url]: 当前加载的图片 URL / Image URL being loaded.
///
/// 返回 / Returns:
/// 占位组件 / Placeholder [Widget].
typedef CachedPlaceholderWidgetBuilder = Widget Function(
  BuildContext context,
  String url,
);

/// 图片下载期间的实时进度指示器构建回调签名。
///
/// Signature for building a real-time download progress indicator widget.
///
/// 参数 / Parameters:
/// - [context]: 构建上下文 / Build context.
/// - [url]: 当前下载的图片 URL / Image URL being downloaded.
/// - [progress]: 实时下载块进度事件（未知时为 `null`）/ Live [ImageChunkEvent], or `null` if unknown.
///
/// 返回 / Returns:
/// 进度指示器组件 / Progress indicator [Widget].
typedef CachedProgressIndicatorBuilder = Widget Function(
  BuildContext context,
  String url,
  ImageChunkEvent? progress,
);

/// 图片加载或解码失败时的降级组件构建回调签名。
///
/// Signature for building a fallback widget when image loading or decoding fails.
///
/// 参数 / Parameters:
/// - [context]: 构建上下文 / Build context.
/// - [url]: 失败的图片 URL / Image URL that failed to load.
/// - [error]: 捕获到的异常对象 / Caught error object.
/// - [stackTrace]: 可选堆栈信息 / Optional stack trace.
///
/// 返回 / Returns:
/// 错误占位组件 / Fallback error [Widget].
typedef CachedLoadingErrorWidgetBuilder = Widget Function(
  BuildContext context,
  String url,
  Object error,
  StackTrace? stackTrace,
);

/// 基于 [XueHuaNaviteCacheManager] 与 [CachedNetworkImageProvider] 的高性能网络图片缓存与展示组件。
///
/// A high-performance widget that downloads, caches, and displays network images
/// using [XueHuaNaviteCacheManager] and [CachedNetworkImageProvider].
///
/// 专为大列表与网格 60/120 FPS 零卡顿滚动设计：
/// - 命中 Flutter 内存 `ImageCache` 时自动跳过淡入动画（`wasSynchronouslyLoaded`），消除滚动闪烁；
/// - 通过 [borderRadius] 直接使用 `ui.ImageShader` + `Canvas.drawRRect` 硬件加速绘制圆角，避免 `ClipRRect` 图层与 `saveLayer` 离屏开销；
/// - 通过 [memCacheWidth] 与 [memCacheHeight] 在 C++ 解码阶段降采样，避免 4K 大图撑爆 GPU 显存；
/// - 支持 HTTP 304 条件重校验、标签分组 [tag]、置顶保护 [pinned] 以及 MD5/SHA-256 [checksumAlgorithm] 完整性校验。
///
/// Designed for zero-jank 60/120 FPS scrolling in large lists and grids:
/// - Automatically short-circuits fade animations when an image is served synchronously
///   from Flutter's in-memory `ImageCache` (`wasSynchronouslyLoaded`).
/// - Supports hardware-accelerated rounded corners via [borderRadius] using direct
///   `ui.ImageShader` + `Canvas.drawRRect` rendering without heavyweight `ClipRRect`
///   compositing layers or `saveLayer` offscreen buffers.
/// - Supports C++ engine downsampling via [memCacheWidth] and [memCacheHeight] so
///   high-resolution images do not spike GPU memory or drop frames during rasterization.
/// - Supports HTTP 304 conditional revalidation, category [tag] grouping, [pinned] protection,
///   and MD5/SHA-256 [checksumAlgorithm] verification.
class CachedNetworkImage extends StatelessWidget {
  /// 创建一个 [CachedNetworkImage] 组件。
  ///
  /// Creates a [CachedNetworkImage] widget.
  const CachedNetworkImage({
    super.key,
    required this.imageUrl,
    this.cacheKey,
    this.tag,
    this.httpHeaders = const <String, String>{},
    this.ttlSeconds,
    this.forceRefresh = false,
    this.fallbackToCacheOnError = true,
    this.pinned = false,
    this.checksumAlgorithm = CacheChecksumAlgorithm.none,
    this.expectedChecksum,
    this.enableChunkedDownload,
    this.chunkDownloadThreads,
    this.cacheManager,
    this.imageBuilder,
    this.placeholder,
    this.progressIndicatorBuilder,
    this.errorBuilder,
    this.fadeInDuration = const Duration(milliseconds: 250),
    this.fadeInCurve = Curves.easeOut,
    this.width,
    this.height,
    this.borderRadius,
    this.fit,
    this.alignment = Alignment.center,
    this.repeat = ImageRepeat.noRepeat,
    this.matchTextDirection = false,
    this.color,
    this.colorBlendMode,
    this.filterQuality = FilterQuality.medium,
    this.memCacheWidth,
    this.memCacheHeight,
    this.scale = 1.0,
    this.semanticLabel,
    this.excludeFromSemantics = false,
    this.gaplessPlayback = true,
    this.errorListener,
  });

  /// 需要展示并缓存的远程 HTTP/HTTPS 图片地址。
  ///
  /// Remote HTTP or HTTPS URL of the image to display and cache.
  final String imageUrl;

  /// 可选自定义缓存键覆盖。
  ///
  /// Optional custom cache key override.
  final String? cacheKey;

  /// 可选逻辑分组标签（如 `'avatars'`、`'feed_images'`），可用于按标签批量清理。
  ///
  /// Optional logical category tag (e.g. `'avatars'`, `'feed_images'`) for `removeByTag`.
  final String? tag;

  /// 下载图片时附加的自定义 HTTP 请求头。
  ///
  /// Optional custom HTTP headers sent when downloading the image.
  final Map<String, String> httpHeaders;

  /// 可选单图 TTL 覆盖（秒）。
  ///
  /// Optional TTL override in seconds for this image.
  final int? ttlSeconds;

  /// 为 `true` 时强制执行 HTTP 条件重校验或重新下载。
  ///
  /// When `true`, forces a conditional HTTP revalidation or full re-download.
  final bool forceRefresh;

  /// 为 `true`（默认）时，网络异常可回退显示本地已过期的缓存图片。
  ///
  /// When `true` (default), serves an expired cached image if the network fails.
  final bool fallbackToCacheOnError;

  /// 为 `true` 时将图片置顶保护，豁免自动配额淘汰。
  ///
  /// When `true`, pins the image in cache so quota eviction skips it.
  final bool pinned;

  /// 可选下载完整性校验算法。
  ///
  /// Optional checksum algorithm to verify the downloaded image.
  final CacheChecksumAlgorithm checksumAlgorithm;

  /// 启用 [checksumAlgorithm] 时的期望十六进制校验摘要。
  ///
  /// Expected hex digest when [checksumAlgorithm] is enabled.
  final String? expectedChecksum;

  /// 可选单请求级多线程分片下载开关（默认 `null` 继承全局配置）。
  ///
  /// Optional per-request chunked download override (`null` inherits global config).
  final bool? enableChunkedDownload;

  /// 可选单请求级分片并发线程数（默认 `null` 继承全局配置）。
  ///
  /// Optional per-request chunk download thread count (`null` inherits global config).
  final int? chunkDownloadThreads;

  /// 可选自定义 [XueHuaNaviteCacheManager] 实例。
  ///
  /// Optional custom [XueHuaNaviteCacheManager] instance.
  final XueHuaNaviteCacheManager? cacheManager;

  /// 图片解析完成后的自定义构建器（例如配合 `CircleAvatar` 或 `DecorationImage`）。
  ///
  /// Optional builder to customize the rendered widget using the resolved [ImageProvider]
  /// (for example, wrapping in a `CircleAvatar` or `Container` with `DecorationImage`).
  final CachedImageWidgetBuilder? imageBuilder;

  /// 图片加载期间显示的静态占位构建器（与 [progressIndicatorBuilder] 互斥）。
  ///
  /// Widget displayed while the image is loading. Mutually exclusive with [progressIndicatorBuilder].
  final CachedPlaceholderWidgetBuilder? placeholder;

  /// 图片下载期间实时更新字节进度的进度指示器构建器。
  ///
  /// Widget displayed with live byte download progress while the image is loading.
  final CachedProgressIndicatorBuilder? progressIndicatorBuilder;

  /// 图片下载或解码失败时展示的错误占位构建器。
  ///
  /// Builder displayed if downloading or decoding the image fails.
  final CachedLoadingErrorWidgetBuilder? errorBuilder;

  /// 异步加载完成时的淡入动画时长；命中内存 `ImageCache` 同步加载时自动跳过。
  ///
  /// Duration of the fade-in transition when an image finishes loading asynchronously.
  /// Ignored when the image hits Flutter's synchronous memory `ImageCache` so scrolling never flickers.
  final Duration fadeInDuration;

  /// 淡入过渡动画曲线。
  ///
  /// Curve of the fade-in transition.
  final Curve fadeInCurve;

  /// 组件目标显示宽度。
  ///
  /// Target display width of the widget.
  final double? width;

  /// 组件目标显示高度。
  ///
  /// Target display height of the widget.
  final double? height;

  /// 可选圆角半径，直接通过画布单次绘制实现，无 `ClipRRect` 图层开销。
  ///
  /// Optional corner radius painted directly on the canvas without `ClipRRect` layer overhead.
  final BorderRadiusGeometry? borderRadius;

  /// 图片在布局边界内的填充与裁剪适配模式。
  ///
  /// How the image should be inscribed into the space allocated during layout.
  final BoxFit? fit;

  /// 图片在边界内的对齐方式。
  ///
  /// How to align the image within its bounds.
  final AlignmentGeometry alignment;

  /// 图片未铺满边界时的平铺重复方式。
  ///
  /// How to paint any portions of the layout bounds not covered by the image.
  final ImageRepeat repeat;

  /// 是否在 RTL 文本方向下水平镜像绘制图片。
  ///
  /// Whether to paint the image in the direction of the [TextDirection].
  final bool matchTextDirection;

  /// 可选与图片混合的着色颜色。
  ///
  /// Optional color to blend with the image.
  final Color? color;

  /// 应用 [color] 时使用的混合模式。
  ///
  /// Blend mode used to apply [color].
  final BlendMode? colorBlendMode;

  /// 图片缩放时的采样滤波质量。
  ///
  /// Sampling quality used when scaling the image.
  final FilterQuality filterQuality;

  /// C++ 图像解码器的目标最大解码宽度（像素），用于降采样降低内存占用。
  ///
  /// Target decode width in pixels inside the C++ image codec.
  /// Setting this on high-resolution images drastically reduces memory footprint and prevents UI jank.
  final int? memCacheWidth;

  /// C++ 图像解码器的目标最大解码高度（像素），用于降采样降低内存占用。
  ///
  /// Target decode height in pixels inside the C++ image codec.
  final int? memCacheHeight;

  /// 图像逻辑像素缩放系数。
  ///
  /// Image scale factor.
  final double scale;

  /// 无障碍辅助语义标签。
  ///
  /// Accessibility label for the image.
  final String? semanticLabel;

  /// 是否从无障碍语义树中排除该图片。
  ///
  /// Whether to exclude this image from semantics.
  final bool excludeFromSemantics;

  /// 切换图片源时是否保留旧帧直至新帧就绪，防止闪烁。
  ///
  /// Whether to continue showing the old image when the image provider changes.
  final bool gaplessPlayback;

  /// 加载或解码发生错误时的可选监听回调。
  ///
  /// Optional callback invoked when an error occurs during loading.
  final void Function(Object error)? errorListener;

  /// 构造并返回当前组件配置对应的底层 [CachedNetworkImageProvider]。
  ///
  /// Creates the underlying [CachedNetworkImageProvider] configured for this widget.
  ///
  /// 返回 / Returns:
  /// 配置完成的 [CachedNetworkImageProvider] 实例 / Configured [CachedNetworkImageProvider].
  CachedNetworkImageProvider get imageProvider => CachedNetworkImageProvider(
    imageUrl,
    scale: scale,
    cacheKey: cacheKey,
    tag: tag,
    headers: httpHeaders,
    ttlSeconds: ttlSeconds,
    forceRefresh: forceRefresh,
    fallbackToCacheOnError: fallbackToCacheOnError,
    pinned: pinned,
    checksumAlgorithm: checksumAlgorithm,
    expectedChecksum: expectedChecksum,
    enableChunkedDownload: enableChunkedDownload,
    chunkDownloadThreads: chunkDownloadThreads,
    maxWidth: memCacheWidth,
    maxHeight: memCacheHeight,
    cacheManager: cacheManager,
    errorListener: errorListener,
  );

  /// 从 `Image` 构建结果中提取底层的 [RawImage] 节点（兼容 `Semantics` 包装）。
  ///
  /// Extracts the underlying [RawImage] from an `Image` subtree (unwrapping `Semantics` if present).
  ///
  /// 参数 / Parameters:
  /// - [widget]: 待提取的组件节点 / Widget subtree produced by `Image`.
  ///
  /// 返回 / Returns:
  /// 找到的 [RawImage]，否则返回 `null` / Extracted [RawImage], or `null` if absent.
  static RawImage? _extractRawImage(Widget widget) {
    if (widget is RawImage) {
      return widget;
    }
    if (widget is Semantics && widget.child is RawImage) {
      return widget.child! as RawImage;
    }
    return null;
  }

  /// 按无障碍配置为子组件按需包裹 [Semantics] 节点。
  ///
  /// Wraps [child] with [Semantics] unless [excludeFromSemantics] is `true`.
  ///
  /// 参数 / Parameters:
  /// - [child]: 待包裹的子组件 / Child widget to annotate.
  ///
  /// 返回 / Returns:
  /// 包裹后的组件或原始子组件 / Semantics-wrapped widget or original [child].
  Widget _wrapWithSemanticsIfNeeded(Widget child) {
    if (excludeFromSemantics) {
      return child;
    }
    return Semantics(
      container: semanticLabel != null,
      image: true,
      label: semanticLabel ?? '',
      child: child,
    );
  }

  /// 为自定义 [imageBuilder] 返回的组件补充合理布局约束，避免在无界父容器中尺寸坍缩。
  ///
  /// Applies explicit or natural-aspect-ratio constraints around [built] so custom
  /// [imageBuilder] widgets do not collapse inside unbounded parents.
  ///
  /// 参数 / Parameters:
  /// - [built]: [imageBuilder] 返回的自定义组件 / Widget returned by [imageBuilder].
  /// - [rawImage]: 可选已解码的 [RawImage]，用于读取图像固有宽高 / Optional decoded [RawImage] used for natural dimensions.
  ///
  /// 返回 / Returns:
  /// 应用约束后的组件 / Constrained widget ready for layout.
  Widget _wrapImageBuilderResult(Widget built, RawImage? rawImage) {
    final ui.Image? decoded = rawImage?.image;
    final double imgScale = (rawImage?.scale != null && rawImage!.scale > 0)
        ? rawImage.scale
        : (scale > 0 ? scale : 1.0);
    final double? naturalWidth = decoded != null && decoded.width > 0
        ? decoded.width / imgScale
        : null;
    final double? naturalHeight = decoded != null && decoded.height > 0
        ? decoded.height / imgScale
        : null;

    bool hasOwnBoundedWidth = false;
    bool hasOwnBoundedHeight = false;
    if (built is Container && built.constraints != null) {
      hasOwnBoundedWidth = built.constraints!.hasBoundedWidth;
      hasOwnBoundedHeight = built.constraints!.hasBoundedHeight;
    } else if (built is SizedBox) {
      hasOwnBoundedWidth = built.width != null;
      hasOwnBoundedHeight = built.height != null;
    } else if (built is ConstrainedBox) {
      hasOwnBoundedWidth = built.constraints.hasBoundedWidth;
      hasOwnBoundedHeight = built.constraints.hasBoundedHeight;
    }

    Widget result = built;
    if (width != null || height != null) {
      result = SizedBox(width: width, height: height, child: result);
    }

    if (width == null || height == null) {
      final double aspectRatio =
          (naturalWidth != null && naturalHeight != null && naturalHeight > 0)
          ? naturalWidth / naturalHeight
          : 1.0;
      final double fallbackWidth =
          width ??
          (hasOwnBoundedWidth
              ? double.infinity
              : (height != null
                    ? height! * aspectRatio
                    : (naturalWidth ?? 100.0)));
      final double fallbackHeight =
          height ??
          (hasOwnBoundedHeight
              ? double.infinity
              : (width != null
                    ? width! / aspectRatio
                    : (naturalHeight ?? 100.0)));

      result = ConstrainedBox(
        constraints: BoxConstraints(
          minWidth: hasOwnBoundedWidth ? 0.0 : fallbackWidth,
          maxWidth: fallbackWidth,
          minHeight: hasOwnBoundedHeight ? 0.0 : fallbackHeight,
          maxHeight: fallbackHeight,
        ),
        child: result,
      );
    }

    return result;
  }

  /// 构建使用硬件加速单次圆角直绘的 [_RoundedRawImage] 组件。
  ///
  /// Builds the hardware-accelerated single-pass [_RoundedRawImage] widget.
  ///
  /// 参数 / Parameters:
  /// - [context]: 构建上下文 / Build context.
  /// - [rawImage]: 已解码的 [RawImage] 源节点 / Decoded [RawImage] source.
  /// - [opacity]: 当前绘制不透明度（0.0..1.0）/ Current paint opacity (`0.0..1.0`).
  ///
  /// 返回 / Returns:
  /// 带无障碍语义包裹的圆角图像组件 / Semantics-wrapped rounded image widget.
  Widget _buildRoundedRawImage(
    BuildContext context,
    RawImage rawImage, {
    required double opacity,
  }) {
    final Widget rounded = _RoundedRawImage(
      image: rawImage.image,
      width: width,
      height: height,
      scale: rawImage.scale,
      borderRadius: borderRadius!,
      fit: fit,
      alignment: alignment,
      repeat: repeat,
      matchTextDirection: matchTextDirection,
      textDirection: Directionality.maybeOf(context),
      color: color,
      colorBlendMode: colorBlendMode,
      filterQuality: filterQuality,
      opacity: opacity,
    );
    return _wrapWithSemanticsIfNeeded(rounded);
  }

  /// 构建图片渲染树，包含占位、进度、圆角直绘、淡入过渡及错误处理。
  ///
  /// Builds the image widget tree with placeholder, progress, rounded-canvas
  /// fast path, fade-in animation, and error fallback handling.
  ///
  /// 参数 / Parameters:
  /// - [context]: 构建上下文 / Build context.
  ///
  /// 返回 / Returns:
  /// 渲染后的图片子树 / Rendered image [Widget] subtree.
  @override
  Widget build(BuildContext context) {
    final CachedNetworkImageProvider provider = imageProvider;
    final bool hasRoundedCorners =
        borderRadius != null && borderRadius != BorderRadius.zero;
    bool hasFrameLoaded = false;

    return Image(
      image: provider,
      width: width,
      height: height,
      fit: fit,
      alignment: alignment,
      repeat: repeat,
      matchTextDirection: matchTextDirection,
      color: color,
      colorBlendMode: colorBlendMode,
      filterQuality: filterQuality,
      semanticLabel: semanticLabel,
      excludeFromSemantics: excludeFromSemantics,
      gaplessPlayback: gaplessPlayback,
      frameBuilder:
          (
            BuildContext context,
            Widget child,
            int? frame,
            bool wasSynchronouslyLoaded,
          ) {
            hasFrameLoaded = frame != null;

            if (frame == null && !wasSynchronouslyLoaded) {
              if (placeholder != null) {
                return SizedBox(
                  width: width,
                  height: height,
                  child: placeholder!(context, imageUrl),
                );
              }
              if (progressIndicatorBuilder != null) {
                return SizedBox(
                  width: width,
                  height: height,
                  child: progressIndicatorBuilder!(context, imageUrl, null),
                );
              }
              return SizedBox(width: width, height: height);
            }

            final RawImage? rawImage = _extractRawImage(child);

            if (imageBuilder == null &&
                hasRoundedCorners &&
                rawImage?.image != null) {
              if (wasSynchronouslyLoaded || fadeInDuration == Duration.zero) {
                return _buildRoundedRawImage(context, rawImage!, opacity: 1.0);
              }
              return TweenAnimationBuilder<double>(
                tween: Tween<double>(begin: 0.0, end: 1.0),
                duration: fadeInDuration,
                curve: fadeInCurve,
                builder: (BuildContext context, double opacity, Widget? _) {
                  return _buildRoundedRawImage(
                    context,
                    rawImage!,
                    opacity: opacity,
                  );
                },
              );
            }

            final Widget resolvedChild = imageBuilder != null
                ? _wrapImageBuilderResult(
                    imageBuilder!(context, provider),
                    rawImage,
                  )
                : child;

            if (wasSynchronouslyLoaded || fadeInDuration == Duration.zero) {
              return resolvedChild;
            }

            return TweenAnimationBuilder<double>(
              tween: Tween<double>(begin: 0.01, end: 1.0),
              duration: fadeInDuration,
              curve: fadeInCurve,
              builder:
                  (BuildContext context, double opacity, Widget? animChild) {
                    return Opacity(opacity: opacity, child: animChild);
                  },
              child: resolvedChild,
            );
          },
      loadingBuilder: progressIndicatorBuilder != null
          ? (
              BuildContext context,
              Widget child,
              ImageChunkEvent? loadingProgress,
            ) {
              if (loadingProgress == null || hasFrameLoaded) {
                return child;
              }
              return SizedBox(
                width: width,
                height: height,
                child: progressIndicatorBuilder!(
                  context,
                  imageUrl,
                  loadingProgress,
                ),
              );
            }
          : null,
      errorBuilder:
          (BuildContext context, Object error, StackTrace? stackTrace) {
            if (errorBuilder != null) {
              return SizedBox(
                width: width,
                height: height,
                child: errorBuilder!(context, imageUrl, error, stackTrace),
              );
            }
            return SizedBox(
              width: width,
              height: height,
              child: const Center(
                child: Icon(Icons.broken_image_outlined, color: Colors.grey),
              ),
            );
          },
    );
  }
}

/// 轻量级叶子 [RenderObjectWidget]，直接在 [Canvas] 上通过 `ui.ImageShader` 绘制圆角图片，
/// 避免创建 `ClipRRectLayer` 或触发 `saveLayer` 离屏渲染。
///
/// A lightweight leaf [RenderObjectWidget] that paints a decoded [ui.Image] with
/// rounded corners directly on the [Canvas] without creating a `ClipRRectLayer`
/// or triggering `saveLayer` offscreen rendering.
class _RoundedRawImage extends LeafRenderObjectWidget {
  /// 构造内部圆角直绘组件。
  ///
  /// Constructs the internal rounded-image leaf widget.
  const _RoundedRawImage({
    required this.image,
    required this.width,
    required this.height,
    required this.scale,
    required this.borderRadius,
    required this.fit,
    required this.alignment,
    required this.repeat,
    required this.matchTextDirection,
    required this.textDirection,
    required this.color,
    required this.colorBlendMode,
    required this.filterQuality,
    required this.opacity,
  });

  /// 已解码图像句柄 / Decoded [ui.Image] handle.
  final ui.Image? image;

  /// 目标宽度 / Target width.
  final double? width;

  /// 目标高度 / Target height.
  final double? height;

  /// 缩放系数 / Scale factor.
  final double scale;

  /// 圆角半径 / Corner radius geometry.
  final BorderRadiusGeometry borderRadius;

  /// 填充适配模式 / Box fit mode.
  final BoxFit? fit;

  /// 对齐方式 / Alignment geometry.
  final AlignmentGeometry alignment;

  /// 重复平铺模式 / Image repeat mode.
  final ImageRepeat repeat;

  /// 是否跟随文本方向镜像 / Whether to match text direction.
  final bool matchTextDirection;

  /// 解析后的文本方向 / Resolved text direction.
  final TextDirection? textDirection;

  /// 着色颜色 / Optional tint color.
  final Color? color;

  /// 着色混合模式 / Optional blend mode.
  final BlendMode? colorBlendMode;

  /// 滤波质量 / Sampling filter quality.
  final FilterQuality filterQuality;

  /// 不透明度（0.0..1.0）/ Opacity between 0.0 and 1.0.
  final double opacity;

  /// 创建对应的 [_RenderRoundedImage] 渲染对象。
  ///
  /// Creates the corresponding [_RenderRoundedImage] render object.
  @override
  RenderObject createRenderObject(BuildContext context) {
    return _RenderRoundedImage(
      image,
      width,
      height,
      scale,
      borderRadius,
      fit,
      alignment,
      repeat,
      matchTextDirection,
      textDirection,
      color,
      colorBlendMode,
      filterQuality,
      opacity,
    );
  }

  /// 将组件属性同步更新至现有 [_RenderRoundedImage]。
  ///
  /// Updates the existing [_RenderRoundedImage] with the latest widget fields.
  ///
  /// 参数 / Parameters:
  /// - [context]: 构建上下文 / Build context.
  /// - [renderObject]: 待更新的圆角图像渲染对象 / Existing [_RenderRoundedImage] to update.
  @override
  void updateRenderObject(
    BuildContext context,
    covariant _RenderRoundedImage renderObject,
  ) {
    renderObject
      ..image = image
      ..width = width
      ..height = height
      ..scale = scale
      ..borderRadius = borderRadius
      ..fit = fit
      ..alignment = alignment
      ..repeat = repeat
      ..matchTextDirection = matchTextDirection
      ..textDirection = textDirection
      ..color = color
      ..colorBlendMode = colorBlendMode
      ..filterQuality = filterQuality
      ..opacity = opacity;
  }
}

/// 使用缓存 `ui.ImageShader` 单次绘制圆角图像的自定义 [RenderBox]。
///
/// Custom [RenderBox] that paints rounded images in a single draw call using a
/// cached `ui.ImageShader` and `Canvas.drawRRect`.
class _RenderRoundedImage extends RenderBox {
  /// 构造 [_RenderRoundedImage] 渲染盒。
  ///
  /// Constructs a [_RenderRoundedImage] render box.
  _RenderRoundedImage(
    this._image,
    this._width,
    this._height,
    this._scale,
    this._borderRadius,
    this._fit,
    this._alignment,
    this._repeat,
    this._matchTextDirection,
    this._textDirection,
    this._color,
    this._colorBlendMode,
    this._filterQuality,
    this._opacity,
  );

  ui.Image? _image;

  /// 更新待绘制的 [ui.Image] 并在尺寸变化时触发重新布局。
  ///
  /// Sets the [ui.Image] to paint and invalidates the cached shader.
  set image(ui.Image? value) {
    if (identical(value, _image)) return;
    final bool sizeChanged =
        value?.width != _image?.width || value?.height != _image?.height;
    _image = value;
    _invalidateShader();
    if (sizeChanged && (_width == null || _height == null)) {
      markNeedsLayout();
    } else {
      markNeedsPaint();
    }
  }

  double? _width;

  /// 更新目标宽度 / Sets target width.
  set width(double? value) {
    if (value == _width) return;
    _width = value;
    _invalidateShader();
    markNeedsLayout();
  }

  double? _height;

  /// 更新目标高度 / Sets target height.
  set height(double? value) {
    if (value == _height) return;
    _height = value;
    _invalidateShader();
    markNeedsLayout();
  }

  double _scale;

  /// 更新缩放系数 / Sets image scale factor.
  set scale(double value) {
    if (value == _scale) return;
    _scale = value;
    _invalidateShader();
    markNeedsLayout();
  }

  BorderRadiusGeometry _borderRadius;

  /// 更新圆角几何描述 / Sets corner radius geometry.
  set borderRadius(BorderRadiusGeometry value) {
    if (value == _borderRadius) return;
    _borderRadius = value;
    markNeedsPaint();
  }

  BoxFit? _fit;

  /// 更新适配模式 / Sets box fit mode.
  set fit(BoxFit? value) {
    if (value == _fit) return;
    _fit = value;
    _invalidateShader();
    markNeedsPaint();
  }

  AlignmentGeometry _alignment;

  /// 更新对齐方式 / Sets alignment geometry.
  set alignment(AlignmentGeometry value) {
    if (value == _alignment) return;
    _alignment = value;
    _invalidateShader();
    markNeedsPaint();
  }

  ImageRepeat _repeat;

  /// 更新平铺模式 / Sets image repeat mode.
  set repeat(ImageRepeat value) {
    if (value == _repeat) return;
    _repeat = value;
    _invalidateShader();
    markNeedsPaint();
  }

  bool _matchTextDirection;

  /// 更新 RTL 镜像标志 / Sets text direction mirroring flag.
  set matchTextDirection(bool value) {
    if (value == _matchTextDirection) return;
    _matchTextDirection = value;
    _invalidateShader();
    markNeedsPaint();
  }

  TextDirection? _textDirection;

  /// 更新文本方向 / Sets text direction.
  set textDirection(TextDirection? value) {
    if (value == _textDirection) return;
    _textDirection = value;
    _invalidateShader();
    markNeedsPaint();
  }

  Color? _color;

  /// 更新着色颜色 / Sets tint color.
  set color(Color? value) {
    if (value == _color) return;
    _color = value;
    markNeedsPaint();
  }

  BlendMode? _colorBlendMode;

  /// 更新着色混合模式 / Sets tint blend mode.
  set colorBlendMode(BlendMode? value) {
    if (value == _colorBlendMode) return;
    _colorBlendMode = value;
    markNeedsPaint();
  }

  FilterQuality _filterQuality;

  /// 更新滤波采样质量 / Sets filter quality.
  set filterQuality(FilterQuality value) {
    if (value == _filterQuality) return;
    _filterQuality = value;
    markNeedsPaint();
  }

  double _opacity;

  /// 更新不透明度 / Sets paint opacity.
  set opacity(double value) {
    if (value == _opacity) return;
    _opacity = value;
    markNeedsPaint();
  }

  ui.ImageShader? _cachedShader;
  Rect? _cachedShaderRect;

  /// 释放并置空缓存的 GPU `ui.ImageShader` 与对应矩形区域。
  ///
  /// Disposes and clears the cached GPU `ui.ImageShader` and its target rect.
  void _invalidateShader() {
    _cachedShader?.dispose();
    _cachedShader = null;
    _cachedShaderRect = null;
  }

  /// 释放缓存的 GPU `ui.ImageShader` 资源。
  ///
  /// Disposes the cached GPU `ui.ImageShader` resource.
  @override
  void dispose() {
    _invalidateShader();
    super.dispose();
  }

  /// 根据父级约束与图像固有比例计算目标渲染尺寸。
  ///
  /// Computes the target render size from [constraints] while preserving the image aspect ratio.
  ///
  /// 参数 / Parameters:
  /// - [constraints]: 父级传入的布局约束 / Incoming box constraints.
  ///
  /// 返回 / Returns:
  /// 约束后的目标尺寸 / Constrained layout [Size].
  Size _sizeForConstraints(BoxConstraints constraints) {
    constraints = BoxConstraints.tightFor(
      width: _width,
      height: _height,
    ).enforce(constraints);

    if (_image == null) {
      return constraints.smallest;
    }

    return constraints.constrainSizeAndAttemptToPreserveAspectRatio(
      Size(
        _image!.width.toDouble() / _scale,
        _image!.height.toDouble() / _scale,
      ),
    );
  }

  /// 计算最小固有宽度 / Computes minimum intrinsic width.
  ///
  /// 参数 / Parameters:
  /// - [height]: 约束高度 / Constraining height.
  ///
  /// 返回 / Returns:
  /// 最小固有宽度（逻辑像素）/ Minimum intrinsic width in logical pixels.
  @override
  double computeMinIntrinsicWidth(double height) {
    assert(height >= 0.0);
    if (_width == null && _height == null) {
      return 0.0;
    }
    return _sizeForConstraints(BoxConstraints.tightForFinite(height: height))
        .width;
  }

  /// 计算最大固有宽度 / Computes maximum intrinsic width.
  ///
  /// 参数 / Parameters:
  /// - [height]: 约束高度 / Constraining height.
  ///
  /// 返回 / Returns:
  /// 最大固有宽度（逻辑像素）/ Maximum intrinsic width in logical pixels.
  @override
  double computeMaxIntrinsicWidth(double height) {
    assert(height >= 0.0);
    return _sizeForConstraints(BoxConstraints.tightForFinite(height: height))
        .width;
  }

  /// 计算最小固有高度 / Computes minimum intrinsic height.
  ///
  /// 参数 / Parameters:
  /// - [width]: 约束宽度 / Constraining width.
  ///
  /// 返回 / Returns:
  /// 最小固有高度（逻辑像素）/ Minimum intrinsic height in logical pixels.
  @override
  double computeMinIntrinsicHeight(double width) {
    assert(width >= 0.0);
    if (_width == null && _height == null) {
      return 0.0;
    }
    return _sizeForConstraints(BoxConstraints.tightForFinite(width: width))
        .height;
  }

  /// 计算最大固有高度 / Computes maximum intrinsic height.
  ///
  /// 参数 / Parameters:
  /// - [width]: 约束宽度 / Constraining width.
  ///
  /// 返回 / Returns:
  /// 最大固有高度（逻辑像素）/ Maximum intrinsic height in logical pixels.
  @override
  double computeMaxIntrinsicHeight(double width) {
    assert(width >= 0.0);
    return _sizeForConstraints(BoxConstraints.tightForFinite(width: width))
        .height;
  }

  /// 始终命中自身区域 / Always accepts hit tests within bounds.
  ///
  /// 参数 / Parameters:
  /// - [position]: 本地坐标点 / Local hit-test offset.
  ///
  /// 返回 / Returns:
  /// 始终返回 `true` / Always returns `true`.
  @override
  bool hitTestSelf(Offset position) => true;

  /// 执行无副作用试算布局 / Computes dry layout size for [constraints].
  @override
  Size computeDryLayout(BoxConstraints constraints) {
    return _sizeForConstraints(constraints);
  }

  /// 计算并应用当前渲染盒最终尺寸 / Performs layout to compute final [size].
  @override
  void performLayout() {
    size = _sizeForConstraints(constraints);
  }

  /// 在 [context] 画布上绘制圆角图像（优先使用单次 `ImageShader` 快速路径）。
  ///
  /// Paints the rounded image onto [context]'s canvas using a single-pass
  /// `ui.ImageShader` fast path when bounds are fully covered.
  ///
  /// 参数 / Parameters:
  /// - [context]: 绘制上下文 / Painting context providing the target canvas.
  /// - [offset]: 绘制起始偏移 / Painting origin offset.
  @override
  void paint(PaintingContext context, Offset offset) {
    final ui.Image? img = _image;
    if (img == null || size.isEmpty || _opacity <= 0.0) {
      return;
    }

    final Rect rect = offset & size;
    final TextDirection resolvedDirection = _textDirection ?? TextDirection.ltr;
    final RRect rrect = _borderRadius.resolve(resolvedDirection).toRRect(rect);
    if (rrect.isEmpty) {
      return;
    }

    final Size inputSize = Size(img.width.toDouble(), img.height.toDouble());
    final BoxFit effectiveFit = _fit ?? BoxFit.scaleDown;
    final FittedSizes fittedSizes = applyBoxFit(
      effectiveFit,
      Size(inputSize.width / _scale, inputSize.height / _scale),
      rect.size,
    );
    final Size sourceSize = fittedSizes.source * _scale;
    final Size destinationSize = fittedSizes.destination;
    if (sourceSize.isEmpty || destinationSize.isEmpty) {
      return;
    }

    final Alignment resolvedAlignment = _alignment.resolve(resolvedDirection);
    final Rect destinationRect = resolvedAlignment.inscribe(
      destinationSize,
      rect,
    );
    final Rect sourceRect = resolvedAlignment.inscribe(
      sourceSize,
      Offset.zero & inputSize,
    );

    final bool coversFullBounds =
        _repeat == ImageRepeat.noRepeat &&
        destinationRect.left <= rect.left + 0.5 &&
        destinationRect.top <= rect.top + 0.5 &&
        destinationRect.right >= rect.right - 0.5 &&
        destinationRect.bottom >= rect.bottom - 0.5;

    if (coversFullBounds) {
      if (_cachedShader == null || _cachedShaderRect != rect) {
        _cachedShader?.dispose();
        final bool flipHorizontally =
            _matchTextDirection && resolvedDirection == TextDirection.rtl;
        final double scaleX = flipHorizontally
            ? -destinationRect.width / sourceRect.width
            : destinationRect.width / sourceRect.width;
        final double scaleY = destinationRect.height / sourceRect.height;
        final double translateX = flipHorizontally
            ? destinationRect.right - sourceRect.left * scaleX
            : destinationRect.left - sourceRect.left * scaleX;
        final double translateY = destinationRect.top - sourceRect.top * scaleY;

        final Float64List matrix4 = Float64List(16)
          ..[0] = scaleX
          ..[5] = scaleY
          ..[10] = 1.0
          ..[12] = translateX
          ..[13] = translateY
          ..[15] = 1.0;

        _cachedShader = ui.ImageShader(
          img,
          TileMode.clamp,
          TileMode.clamp,
          matrix4,
        );
        _cachedShaderRect = rect;
      }

      final Paint paint = Paint()
        ..isAntiAlias = true
        ..filterQuality = _filterQuality
        ..shader = _cachedShader;

      if (_opacity < 1.0) {
        paint.color = Color.fromRGBO(255, 255, 255, _opacity.clamp(0.0, 1.0));
      }
      if (_color != null) {
        paint.colorFilter = ColorFilter.mode(
          _color!,
          _colorBlendMode ?? BlendMode.srcIn,
        );
      }

      context.canvas.drawRRect(rrect, paint);
      return;
    }

    final Canvas canvas = context.canvas;
    canvas.save();
    canvas.clipRRect(rrect, doAntiAlias: true);
    paintImage(
      canvas: canvas,
      rect: rect,
      image: img,
      scale: _scale,
      fit: _fit,
      alignment: resolvedAlignment,
      repeat: _repeat,
      flipHorizontally:
          _matchTextDirection && resolvedDirection == TextDirection.rtl,
      opacity: _opacity.clamp(0.0, 1.0),
      colorFilter: _color != null
          ? ColorFilter.mode(_color!, _colorBlendMode ?? BlendMode.srcIn)
          : null,
      filterQuality: _filterQuality,
      isAntiAlias: true,
    );
    canvas.restore();
  }
}
