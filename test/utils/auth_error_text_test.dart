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

  test('character mix rule is not reported as a length problem', () {
    final text = friendlyAuthErrorText(Exception(
        'AuthWeakPasswordException(message: Password should contain at least one character of each: abcdefghijklmnopqrstuvwxyz, ABCDEFGHIJKLMNOPQRSTUVWXYZ, 0123456789, statusCode: 422)'));
    expect(text, contains('mix of letters and numbers'));
    expect(text, isNot(contains('6 characters')));
  });

  test('short password gets the 6 character message', () {
    expect(
      friendlyAuthErrorText(Exception(
          'AuthWeakPasswordException(message: Password should be at least 6 characters., statusCode: 422)')),
      'Password must be at least 6 characters.',
    );
  });

  test('other weak passwords do not claim a length rule', () {
    final text = friendlyAuthErrorText(Exception(
        'AuthWeakPasswordException(message: Password is known to be weak and easy to guess, statusCode: 422)'));
    expect(text, isNot(contains('6 characters')));
    expect(text, contains('too easy to guess'));
  });

  test('unknown errors never echo raw text', () {
    expect(friendlyAuthErrorText(Exception('weird_internal_code_42')), isNot(contains('weird_internal')));
  });
}
