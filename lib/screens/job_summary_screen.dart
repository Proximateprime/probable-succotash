import 'dart:typed_data';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';

import '../services/network_status_service.dart';
import '../services/storage_service.dart';
import '../widgets/app_ui.dart';

class JobSummaryResult {
  const JobSummaryResult({
    required this.generatePdf,
    required this.discard,
    required this.notes,
    this.photoUrl,
  });

  final bool generatePdf;
  final bool discard;
  final String notes;
  final String? photoUrl;
}

class JobSummaryScreen extends StatefulWidget {
  const JobSummaryScreen({
    Key? key,
    required this.propertyName,
    required this.propertyId,
    required this.sessionId,
    required this.acresCovered,
    required this.coveragePercent,
    required this.timeTakenSeconds,
    required this.overlapPercent,
    required this.estimatedChemicalUsed,
    required this.potentialSavings,
    required this.applicationRateUnit,
  }) : super(key: key);

  final String propertyName;
  final String propertyId;
  final String sessionId;
  final double acresCovered;
  final double coveragePercent;
  final int timeTakenSeconds;
  final double overlapPercent;
  final double? estimatedChemicalUsed;
  final double? potentialSavings;
  final String applicationRateUnit;

  @override
  State<JobSummaryScreen> createState() => _JobSummaryScreenState();
}

class _JobSummaryScreenState extends State<JobSummaryScreen> {
  final TextEditingController _notesController = TextEditingController();
  final ImagePicker _imagePicker = ImagePicker();
  final Connectivity _connectivity = Connectivity();
  bool _isOffline = false;
  bool _isUploadingPhoto = false;
  // Storage reference (ct-storage:...) of the uploaded photo.
  String? _photoRef;
  String? _photoName;
  Uint8List? _photoPreview;

  @override
  void initState() {
    super.initState();
    _loadConnectivity();
  }

  Future<void> _loadConnectivity() async {
    final online = await NetworkStatusService.checkCurrentConnection(_connectivity);
    if (!mounted) return;
    setState(() => _isOffline = !online);
  }

  String _formatDuration(int seconds) {
    final hours = seconds ~/ 3600;
    final minutes = (seconds % 3600) ~/ 60;
    final remaining = seconds % 60;
    if (hours > 0) {
      return '${hours}h ${minutes}m ${remaining}s';
    }
    return '${minutes}m ${remaining}s';
  }

  Future<ImageSource?> _choosePhotoSource() {
    return showModalBottomSheet<ImageSource>(
      context: context,
      showDragHandle: true,
      builder: (sheetContext) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.photo_camera_outlined),
              title: const Text('Take a photo'),
              onTap: () => Navigator.of(sheetContext).pop(ImageSource.camera),
            ),
            ListTile(
              leading: const Icon(Icons.photo_library_outlined),
              title: const Text('Choose from gallery'),
              onTap: () => Navigator.of(sheetContext).pop(ImageSource.gallery),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _pickAndUploadPhoto() async {
    if (_isUploadingPhoto) return;

    final online = await NetworkStatusService.checkCurrentConnection(_connectivity);
    if (!mounted) return;
    setState(() => _isOffline = !online);

    if (!online) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        AppSnackBar.warning("You're offline. Adding a photo needs an internet connection."),
      );
      return;
    }

    final source = await _choosePhotoSource();
    if (source == null || !mounted) return;

    XFile? picked;
    try {
      picked = await _imagePicker.pickImage(
        source: source,
        imageQuality: 82,
        maxWidth: 2048,
      );
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        AppSnackBar.error(
          source == ImageSource.camera
              ? "Couldn't open the camera. Check that CoverTrack is allowed to use it."
              : "Couldn't open your photos. Check that CoverTrack is allowed to use them.",
        ),
      );
      return;
    }
    if (picked == null || !mounted) return;
    if (StorageService.uploadsDisabled) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text("Photos aren't kept in this demo.")),
      );
      return;
    }
    final photo = picked;

    setState(() {
      _isUploadingPhoto = true;
      _photoName = photo.name;
    });

    try {
      final bytes = await photo.readAsBytes();
      final ext = photo.name.contains('.')
          ? photo.name.split('.').last.toLowerCase()
          : 'jpg';
      final ref = await StorageService().uploadSessionPhoto(
        imageBytes: Uint8List.fromList(bytes),
        propertyId: widget.propertyId,
        sessionId: widget.sessionId,
        extension: ext,
      );

      if (!mounted) return;
      if (ref == null) {
        ScaffoldMessenger.of(context).showSnackBar(
          AppSnackBar.error("Couldn't upload the photo. Please try again."),
        );
      } else {
        setState(() {
          _photoRef = ref;
          _photoPreview = Uint8List.fromList(bytes);
        });
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Photo added to this job.')),
        );
      }
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          AppSnackBar.error("Couldn't upload the photo. Please try again."),
        );
      }
    } finally {
      if (mounted) {
        setState(() => _isUploadingPhoto = false);
      }
    }
  }

  @override
  void dispose() {
    _notesController.dispose();
    super.dispose();
  }

  JobSummaryResult _result({required bool generatePdf, required bool discard}) {
    return JobSummaryResult(
      generatePdf: generatePdf,
      discard: discard,
      notes: _notesController.text.trim(),
      photoUrl: _photoRef,
    );
  }

  @override
  Widget build(BuildContext context) {
    final potential = widget.potentialSavings;

    // System Back (and the app bar's back arrow) keeps the notes and photo
    // and just skips the PDF, so nothing typed here is lost.
    return PopScope<JobSummaryResult>(
      canPop: false,
      onPopInvokedWithResult: (bool didPop, JobSummaryResult? result) {
        if (didPop) return;
        // Leaving now would drop the photo being uploaded.
        if (_isUploadingPhoto) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('Wait for the photo to finish uploading.')),
          );
          return;
        }
        Navigator.of(context).pop(
          _result(generatePdf: false, discard: false),
        );
      },
      child: Scaffold(
        appBar: AppBar(
          title: const Text('Job summary'),
        ),
        body: SafeArea(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (_isOffline)
                  Container(
                    width: double.infinity,
                    margin: const EdgeInsets.only(bottom: 12),
                    padding:
                        const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(10),
                      color: Colors.orange.withValues(alpha: 0.14),
                      border: Border.all(
                          color: Colors.orange.withValues(alpha: 0.38)),
                    ),
                    child: const Text(
                      "You're offline. Your summary is still here, but adding a photo needs an internet connection.",
                    ),
                  ),
                Text(
                  widget.propertyName,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context)
                      .textTheme
                      .headlineSmall
                      ?.copyWith(fontWeight: FontWeight.w700),
                ),
                const SizedBox(height: 14),
                _line('Acres covered', widget.acresCovered.toStringAsFixed(2)),
                _line('Coverage', '${widget.coveragePercent.toStringAsFixed(1)}%'),
                _line('Time taken', _formatDuration(widget.timeTakenSeconds)),
                _line('Overlap (estimate)', '${widget.overlapPercent.toStringAsFixed(1)}%'),
                _line(
                  'Product used (estimate)',
                  widget.estimatedChemicalUsed == null
                      ? 'Unavailable'
                      : '${widget.estimatedChemicalUsed!.toStringAsFixed(2)} ${widget.applicationRateUnit}',
                ),
                if (widget.overlapPercent > 15 && potential != null)
                  _line(
                    'Possible savings with less overlap',
                    '~\$${potential.toStringAsFixed(2)}',
                  ),
                const SizedBox(height: 18),
                TextField(
                  controller: _notesController,
                  maxLines: 4,
                  // Keeps the note to a size that prints cleanly on the PDF.
                  maxLength: 2000,
                  decoration: const InputDecoration(
                    labelText: 'Notes (optional)',
                    hintText: 'Gate code, weather, anything the client should know',
                    alignLabelWithHint: true,
                    border: OutlineInputBorder(),
                  ),
                ),
                const SizedBox(height: 12),
                OutlinedButton.icon(
                  onPressed: _isUploadingPhoto ? null : _pickAndUploadPhoto,
                  icon: _isUploadingPhoto
                      ? const SizedBox(
                          width: 14,
                          height: 14,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.add_a_photo_outlined),
                  label: Text(_photoRef == null ? 'Add photo' : 'Change photo'),
                ),
                if (_photoPreview != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 8),
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(8),
                      child: Image.memory(
                        _photoPreview!,
                        height: 120,
                        fit: BoxFit.cover,
                      ),
                    ),
                  )
                else if (_photoName != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 6),
                    child: Text('Selected: $_photoName'),
                  ),
                const SizedBox(height: 24),
                Row(
                  children: [
                    Expanded(
                      // Same size and style as Skip PDF beside it.
                      child: ElevatedButton(
                        // Wait for a photo upload to finish so it isn't left
                        // out of the job and the PDF.
                        onPressed: _isUploadingPhoto
                            ? null
                            : () {
                                Navigator.of(context).pop(
                                  _result(generatePdf: true, discard: false),
                                );
                              },
                        child: const Text('Create PDF'),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: OutlinedButton(
                        onPressed: _isUploadingPhoto
                            ? null
                            : () {
                                Navigator.of(context).pop(
                                  _result(generatePdf: false, discard: true),
                                );
                              },
                        // The job is already saved. This only skips the PDF.
                        child: const Text('Skip PDF'),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _line(String label, String value) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: Text(
              label,
              style: const TextStyle(fontWeight: FontWeight.w600),
            ),
          ),
          const SizedBox(width: 8),
          Text(
            value,
            style: const TextStyle(fontWeight: FontWeight.w700),
          ),
        ],
      ),
    );
  }
}

