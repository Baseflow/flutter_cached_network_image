import 'package:cached_network_image/src/image_provider/multi_image_stream_completer.dart';
import 'package:cached_network_image_platform_interface/cached_network_image_platform_interface.dart'
    show ImageRenderMethodForWeb;
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

/// Overrides [kIsWeb] in [detectsDiskCacheHits], for tests.
@visibleForTesting
bool? debugIsWebOverride;

/// Whether the image is loaded through the cache manager, whose download
/// progress tells a download apart from a disk cache hit.
///
/// That holds on IO and on web with [ImageRenderMethodForWeb.HttpGet]. With
/// [ImageRenderMethodForWeb.HtmlImage] the browser loads the image and its
/// chunk events say nothing about the cache: CanvasKit always reports one,
/// skwasm none.
bool detectsDiskCacheHits(ImageRenderMethodForWeb method) =>
    !(debugIsWebOverride ?? kIsWeb) ||
    method == ImageRenderMethodForWeb.HttpGet;

/// Builds its child with `fade` false once the first frame of [image] arrives
/// without a download, so an image read from the disk cache shows at once
/// instead of fading in like a download.
///
/// [Image] only skips the fade for a frame it gets synchronously, from the
/// [ImageCache]. A disk cache hit still reads and decodes the file
/// asynchronously, so without this it would fade in like a download.
///
/// With [gaplessPlayback], an image that replaces one already shown keeps the
/// cross-fade, as OctoImage does for an [ImageCache] hit.
class DiskCacheFade extends StatefulWidget {
  /// Creates a [DiskCacheFade].
  const DiskCacheFade({
    super.key,
    required this.image,
    required this.gaplessPlayback,
    required this.builder,
  });

  /// The provider the child resolves, so both share one [ImageStream].
  final ImageProvider image;

  /// Whether the child keeps showing the old image while a new one loads.
  final bool gaplessPlayback;

  /// Builds the child, with `fade` false for a disk cache hit.
  final Widget Function(BuildContext context, bool fade) builder;

  @override
  State<DiskCacheFade> createState() => _DiskCacheFadeState();
}

class _DiskCacheFadeState extends State<DiskCacheFade> {
  ImageStream? _stream;
  ImageStreamListener? _listener;
  bool _fade = true;

  /// Whether the current image has shown a frame.
  bool _hasShown = false;

  /// Whether the child cross-fades from an earlier image, like OctoImage's
  /// previous handler under gapless playback.
  bool _replacesShownImage = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _resolve();
  }

  @override
  void didUpdateWidget(DiskCacheFade oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.image != oldWidget.image) _resolve();
  }

  @override
  void dispose() {
    _stopListening();
    super.dispose();
  }

  void _resolve() {
    final stream = widget.image.resolve(createLocalImageConfiguration(context));
    if (stream.key == _stream?.key) return;
    if (_stream != null) {
      // Mirrors OctoImage: under gapless playback the last image that showed
      // stays as the cross-fade source until a new one shows.
      _replacesShownImage =
          widget.gaplessPlayback && (_hasShown || _replacesShownImage);
    }
    _stopListening();
    _stream = stream;
    _fade = true;
    _hasShown = false;
    // No onError: errors stay with Image and FlutterError as before.
    final listener = ImageStreamListener(_handleImage);
    _listener = listener;
    stream.addListener(listener);
  }

  void _handleImage(ImageInfo imageInfo, bool synchronousCall) {
    imageInfo.dispose();
    _hasShown = true;
    final replaces = _replacesShownImage;
    _replacesShownImage = false;
    if (synchronousCall) {
      // A memory cache hit, which Image already shows without a fade. This
      // runs inside addListener, during build, so unsubscribe after it.
      final stream = _stream;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (identical(stream, _stream)) _stopListening();
      });
      return;
    }
    // Only the first frame decides; staying subscribed would keep an animated
    // image decoding while Image has paused it.
    _stopListening();
    if (replaces) return;
    final completer = _stream?.completer;
    final downloaded =
        completer is! MultiImageStreamCompleter ||
        reportedChunkEvents(completer);
    if (!downloaded) setState(() => _fade = false);
  }

  void _stopListening() {
    final listener = _listener;
    if (listener == null) return;
    _listener = null;
    _stream?.removeListener(listener);
  }

  @override
  Widget build(BuildContext context) => widget.builder(context, _fade);
}
