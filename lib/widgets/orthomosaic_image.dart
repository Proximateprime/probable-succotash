import 'package:flutter/material.dart';

import '../services/storage_service.dart';

/// Shows a property's map image from the private orthomosaics bucket.
///
/// [stored] is the value saved in orthomosaic_url (a storage path, or an
/// older link). A signed link is fetched first; [placeholder] shows while
/// it loads, and [errorWidget] (or [placeholder]) when the image can't be
/// shown.
class OrthomosaicImage extends StatefulWidget {
  const OrthomosaicImage({
    super.key,
    required this.stored,
    required this.placeholder,
    this.errorWidget,
    this.fit = BoxFit.cover,
  });

  final String stored;
  final Widget placeholder;
  final Widget? errorWidget;
  final BoxFit fit;

  @override
  State<OrthomosaicImage> createState() => _OrthomosaicImageState();
}

class _OrthomosaicImageState extends State<OrthomosaicImage> {
  late Future<String?> _url;

  @override
  void initState() {
    super.initState();
    _url = StorageService.orthomosaicDisplayUrl(widget.stored);
  }

  @override
  void didUpdateWidget(covariant OrthomosaicImage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.stored != widget.stored) {
      _url = StorageService.orthomosaicDisplayUrl(widget.stored);
    }
  }

  @override
  Widget build(BuildContext context) {
    final error = widget.errorWidget ?? widget.placeholder;
    return FutureBuilder<String?>(
      future: _url,
      builder: (context, snapshot) {
        if (snapshot.connectionState != ConnectionState.done) {
          return widget.placeholder;
        }
        final url = snapshot.data;
        if (url == null) return error;
        return Image.network(
          url,
          fit: widget.fit,
          errorBuilder: (_, __, ___) => error,
        );
      },
    );
  }
}
