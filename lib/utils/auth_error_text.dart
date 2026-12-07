/// Turns a Supabase auth exception into a plain sentence for the sign-in screen,
/// instead of showing raw text like "AuthApiException(message: ..., statusCode: 400)".
String friendlyAuthErrorText(Object error) {
  final m = error.toString().toLowerCase();
  if (m.contains('failed host lookup') ||
      m.contains('socketexception') ||
      m.contains('clientexception') ||
      m.contains('failed to fetch') ||
      m.contains('network')) {
    return "Can't reach the sign-in server. Check your connection and try again.";
  }
  if (m.contains('invalid login credentials')) {
    return "That email and password don't match. Check for typos, or create an account.";
  }
  if (m.contains('email not confirmed')) {
    return 'Confirm your email first. Check your inbox (and spam), then sign in.';
  }
  if (m.contains('already registered') || m.contains('already exists')) {
    return 'That email already has an account. Try signing in.';
  }
  if (m.contains('not authorized') || m.contains('error sending')) {
    return "We couldn't send an email to that address right now. Please try again later.";
  }
  if (m.contains('rate limit') || m.contains('for security purposes')) {
    return 'Too many attempts. Wait a minute and try again.';
  }
  // Check the character mix rule first: its text also says "at least".
  if (m.contains('password') && m.contains('one character')) {
    return 'Your password needs a mix of letters and numbers. Try adding a capital letter and a number.';
  }
  if (m.contains('password') && m.contains('at least 6')) {
    return 'Password must be at least 6 characters.';
  }
  if (m.contains('password') && m.contains('weak')) {
    return 'That password is too easy to guess. Try a longer one.';
  }
  return 'Something went wrong. Please try again.';
}
