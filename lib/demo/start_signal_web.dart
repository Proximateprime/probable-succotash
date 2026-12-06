import 'dart:js_interop';
import 'dart:js_interop_unsafe';

import 'package:latlong2/latlong.dart';

export 'start_signal_stub.dart' show StartSignal;
import 'start_signal_stub.dart' show StartSignal;

/// Set by the demo's intro page (web_demo/index.html): resolves when the
/// visitor presses Start, with their position if the browser shared it.
@JS('covertrackStart')
external JSPromise<JSAny?>? get _covertrackStart;

Future<StartSignal> waitForStart() async {
  final promise = _covertrackStart;
  if (promise == null) return const StartSignal(fromIntro: false);
  try {
    final result = await promise.toDart;
    if (result == null) {
      return const StartSignal(fromIntro: true);
    }
    final spot = result as JSObject;
    final lat = spot.getProperty<JSNumber>('lat'.toJS).toDartDouble;
    final lng = spot.getProperty<JSNumber>('lng'.toJS).toDartDouble;
    return StartSignal(fromIntro: true, position: LatLng(lat, lng));
  } catch (_) {
    return const StartSignal(fromIntro: true);
  }
}
