/// What the dashboard says about jobs the server refused because the user no
/// longer has access to their property (for example a worker who was
/// unassigned before the job synced). Returns null when there are none.
String? noAccessSyncText(int count) {
  if (count <= 0) return null;
  if (count == 1) {
    return 'You no longer have access to this property. '
        'Ask your company admin to reassign it, then tap Retry failed.';
  }
  return 'You no longer have access to the properties for $count jobs. '
      'Ask your company admin to reassign them, then tap Retry failed.';
}
