import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
void main() {
  group('beta.87 movil en negro + media en marcha sin tocar', () {
    final prefs = File('android/app/src/full/kotlin/com/chiller3/mirrormobile/Preferences.kt').readAsStringSync();
    final blackout = File('android/app/src/full/kotlin/com/chiller3/mirrormobile/mirror/PhoneBlackout.kt').readAsStringSync();
    final media = File('android/app/src/full/kotlin/com/chiller3/mirrormobile/mirror/MediaButtons.kt').readAsStringSync();
    final capture = File('android/app/src/full/kotlin/com/chiller3/mirrormobile/mirror/CaptureService.kt').readAsStringSync();
    final settings = File('android/app/src/full/kotlin/com/chiller3/mirrormobile/mirror/MirrorSettingsActivity.kt').readAsStringSync();
    final car = File('android/app/src/full/kotlin/com/chiller3/mirrormobile/mirror/MirrorCarScreens.kt').readAsStringSync();
    final manifest = File('android/app/src/full/AndroidManifest.xml').readAsStringSync();
    test('movil en negro activado por defecto, apagable', () {
      expect(prefs, contains('getBoolean(PREF_PHONE_BLACKOUT, true)'));
      expect(settings, contains('Movil oscuro mientras captura'));
      expect(car, contains('Movil oscuro'));
    });
    test('overlay experimental apagado, no defecto beta.88', () {
      expect(blackout, contains('blackoutOverlayExperimental && canOverlay'));
      expect(prefs, contains('getBoolean(PREF_BLACKOUT_OVERLAY_EXP, false)'));
      expect(blackout, contains('TYPE_APPLICATION_OVERLAY'));
      expect(blackout, contains('WAKE_MS = 10_000L'));
      expect(manifest, contains('SYSTEM_ALERT_WINDOW'));
    });
    test('reserva brillo minimo y restauracion al parar', () {
      expect(blackout, contains('SCREEN_BRIGHTNESS, 1'));
      expect(blackout, contains('restoreBrightness'));
      expect(capture, contains('PhoneBlackout.stop'));
      expect(capture, contains('PhoneBlackout.start'));
    });
    test('tactil coche no choca con la capa', () {
      expect(blackout, contains('FLAG_NOT_TOUCHABLE'));
      expect(prefs, contains('touch_enabled_v86'));
      expect(prefs, contains('getBoolean(PREF_TOUCH_ENABLED, false)'));
    });
    test('media session volante pausa/siguiente/anterior', () {
      expect(media, contains('MediaSession'));
      expect(media, contains('KEYCODE_MEDIA_NEXT'));
      expect(media, contains('KEYCODE_MEDIA_PREVIOUS'));
      expect(car, contains('Pausa / Reanudar'));
      expect(settings, contains('Ok Google, pausa'));
    });
    test('limites beta.86 intactos: listas max 6', () {
      expect(car, contains('.take(6)'));
    });
    test('version beta.88', () {
      expect(File('pubspec.yaml').readAsStringSync(), contains('version: 3.60.320-beta.88+2026123005'));
    });
  });
}
