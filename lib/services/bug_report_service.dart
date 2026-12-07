import 'package:logger/logger.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../constants/db_names.dart';

enum BugCategory {
  uiBug,
  dataIssue,
  performance,
  featureRequest,
  other,
}

extension BugCategoryLabel on BugCategory {
  String get label {
    switch (this) {
      case BugCategory.uiBug:
        return 'UI Bug';
      case BugCategory.dataIssue:
        return 'Data Issue';
      case BugCategory.performance:
        return 'Performance';
      case BugCategory.featureRequest:
        return 'Feature Request';
      case BugCategory.other:
        return 'Other';
    }
  }

  String get value {
    switch (this) {
      case BugCategory.uiBug:
        return 'ui_bug';
      case BugCategory.dataIssue:
        return 'data_issue';
      case BugCategory.performance:
        return 'performance';
      case BugCategory.featureRequest:
        return 'feature_request';
      case BugCategory.other:
        return 'other';
    }
  }
}

class BugReportService {
  final Logger _logger = Logger();

  /// App version sent with each report. Keep in step with `version:` in
  /// pubspec.yaml (there is no package_info dependency to read it).
  static const String appVersion = '1.0.0+1';

  static final RegExp _emailPattern =
      RegExp(r'^[^\s@]+@[^\s@]+\.[^\s@]+$');

  /// True for an empty value (email is optional) or a plausible address.
  static bool isValidOptionalEmail(String? value) {
    final trimmed = value?.trim() ?? '';
    return trimmed.isEmpty || _emailPattern.hasMatch(trimmed);
  }

  Future<void> submit({
    required String title,
    required String description,
    required BugCategory category,
    String? userEmail,
    String? platformInfo,
  }) async {
    final client = Supabase.instance.client;
    final userId = client.auth.currentUser?.id;
    final typedEmail = userEmail?.trim();
    final email = (typedEmail != null && typedEmail.isNotEmpty)
        ? typedEmail
        : client.auth.currentUser?.email;

    try {
      await client.from(DbNames.bugReports).insert({
        'user_id': userId,
        'user_email': email,
        'category': category.value,
        'title': title.trim(),
        'description': description.trim(),
        'app_version': appVersion,
        'platform': platformInfo ?? 'unknown',
      });
      _logger.i('Bug report submitted: $title');
    } catch (e) {
      _logger.e('Bug report submission failed: $e');
      rethrow;
    }
  }
}
