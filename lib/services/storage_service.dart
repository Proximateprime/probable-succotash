import 'dart:typed_data';

import 'package:logger/logger.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../constants/db_names.dart';

/// Uploads proof PDFs and job photos to the private proof bucket.
///
/// The bucket is private and signed links expire, so uploads return a
/// storage reference (`ct-storage:<path>`) instead of a link. Save that
/// reference, and call [StorageService.openableUrl] each time you need a
/// link to open, share or download the file.
class StorageService {
  final supabase = Supabase.instance.client;
  final Logger _logger = Logger();

  /// Prefix for stored references to files in the proof bucket.
  static const String refPrefix = 'ct-storage:';

  /// True when [stored] is a storage reference made by this service.
  static bool isStorageRef(String? stored) =>
      stored != null && stored.trim().startsWith(refPrefix);

  /// Turns a stored value into a link that can be opened right now.
  ///
  /// For a `ct-storage:<path>` reference this asks Supabase for a fresh
  /// signed link that lasts [expiresInSeconds] (one hour by default).
  /// Any other non-empty string (for example an older saved link) is
  /// returned unchanged. Returns null for an empty value or when a link
  /// can't be made, for example when offline.
  static Future<String?> openableUrl(
    String stored, {
    int expiresInSeconds = 3600,
  }) async {
    final value = stored.trim();
    if (value.isEmpty) return null;
    if (!value.startsWith(refPrefix)) return value;

    final path = value.substring(refPrefix.length);
    if (path.isEmpty) return null;
    try {
      return await Supabase.instance.client.storage
          .from(DbNames.proofPdfsBucket)
          .createSignedUrl(path, expiresInSeconds);
    } catch (e) {
      Logger().e('Could not create a signed link: $e');
      return null;
    }
  }

  /// Uploads go in a folder named after the signed-in user, which the
  /// storage rules require (migration 021).
  String _ownerFolder() {
    final uid = supabase.auth.currentUser?.id;
    if (uid == null || uid.isEmpty) {
      throw StateError('Sign in to upload files.');
    }
    return uid;
  }

  /// Upload a proof PDF and return its storage reference
  /// (`ct-storage:<path>`), or null if the upload failed.
  ///
  /// Every upload gets its own file name, so exporting the same job again
  /// never needs to overwrite (the bucket allows insert but not update).
  Future<String?> uploadPdf({
    required Uint8List pdfBytes,
    required String propertyId,
    required String sessionId,
  }) async {
    try {
      final millis = DateTime.now().millisecondsSinceEpoch;
      final fileName = 'proof_${propertyId}_${sessionId}_$millis.pdf';
      final path = '${_ownerFolder()}/proof-pdfs/$fileName';

      _logger.i('Uploading PDF: $path (${pdfBytes.length} bytes)');

      await supabase.storage.from(DbNames.proofPdfsBucket).uploadBinary(
            path,
            pdfBytes,
            fileOptions: const FileOptions(contentType: 'application/pdf'),
          );

      _logger.i('PDF uploaded successfully: $fileName');
      return '$refPrefix$path';
    } catch (e) {
      _logger.e('PDF upload error: $e');
      return null;
    }
  }

  /// Upload a job photo and return its storage reference
  /// (`ct-storage:<path>`), or null if the upload failed.
  Future<String?> uploadSessionPhoto({
    required Uint8List imageBytes,
    required String propertyId,
    required String sessionId,
    String extension = 'jpg',
  }) async {
    try {
      final safeExt = extension
          .replaceAll(RegExp(r'[^a-zA-Z0-9]'), '')
          .toLowerCase();
      final ext = safeExt.isEmpty ? 'jpg' : safeExt;
      final fileName =
          'session_photo_${propertyId}_${sessionId}_${DateTime.now().millisecondsSinceEpoch}.$ext';
      final path = '${_ownerFolder()}/session-photos/$fileName';

      await supabase.storage
          .from(DbNames.proofPdfsBucket)
          .uploadBinary(path, imageBytes);
      return '$refPrefix$path';
    } catch (e) {
      _logger.e('Session photo upload error: $e');
      return null;
    }
  }
}
