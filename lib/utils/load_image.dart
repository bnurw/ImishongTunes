// ignore_for_file: public_member_api_docs, sort_constructors_first
import 'dart:io';
import 'dart:ui' as ui;
import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;

// Helpers
bool _isValidNetworkUrl(String? url) {
  if (url == null || url.trim().isEmpty) return false;
  final parsed = Uri.tryParse(url.trim());
  return parsed != null &&
      (parsed.scheme == 'http' || parsed.scheme == 'https') &&
      parsed.host.isNotEmpty;
}

File? _resolveLocalImageFile(String? url) {
  if (url == null || url.trim().isEmpty) return null;

  final trimmed = url.trim();
  final parsed = Uri.tryParse(trimmed);

  String? path;
  if (parsed != null && parsed.scheme == 'file') {
    try {
      path = parsed.toFilePath(windows: Platform.isWindows);
    } catch (_) {
      path = null;
    }
  }

  if (path == null && trimmed.startsWith('file://')) {
    final rawPath = trimmed.substring('file://'.length);
    if (rawPath.startsWith('/') ||
        rawPath.startsWith(r'\\') ||
        RegExp(r'^[a-zA-Z]:[\\/]').hasMatch(rawPath)) {
      path = rawPath;
    }
  } else if (trimmed.startsWith('/') ||
      trimmed.startsWith(r'\\') ||
      RegExp(r'^[a-zA-Z]:[\\/]').hasMatch(trimmed)) {
    path = trimmed;
  }

  if (path == null || path.isEmpty) return null;

  // This runs during build, so avoid hitting the disk on every rebuild.
  // Only hits are cached: a missing file may appear later (e.g. a finished
  // download), and a deleted one falls back via Image.file's errorBuilder.
  if (_existingLocalPaths.contains(path)) return File(path);
  final file = File(path);
  if (!file.existsSync()) return null;
  if (_existingLocalPaths.length >= 2000) _existingLocalPaths.clear();
  _existingLocalPaths.add(path);
  return file;
}

final Set<String> _existingLocalPaths = <String>{};

/// Imishong Tunes placeholder: Coral Arcs symbol on coral, shown whenever
/// artwork is missing or fails to load. No flower, no name inside.
Widget _placeholderImage(String placeholderPath, BoxFit fit) {
  return const _ImishongPlaceholder();
}

Widget _lazyLoadingPlaceholder(BoxFit fit) {
  return const _ImishongPlaceholder();
}

class _ImishongPlaceholder extends StatefulWidget {
  const _ImishongPlaceholder();
  @override
  State<_ImishongPlaceholder> createState() => _ImishongPlaceholderState();
}

class _ImishongPlaceholderState extends State<_ImishongPlaceholder>
    with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(
      vsync: this, duration: const Duration(milliseconds: 1600))
    ..repeat();
  @override
  void dispose() { _c.dispose(); super.dispose(); }
  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: () => _c.forward(from: 0),
      child: Container(
        color: const Color(0xFFFF3B5C),
        child: Stack(
          fit: StackFit.expand,
          children: [
            AnimatedBuilder(
              animation: _c,
              builder: (_, __) => CustomPaint(
                  painter: _ArcsPainter(_c.value), size: Size.infinite),
            ),
            const Positioned(
              left: 4, right: 4, bottom: 6,
              child: Text(
                'Content not loaded yet',
                textAlign: TextAlign.center,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                    color: Colors.white,
                    fontSize: 10,
                    fontWeight: FontWeight.w600),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _ArcsPainter extends CustomPainter {
  final double t;
  _ArcsPainter([this.t = 0]);
  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = Colors.white
      ..style = PaintingStyle.stroke
      ..strokeWidth = size.shortestSide * 0.055
      ..strokeCap = StrokeCap.round;
    final center = Offset(size.width * 0.5, size.height * 0.52);
    for (var i = 0; i < 3; i++) {
      final r = size.shortestSide * (0.13 + i * 0.11);
      canvas.drawArc(
          Rect.fromCircle(center: center, radius: r), 2.36 + (i.isEven ? 1 : -1) * t * 6.283, 3.46, false, paint);
    }
  }

  @override
  bool shouldRepaint(covariant _ArcsPainter oldDelegate) => oldDelegate.t != t;
}

Widget _buildLocalFileImage({
  required File file,
  required String placeholderPath,
  required BoxFit fit,
  double? width,
  double? height,
  int? cacheWidth,
}) {
  return Image.file(
    file,
    cacheWidth: cacheWidth,
    fit: fit,
    width: width,
    height: height,
    errorBuilder: (context, error, stackTrace) =>
        _placeholderImage(placeholderPath, fit),
  );
}

// Synchronous ImageProvider resolver
ImageProvider<Object> getImageProviderSync(
  String? imageUrl, {
  String? fallbackUrl,
  String placeholderUrl = "assets/icons/bloomee_new_logo_c.png",
}) {
  final primaryFile = _resolveLocalImageFile(imageUrl);
  if (primaryFile != null) return FileImage(primaryFile);

  final fallbackFile = _resolveLocalImageFile(fallbackUrl);
  if (fallbackFile != null && !_isValidNetworkUrl(imageUrl)) {
    return FileImage(fallbackFile);
  }

  if (_isValidNetworkUrl(imageUrl)) {
    return CachedNetworkImageProvider(imageUrl!.trim());
  }
  if (_isValidNetworkUrl(fallbackUrl)) {
    return CachedNetworkImageProvider(fallbackUrl!.trim());
  }

  return AssetImage(placeholderUrl);
}

class LoadImageCached extends StatefulWidget {
  final String imageUrl;
  final String? fallbackUrl;
  final String placeholderUrl;
  final BoxFit fit;
  final double? width;
  final double? height;
  final BorderRadius? borderRadius;
  final bool expandable;

  const LoadImageCached({
    Key? key,
    required this.imageUrl,
    this.placeholderUrl = "assets/icons/bloomee_new_logo_c.png",
    this.fit = BoxFit.cover,
    this.fallbackUrl,
    this.width,
    this.height,
    this.borderRadius,
    this.expandable = true,
  }) : super(key: key);

  /// Creates a LoadImageCached that automatically fills all available space
  /// from its parent, making sizing fully deterministic and independent of
  /// the source image resolution.
  static Widget deterministic({
    Key? key,
    required String imageUrl,
    String? fallbackUrl,
    String placeholderUrl = "assets/icons/bloomee_new_logo_c.png",
    BoxFit fit = BoxFit.cover,
    BorderRadius? borderRadius,
  }) {
    return LayoutBuilder(
      builder: (context, constraints) {
        // Resolve finite dimensions from the layout
        final w = constraints.maxWidth.isFinite ? constraints.maxWidth : null;
        final h = constraints.maxHeight.isFinite ? constraints.maxHeight : null;

        return LoadImageCached(
          key: key,
          imageUrl: imageUrl,
          fallbackUrl: fallbackUrl,
          placeholderUrl: placeholderUrl,
          fit: fit,
          width: w,
          height: h,
          borderRadius: borderRadius,
        );
      },
    );
  }

  @override
  State<LoadImageCached> createState() => _LoadImageCachedState();
}

class _LoadImageCachedState extends State<LoadImageCached> {
  static final Set<String> _failedImageUrls = <String>{};

  /// Compute memCacheWidth based on explicit width + device pixel ratio
  /// for efficient memory usage while maintaining sharpness.
  int? get _memCacheWidth {
    if (widget.width == null) return 500; // sensible default
    final dpr = MediaQuery.devicePixelRatioOf(context);
    return (widget.width! * dpr).ceil().clamp(100, 1500);
  }

  void _expand(BuildContext context) {
    showGeneralDialog<void>(
      context: context,
      barrierDismissible: true,
      barrierLabel: 'Dismiss',
      barrierColor: Colors.black.withValues(alpha: 0.45),
      transitionDuration: const Duration(milliseconds: 260),
      transitionBuilder: (context, animation, secondary, child) {
        final curved =
            CurvedAnimation(parent: animation, curve: Curves.easeOutCubic);
        return BackdropFilter(
          filter: ui.ImageFilter.blur(
            sigmaX: 18 * curved.value,
            sigmaY: 18 * curved.value,
          ),
          child: FadeTransition(
            opacity: curved,
            child: ScaleTransition(
              scale: Tween<double>(begin: 0.92, end: 1).animate(curved),
              child: child,
            ),
          ),
        );
      },
      pageBuilder: (dialogContext, animation, secondary) => GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () => Navigator.of(dialogContext).pop(),
        child: Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(20),
              child: LoadImageCached(
                imageUrl: widget.imageUrl,
                fallbackUrl: widget.fallbackUrl,
                fit: BoxFit.contain,
                width: MediaQuery.sizeOf(dialogContext).width,
                expandable: false,
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget build(BuildContext context) {
    // 350ms long-press: wins over row/menu long-press (500ms) on the image
    // itself, so preview opens instead of the options menu.
    final content = widget.expandable
        ? RawGestureDetector(
            behavior: HitTestBehavior.opaque,
            gestures: {
              LongPressGestureRecognizer:
                  GestureRecognizerFactoryWithHandlers<
                      LongPressGestureRecognizer>(
                () => LongPressGestureRecognizer(
                    duration: const Duration(milliseconds: 250)),
                (recognizer) =>
                    recognizer.onLongPress = () => _expand(context),
              ),
            },
            child: _buildImageContent(),
          )
        : _buildImageContent();

    // Wrap with explicit size if provided — this is the key to deterministic rendering
    if (widget.width != null || widget.height != null) {
      return SizedBox(
        width: widget.width,
        height: widget.height,
        child: widget.borderRadius != null
            ? ClipRRect(borderRadius: widget.borderRadius!, child: content)
            : content,
      );
    }

    return widget.borderRadius != null
        ? ClipRRect(borderRadius: widget.borderRadius!, child: content)
        : content;
  }

  Widget _buildImageContent() {
    // ── 1. Try local file (primary) ──
    final primaryFile = _resolveLocalImageFile(widget.imageUrl);
    if (primaryFile != null) {
      return _buildLocalFileImage(
        file: primaryFile,
        placeholderPath: widget.placeholderUrl,
        cacheWidth: _memCacheWidth,
        fit: widget.fit,
        width: widget.width,
        height: widget.height,
      );
    }

    // ── 2. Try local file (fallback) when primary is not a valid network URL ──
    final fallbackFile = _resolveLocalImageFile(widget.fallbackUrl);
    if (!_isValidNetworkUrl(widget.imageUrl) && fallbackFile != null) {
      return _buildLocalFileImage(
        file: fallbackFile,
        placeholderPath: widget.placeholderUrl,
        cacheWidth: _memCacheWidth,
        fit: widget.fit,
        width: widget.width,
        height: widget.height,
      );
    }

    // ── 3. Resolve network URLs ──
    final hasPrimary = _isValidNetworkUrl(widget.imageUrl);
    final hasFallback = _isValidNetworkUrl(widget.fallbackUrl);

    if (!hasPrimary && !hasFallback) {
      return _placeholderImage(widget.placeholderUrl, widget.fit);
    }

    final primaryUrl = hasPrimary ? widget.imageUrl : widget.fallbackUrl!;
    final fallbackUrl = hasPrimary && hasFallback ? widget.fallbackUrl : null;

    // Both already known to fail — skip network entirely
    if (_failedImageUrls.contains(primaryUrl) &&
        (fallbackUrl == null || _failedImageUrls.contains(fallbackUrl))) {
      return _placeholderImage(widget.placeholderUrl, widget.fit);
    }

    // ── 4. Primary network image ──
    return CachedNetworkImage(
      imageUrl: primaryUrl,
      width: widget.width,
      height: widget.height,
      memCacheWidth: _memCacheWidth,
      placeholder: (context, url) => _lazyLoadingPlaceholder(widget.fit),
      errorWidget: (context, url, error) {
        _failedImageUrls.add(url);

        // Try local fallback file
        if (fallbackFile != null) {
          return _buildLocalFileImage(
            file: fallbackFile,
            placeholderPath: widget.placeholderUrl,
            cacheWidth: _memCacheWidth,
            fit: widget.fit,
            width: widget.width,
            height: widget.height,
          );
        }

        // Try network fallback
        if (fallbackUrl == null || _failedImageUrls.contains(fallbackUrl)) {
          return _placeholderImage(widget.placeholderUrl, widget.fit);
        }

        return CachedNetworkImage(
          imageUrl: fallbackUrl,
          width: widget.width,
          height: widget.height,
          memCacheWidth: _memCacheWidth,
          placeholder: (context, url) => _lazyLoadingPlaceholder(widget.fit),
          errorWidget: (context, url, error) {
            _failedImageUrls.add(url);
            return _placeholderImage(widget.placeholderUrl, widget.fit);
          },
          fadeInDuration: const Duration(milliseconds: 300),
          fit: widget.fit,
        );
      },
      fadeInDuration: const Duration(milliseconds: 300),
      fit: widget.fit,
    );
  }
}

// Async ImageProvider resolver (unchanged API)
Future<ImageProvider> getImageProvider(
  String imageUrl, {
  String placeholderUrl = "assets/icons/bloomee_new_logo_c.png",
}) async {
  final localFile = _resolveLocalImageFile(imageUrl);
  if (localFile != null) return FileImage(localFile);

  final parsed = Uri.tryParse(imageUrl);
  if (parsed != null &&
      (parsed.scheme == 'http' || parsed.scheme == 'https') &&
      parsed.host.isNotEmpty) {
    final response = await http.head(parsed);
    if (response.statusCode == 200) {
      return CachedNetworkImageProvider(imageUrl);
    } else {
      return AssetImage(placeholderUrl);
    }
  }
  return AssetImage(placeholderUrl);
}
