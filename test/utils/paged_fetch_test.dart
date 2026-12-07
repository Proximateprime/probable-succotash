import 'package:flutter_test/flutter_test.dart';
import 'package:covertrack/utils/paged_fetch.dart';

void main() {
  Future<List<int>> Function(int, int) source(int total, List<List<int>> calls) {
    return (from, to) async {
      calls.add([from, to]);
      final end = (to + 1).clamp(0, total);
      if (from >= total) return <int>[];
      return [for (var i = from; i < end; i++) i];
    };
  }

  test('reads past the first page', () async {
    final calls = <List<int>>[];
    final rows = await fetchAllPages(source(2500, calls));
    expect(rows.length, 2500);
    expect(rows.first, 0);
    expect(rows.last, 2499);
    expect(calls, [
      [0, 999],
      [1000, 1999],
      [2000, 2999],
    ]);
  });

  test('a short first page needs one request', () async {
    final calls = <List<int>>[];
    final rows = await fetchAllPages(source(12, calls));
    expect(rows.length, 12);
    expect(calls.length, 1);
  });

  test('an exact multiple of the page size stops on the empty page', () async {
    final calls = <List<int>>[];
    final rows = await fetchAllPages(source(20, calls), pageSize: 10);
    expect(rows.length, 20);
    expect(calls.length, 3);
  });

  test('no rows', () async {
    final rows = await fetchAllPages(source(0, []));
    expect(rows, isEmpty);
  });

  test('a row shifted onto the next page is kept once', () async {
    // A new job lands while page two loads, so its first row repeats.
    var call = 0;
    final rows = await fetchAllPages<int>(
      (from, to) async {
        call++;
        if (call == 1) return [1, 2, 3];
        if (call == 2) return [3, 4];
        return <int>[];
      },
      pageSize: 3,
      idOf: (row) => row,
    );
    expect(rows, [1, 2, 3, 4]);
  });
}
