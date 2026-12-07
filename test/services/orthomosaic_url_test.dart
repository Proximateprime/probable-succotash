import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:covertrack/services/storage_service.dart';
import 'package:covertrack/widgets/orthomosaic_image.dart';

// All ids, hosts and file names here are made up.
const _path = '0b1e2c3d-0000-4000-8000-000000000001_1700000000000_ortho.png';
const _oldPublicLink =
    'https://demo-project.supabase.test/storage/v1/object/public/ct-orthomosaics/$_path';

void main() {
  group('orthomosaicPath', () {
    test('keeps a plain storage path', () {
      expect(StorageService.orthomosaicPath(_path), _path);
      expect(StorageService.orthomosaicPath('  $_path  '), _path);
    });

    test('turns an old public link into its path', () {
      expect(StorageService.orthomosaicPath(_oldPublicLink), _path);
      expect(StorageService.orthomosaicPath('$_oldPublicLink?t=1'), _path);
      expect(StorageService.orthomosaicPath('$_oldPublicLink#top'), _path);
    });

    test('returns null for empty values and other links', () {
      expect(StorageService.orthomosaicPath(null), isNull);
      expect(StorageService.orthomosaicPath(''), isNull);
      expect(StorageService.orthomosaicPath('   '), isNull);
      expect(
        StorageService.orthomosaicPath(
            'https://demo-project.supabase.test/storage/v1/object/public/ct-orthomosaics/'),
        isNull,
      );
      expect(
        StorageService.orthomosaicPath('https://tiles.example.test/ortho.png'),
        isNull,
      );
      expect(
        StorageService.orthomosaicPath(
            'https://demo-project.supabase.test/storage/v1/object/public/pq-files/a.png'),
        isNull,
      );
    });

    test('isWebLink spots http and https links only', () {
      expect(StorageService.isWebLink('https://example.test/a.png'), isTrue);
      expect(StorageService.isWebLink('HTTP://example.test/a.png'), isTrue);
      expect(StorageService.isWebLink(_path), isFalse);
      expect(StorageService.isWebLink(''), isFalse);
    });
  });

  group('orthomosaicDisplayUrl', () {
    late List<String> signed;
    late DateTime now;
    late bool failNext;

    setUp(() {
      signed = [];
      now = DateTime(2026, 1, 1, 9);
      failNext = false;
      StorageService.clearOrthomosaicUrlCache();
      StorageService.nowForTesting = () => now;
      StorageService.orthomosaicSignerForTesting = (path, seconds) async {
        if (failNext) {
          failNext = false;
          throw StateError('offline');
        }
        signed.add(path);
        return 'https://signed.example.test/$path?n=${signed.length}&s=$seconds';
      };
    });

    tearDown(() {
      StorageService.orthomosaicSignerForTesting = null;
      StorageService.nowForTesting = DateTime.now;
      StorageService.clearOrthomosaicUrlCache();
    });

    test('returns null for empty values without signing', () async {
      expect(await StorageService.orthomosaicDisplayUrl(null), isNull);
      expect(await StorageService.orthomosaicDisplayUrl('  '), isNull);
      expect(signed, isEmpty);
    });

    test('passes other links through unchanged', () async {
      const other = 'https://tiles.example.test/ortho.png';
      expect(await StorageService.orthomosaicDisplayUrl(other), other);
      expect(signed, isEmpty);
    });

    test('signs a path for one hour by default', () async {
      expect(
        await StorageService.orthomosaicDisplayUrl(_path),
        'https://signed.example.test/$_path?n=1&s=3600',
      );
      expect(signed, [_path]);
    });

    test('signs old public links as their path', () async {
      final url = await StorageService.orthomosaicDisplayUrl(_oldPublicLink);
      expect(url, startsWith('https://signed.example.test/$_path'));
      expect(signed, [_path]);
    });

    test('reuses a link until shortly before it expires', () async {
      final first = await StorageService.orthomosaicDisplayUrl(_path);
      now = now.add(const Duration(minutes: 54));
      expect(await StorageService.orthomosaicDisplayUrl(_path), first);
      // Old links and paths share one cache entry.
      expect(await StorageService.orthomosaicDisplayUrl(_oldPublicLink), first);
      expect(signed.length, 1);

      now = now.add(const Duration(minutes: 2));
      final second = await StorageService.orthomosaicDisplayUrl(_path);
      expect(second, isNot(first));
      expect(signed.length, 2);
    });

    test('asks once when several images load at the same time', () async {
      final results = await Future.wait([
        StorageService.orthomosaicDisplayUrl(_path),
        StorageService.orthomosaicDisplayUrl(_path),
      ]);
      expect(results[0], results[1]);
      expect(signed.length, 1);
    });

    test('tries again after a failure', () async {
      failNext = true;
      expect(await StorageService.orthomosaicDisplayUrl(_path), isNull);
      await Future<void>.delayed(Duration.zero);
      expect(await StorageService.orthomosaicDisplayUrl(_path), isNotNull);
      expect(signed, [_path]);
    });

    test('short links refresh at half their life', () async {
      await StorageService.orthomosaicDisplayUrl(_path, expiresInSeconds: 60);
      now = now.add(const Duration(seconds: 29));
      await StorageService.orthomosaicDisplayUrl(_path, expiresInSeconds: 60);
      expect(signed.length, 1);
      now = now.add(const Duration(seconds: 2));
      await StorageService.orthomosaicDisplayUrl(_path, expiresInSeconds: 60);
      expect(signed.length, 2);
    });

    test('clearing the cache signs again', () async {
      await StorageService.orthomosaicDisplayUrl(_path);
      StorageService.clearOrthomosaicUrlCache();
      await StorageService.orthomosaicDisplayUrl(_path);
      expect(signed.length, 2);
    });
  });

  group('OrthomosaicImage', () {
    tearDown(() {
      StorageService.orthomosaicSignerForTesting = null;
      StorageService.clearOrthomosaicUrlCache();
    });

    testWidgets('shows the placeholder while loading, then the error',
        (tester) async {
      final pending = Completer<String?>();
      StorageService.clearOrthomosaicUrlCache();
      StorageService.orthomosaicSignerForTesting = (_, __) => pending.future;

      await tester.pumpWidget(const MaterialApp(
        home: OrthomosaicImage(
          stored: _path,
          placeholder: Text('Loading'),
          errorWidget: Text('No image'),
        ),
      ));
      expect(find.text('Loading'), findsOneWidget);

      pending.complete(null);
      await tester.pump();
      expect(find.text('No image'), findsOneWidget);
    });
  });
}
