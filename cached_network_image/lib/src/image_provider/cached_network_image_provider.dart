import 'dart:async'
    show Future, StreamController, StreamTransformer, scheduleMicrotask;
import 'dart:ui' as ui show Codec, FrameInfo;

import 'package:cached_network_image/src/image_provider/multi_image_stream_completer.dart';
import 'package:cached_network_image_platform_interface/cached_network_image_platform_interface.dart'
    show ErrorListener, ImageRenderMethodForWeb;
import 'package:cached_network_image_platform_interface/cached_network_image_platform_interface.dart'
    if (dart.library.io) '_image_loader.dart'
    if (dart.library.js_interop) 'package:cached_network_image_web/cached_network_image_web.dart'
    show ImageLoader;
import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_cache_manager/flutter_cache_manager.dart';

/// IO implementation of the CachedNetworkImageProvider; the ImageProvider to
/// load network images using a cache.
@immutable
class CachedNetworkImageProvider
    extends ImageProvider<CachedNetworkImageProvider> {
  /// Creates an ImageProvider which loads an image from the [url], using the [scale].
  /// When the image fails to load [errorListener] is called.
  const CachedNetworkImageProvider(
    this.url, {
    this.maxHeight,
    this.maxWidth,
    this.scale = 1.0,
    this.errorListener,
    this.headers,
    this.cacheManager,
    this.cacheKey,
    this.imageRenderMethodForWeb = ImageRenderMethodForWeb.HtmlImage,
    this.minFrameDuration,
  });

  /// CacheManager from which the image files are loaded.
  final BaseCacheManager? cacheManager;

  /// The default cache manager used for image caching.
  static BaseCacheManager defaultCacheManager = DefaultCacheManager();

  /// Web url of the image to load
  final String url;

  /// Cache key of the image to cache
  final String? cacheKey;

  /// Scale of the image
  final double scale;

  /// Listener to be called when images fails to load.
  final ErrorListener? errorListener;

  /// Set headers for the image provider, for example for authentication
  final Map<String, String>? headers;

  /// Maximum height of the loaded image. If not null and using an
  /// [ImageCacheManager] the image is resized on disk to fit the height.
  final int? maxHeight;

  /// Maximum width of the loaded image. If not null and using an
  /// [ImageCacheManager] the image is resized on disk to fit the width.
  final int? maxWidth;

  /// Render option for images on the web platform.
  final ImageRenderMethodForWeb imageRenderMethodForWeb;

  /// {@macro cached_network_image.minFrameDuration}
  final Duration? minFrameDuration;

  @override
  Future<CachedNetworkImageProvider> obtainKey(
    ImageConfiguration configuration,
  ) {
    return SynchronousFuture<CachedNetworkImageProvider>(this);
  }

  @Deprecated('loadBuffer is deprecated, use loadImage instead')
  @override
  ImageStreamCompleter loadBuffer(
    CachedNetworkImageProvider key,
    DecoderBufferCallback decode,
  ) {
    final chunkEvents = StreamController<ImageChunkEvent>();
    return _createCompleter(
      key,
      _loadBufferAsync(key, chunkEvents, decode),
      chunkEvents,
    );
  }

  @Deprecated('_loadBufferAsync is deprecated, use _loadImageAsync instead')
  Stream<ui.Codec> _loadBufferAsync(
    CachedNetworkImageProvider key,
    StreamController<ImageChunkEvent> chunkEvents,
    DecoderBufferCallback decode,
  ) {
    assert(key == this);
    return ImageLoader().loadBufferAsync(
      url,
      cacheKey,
      chunkEvents,
      decode,
      cacheManager ?? defaultCacheManager,
      maxHeight,
      maxWidth,
      headers,
      imageRenderMethodForWeb,
      () => PaintingBinding.instance.imageCache.evict(key),
    );
  }

  @override
  ImageStreamCompleter loadImage(
    CachedNetworkImageProvider key,
    ImageDecoderCallback decode,
  ) {
    final chunkEvents = StreamController<ImageChunkEvent>();
    return _createCompleter(
      key,
      _loadImageAsync(key, chunkEvents, decode),
      chunkEvents,
    );
  }

  MultiImageStreamCompleter _createCompleter(
    CachedNetworkImageProvider key,
    Stream<ui.Codec> codec,
    StreamController<ImageChunkEvent> chunkEvents,
  ) {
    final errorListener = this.errorListener;
    // The error listener marks errors as handled, but it also keeps the
    // completer alive. Remove it once loading is done and the first frame of
    // every codec has decoded or failed. Later animation frames are not covered.
    late final MultiImageStreamCompleter completer;
    late final ImageStreamListener listener;
    var attached = errorListener != null;
    var loadingDone = false;
    var unsettledCodecs = 0;
    void maybeDetach() {
      if (attached && loadingDone && unsettledCodecs == 0) {
        attached = false;
        completer.removeListener(listener);
      }
    }

    // Deferred, so a frame error being reported still finds the listener.
    void detachLater() => scheduleMicrotask(maybeDetach);

    if (errorListener != null) {
      codec = codec.transform(
        StreamTransformer.fromHandlers(
          handleData: (codec, sink) {
            unsettledCodecs++;
            sink.add(
              _SettleTrackingCodec(codec, () {
                unsettledCodecs--;
                detachLater();
              }),
            );
          },
          handleDone: (sink) {
            sink.close();
            loadingDone = true;
            detachLater();
          },
        ),
      );
    }

    completer = MultiImageStreamCompleter(
      codec: codec,
      chunkEvents: chunkEvents.stream,
      scale: key.scale,
      minFrameDuration: key.minFrameDuration,
      debugLabel: key.url,
      informationCollector: () => <DiagnosticsNode>[
        DiagnosticsProperty<ImageProvider>('Image provider', this),
        DiagnosticsProperty<CachedNetworkImageProvider>('Image key', key),
      ],
    );

    if (errorListener != null) {
      listener = ImageStreamListener((image, _) {
        image.dispose();
        maybeDetach();
      }, onError: (Object error, _) => errorListener(error));
      completer.addListener(listener);
    }

    return completer;
  }

  Stream<ui.Codec> _loadImageAsync(
    CachedNetworkImageProvider key,
    StreamController<ImageChunkEvent> chunkEvents,
    ImageDecoderCallback decode,
  ) {
    assert(key == this);
    return ImageLoader().loadImageAsync(
      url,
      cacheKey,
      chunkEvents,
      decode,
      cacheManager ?? defaultCacheManager,
      maxHeight,
      maxWidth,
      headers,
      imageRenderMethodForWeb,
      () => PaintingBinding.instance.imageCache.evict(key),
    );
  }

  @override
  bool operator ==(Object other) {
    if (other is CachedNetworkImageProvider) {
      return ((cacheKey ?? url) == (other.cacheKey ?? other.url)) &&
          scale == other.scale &&
          maxHeight == other.maxHeight &&
          maxWidth == other.maxWidth &&
          minFrameDuration == other.minFrameDuration;
    }
    return false;
  }

  @override
  int get hashCode => Object.hash(
    cacheKey ?? url,
    scale,
    maxHeight,
    maxWidth,
    minFrameDuration,
  );

  @override
  String toString() =>
      'CachedNetworkImageProvider("$url", scale: $scale'
      '${minFrameDuration == null ? '' : ', minFrameDuration: $minFrameDuration'})';
}

/// Calls [_onSettled] once the first frame has decoded or failed, or when the
/// codec is disposed before that.
class _SettleTrackingCodec implements ui.Codec {
  _SettleTrackingCodec(this._codec, this._onSettled);

  final ui.Codec _codec;
  void Function()? _onSettled;

  void _settle() {
    final onSettled = _onSettled;
    _onSettled = null;
    onSettled?.call();
  }

  @override
  int get frameCount => _codec.frameCount;

  @override
  int get repetitionCount => _codec.repetitionCount;

  @override
  Future<ui.FrameInfo> getNextFrame() =>
      Future.sync(_codec.getNextFrame).whenComplete(_settle);

  @override
  void dispose() {
    _settle();
    _codec.dispose();
  }
}
