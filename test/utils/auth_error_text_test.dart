import 'package:flutter_test/flutter_test.dart';
import 'package:covertrack/utils/auth_error_text.dart';

void main() {
  test('network failures get a plain connection message', () {
    expect(
      friendlyAuthErrorText(Exception('ClientException: Failed host lookup: x.supabase.co')),
      contains("Can't reach the sign-in server"),
    );
  });

  test('wrong password is explained without raw exception text', () {
    final text = friendlyAuthErrorText(
        Exception('AuthApiException(message: Invalid login credentials, statusCode: 400)'));
    expect(text, contains("don't match"));
    expect(text, isNot(contains('AuthApiException')));
  });

  test('unknown errors never echo raw text', () {
    expect(friendlyAuthErrorText(Exception('weird_internal_code_42')), isNot(contains('weird_internal')));
  });
}
