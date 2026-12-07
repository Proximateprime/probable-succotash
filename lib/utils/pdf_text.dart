import 'package:flutter/services.dart' show rootBundle;
import 'package:pdf/widgets.dart' as pw;

/// Fonts for printed reports.
///
/// The PDF library's built-in Helvetica only knows plain ASCII-like Latin,
/// so a curly apostrophe, a dash or a name like "José" prints as a box or
/// stops the PDF. Roboto (bundled under assets/pdf_fonts) covers those.
/// The files are renamed so google_fonts doesn't pick them up for the
/// app's own screens.
class PdfFonts {
  PdfFonts._();

  static pw.ThemeData? _theme;

  /// A theme with Roboto, or the library's default if the fonts can't be
  /// loaded (the report still prints, just with fewer characters).
  static Future<pw.ThemeData> theme() async {
    final cached = _theme;
    if (cached != null) return cached;
    try {
      Future<pw.Font> load(String style) async => pw.Font.ttf(
          await rootBundle.load('assets/pdf_fonts/pdf-roboto-$style.ttf'));
      _theme = pw.ThemeData.withFont(
        base: await load('regular'),
        bold: await load('bold'),
        italic: await load('italic'),
        boldItalic: await load('bolditalic'),
      );
      return _theme!;
    } catch (_) {
      return pw.ThemeData.base();
    }
  }
}

/// Splits free text (notes) into paragraphs so a long note can run across
/// pages in a report instead of overflowing one page. Blank lines are
/// dropped and very long lines are cut into pieces of about [maxChars].
List<String> pdfParagraphs(String text, {int maxChars = 1200}) {
  final out = <String>[];
  for (final raw in text.split(RegExp(r'\r?\n'))) {
    var line = raw.trimRight();
    if (line.trim().isEmpty) continue;
    while (line.length > maxChars) {
      var cut = line.lastIndexOf(' ', maxChars);
      if (cut < maxChars ~/ 2) cut = maxChars;
      out.add(line.substring(0, cut).trimRight());
      line = line.substring(cut).trimLeft();
    }
    if (line.isNotEmpty) out.add(line);
  }
  return out;
}

/// Number of corners in a polygon ring. A closed GeoJSON ring repeats its
/// first point at the end; that repeat is not another corner.
int ringCornerCount(List<dynamic> ring) {
  if (ring.length >= 2 && _samePoint(ring.first, ring.last)) {
    return ring.length - 1;
  }
  return ring.length;
}

bool _samePoint(dynamic a, dynamic b) {
  if (a is List && b is List && a.length >= 2 && b.length >= 2) {
    return a[0] == b[0] && a[1] == b[1];
  }
  return false;
}
