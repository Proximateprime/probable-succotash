import 'package:flutter_test/flutter_test.dart';
import 'package:covertrack/models/plan_model.dart';
import 'package:covertrack/services/bug_report_service.dart';

void main() {
  test('Corporate plan text matches its team size limit', () {
    final corporate = Plan.getPlanByType(PlanType.corporate)!;
    expect(corporate.maxUsers, 5);
    expect(corporate.features, contains('Up to 5 team members'));
    expect(
      corporate.features.any((f) => f.toLowerCase().contains('unlimited users')),
      isFalse,
    );
  });

  test('plans do not list features that are not built', () {
    const notBuilt = [
      'API access',
      'Custom branding',
      'Dedicated account manager',
      'Ultra-high resolution orthomosaics',
    ];
    for (final plan in Plan.getAllPlans()) {
      for (final feature in notBuilt) {
        expect(plan.features, isNot(contains(feature)), reason: plan.name);
      }
      expect(plan.description.contains('SprayMap'), isFalse);
      for (final feature in plan.features) {
        final f = feature.toLowerCase();
        expect(f.contains('cloud storage'), isFalse, reason: feature);
        expect(f.contains('acres'), isFalse, reason: feature);
      }
    }
  });

  test('bug report email is optional but must look like an email', () {
    expect(BugReportService.isValidOptionalEmail(null), isTrue);
    expect(BugReportService.isValidOptionalEmail('   '), isTrue);
    expect(BugReportService.isValidOptionalEmail('pat@example.com'), isTrue);
    expect(BugReportService.isValidOptionalEmail('pat@example'), isFalse);
    expect(BugReportService.isValidOptionalEmail('not an email'), isFalse);
  });
}
