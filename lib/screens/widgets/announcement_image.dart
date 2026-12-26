import 'dart:async';

import 'package:Bloomee/core/theme/app_theme.dart';
import 'package:Bloomee/services/announcement_image_cache.dart';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';

/// Announcement/news image: downloaded once into
/// [AnnouncementImageCache] (disk), then always served from cache —
/// reopening the inbox or the announcement never re-downloads it.
///
/// If the first load fails (offline, server error), it retries with
/// backoff (2s / 10s / 30s, see [AnnouncementImageCache.retryDelays])
/// and then stops, leaving the placeholder. Retrying happens only on
/// failure; a cached image triggers no network request at all.
class AnnouncementImage extends StatefulWidget {
  final String url;
  final double aspect;
  final double borderRadius;

  /// Shown while loading / after retries are exhausted. Mail rows pass
  /// the entry's kind icon so a failed thumbnail still reads as that
  /// kind of entry.
  final IconData placeholderIcon;

  const AnnouncementImage({
    super.key,
    required this.url,
    this.aspect = 2,
    this.borderRadius = 12,
    this.placeholderIcon = Icons.image_outlined,
  });

  @override
  State<AnnouncementImage> createState() => _AnnouncementImageState();
}

class _AnnouncementImageState extends State<AnnouncementImage> {
  int _failedAttempts = 0;
  int _generation = 0;
  Timer? _retryTimer;
  bool _retryScheduled = false;

  @override
  void didUpdateWidget(AnnouncementImage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.url != widget.url) {
      _retryTimer?.cancel();
      _retryScheduled = false;
      _failedAttempts = 0;
      _generation++;
    }
  }

  @override
  void dispose() {
    _retryTimer?.cancel();
    super.dispose();
  }

  void _onError() {
    if (_retryScheduled) return;
    _failedAttempts++;
    final delay = AnnouncementImageCache.retryDelay(_failedAttempts);
    if (delay == null) return; // retries exhausted: placeholder stays
    _retryScheduled = true;
    _retryTimer = Timer(delay, () async {
      _retryScheduled = false;
      // Clear any partial/corrupt entry from the failed attempt so the
      // retry is a clean single download, then rebuild to re-request.
      await AnnouncementImageCache.instance.removeFile(widget.url);
      if (mounted) setState(() => _generation++);
    });
  }

  Widget _placeholder() => AspectRatio(
        aspectRatio: widget.aspect,
        child: ColoredBox(
          color: Default_Theme.primaryColor1.withValues(alpha: 0.05),
          child: Icon(
            widget.placeholderIcon,
            color: Default_Theme.primaryColor2.withValues(alpha: 0.35),
          ),
        ),
      );

  @override
  Widget build(BuildContext context) {
    return ClipRRect(
      borderRadius: BorderRadius.circular(widget.borderRadius),
      child: CachedNetworkImage(
        key: ValueKey('${widget.url}#$_generation'),
        imageUrl: widget.url,
        cacheManager: AnnouncementImageCache.instance,
        fadeInDuration: const Duration(milliseconds: 180),
        memCacheWidth: 1000,
        imageBuilder: (_, image) => AspectRatio(
          aspectRatio: widget.aspect,
          child: Image(image: image, fit: BoxFit.cover),
        ),
        placeholder: (_, __) => _placeholder(),
        errorWidget: (_, __, ___) {
          // Schedule outside build; placeholder shows meanwhile.
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted) _onError();
          });
          return _placeholder();
        },
      ),
    );
  }
}
