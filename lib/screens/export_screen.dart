import 'dart:convert';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:intl/intl.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:provider/provider.dart';
import 'package:printing/printing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:signature/signature.dart';
import 'package:url_launcher/url_launcher.dart';
import '../models/property_model.dart';
import '../models/session_model.dart';
import '../services/storage_service.dart';
import '../services/supabase_service.dart';
import '../utils/app_theme.dart';
import '../utils/pdf_text.dart';

class ExportScreen extends StatefulWidget {
  final String sessionId;
  final String propertyId;
  final String propertyName;
  final List<TrackingPath> paths;
  final double coverage;
  final double distance;
  final double? acresCovered;
  final int? timeTakenSeconds;
  final String? summaryNotes;
  final String? summaryPhotoUrl;
  final double? overlapPercent;
  final double? estimatedChemicalUsed;
  final double? potentialSavings;
  final String? applicationRateUnit;
  /// The job and property as the phone has them, used when the server
  /// doesn't have them yet (a job saved offline).
  final TrackingSession? localSession;
  final Property? localProperty;

  const ExportScreen({
    Key? key,
    required this.sessionId,
    required this.propertyId,
    required this.propertyName,
    required this.paths,
    required this.coverage,
    required this.distance,
    this.acresCovered,
    this.timeTakenSeconds,
    this.summaryNotes,
    this.summaryPhotoUrl,
    this.overlapPercent,
    this.estimatedChemicalUsed,
    this.potentialSavings,
    this.applicationRateUnit,
    this.localSession,
    this.localProperty,
  }) : super(key: key);

  @override
  State<ExportScreen> createState() => _ExportScreenState();
}

class _ExportScreenState extends State<ExportScreen> {
  String _formatDuration(int seconds) {
    final hours = seconds ~/ 3600;
    final minutes = (seconds % 3600) ~/ 60;
    final remaining = seconds % 60;
    if (hours > 0) return '${hours}h ${minutes}m ${remaining}s';
    return '${minutes}m ${remaining}s';
  }

  static const String _savedSignatureKey = 'export_saved_signature_png_b64';
  static const String _savedSignatureNameKey = 'export_saved_signature_name';

  bool _isGenerating = false;
  bool _success = false;
  bool _isLoadingSavedSignature = true;
  // A saved signature is only used when the applicator taps
  // "Use my saved signature" for this job.
  bool _useSavedSignature = false;
  bool _isUploading = false;
  bool _uploadFailed = false;
  // Storage reference (ct-storage:...) of the uploaded PDF, not a link.
  String? _pdfRef;
  String? _savedApplicatorName;
  Uint8List? _savedSignatureBytes;
  Uint8List? _lastGeneratedPdfBytes;
  final SignatureController _signatureController = SignatureController(
    penStrokeWidth: 2.2,
    penColor: Colors.black,
    exportBackgroundColor: Colors.white,
  );
  final TextEditingController _applicatorNameController =
      TextEditingController();

  @override
  void initState() {
    super.initState();
    _loadSavedSignatureProfile();
  }

  @override
  void dispose() {
    _signatureController.dispose();
    _applicatorNameController.dispose();
    super.dispose();
  }

  Future<void> _loadSavedSignatureProfile() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final b64 = prefs.getString(_savedSignatureKey);
      final savedName = prefs.getString(_savedSignatureNameKey);
      Uint8List? bytes;

      if (b64 != null && b64.trim().isNotEmpty) {
        bytes = base64Decode(b64);
      }

      if (!mounted) return;
      setState(() {
        _savedSignatureBytes = bytes;
        _savedApplicatorName = savedName;
        _isLoadingSavedSignature = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() => _isLoadingSavedSignature = false);
    }
  }

  Future<void> _saveCurrentSignatureProfile() async {
    if (_signatureController.isEmpty) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
            content: Text('Draw your signature first, then tap Save signature.')),
      );
      return;
    }

    final bytes =
        await _signatureController.toPngBytes(height: 180, width: 900);
    if (bytes == null || bytes.isEmpty) return;

    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_savedSignatureKey, base64Encode(bytes));
    await prefs.setString(
      _savedSignatureNameKey,
      _applicatorNameController.text.trim(),
    );

    if (!mounted) return;
    setState(() {
      _savedSignatureBytes = bytes;
      _savedApplicatorName = _applicatorNameController.text.trim();
    });

    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
          content: Text(
              'Signature saved. Tap "Use my saved signature" on a later job to reuse it.')),
    );
  }

  Future<void> _clearSavedSignatureProfile() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_savedSignatureKey);
    await prefs.remove(_savedSignatureNameKey);

    if (!mounted) return;
    setState(() {
      _savedSignatureBytes = null;
      _savedApplicatorName = null;
      _useSavedSignature = false;
    });

    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('Saved signature deleted.')),
    );
  }

  List<_ExclusionZonePdfInfo> _parseExclusionZoneEntries(dynamic entries) {
    if (entries is! List) {
      return const [];
    }

    final zones = <_ExclusionZonePdfInfo>[];

    for (final entry in entries) {
      if (entry is! Map) {
        continue;
      }

      final mapEntry = Map<String, dynamic>.from(entry);
      Map<String, dynamic>? polygon;
      String? note;

      final wrappedPolygon = mapEntry['polygon'];
      if (wrappedPolygon is Map) {
        polygon = Map<String, dynamic>.from(wrappedPolygon);
        final wrappedNote = mapEntry['note'];
        if (wrappedNote is String && wrappedNote.trim().isNotEmpty) {
          note = wrappedNote.trim();
        }
      } else if (mapEntry['type'] == 'Polygon') {
        polygon = mapEntry;
      }

      if (polygon == null || polygon['type'] != 'Polygon') {
        continue;
      }

      final coordinates = polygon['coordinates'];
      if (coordinates is! List || coordinates.isEmpty) {
        continue;
      }

      final firstRing = coordinates.first;
      if (firstRing is! List) {
        continue;
      }

      zones.add(
        _ExclusionZonePdfInfo(
            pointCount: ringCornerCount(firstRing), note: note),
      );
    }

    return zones;
  }

  Future<Uint8List?> _buildPathPreviewImage() async {
    if (widget.paths.length < 2) return null;

    const width = 880.0;
    const height = 460.0;
    const padding = 28.0;

    final lats = widget.paths.map((p) => p.latitude).toList(growable: false);
    final lngs = widget.paths.map((p) => p.longitude).toList(growable: false);
    final minLat = lats.reduce(math.min);
    final maxLat = lats.reduce(math.max);
    final minLng = lngs.reduce(math.min);
    final maxLng = lngs.reduce(math.max);

    // One scale for both axes so the shape isn't stretched. A degree of
    // longitude is shorter than a degree of latitude away from the
    // equator, so longitude is scaled by cos(latitude).
    final midLatRadians = ((minLat + maxLat) / 2) * math.pi / 180;
    final lngFactor = math.max(0.01, math.cos(midLatRadians));
    final spanX = math.max(1e-9, (maxLng - minLng) * lngFactor);
    final spanY = math.max(1e-9, maxLat - minLat);
    const drawWidth = width - (padding * 2);
    const drawHeight = height - (padding * 2);
    final scale = math.min(drawWidth / spanX, drawHeight / spanY);
    final offsetX = (width - ((maxLng - minLng) * lngFactor * scale)) / 2;
    final offsetY = (height - ((maxLat - minLat) * scale)) / 2;

    final recorder = ui.PictureRecorder();
    final canvas = ui.Canvas(recorder);
    const rect = ui.Rect.fromLTWH(0, 0, width, height);
    canvas.drawRect(rect, ui.Paint()..color = const Color(0xFFF7F8FA));

    final gridPaint = ui.Paint()
      ..color = const Color(0xFFE6E8EC)
      ..strokeWidth = 1;
    for (var i = 1; i <= 4; i++) {
      final y = (height / 5) * i;
      final x = (width / 5) * i;
      canvas.drawLine(ui.Offset(0, y), ui.Offset(width, y), gridPaint);
      canvas.drawLine(ui.Offset(x, 0), ui.Offset(x, height), gridPaint);
    }

    ui.Offset normalize(TrackingPath p) {
      final x = offsetX + ((p.longitude - minLng) * lngFactor * scale);
      final y = height - (offsetY + ((p.latitude - minLat) * scale));
      return ui.Offset(x, y);
    }

    final path = ui.Path();
    final start = normalize(widget.paths.first);
    path.moveTo(start.dx, start.dy);
    for (final point in widget.paths.skip(1)) {
      final offset = normalize(point);
      // A pause or GPS gap is not sprayed ground: lift the pen.
      if (point.segmentStart) {
        path.moveTo(offset.dx, offset.dy);
      } else {
        path.lineTo(offset.dx, offset.dy);
      }
    }

    canvas.drawPath(
      path,
      ui.Paint()
        ..color = const Color(0xFF2E7D32)
        ..style = ui.PaintingStyle.stroke
        ..strokeCap = ui.StrokeCap.round
        ..strokeJoin = ui.StrokeJoin.round
        ..strokeWidth = 3,
    );

    final startPaint = ui.Paint()..color = const Color(0xFF1565C0);
    final endPaint = ui.Paint()..color = const Color(0xFFD32F2F);
    canvas.drawCircle(start, 6, startPaint);
    final end = normalize(widget.paths.last);
    canvas.drawCircle(end, 6, endPaint);

    final picture = recorder.endRecording();
    final image = await picture.toImage(width.toInt(), height.toInt());
    final byteData = await image.toByteData(format: ui.ImageByteFormat.png);
    return byteData?.buffer.asUint8List();
  }

  static const List<String> _checklistKeys = [
    'covered_bare_soil',
    'avoided_green_areas',
    'no_product_left',
  ];

  String get _pdfFileName => 'covertrack_${widget.sessionId}.pdf';

  /// Date and time in the phone's time zone, with the zone name, for the PDF.
  static String _formatDateTime(DateTime time) {
    final local = time.toLocal();
    return '${DateFormat.yMMMd().add_jm().format(local)} ${local.timeZoneName}';
  }

  static String _shortId(String id) =>
      id.length > 16 ? id.substring(0, 16) : id;

  static String _yesNo(dynamic value) => value == true ? 'Yes' : 'No';

  static String _textOf(dynamic value) =>
      value == null ? '' : value.toString().trim();

  /// Downloads the job photo so it can be embedded in the PDF. Returns null
  /// when it can't be fetched or decoded, so the PDF never carries a link
  /// that expires.
  Future<pw.MemoryImage?> _loadJobPhoto(String stored) async {
    try {
      final url = await StorageService.openableUrl(stored);
      if (url == null) return null;
      final uri = Uri.tryParse(url);
      if (uri == null || !(uri.isScheme('https') || uri.isScheme('http'))) {
        return null;
      }
      final response =
          await http.get(uri).timeout(const Duration(seconds: 15));
      final bytes = response.bodyBytes;
      if (response.statusCode != 200 || bytes.isEmpty) return null;

      // JPEG goes into the PDF as is. Anything else (PNG, HEIC and so on)
      // is decoded by the phone and re-encoded as PNG.
      final isJpeg = bytes.length > 2 && bytes[0] == 0xFF && bytes[1] == 0xD8;
      if (isJpeg) {
        return pw.MemoryImage(bytes);
      }
      final codec = await ui.instantiateImageCodec(bytes, targetWidth: 1200);
      final frame = await codec.getNextFrame();
      final data =
          await frame.image.toByteData(format: ui.ImageByteFormat.png);
      frame.image.dispose();
      if (data == null) return null;
      return pw.MemoryImage(data.buffer.asUint8List());
    } catch (e) {
      logger.w('Could not add the job photo to the PDF: $e');
      return null;
    }
  }

  void _showMessage(String message, {bool isError = false}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(message),
        backgroundColor: isError ? Colors.red : null,
      ),
    );
  }

  void _toggleSavedSignature() {
    setState(() {
      _useSavedSignature = !_useSavedSignature;
      if (_useSavedSignature &&
          _applicatorNameController.text.trim().isEmpty &&
          (_savedApplicatorName?.trim().isNotEmpty ?? false)) {
        _applicatorNameController.text = _savedApplicatorName!.trim();
      }
    });
  }

  Future<void> _generatePdf() async {
    if (widget.propertyId.isEmpty || widget.sessionId.isEmpty) {
      _showMessage('Save the job first, then create the PDF.', isError: true);
      return;
    }

    setState(() => _isGenerating = true);

    try {
      final supabase = context.read<SupabaseService>();
      final property = await supabase.fetchProperty(widget.propertyId) ??
          widget.localProperty;
      final session = await supabase.fetchTrackingSession(widget.sessionId) ??
          widget.localSession;
      final exclusionZoneInfos =
          _parseExclusionZoneEntries(property?.exclusionZones);
      final signatureBytes = _signatureController.isNotEmpty
          ? await _signatureController.toPngBytes(height: 180, width: 900)
          : (_useSavedSignature ? _savedSignatureBytes : null);
      final pathPreviewBytes = await _buildPathPreviewImage();
      final typedName = _applicatorNameController.text.trim();
      final applicatorName = typedName.isNotEmpty
          ? typedName
          : (_useSavedSignature ? (_savedApplicatorName ?? '').trim() : '');

      final checklist = session?.checklistData;
      final hasChecklistAnswers = checklist != null &&
          _checklistKeys.any((key) => checklist.containsKey(key));
      final checklistSkipped = checklist != null &&
          checklist['skipped'] == true &&
          !hasChecklistAnswers;
      final checklistNotes = _textOf(checklist?['notes']);

      final summaryNotes = (widget.summaryNotes ?? '').trim().isNotEmpty
          ? widget.summaryNotes!.trim()
          : _textOf(checklist?['job_summary_notes']);
      final storedPhoto = (widget.summaryPhotoUrl ?? '').trim().isNotEmpty
          ? widget.summaryPhotoUrl!.trim()
          : _textOf(checklist?['job_summary_photo_url']);
      final hasPhoto = storedPhoto.isNotEmpty;
      final jobPhoto = hasPhoto ? await _loadJobPhoto(storedPhoto) : null;

      // A failed fetch must not print as a fact ("Not recorded", "No
      // exclusion zones"): say it couldn't be loaded instead.
      final sessionLoaded = session != null;
      final propertyLoaded = property != null;
      const couldNotLoad = "Couldn't load, try again with a connection";
      final jobStart = session?.startTime;
      final jobEnd = session?.endTime;
      final productUsed = widget.estimatedChemicalUsed;
      final productUnit = (widget.applicationRateUnit ?? '').trim();
      final partialReason = _textOf(session?.partialCompletionReason);

      final pdf = pw.Document(theme: await PdfFonts.theme());
      final createdAt = DateTime.now();
      final heading =
          pw.TextStyle(fontSize: 18, fontWeight: pw.FontWeight.bold);

      pdf.addPage(
        pw.MultiPage(
          pageFormat: PdfPageFormat.a4,
          margin: const pw.EdgeInsets.all(32),
          build: (pdfContext) => [
            pw.Text(
              'CoverTrack Proof of Coverage',
              style: pw.TextStyle(fontSize: 24, fontWeight: pw.FontWeight.bold),
            ),
            pw.SizedBox(height: 20),
            pw.Container(
              decoration: pw.BoxDecoration(
                border: pw.Border.all(color: PdfColors.grey300),
              ),
              padding: const pw.EdgeInsets.all(16),
              child: pw.Column(
                crossAxisAlignment: pw.CrossAxisAlignment.start,
                children: [
                  pw.Text('Property: ${widget.propertyName}'),
                  pw.SizedBox(height: 8),
                  pw.Text('Job ID: ${_shortId(widget.sessionId)}'),
                  pw.SizedBox(height: 8),
                  pw.Text(
                    'Job started: ${jobStart != null ? _formatDateTime(jobStart) : (sessionLoaded ? 'Not recorded' : couldNotLoad)}',
                  ),
                  pw.SizedBox(height: 8),
                  pw.Text(
                    'Job finished: ${jobEnd != null ? _formatDateTime(jobEnd) : (sessionLoaded ? 'Not recorded' : couldNotLoad)}',
                  ),
                  pw.SizedBox(height: 8),
                  pw.Text('Report created: ${_formatDateTime(createdAt)}'),
                ],
              ),
            ),
            pw.SizedBox(height: 20),
            pw.Container(
              decoration: pw.BoxDecoration(
                border: pw.Border.all(color: PdfColors.grey300),
              ),
              padding: const pw.EdgeInsets.all(16),
              child: pw.Column(
                crossAxisAlignment: pw.CrossAxisAlignment.start,
                children: [
                  pw.Text('Coverage: ${widget.coverage.toStringAsFixed(1)}%'),
                  pw.SizedBox(height: 8),
                  pw.Text(
                      'Distance: ${widget.distance.toStringAsFixed(2)} miles'),
                  if (widget.acresCovered != null) ...[
                    pw.SizedBox(height: 8),
                    pw.Text(
                      'Acres covered: ${widget.acresCovered!.toStringAsFixed(2)}',
                    ),
                  ],
                  if (widget.timeTakenSeconds != null) ...[
                    pw.SizedBox(height: 8),
                    pw.Text(
                      'Active time (pauses excluded): ${_formatDuration(widget.timeTakenSeconds!)}',
                    ),
                  ],
                  if (productUsed != null) ...[
                    pw.SizedBox(height: 8),
                    pw.Text(
                      'Estimated product used: ${productUsed.toStringAsFixed(2)}${productUnit.isEmpty ? '' : ' $productUnit'}',
                    ),
                  ],
                  pw.SizedBox(height: 8),
                  pw.Text('GPS points: ${widget.paths.length}'),
                  if (partialReason.isNotEmpty) ...[
                    pw.SizedBox(height: 8),
                    pw.Text('Partial completion note: $partialReason'),
                  ],
                ],
              ),
            ),
            pw.SizedBox(height: 20),
            pw.Text('Coverage Path Snapshot', style: heading),
            pw.SizedBox(height: 8),
            if (pathPreviewBytes == null)
              pw.Text('No GPS path data available for preview.')
            else
              pw.Container(
                decoration: pw.BoxDecoration(
                  border: pw.Border.all(color: PdfColors.grey300),
                ),
                padding: const pw.EdgeInsets.all(8),
                child: pw.Image(
                  pw.MemoryImage(pathPreviewBytes),
                  fit: pw.BoxFit.contain,
                ),
              ),
            pw.SizedBox(height: 20),
            pw.Text('Treatment Checklist', style: heading),
            pw.SizedBox(height: 8),
            if (!sessionLoaded)
              pw.Text("Couldn't load the checklist for this job.")
            else if (hasChecklistAnswers) ...[
              pw.Text(
                'Covered all intended bare soil: ${_yesNo(checklist['covered_bare_soil'])}',
              ),
              pw.Text(
                'Avoided all green areas: ${_yesNo(checklist['avoided_green_areas'])}',
              ),
              pw.Text(
                'No product left in tank: ${_yesNo(checklist['no_product_left'])}',
              ),
              if (checklistNotes.isNotEmpty) ...[
                pw.SizedBox(height: 6),
                pw.Text('Notes:'),
                for (final paragraph in pdfParagraphs(checklistNotes))
                  pw.Text(paragraph),
              ],
            ] else if (checklistSkipped) ...[
              pw.Text('Checklist skipped'),
              if (checklistNotes.isNotEmpty) ...[
                pw.SizedBox(height: 6),
                pw.Text('Notes:'),
                for (final paragraph in pdfParagraphs(checklistNotes))
                  pw.Text(paragraph),
              ],
            ] else
              pw.Text('No checklist was saved.'),
            if (summaryNotes.isNotEmpty || hasPhoto) ...[
              pw.SizedBox(height: 20),
              pw.Text('Job Summary Notes', style: heading),
              pw.SizedBox(height: 8),
              for (final paragraph in pdfParagraphs(summaryNotes))
                pw.Text(paragraph),
              if (jobPhoto != null) ...[
                pw.SizedBox(height: 8),
                pw.Container(
                  height: 240,
                  alignment: pw.Alignment.centerLeft,
                  child: pw.Image(jobPhoto, fit: pw.BoxFit.contain),
                ),
              ] else if (hasPhoto) ...[
                pw.SizedBox(height: 6),
                pw.Text('Photo saved with the job'),
              ],
            ],
            pw.SizedBox(height: 20),
            pw.Text('No-spray zones', style: heading),
            pw.SizedBox(height: 8),
            if (!propertyLoaded)
              pw.Text("Couldn't load the no-spray zones for this property.")
            else if (exclusionZoneInfos.isEmpty)
              pw.Text('None recorded.')
            else
              pw.Column(
                crossAxisAlignment: pw.CrossAxisAlignment.start,
                children: [
                  for (var i = 0; i < exclusionZoneInfos.length; i++)
                    pw.Padding(
                      padding: const pw.EdgeInsets.only(bottom: 6),
                      child: pw.Text(
                        'Zone ${i + 1}: ${exclusionZoneInfos[i].pointCount} corners. Note: ${exclusionZoneInfos[i].note ?? 'No note'}',
                      ),
                    ),
                ],
              ),
            pw.SizedBox(height: 20),
            pw.Text('Applicator Sign-Off', style: heading),
            pw.SizedBox(height: 8),
            pw.Container(
              width: double.infinity,
              decoration: pw.BoxDecoration(
                border: pw.Border.all(color: PdfColors.grey300),
              ),
              padding: const pw.EdgeInsets.all(12),
              child: pw.Column(
                crossAxisAlignment: pw.CrossAxisAlignment.start,
                children: [
                  pw.Text(
                      'Applicator: ${applicatorName.isEmpty ? 'Not provided' : applicatorName}'),
                  pw.SizedBox(height: 10),
                  if (signatureBytes != null) ...[
                    pw.Text('Signed at: ${_formatDateTime(createdAt)}'),
                    pw.SizedBox(height: 10),
                    pw.Container(
                      height: 80,
                      padding: const pw.EdgeInsets.all(4),
                      decoration: pw.BoxDecoration(
                        border: pw.Border.all(color: PdfColors.grey300),
                      ),
                      child: pw.Image(
                        pw.MemoryImage(signatureBytes),
                        fit: pw.BoxFit.contain,
                      ),
                    ),
                  ] else
                    pw.Text('No signature captured.'),
                ],
              ),
            ),
          ],
        ),
      );

      final Uint8List pdfBytes = await pdf.save();
      if (!mounted) return;
      setState(() {
        _lastGeneratedPdfBytes = pdfBytes;
        _success = true;
        _pdfRef = null;
        _uploadFailed = false;
      });

      if (StorageService.uploadsDisabled) {
        _showMessage('Proof PDF ready. Tap View PDF to open it.');
        return;
      }

      logger.i(
        'Uploading PDF for property ${widget.propertyId}, session ${widget.sessionId}',
      );
      await _uploadPdf(pdfBytes, supabase);
    } catch (e) {
      logger.e('Proof PDF could not be created: $e');
      _showMessage("Couldn't create the PDF. Please try again.",
          isError: true);
    } finally {
      if (mounted) {
        setState(() => _isGenerating = false);
      }
    }
  }

  /// Uploads [pdfBytes] and saves its storage reference on the job.
  Future<void> _uploadPdf(Uint8List pdfBytes, SupabaseService supabase) async {
    if (mounted) {
      setState(() {
        _isUploading = true;
        _uploadFailed = false;
      });
    }

    String? ref;
    try {
      ref = await StorageService().uploadPdf(
        pdfBytes: pdfBytes,
        propertyId: widget.propertyId,
        sessionId: widget.sessionId,
      );
      if (ref != null) {
        // Save the storage reference, not a link: links expire, and
        // StorageService.openableUrl makes a fresh one when needed.
        await supabase.updateSessionProofPdfUrl(
          sessionId: widget.sessionId,
          proofPdfUrl: ref,
        );
      }
    } catch (e) {
      logger.w('Saving the proof PDF failed: $e');
      ref = null;
    }

    if (!mounted) return;
    setState(() {
      _isUploading = false;
      _pdfRef = ref;
      _uploadFailed = ref == null;
    });

    if (ref != null) {
      _showMessage('Proof PDF saved to your account.');
    } else {
      _showMessage(
        "Couldn't upload the PDF. You can still share or print it from this screen.",
        isError: true,
      );
    }
  }

  Future<void> _retryUpload() async {
    final bytes = _lastGeneratedPdfBytes;
    if (bytes == null || bytes.isEmpty || _isUploading) return;
    await _uploadPdf(bytes, context.read<SupabaseService>());
  }

  Future<void> _openLocalPdfPreview() async {
    final bytes = _lastGeneratedPdfBytes;
    if (bytes == null || bytes.isEmpty) return;

    try {
      await Printing.layoutPdf(
        onLayout: (format) async => bytes,
        name: _pdfFileName,
      );
    } catch (e) {
      logger.w('Opening the print preview failed: $e');
      _showMessage("Couldn't open the print preview. Please try again.",
          isError: true);
    }
  }

  Future<void> _shareLocalPdf() async {
    final bytes = _lastGeneratedPdfBytes;
    if (bytes == null || bytes.isEmpty) return;

    try {
      await Printing.sharePdf(bytes: bytes, filename: _pdfFileName);
    } catch (e) {
      logger.w('Sharing the PDF failed: $e');
      _showMessage("Couldn't open the share menu. Please try again.",
          isError: true);
    }
  }

  Future<void> _copyPdfLink() async {
    final ref = _pdfRef;
    if (ref == null) return;
    const sevenDays = 7 * 24 * 60 * 60;
    final url =
        await StorageService.openableUrl(ref, expiresInSeconds: sevenDays);
    if (url == null) {
      _showMessage("Couldn't make a link. Check your connection and try again.",
          isError: true);
      return;
    }
    await Clipboard.setData(ClipboardData(text: url));
    _showMessage('Link copied. It works for 7 days.');
  }

  Future<void> _openSavedPdf() async {
    final ref = _pdfRef;
    if (ref == null) return;
    final url = await StorageService.openableUrl(ref);
    final uri = url == null ? null : Uri.tryParse(url);
    var opened = false;
    if (uri != null) {
      try {
        opened = await launchUrl(uri, mode: LaunchMode.externalApplication);
      } catch (e) {
        logger.w('Opening the saved PDF failed: $e');
      }
    }
    if (!opened) {
      _showMessage("Couldn't open the PDF. Check your connection and try again.",
          isError: true);
    }
  }

  @override
  Widget build(BuildContext context) {
    final overlap = widget.overlapPercent;
    final savings = widget.potentialSavings;
    final savedSignature = _savedSignatureBytes;

    return Scaffold(
      appBar: AppBar(title: const Text('PDF proof')),
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Card(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Property: ${widget.propertyName}',
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                    const SizedBox(height: 8),
                    Text('Coverage: ${widget.coverage.toStringAsFixed(1)}%'),
                    const SizedBox(height: 8),
                    Text(
                        'Distance: ${widget.distance.toStringAsFixed(2)} miles'),
                    const SizedBox(height: 8),
                    Text('GPS points: ${widget.paths.length}'),
                    if (overlap != null || savings != null) ...[
                      const SizedBox(height: 12),
                      if (overlap != null)
                        Text('Overlap: ${overlap.toStringAsFixed(1)}%'),
                      if (savings != null) ...[
                        const SizedBox(height: 4),
                        Text(
                          'Possible savings with less overlap: \$${savings.toStringAsFixed(2)}',
                        ),
                      ],
                      const SizedBox(height: 4),
                      Text(
                        'For you only. Overlap and savings are not shown on the client PDF.',
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                    ],
                  ],
                ),
              ),
            ),
            const SizedBox(height: 12),
            Card(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text(
                      'Applicator signature',
                      style: TextStyle(fontWeight: FontWeight.w700),
                    ),
                    const SizedBox(height: 10),
                    TextField(
                      controller: _applicatorNameController,
                      decoration: const InputDecoration(
                        labelText: 'Applicator name (optional)',
                      ),
                    ),
                    const SizedBox(height: 10),
                    Container(
                      height: 150,
                      width: double.infinity,
                      decoration: BoxDecoration(
                        border: Border.all(color: Colors.grey.shade400),
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: Signature(
                        controller: _signatureController,
                        backgroundColor: Colors.white,
                      ),
                    ),
                    const SizedBox(height: 8),
                    Align(
                      alignment: Alignment.centerRight,
                      child: TextButton.icon(
                        onPressed: _signatureController.clear,
                        icon: const Icon(Icons.clear),
                        label: const Text('Clear signature'),
                      ),
                    ),
                    const SizedBox(height: 6),
                    if (_isLoadingSavedSignature)
                      const LinearProgressIndicator(minHeight: 2)
                    else ...[
                      if (savedSignature != null) ...[
                        Row(
                          children: [
                            Container(
                              height: 48,
                              width: 120,
                              padding: const EdgeInsets.all(4),
                              decoration: BoxDecoration(
                                color: Colors.white,
                                border:
                                    Border.all(color: Colors.grey.shade300),
                                borderRadius: BorderRadius.circular(6),
                              ),
                              child: Image.memory(
                                savedSignature,
                                fit: BoxFit.contain,
                              ),
                            ),
                            const SizedBox(width: 12),
                            Expanded(
                              child: OutlinedButton.icon(
                                onPressed: _toggleSavedSignature,
                                icon: Icon(
                                  _useSavedSignature
                                      ? Icons.check_circle
                                      : Icons.person_pin_outlined,
                                ),
                                label: Text(
                                  _useSavedSignature
                                      ? 'Using saved signature'
                                      : 'Use my saved signature',
                                ),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 8),
                      ],
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          OutlinedButton.icon(
                            onPressed: _saveCurrentSignatureProfile,
                            icon: const Icon(Icons.save_outlined),
                            label: const Text('Save signature'),
                          ),
                          OutlinedButton.icon(
                            onPressed: savedSignature == null
                                ? null
                                : _clearSavedSignatureProfile,
                            icon: const Icon(Icons.delete_outline),
                            label: const Text('Delete saved'),
                          ),
                        ],
                      ),
                    ],
                    if (savedSignature != null && _useSavedSignature)
                      Padding(
                        padding: const EdgeInsets.only(top: 8),
                        child: Text(
                          'Your saved signature goes on this PDF unless you draw a new one above. Tap the button again to stop using it.',
                          style: Theme.of(context).textTheme.bodySmall,
                        ),
                      ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 24),
            SizedBox(
              width: double.infinity,
              child: ElevatedButton(
                onPressed: _isGenerating ? null : _generatePdf,
                child: _isGenerating
                    ? const Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          SizedBox(
                            height: 20,
                            width: 20,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          ),
                          SizedBox(width: 12),
                          Flexible(
                            child: Text(
                              'Making your PDF...',
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        ],
                      )
                    : Text(_success ? 'Create PDF again' : 'Create PDF'),
              ),
            ),
            if (_success && _lastGeneratedPdfBytes != null)
              Padding(
                padding: const EdgeInsets.only(top: 16),
                child: Card(
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text(
                          'Your PDF is ready',
                          style: TextStyle(fontWeight: FontWeight.bold),
                        ),
                        const SizedBox(height: 8),
                        if (_isUploading)
                          const Row(
                            children: [
                              SizedBox(
                                height: 16,
                                width: 16,
                                child:
                                    CircularProgressIndicator(strokeWidth: 2),
                              ),
                              SizedBox(width: 8),
                              Expanded(
                                child: Text('Saving a copy to your account...'),
                              ),
                            ],
                          )
                        else if (_pdfRef != null)
                          const Text('A copy is saved with this job.')
                        else if (_uploadFailed) ...[
                          const Text(
                            "Couldn't upload the PDF. You can still share or print it from this screen.",
                          ),
                          const SizedBox(height: 8),
                          OutlinedButton.icon(
                            onPressed: _retryUpload,
                            icon: const Icon(Icons.refresh),
                            label: const Text('Retry upload'),
                          ),
                        ],
                        const SizedBox(height: 12),
                        Wrap(
                          spacing: 8,
                          runSpacing: 8,
                          children: [
                            ElevatedButton.icon(
                              onPressed: _openLocalPdfPreview,
                              icon: const Icon(Icons.print_outlined),
                              label: const Text('View or print'),
                            ),
                            ElevatedButton.icon(
                              onPressed: _shareLocalPdf,
                              icon: const Icon(Icons.share_outlined),
                              label: const Text('Share PDF'),
                            ),
                            if (_pdfRef != null) ...[
                              OutlinedButton.icon(
                                onPressed: _openSavedPdf,
                                icon: const Icon(Icons.open_in_new),
                                label: const Text('Open saved copy'),
                              ),
                              OutlinedButton.icon(
                                onPressed: _copyPdfLink,
                                icon: const Icon(Icons.link),
                                label: const Text('Copy link'),
                              ),
                            ],
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            const SizedBox(height: 24),
            SizedBox(
              width: double.infinity,
              child: ElevatedButton(
                onPressed: () => Navigator.pop(context),
                child: const Text('Done'),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _ExclusionZonePdfInfo {
  final int pointCount;
  final String? note;

  const _ExclusionZonePdfInfo({required this.pointCount, this.note});
}
