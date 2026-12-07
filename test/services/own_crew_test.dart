import 'package:flutter_test/flutter_test.dart';
import 'package:covertrack/models/user_model.dart';
import 'package:covertrack/services/supabase_service.dart';

UserProfile _profile({String role = 'worker', String? admin}) => UserProfile(
      id: 'w1',
      email: 'crew@example.test',
      role: role,
      tier: 'hobbyist',
      createdAt: DateTime(2026),
      companyAdminId: admin,
    );

void main() {
  test('reads the crew link from the server row', () {
    final p = UserProfile.fromJson({
      'id': 'w1',
      'email': 'crew@example.test',
      'role': 'worker',
      'tier': 'hobbyist',
      'created_at': '2026-12-07T00:00:00Z',
      'company_admin_id': 'a1',
    });
    expect(p.companyAdminId, 'a1');
  });

  test('only a worker linked to this admin is their crew', () {
    expect(SupabaseService.isOwnCrew(_profile(admin: 'a1'), 'a1'), isTrue);
    expect(SupabaseService.isOwnCrew(_profile(admin: 'a2'), 'a1'), isFalse);
    expect(SupabaseService.isOwnCrew(_profile(admin: null), 'a1'), isFalse);
    expect(SupabaseService.isOwnCrew(_profile(role: 'hobbyist', admin: 'a1'), 'a1'),
        isFalse);
    expect(SupabaseService.isOwnCrew(_profile(admin: 'a1'), null), isFalse);
  });
}
