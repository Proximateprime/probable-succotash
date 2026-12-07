import 'dart:convert';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:logger/logger.dart';
import 'package:provider/provider.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:webview_flutter/webview_flutter.dart';

import '../services/supabase_service.dart';
import '../utils/app_theme.dart';
import '../utils/map_import_validator.dart';
import '../constants/db_names.dart';

final _webodmLog = Logger();

class WebODMScreen extends StatefulWidget {
  final String propertyId;
  final String propertyName;
  final String userTier;
  final bool hadExistingMap;
  final VoidCallback onMapImported;

  const WebODMScreen({
    Key? key,
    required this.propertyId,
    required this.propertyName,
    required this.userTier,
    required this.hadExistingMap,
    required this.onMapImported,
  }) : super(key: key);

  @override
  State<WebODMScreen> createState() => _WebODMScreenState();
}

class _WebODMScreenState extends State<WebODMScreen> {
  static const String _webOdmUrl = 'https://webodm.net/cloud';

  WebViewController? _webViewController;
  bool _isImporting = false;
  PlatformFile? _selectedGeoFile;
  PlatformFile? _selectedOrthoFile;

  @override
  void initState() {
    super.initState();
    if (!kIsWeb) {
      _webViewController = WebViewController()
        ..setJavaScriptMode(JavaScriptMode.unrestricted)
        ..loadRequest(Uri.parse(_webOdmUrl));
    }
  }

  Future<void> _openWebODMExternally() async {
    final uri = Uri.parse(_webOdmUrl);
    if (!await launchUrl(uri, mode: LaunchMode.externalApplication)) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Could not open WebODM Lightning.'),
          backgroundColor: Colors.red,
        ),
      );
    }
  }

  static const int _mb = 1024 * 1024;
  static const int _maxGeoFileBytes = 50 * _mb;
  static const int _maxImageBytes = 100 * _mb;

  Uint8List? _geoBytes;
  Uint8List? _orthoBytes;

  void _showError(String message) {
    if (!mounted) return;
    final messenger = ScaffoldMessenger.of(context);
    messenger.hideCurrentSnackBar();
    messenger.showSnackBar(
      SnackBar(
        content: Text(message),
        backgroundColor: Colors.red,
        duration: const Duration(seconds: 5),
      ),
    );
  }

  /// Reads a picked file's bytes from its stream, after its size was checked.
  Future<Uint8List?> _readPickedFile(PlatformFile file) async {
    if (file.bytes != null) return file.bytes;
    final stream = file.readStream;
    if (stream == null) return null;
    final builder = BytesBuilder(copy: false);
    await for (final chunk in stream) {
      builder.add(chunk);
    }
    return builder.takeBytes();
  }

  Future<void> _pickGeoFile() async {
    FilePickerResult? result;
    try {
      result = await FilePicker.platform.pickFiles(
        type: FileType.custom,
        allowMultiple: false,
        withData: false,
        withReadStream: true,
        allowedExtensions: const ['geojson', 'json'],
        dialogTitle: 'Select downloaded GeoJSON file',
      );
    } catch (e) {
      _webodmLog.w('GeoJSON pick error: $e');
      _showError('Could not open that file. Please try again.');
      return;
    }

    if (result == null || result.files.isEmpty) return;
    final file = result.files.single;

    if (file.size > _maxGeoFileBytes) {
      _showError(
        'That GeoJSON file is ${(file.size / _mb).toStringAsFixed(0)} MB. '
        'The limit is ${_maxGeoFileBytes ~/ _mb} MB. Export a smaller area and try again.',
      );
      return;
    }

    try {
      final bytes = await _readPickedFile(file);
      if (!mounted) return;
      if (bytes == null || bytes.isEmpty) {
        _showError('That file looks empty. Choose the GeoJSON again.');
        return;
      }
      setState(() {
        _selectedGeoFile = file;
        _geoBytes = bytes;
      });
    } catch (e) {
      _webodmLog.w('GeoJSON read error: $e');
      _showError('Could not read that file. Please try again.');
    }
  }

  Future<void> _pickOrthomosaicFile() async {
    FilePickerResult? result;
    try {
      result = await FilePicker.platform.pickFiles(
        type: FileType.custom,
        allowMultiple: false,
        withData: false,
        withReadStream: true,
        allowedExtensions: const ['png', 'jpg', 'jpeg'],
        dialogTitle: 'Select a PNG or JPG map preview',
      );
    } catch (e) {
      _webodmLog.w('Image pick error: $e');
      _showError('Could not open that image. Please try again.');
      return;
    }

    if (result == null || result.files.isEmpty) return;
    final file = result.files.single;
    final extension = (file.extension ?? '').toLowerCase();
    if (!const ['png', 'jpg', 'jpeg'].contains(extension)) {
      _showError('Choose a PNG or JPG image.');
      return;
    }

    if (file.size > _maxImageBytes) {
      _showError(
        'That image is ${(file.size / _mb).toStringAsFixed(0)} MB. '
        'The limit is ${_maxImageBytes ~/ _mb} MB. Export a smaller PNG or JPG.',
      );
      return;
    }

    try {
      final bytes = await _readPickedFile(file);
      if (!mounted) return;
      if (bytes == null || bytes.isEmpty) {
        _showError('That image looks empty. Choose it again.');
        return;
      }
      setState(() {
        _selectedOrthoFile = file;
        _orthoBytes = bytes;
      });
    } catch (e) {
      _webodmLog.w('Image read error: $e');
      _showError('Could not read that image. Please try again.');
    }
  }

  Future<void> _importProcessedMap() async {
    if (_isImporting) return;
    final geoFile = _selectedGeoFile;
    final geoBytes = _geoBytes;
    if (geoFile == null || geoBytes == null) {
      _showError('Choose a GeoJSON file first.');
      return;
    }

    final extension = (geoFile.extension ?? '').toLowerCase();
    if (extension != 'geojson' && extension != 'json') {
      _showError('Only GeoJSON files can be imported. Choose a .geojson file.');
      return;
    }

    setState(() => _isImporting = true);

    try {
      final supabase = context.read<SupabaseService>();

      final validation = MapImportValidator.validate(
        tier: widget.userTier,
        geoFileBytes: geoBytes,
        geoFileExtension: extension,
        orthomosaicBytes: _orthoBytes,
      );

      if (!validation.isValid) {
        _showError(
          validation.errorMessage ??
              'This map is too big for your plan. Use a smaller area, or upgrade your plan.',
        );
        return;
      }

      dynamic storedMapValue;
      try {
        storedMapValue = jsonDecode(utf8.decode(geoBytes));
      } catch (_) {
        _showError(
          "That file isn't valid GeoJSON. Export the boundary as GeoJSON and try again.",
        );
        return;
      }

      final geoProblem = GeoPolygonMath.validateBoundaryGeoJson(storedMapValue);
      if (geoProblem != null) {
        _showError(geoProblem);
        return;
      }

      // The bucket is private: save the storage path, not a link. The app
      // makes a signed link each time it shows the image.
      String? orthomosaicPath;
      String? orthomosaicWarning;
      final orthoFile = _selectedOrthoFile;
      final orthoBytes = _orthoBytes;
      if (orthoFile != null && orthoBytes != null) {
        final safeName = orthoFile.name.replaceAll(RegExp(r'[^A-Za-z0-9._-]'), '_');
        final storagePath =
            '${widget.propertyId}_${DateTime.now().millisecondsSinceEpoch}_$safeName';

        try {
          await supabase.client.storage
              .from(DbNames.orthomosaicsBucket)
              .uploadBinary(storagePath, orthoBytes);

          orthomosaicPath = storagePath;
        } catch (e) {
          orthomosaicWarning =
              'Map imported, but the preview image could not be uploaded.';
          _webodmLog.w('Orthomosaic upload error: $e');
        }
      }

      // The preview is stretched over the map's outline. When a new image
      // was chosen but didn't upload, drop the old one rather than show it
      // over a different outline.
      final clearOldPreview = orthoFile != null && orthomosaicPath == null;
      await supabase.updateProperty(
        widget.propertyId,
        {
          'map_geojson': storedMapValue,
          if (orthomosaicPath != null || clearOldPreview)
            'orthomosaic_url': orthomosaicPath,
        },
      );

      if (!mounted) return;

      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(orthomosaicWarning ?? 'Map ready for tracking.'),
          backgroundColor:
              orthomosaicWarning == null ? Colors.green : Colors.orange,
        ),
      );

      widget.onMapImported();
      Navigator.of(context).pop(true);
    } catch (e) {
      _webodmLog.e('Map import error: $e');
      _showError(FriendlyError.message(
        e,
        fallback: 'Import failed. Check your connection and try again.',
      ));
    } finally {
      if (mounted) {
        setState(() => _isImporting = false);
      }
    }
  }

  Widget _buildFilePickerButton({
    required VoidCallback onPressed,
    required IconData icon,
    required String label,
    required bool isCompactLayout,
  }) {
    final button = OutlinedButton.icon(
      onPressed: onPressed,
      icon: Icon(icon),
      label: Text(
        label,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
    );

    if (isCompactLayout) {
      return SizedBox(width: double.infinity, child: button);
    }

    return Flexible(child: button);
  }

  /// Collapsed by default so the WebODM page keeps most of the screen.
  Widget _buildGuideCard() {
    final scheme = Theme.of(context).colorScheme;
    final mutedStyle = TextStyle(color: scheme.onSurfaceVariant);
    return Container(
      width: double.infinity,
      color: AppTheme.primaryColor.withValues(alpha: 0.08),
      child: ExpansionTile(
        title: const Text(
          'How it works',
          style: TextStyle(fontWeight: FontWeight.bold),
        ),
        subtitle: Text(
          'Property: ${widget.propertyName}',
          style: mutedStyle,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
        dense: true,
        childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
        expandedCrossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            'Upload your drone video to WebODM. When it finishes, download the GeoJSON boundary and a PNG or JPG map preview.',
            style: TextStyle(fontWeight: FontWeight.bold),
          ),
          const SizedBox(height: 12),
          const Text(
            'Quick guide:\n'
            '1. Upload the drone video to WebODM Lightning.\n'
            '2. Let processing finish.\n'
            '3. Download the GeoJSON boundary.\n'
            '4. Download a PNG or JPG map preview if you want one.\n'
            '5. Come back here and import them.',
          ),
          const SizedBox(height: 8),
          Text(
            'Plan limits apply to file size and map area. GeoJSON files can be up to 50 MB.',
            style: mutedStyle,
          ),
        ],
      ),
    );
  }

  /// Uploading and downloading files may not work inside the app, so offer
  /// the browser on every platform.
  Widget _buildOpenInBrowserBar() {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(16, 4, 8, 4),
      decoration: BoxDecoration(
        border: Border(
          bottom: BorderSide(color: Theme.of(context).dividerColor),
        ),
      ),
      child: Row(
        children: [
          Expanded(
            child: Text(
              'Uploads and downloads work best in your browser.',
              style: TextStyle(fontSize: 13, color: scheme.onSurfaceVariant),
            ),
          ),
          TextButton.icon(
            onPressed: _openWebODMExternally,
            icon: const Icon(Icons.launch, size: 18),
            label: const Text('Open WebODM Lightning'),
          ),
        ],
      ),
    );
  }

  Widget _buildImportPanel() {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        border: Border(
          top: BorderSide(color: Theme.of(context).dividerColor),
        ),
      ),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final isCompactLayout = constraints.maxWidth < 560;

          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'Import processed map',
                style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
              ),
              const SizedBox(height: 12),
              if (isCompactLayout)
                Column(
                  children: [
                    _buildFilePickerButton(
                      onPressed: _pickGeoFile,
                      icon: Icons.map_outlined,
                      label: _selectedGeoFile == null
                          ? 'Choose GeoJSON'
                          : _selectedGeoFile!.name,
                      isCompactLayout: true,
                    ),
                    const SizedBox(height: 12),
                    _buildFilePickerButton(
                      onPressed: _pickOrthomosaicFile,
                      icon: Icons.image_outlined,
                      label: _selectedOrthoFile == null
                          ? 'Choose map preview (PNG or JPG)'
                          : _selectedOrthoFile!.name,
                      isCompactLayout: true,
                    ),
                  ],
                )
              else
                Row(
                  children: [
                    _buildFilePickerButton(
                      onPressed: _pickGeoFile,
                      icon: Icons.map_outlined,
                      label: _selectedGeoFile == null
                          ? 'Choose GeoJSON'
                          : _selectedGeoFile!.name,
                      isCompactLayout: false,
                    ),
                    const SizedBox(width: 12),
                    _buildFilePickerButton(
                      onPressed: _pickOrthomosaicFile,
                      icon: Icons.image_outlined,
                      label: _selectedOrthoFile == null
                          ? 'Choose map preview (PNG or JPG)'
                          : _selectedOrthoFile!.name,
                      isCompactLayout: false,
                    ),
                  ],
                ),
              const SizedBox(height: 12),
              SizedBox(
                width: double.infinity,
                child: ElevatedButton.icon(
                  onPressed: _isImporting ? null : _importProcessedMap,
                  icon: const Icon(Icons.download_done),
                  label: _isImporting
                      ? const SizedBox(
                          height: 18,
                          width: 18,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Text('Import processed map'),
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    // While typing in the WebODM page, give it the whole screen.
    final keyboardOpen = MediaQuery.viewInsetsOf(context).bottom > 0;
    return Scaffold(
      appBar: AppBar(
        title: const Text('Add new map'),
      ),
      body: Column(
        children: [
          if (!keyboardOpen) _buildGuideCard(),
          if (!kIsWeb) _buildOpenInBrowserBar(),
          Expanded(
            child: kIsWeb
                ? Center(
                    child: Padding(
                      padding: const EdgeInsets.all(24),
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          const Icon(Icons.open_in_browser, size: 64),
                          const SizedBox(height: 16),
                          const Text(
                            'WebODM Lightning opens in a separate browser tab on web.',
                            textAlign: TextAlign.center,
                            style: TextStyle(
                              fontSize: 18,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          const SizedBox(height: 12),
                          const Text(
                            'Use the button below, finish processing there, then return here and import the downloaded files.',
                            textAlign: TextAlign.center,
                          ),
                          const SizedBox(height: 20),
                          ElevatedButton.icon(
                            onPressed: _openWebODMExternally,
                            icon: const Icon(Icons.launch),
                            label: const Text('Open WebODM Lightning'),
                          ),
                        ],
                      ),
                    ),
                  )
                : WebViewWidget(controller: _webViewController!),
          ),
          if (!keyboardOpen) _buildImportPanel(),
        ],
      ),
    );
  }
}