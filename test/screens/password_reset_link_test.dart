import 'package:covertrack/main.dart';
import 'package:covertrack/services/supabase_service.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('recognises a reset link in the address fragment', () {
    expect(
      isPasswordRecoveryLink(Uri.parse(
          'https://proximateprime.github.io/probable-succotash/#access_token=a&type=recovery')),
      isTrue,
    );
    expect(
      isPasswordRecoveryLink(Uri.parse(
          'https://proximateprime.github.io/probable-succotash/#access_token=a&type=signup')),
      isFalse,
    );
    expect(
      isPasswordRecoveryLink(
          Uri.parse('https://proximateprime.github.io/probable-succotash/')),
      isFalse,
    );
  });

  test('web reset links come back to the page the app is served from', () {
    expect(
      SupabaseService.authRedirectUrl(Uri.parse(
          'https://proximateprime.github.io/probable-succotash/?x=1#frag')),
      'https://proximateprime.github.io/probable-succotash/',
    );
  });
}
