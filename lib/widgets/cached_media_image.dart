import 'dart:io';
import 'package:flutter/material.dart';
import '../services/media_cache_service.dart';

class CachedMediaImage extends StatefulWidget {
  final int wordId;
  final String imageUrl;
  final double? width;
  final double? height;
  final BoxFit? fit;
  final Widget Function(BuildContext, Object, StackTrace?)? errorBuilder;

  const CachedMediaImage({
    super.key,
    required this.wordId,
    required this.imageUrl,
    this.width,
    this.height,
    this.fit,
    this.errorBuilder,
  });

  @override
  State<CachedMediaImage> createState() => _CachedMediaImageState();
}

class _CachedMediaImageState extends State<CachedMediaImage> {
  File? _localFile;
  String? _fallbackUrl;

  @override
  void initState() {
    super.initState();
    final syncFile =
        MediaCacheService.getLocalFileSync(widget.wordId, widget.imageUrl);
    if (syncFile != null) {
      _localFile = syncFile;
    } else {
      _checkLocalCache();
    }
  }

  Future<void> _checkLocalCache() async {
    final file =
        await MediaCacheService.getLocalFile(widget.wordId, widget.imageUrl);
    if (file != null && await file.exists() && await file.length() > 0) {
      if (mounted) setState(() => _localFile = file);
      return;
    }

    bool resolved = false;
    Future.delayed(const Duration(milliseconds: 1200), () {
      if (!resolved &&
          mounted &&
          _localFile == null &&
          _fallbackUrl == null) {
        setState(() => _fallbackUrl = widget.imageUrl);
      }
    });

    final cachedFile = await MediaCacheService.ensureMediaCached(
      widget.wordId,
      widget.imageUrl,
    );
    resolved = true;

    if (mounted) {
      if (cachedFile != null) {
        setState(() => _localFile = cachedFile);
      } else if (_fallbackUrl == null) {
        setState(() => _fallbackUrl = widget.imageUrl);
      }
    }
  }

  Widget _defaultErrorFallback(
    BuildContext context,
    Object error,
    StackTrace? stackTrace,
  ) {
    if (widget.errorBuilder != null) {
      return widget.errorBuilder!(context, error, stackTrace);
    }
    return Container(
      width: widget.width,
      height: widget.height,
      alignment: Alignment.center,
      color: Colors.white.withValues(alpha: 0.03),
      child: const Icon(
        Icons.image_not_supported_outlined,
        color: Colors.white24,
        size: 32,
      ),
    );
  }

  @override
  void didUpdateWidget(CachedMediaImage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.imageUrl != widget.imageUrl ||
        oldWidget.wordId != widget.wordId) {
      final syncFile =
          MediaCacheService.getLocalFileSync(widget.wordId, widget.imageUrl);
      setState(() {
        _localFile = syncFile;
        _fallbackUrl = null;
      });
      if (syncFile == null) {
        _checkLocalCache();
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_localFile != null) {
      return Image.file(
        _localFile!,
        width: widget.width,
        height: widget.height,
        fit: widget.fit,
        errorBuilder: _defaultErrorFallback,
      );
    } else if (_fallbackUrl != null) {
      return Image.network(
        _fallbackUrl!,
        width: widget.width,
        height: widget.height,
        fit: widget.fit,
        errorBuilder: _defaultErrorFallback,
      );
    } else {
      return SizedBox(
        width: widget.width,
        height: widget.height,
        child: const Center(child: CircularProgressIndicator(strokeWidth: 2)),
      );
    }
  }
}
