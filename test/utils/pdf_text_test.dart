import 'package:covertrack/utils/pdf_text.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('notes split into paragraphs, blank lines dropped', () {
    expect(pdfParagraphs('Gate code 1234\n\n  \nDog in yard\r\nCall first'),
        ['Gate code 1234', 'Dog in yard', 'Call first']);
  });

  test('a very long line is cut at spaces into printable pieces', () {
    final words = List.filled(600, 'word').join(' ');
    final parts = pdfParagraphs(words, maxChars: 500);
    expect(parts.length, greaterThan(4));
    expect(parts.every((p) => p.length <= 500), isTrue);
    expect(parts.join(' '), words);
  });

  test('a closed ring does not count its repeated first point', () {
    final closed = [
      [0.0, 0.0],
      [1.0, 0.0],
      [1.0, 1.0],
      [0.0, 0.0],
    ];
    expect(ringCornerCount(closed), 3);
    expect(ringCornerCount(closed.sublist(0, 3)), 3);
  });

  test('a report with curly quotes, dashes, accents and a long note prints',
      () async {
    final theme = await PdfFonts.theme();
    // The bundled Roboto loaded, not the built-in Helvetica fallback.
    expect(theme.defaultTextStyle.font, isA<pw.TtfFont>());
    final note = List.generate(
      80,
      (i) => 'Line $i: José’s back field – “north” side, gate code ½.',
    ).join('\n');
    final doc = pw.Document(theme: theme);
    doc.addPage(
      pw.MultiPage(
        pageFormat: PdfPageFormat.a4,
        build: (_) => [
          pw.Text('Property: Café “Sample” Park — North Field'),
          for (final p in pdfParagraphs(note)) pw.Text(p),
        ],
      ),
    );
    final bytes = await doc.save();
    expect(bytes.length, greaterThan(1000));
  });
}
