/// Join codes a company admin gives a new crew member (migration 025).
///
/// Codes are 8 characters from [crewCodeAlphabet]: uppercase letters and
/// digits without the look-alikes 0, O, 1 and I.
const String crewCodeAlphabet = 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789';

/// How long a code works after the admin makes it.
const int crewCodeValidDays = 7;

/// Cleans up a typed or pasted code: trims it, drops spaces and dashes,
/// and uppercases it. The server does the same.
String normalizeCrewCode(String raw) {
  return raw.toUpperCase().replaceAll(RegExp(r'[^A-Z0-9]'), '');
}

/// True when [raw], once cleaned up, has the shape of a join code.
bool looksLikeCrewCode(String raw) {
  final code = normalizeCrewCode(raw);
  if (code.length != 8) return false;
  for (final char in code.split('')) {
    if (!crewCodeAlphabet.contains(char)) return false;
  }
  return true;
}

/// Plain words for a failed join.
String crewJoinErrorText(Object error) {
  final text = error.toString().toLowerCase();
  if (text.contains("admins can't join") || text.contains('admins can')) {
    return "Company admins can't join a crew.";
  }
  if (text.contains('socket') ||
      text.contains('network') ||
      text.contains('connection') ||
      text.contains('timed out') ||
      text.contains('timeout')) {
    return "Couldn't reach CoverTrack. Check your connection and try again.";
  }
  return "That code isn't right or has expired. Ask for a new one.";
}
