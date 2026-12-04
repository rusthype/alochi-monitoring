import 'dart:io';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';

import '../../core/api/api_client.dart';
import '../../core/cache/image_cache_manager.dart';
import '../../core/cache/test_image_store.dart';
import '../../core/offline/offline_media.dart';
import '../../core/theme/app_colors.dart';
import '../../l10n/app_localizations.dart';

/// Question art is often black line work on transparency: on dark, paint white
/// under the image's own pixels (use with [BlendMode.dstOver]). Opaque photos
/// look exactly the same, so no frame appears around them.
Color? imagePaper(BuildContext context) =>
    Theme.of(context).brightness == Brightness.dark ? Colors.white : null;

/// Barcha server rasmlar uchun shu widget ishlatiladi.
/// Bir marta yuklab, diskda saqlaydi (30 kun)
/// Offline bo'lsa ham ko'rsatadi (cached versiya)
/// Windows SSL muammosi yo'q
/// Loading va error holatlari bor
class AppNetworkImage extends StatefulWidget {
  final String? url;
  final double? height;
  final double? width;
  final BoxFit fit;
  final BorderRadius? borderRadius;
  final Widget? placeholder;
  final Widget? errorWidget;

  /// Like [errorWidget] but receives a `retry` callback that evicts the failed
  /// cache entry and reloads in place. Takes precedence over [errorWidget]
  /// for network failures.
  final Widget Function(BuildContext context, VoidCallback retry)? errorBuilder;
  final Alignment alignment;
  final bool showZoom;

  const AppNetworkImage({
    super.key,
    required this.url,
    this.height,
    this.width,
    this.fit = BoxFit.contain,
    this.alignment = Alignment.center,
    this.borderRadius,
    this.placeholder,
    this.errorWidget,
    this.errorBuilder,
    this.showZoom = false,
  });

  @override
  State<AppNetworkImage> createState() => _AppNetworkImageState();
}

class _AppNetworkImageState extends State<AppNetworkImage> {
  /// Bumped on tap-to-retry — forces `CachedNetworkImage` to rebuild with a
  /// fresh key after the previous failed cache entry is evicted, instead of
  /// re-rendering the same stuck error widget.
  int _retryNonce = 0;

  /// URLs whose stored copy failed to decode: skipped for the rest of this
  /// widget's life (the file itself is deleted, so a later download replaces it).
  final Set<String> _brokenStored = {};

  void _onStoredBroken(String fixedUrl) {
    if (!_brokenStored.add(fixedUrl)) return;
    TestImageStore.instance.evict(fixedUrl);
    // Not during layout/build: rebuild with the network path next frame.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) setState(() {});
    });
  }

  @override
  Widget build(BuildContext context) {
    // Offline USB pack image: a file on disk, not a URL.
    final packFile = OfflineMedia.fileFor(widget.url);
    if (packFile != null) {
      Widget local = Image.file(
        packFile,
        height: widget.height,
        width: widget.width,
        fit: widget.fit,
        alignment: widget.alignment,
        color: imagePaper(context),
        colorBlendMode: BlendMode.dstOver,
        errorBuilder: (_, __, ___) =>
            widget.errorWidget ??
            SizedBox(height: widget.height ?? 80, width: widget.width),
      );
      if (widget.borderRadius != null) {
        local = ClipRRect(borderRadius: widget.borderRadius!, child: local);
      }
      return local;
    }
    final fixedUrl = MonitoringApi.fixImageUrl(widget.url);
    if (fixedUrl.isEmpty) {
      return widget.errorWidget ??
          SizedBox(
            height: widget.height ?? 80,
            width: widget.width,
          );
    }

    // Downloaded-test image: a file in the persistent store, rendered on the
    // very first frame (sync lookup) — no spinner, no network.
    final stored = _brokenStored.contains(fixedUrl)
        ? null
        : TestImageStore.instance.cachedFile(fixedUrl);

    final paper = imagePaper(context);
    final Widget network = CachedNetworkImage(
      key: ValueKey('$fixedUrl#$_retryNonce'),
      imageUrl: fixedUrl,
      cacheManager: AlochiImageCacheManager(),
      height: widget.height,
      width: widget.width,
      fit: widget.fit,
      alignment: widget.alignment,
      filterQuality: FilterQuality.medium,
      color: paper,
      colorBlendMode: BlendMode.dstOver,
      // Zoom is offered only on a picture that actually loaded: over a small
      // error icon the badge was clipped and the tap opened an empty viewer.
      imageBuilder: !widget.showZoom
          ? null
          : (ctx, provider) => _zoomable(
                Image(
                  image: provider,
                  height: widget.height,
                  width: widget.width,
                  fit: widget.fit,
                  alignment: widget.alignment,
                  filterQuality: FilterQuality.medium,
                  color: paper,
                  colorBlendMode: BlendMode.dstOver,
                ),
                fixedUrl,
                null,
              ),
      httpHeaders: const {'User-Agent': 'AlochiMonitoring/1.0'},
      placeholder: (ctx, url) => SizedBox(
        height: widget.height ?? 80,
        width: widget.width,
        child: widget.placeholder ??
            const Center(
              child: CircularProgressIndicator(
                strokeWidth: 2,
                valueColor: AlwaysStoppedAnimation(AppColors.flame),
              ),
            ),
      ),
      errorWidget: (ctx, url, err) {
        Future<void> retry() async {
          await AlochiImageCacheManager().removeFile(fixedUrl);
          if (mounted) setState(() => _retryNonce++);
        }

        if (widget.errorBuilder != null) {
          return widget.errorBuilder!(ctx, retry);
        }
        return widget.errorWidget ??
          InkWell(
            onTap: retry,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.broken_image_outlined,
                    size: 24, color: Colors.grey[400]),
                const SizedBox(height: 4),
                Text(
                  AppLocalizations.of(context)!.retry,
                  style: TextStyle(fontSize: 11, color: Colors.grey[400]),
                ),
              ],
            ),
          );
      },
    );

    Widget img = network;
    if (stored != null) {
      img = Image.file(
        stored,
        key: ValueKey('$fixedUrl#stored'),
        height: widget.height,
        width: widget.width,
        fit: widget.fit,
        alignment: widget.alignment,
        filterQuality: FilterQuality.medium,
        color: paper,
        colorBlendMode: BlendMode.dstOver,
        frameBuilder: !widget.showZoom
            ? null
            : (_, child, frame, sync) => frame == null && !sync
                ? child
                : _zoomable(child, fixedUrl, stored),
        // A stored file that does not decode (damaged / not an image): drop it
        // and show the network image instead of an empty box.
        errorBuilder: (_, __, ___) {
          _onStoredBroken(fixedUrl);
          return network;
        },
      );
    }

    if (widget.borderRadius != null) {
      img = ClipRRect(borderRadius: widget.borderRadius!, child: img);
    }

    return img;
  }

  Widget _zoomable(Widget loaded, String fixedUrl, File? stored) {
    return GestureDetector(
      onTap: () {
        showDialog(
          context: context,
          barrierColor: Colors.black87,
          builder: (ctx) => Dialog(
            backgroundColor: Colors.transparent,
            insetPadding: EdgeInsets.zero,
            child: SizedBox(
              width: MediaQuery.of(ctx).size.width,
              height: MediaQuery.of(ctx).size.height,
              child: Stack(
                fit: StackFit.expand,
                children: [
                  InteractiveViewer(
                    maxScale: 5.0,
                    child: Center(
                      child: stored != null
                          ? Image.file(stored,
                              fit: BoxFit.contain,
                              // The viewer is near-black in
                              // both themes.
                              color: Colors.white,
                              colorBlendMode: BlendMode.dstOver)
                          : CachedNetworkImage(
                              imageUrl: fixedUrl,
                              cacheManager: AlochiImageCacheManager(),
                              fit: BoxFit.contain,
                              filterQuality: FilterQuality.medium,
                              color: Colors.white,
                              colorBlendMode: BlendMode.dstOver,
                              httpHeaders: const {
                                'User-Agent': 'AlochiMonitoring/1.0'
                              },
                              placeholder: (c, u) => const Center(
                                child: CircularProgressIndicator(
                                    color: Colors.white),
                              ),
                            ),
                    ),
                  ),
                  Positioned(
                    top: 20,
                    right: 20,
                    child: IconButton(
                      icon: const Icon(Icons.close,
                          color: Colors.white, size: 32),
                      onPressed: () => Navigator.pop(ctx),
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
      child: Stack(
        alignment: Alignment.center,
        children: [
          loaded,
          Positioned(
            bottom: 8,
            right: 8,
            child: Container(
              padding: const EdgeInsets.all(6),
              decoration: BoxDecoration(
                color: Colors.black.withValues(alpha: 0.5),
                shape: BoxShape.circle,
              ),
              child: const Icon(Icons.zoom_in, color: Colors.white, size: 16),
            ),
          ),
        ],
      ),
    );
  }
}
