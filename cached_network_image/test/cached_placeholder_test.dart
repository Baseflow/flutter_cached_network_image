import 'package:cached_network_image/cached_network_image.dart';
import 'package:cached_network_image/src/disk_cache_fade.dart';
import 'package:cached_network_image_platform_interface/cached_network_image_platform_interface.dart';
import 'package:file/file.dart' show File;
import 'package:file/memory.dart';
import 'package:flutter_cache_manager/flutter_cache_manager.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mocktail/mocktail.dart';

import 'fake_cache_manager.dart';
import 'image_data.dart';

/// What one frame shows: whether the placeholder is on screen, and the opacity
/// the image is painted with (null while it has no decoded frame).
typedef _Frame = ({bool placeholder, double? imageOpacity});

_Frame _frame(WidgetTester tester) {
  final placeholder = find.byType(Placeholder).evaluate().isNotEmpty;
  final rawImage = find.byType(RawImage);
  if (rawImage.evaluate().isEmpty ||
      tester.widget<RawImage>(rawImage).image == null) {
    return (placeholder: placeholder, imageOpacity: null);
  }
  var opacity = 1.0;
  for (final fade in tester.widgetList<FadeTransition>(
    find.ancestor(of: rawImage, matching: find.byType(FadeTransition)),
  )) {
    opacity *= fade.opacity.value;
  }
  return (placeholder: placeholder, imageOpacity: opacity);
}

/// The opacity the newest decoded frame of [url] is painted with, or null
/// while [url] has no decoded frame on screen.
double? _opacityOf(WidgetTester tester, String url) {
  for (final element in find.byType(RawImage).evaluate().toList().reversed) {
    final raw = element.widget as RawImage;
    if (raw.image == null || raw.debugImageLabel != url) continue;
    var opacity = 1.0;
    for (final fade in tester.widgetList<FadeTransition>(
      find.ancestor(
        of: find.byWidget(raw),
        matching: find.byType(FadeTransition),
      ),
    )) {
      opacity *= fade.opacity.value;
    }
    return opacity;
  }
  return null;
}

Widget _app(Widget child) => MaterialApp(home: Center(child: child));

class _NoProgressCacheManager extends Mock implements BaseCacheManager {}

/// Serves [bytes] for any url, as a server would.
class _BytesFileService extends FileService {
  _BytesFileService(this.bytes);

  final List<int> bytes;
  int requests = 0;

  @override
  Future<FileServiceResponse> get(
    String url, {
    Map<String, String>? headers,
  }) async {
    requests++;
    return _BytesResponse(bytes);
  }
}

class _BytesResponse implements FileServiceResponse {
  _BytesResponse(this.bytes);

  final List<int> bytes;

  @override
  Stream<List<int>> get content =>
      Stream.fromIterable([bytes.sublist(0, 8), bytes.sublist(8)]);

  @override
  int? get contentLength => bytes.length;

  @override
  int get statusCode => 200;

  @override
  DateTime get validTill => DateTime.now().add(const Duration(days: 7));

  @override
  String? get eTag => null;

  @override
  String get fileExtension => '.png';
}

class _MemoryCacheFileSystem implements FileSystem {
  final _fs = MemoryFileSystem();

  @override
  Future<File> createFile(String name) async {
    final file = _fs.systemTempDirectory.childFile(name);
    await file.parent.create(recursive: true);
    return file;
  }
}

/// A cache info repository that keeps its rows in memory.
class _MemoryCacheInfoRepository extends NonStoringObjectProvider {
  final _rows = <String, CacheObject>{};
  var _nextId = 1;

  @override
  Future<CacheObject?> get(String key) async => _rows[key];

  @override
  Future<CacheObject> insert(
    CacheObject cacheObject, {
    bool setTouchedToNow = true,
  }) async {
    final row = cacheObject.copyWith(id: _nextId++);
    _rows[row.key] = row;
    return row;
  }

  @override
  Future<int> update(
    CacheObject cacheObject, {
    bool setTouchedToNow = true,
  }) async {
    _rows[cacheObject.key] = cacheObject;
    return 1;
  }

  @override
  Future<dynamic> updateOrInsert(CacheObject cacheObject) =>
      cacheObject.id == null ? insert(cacheObject) : update(cacheObject);
}

void main() {
  late FakeCacheManager cacheManager;

  setUp(() => cacheManager = FakeCacheManager());

  tearDown(() {
    PaintingBinding.instance.imageCache.clear();
    PaintingBinding.instance.imageCache.clearLiveImages();
  });

  CachedNetworkImage image(String url, {bool withPlaceholder = true}) =>
      CachedNetworkImage(
        imageUrl: url,
        cacheManager: cacheManager,
        placeholder: withPlaceholder ? (_, _) => const Placeholder() : null,
      );

  /// Pumps frames 16ms apart until the image is fully opaque with no
  /// placeholder, and returns every frame seen on the way.
  Future<List<_Frame>> framesUntilSettled(WidgetTester tester) async {
    final frames = <_Frame>[_frame(tester)];
    for (var i = 0; i < 120; i++) {
      final last = frames.last;
      if (!last.placeholder && last.imageOpacity == 1.0) break;
      // Let file reads and the codec finish outside the fake clock.
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      await tester.pump(const Duration(milliseconds: 16));
      frames.add(_frame(tester));
    }
    return frames;
  }

  testWidgets('a memory cache hit shows the image in the first frame', (
    tester,
  ) async {
    cacheManager.returns('memory', kTransparentImage);
    await tester.pumpWidget(_app(image('memory')));
    await framesUntilSettled(tester);
    await tester.pumpWidget(_app(const SizedBox()));

    await tester.pumpWidget(_app(image('memory')));
    final frames = await framesUntilSettled(tester);

    expect(frames.first, (placeholder: false, imageOpacity: 1.0));
  });

  testWidgets('a disk cache hit shows the image without a fade', (
    tester,
  ) async {
    cacheManager.returns('disk', kTransparentImage, source: FileSource.Cache);
    await tester.pumpWidget(_app(image('disk')));
    final frames = await framesUntilSettled(tester);

    final firstImageFrame = frames.firstWhere((f) => f.imageOpacity != null);
    expect(firstImageFrame, (placeholder: false, imageOpacity: 1.0));
  });

  testWidgets('a download still fades the image in', (tester) async {
    cacheManager.returns('online', kTransparentImage);
    await tester.pumpWidget(_app(image('online')));
    final frames = await framesUntilSettled(tester);

    final firstImageFrame = frames.firstWhere((f) => f.imageOpacity != null);
    expect(firstImageFrame.placeholder, isTrue);
    expect(firstImageFrame.imageOpacity, lessThan(1.0));
  });

  testWidgets('a disk cache hit skips the progress indicator fade', (
    tester,
  ) async {
    cacheManager.returns('disk', kTransparentImage, source: FileSource.Cache);
    await tester.pumpWidget(
      _app(
        CachedNetworkImage(
          imageUrl: 'disk',
          cacheManager: cacheManager,
          progressIndicatorBuilder: (_, _, _) => const Placeholder(),
        ),
      ),
    );
    final frames = await framesUntilSettled(tester);

    final firstImageFrame = frames.firstWhere((f) => f.imageOpacity != null);
    expect(firstImageFrame, (placeholder: false, imageOpacity: 1.0));
  });

  testWidgets('a download still fades out the progress indicator', (
    tester,
  ) async {
    cacheManager.returns('online', kTransparentImage);
    await tester.pumpWidget(
      _app(
        CachedNetworkImage(
          imageUrl: 'online',
          cacheManager: cacheManager,
          progressIndicatorBuilder: (_, _, _) => const Placeholder(),
        ),
      ),
    );
    final frames = await framesUntilSettled(tester);

    final firstImageFrame = frames.firstWhere((f) => f.imageOpacity != null);
    expect(firstImageFrame.placeholder, isTrue);
    expect(firstImageFrame.imageOpacity, lessThan(1.0));
  });

  testWidgets('a new url read from the disk cache does not fade in', (
    tester,
  ) async {
    cacheManager.returns('online', kTransparentImage);
    cacheManager.returns('disk', kTransparentImage, source: FileSource.Cache);
    await tester.pumpWidget(_app(image('online')));
    await framesUntilSettled(tester);

    await tester.pumpWidget(_app(image('disk')));
    final frames = await framesUntilSettled(tester);

    final firstImageFrame = frames.firstWhere((f) => f.imageOpacity != null);
    expect(firstImageFrame, (placeholder: false, imageOpacity: 1.0));
  });

  testWidgets('memCacheWidth loads the image once', (tester) async {
    cacheManager.returns('resized', kTransparentImage);
    await tester.pumpWidget(
      _app(
        CachedNetworkImage(
          imageUrl: 'resized',
          cacheManager: cacheManager,
          memCacheWidth: 1,
        ),
      ),
    );
    await framesUntilSettled(tester);

    verify(
      () => cacheManager.getFileStream(
        'resized',
        key: any(named: 'key'),
        headers: any(named: 'headers'),
        withProgress: any(named: 'withProgress'),
      ),
    ).called(1);
  });

  testWidgets('an image that joins a running download still fades in', (
    tester,
  ) async {
    const delay = Duration(milliseconds: 1);
    cacheManager.returns(
      'shared',
      kTransparentImage,
      delayBetweenChunks: delay,
    );
    Widget images(int count) => _app(
      Row(
        children: [
          for (var i = 0; i < count; i++)
            SizedBox.square(dimension: 10, child: image('shared')),
        ],
      ),
    );
    await tester.pumpWidget(images(1));
    await tester.pump(delay);
    await tester.pump(delay);

    // The second image subscribes after the first chunks were reported.
    await tester.pumpWidget(images(2));
    bool bothDecoded() =>
        tester
            .widgetList<RawImage>(find.byType(RawImage))
            .where((raw) => raw.image != null)
            .length ==
        2;
    for (var i = 0; i < 120 && !bothDecoded(); i++) {
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      await tester.pump(const Duration(milliseconds: 16));
    }

    expect(bothDecoded(), isTrue);
    final rawImages = find.byType(RawImage);
    expect(rawImages, findsNWidgets(2));
    for (var i = 0; i < 2; i++) {
      final fades = tester.widgetList<FadeTransition>(
        find.ancestor(
          of: rawImages.at(i),
          matching: find.byType(FadeTransition),
        ),
      );
      expect(fades.any((fade) => fade.opacity.value < 1.0), isTrue);
    }
  });

  group('useOldImageOnUrlChange keeps the cross-fade from a shown image', () {
    CachedNetworkImage gapless(String url) => CachedNetworkImage(
      imageUrl: url,
      cacheManager: cacheManager,
      useOldImageOnUrlChange: true,
      placeholder: (_, _) => const Placeholder(),
    );

    Future<double?> firstOpacityOf(WidgetTester tester, String url) async {
      for (var i = 0; i < 120; i++) {
        final opacity = _opacityOf(tester, url);
        if (opacity != null) return opacity;
        await tester.runAsync(() => Future<void>.delayed(Duration.zero));
        await tester.pump(const Duration(milliseconds: 16));
      }
      return null;
    }

    testWidgets('to an image from the disk cache', (tester) async {
      cacheManager.returns('first', kTransparentImage);
      cacheManager.returns('disk', kTransparentImage, source: FileSource.Cache);
      await tester.pumpWidget(_app(gapless('first')));
      await framesUntilSettled(tester);

      await tester.pumpWidget(_app(gapless('disk')));

      expect(await firstOpacityOf(tester, 'disk'), lessThan(1.0));
    });

    testWidgets('to an image from the memory cache', (tester) async {
      cacheManager.returns('memory', kTransparentImage);
      cacheManager.returns('first', kTransparentImage);
      await tester.pumpWidget(_app(gapless('memory')));
      await framesUntilSettled(tester);
      await tester.pumpWidget(_app(gapless('first')));
      await firstOpacityOf(tester, 'first');
      for (var i = 0; i < 120; i++) {
        await tester.pump(const Duration(milliseconds: 16));
      }

      await tester.pumpWidget(_app(gapless('memory')));

      expect(await firstOpacityOf(tester, 'memory'), lessThan(1.0));
    });
  });

  testWidgets('fadeOnDiskCacheHit keeps the fade for a disk cache hit', (
    tester,
  ) async {
    cacheManager.returns('disk', kTransparentImage, source: FileSource.Cache);
    await tester.pumpWidget(
      _app(
        CachedNetworkImage(
          imageUrl: 'disk',
          cacheManager: cacheManager,
          fadeOnDiskCacheHit: true,
          placeholder: (_, _) => const Placeholder(),
        ),
      ),
    );
    final frames = await framesUntilSettled(tester);

    final firstImageFrame = frames.firstWhere((f) => f.imageOpacity != null);
    expect(firstImageFrame.placeholder, isTrue);
    expect(firstImageFrame.imageOpacity, lessThan(1.0));
  });

  group('on web', () {
    setUp(() => debugIsWebOverride = true);
    tearDown(() => debugIsWebOverride = null);

    test('only HttpGet loads through the cache manager', () {
      expect(detectsDiskCacheHits(ImageRenderMethodForWeb.HttpGet), isTrue);
      expect(detectsDiskCacheHits(ImageRenderMethodForWeb.HtmlImage), isFalse);
      debugIsWebOverride = false;
      expect(detectsDiskCacheHits(ImageRenderMethodForWeb.HtmlImage), isTrue);
    });

    Future<_Frame> firstImageFrame(
      WidgetTester tester,
      ImageRenderMethodForWeb method,
    ) async {
      cacheManager.returns('disk', kTransparentImage, source: FileSource.Cache);
      await tester.pumpWidget(
        _app(
          CachedNetworkImage(
            imageUrl: 'disk',
            cacheManager: cacheManager,
            imageRenderMethodForWeb: method,
            placeholder: (_, _) => const Placeholder(),
          ),
        ),
      );
      final frames = await framesUntilSettled(tester);
      return frames.firstWhere((f) => f.imageOpacity != null);
    }

    testWidgets('HtmlImage keeps the fade, its chunk events say nothing', (
      tester,
    ) async {
      final frame = await firstImageFrame(
        tester,
        ImageRenderMethodForWeb.HtmlImage,
      );
      expect(frame.placeholder, isTrue);
      expect(frame.imageOpacity, lessThan(1.0));
    });

    testWidgets('HttpGet skips the fade for a disk cache hit', (tester) async {
      final frame = await firstImageFrame(
        tester,
        ImageRenderMethodForWeb.HttpGet,
      );
      expect(frame, (placeholder: false, imageOpacity: 1.0));
    });
  });

  // flutter_cache_manager documents that getFileStream dispatches
  // DownloadProgress only when the file is not in the cache. A custom
  // BaseCacheManager that downloads without reporting progress cannot be told
  // apart from a disk cache hit, so its downloads show without a fade.
  testWidgets('a download without DownloadProgress shows without a fade', (
    tester,
  ) async {
    final noProgress = _NoProgressCacheManager();
    when(
      () => noProgress.getFileStream(
        any(),
        key: any(named: 'key'),
        headers: any(named: 'headers'),
        withProgress: any(named: 'withProgress'),
      ),
    ).thenAnswer((_) async* {
      final file = MemoryFileSystem().systemTempDirectory.childFile('x.png');
      await file.writeAsBytes(kTransparentImage);
      yield FileInfo(
        file,
        FileSource.Online,
        DateTime.now().add(const Duration(days: 1)),
        'custom',
      );
    });
    await tester.pumpWidget(
      _app(
        CachedNetworkImage(
          imageUrl: 'custom',
          cacheManager: noProgress,
          placeholder: (_, _) => const Placeholder(),
        ),
      ),
    );
    final frames = await framesUntilSettled(tester);

    final firstImageFrame = frames.firstWhere((f) => f.imageOpacity != null);
    expect(firstImageFrame, (placeholder: false, imageOpacity: 1.0));
  });

  test('CacheManager reports DownloadProgress only for a download', () async {
    final fileService = _BytesFileService(kTransparentImage);
    final manager = CacheManager(
      Config(
        'cni164',
        repo: _MemoryCacheInfoRepository(),
        fileSystem: _MemoryCacheFileSystem(),
        fileService: fileService,
      ),
    );

    final download = await manager
        .getFileStream('https://example.com/a.png', withProgress: true)
        .toList();
    final diskHit = await manager
        .getFileStream('https://example.com/a.png', withProgress: true)
        .toList();

    expect(fileService.requests, 1);
    expect(download.whereType<DownloadProgress>(), isNotEmpty);
    expect(download.last, isA<FileInfo>());
    expect(diskHit.whereType<DownloadProgress>(), isEmpty);
    expect(diskHit.single, isA<FileInfo>());
    expect((diskHit.single as FileInfo).source, FileSource.Cache);
  });
}
