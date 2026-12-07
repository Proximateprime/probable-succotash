/// The server returns at most 1,000 rows per request, so a long history
/// comes back cut short unless it is read in pages.
const int defaultPageSize = 1000;

/// Reads every page from [fetchPage] until a short page comes back.
/// [fetchPage] gets inclusive row offsets, the way PostgREST's range works.
Future<List<T>> fetchAllPages<T>(
  Future<List<T>> Function(int from, int to) fetchPage, {
  int pageSize = defaultPageSize,
}) async {
  assert(pageSize > 0);
  final all = <T>[];
  var from = 0;
  while (true) {
    final page = await fetchPage(from, from + pageSize - 1);
    all.addAll(page);
    if (page.length < pageSize) return all;
    from += pageSize;
  }
}
