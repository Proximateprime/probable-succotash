import 'package:latlong2/latlong.dart';

/// What the demo's intro page said when the visitor pressed Start.
class StartSignal {
  const StartSignal({required this.fromIntro, this.position});

  /// False when there was no intro page to ask (a plain `flutter run`).
  final bool fromIntro;

  /// The visitor's position, or null when they kept it to themselves.
  final LatLng? position;
}

/// No intro page outside the browser.
Future<StartSignal> waitForStart() async => const StartSignal(fromIntro: false);
