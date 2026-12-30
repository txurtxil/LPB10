import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
void main() {
  group('beta.88 movil oscuro por brillo, overlay experimental off', () {
    final prefs = File('android/app/src/full/kotlin/com/chiller3/mirrormobile/Preferences.kt').readAsStringSync();
    final blackout = File('android/app/src/full/kotlin/com/chiller3/mirrormobile/mirror/PhoneBlackout.kt').readAsStringSync();
    final settings = File('android/app/src/full/kotlin/com/chiller3/mirrormobile/mirror/MirrorSettingsActivity.kt').readAsStringSync();
    final car = File('android/app/src/full/kotlin/com/chiller3/mirrormobile/mirror/MirrorCarScreens.kt').readAsStringSync();
    test('defecto brillo minimo, sin caer a overlay sin permiso', () {
      expect(blackout, contains('dimBrightness(context, prefs)'));
      expect(blackout, contains('SCREEN_BRIGHTNESS, 1'));
      expect(blackout, contains('restoreBrightness'));
      expect(blackout, isNot(contains('excluded from capture')));
      expect(settings, contains('Permitir brillo minimo'));
      expect(settings, contains('ACTION_MANAGE_WRITE_SETTINGS'));
      expect(car, contains('Brillo minimo del movil'));
    });
    test('overlay solo experimental apagado con aviso replica', () {
      expect(prefs, contains('blackout_overlay_exp_v88'));
      expect(prefs, contains('getBoolean(PREF_BLACKOUT_OVERLAY_EXP, false)'));
      expect(settings, contains('puede replicarse en el coche'));
      expect(blackout, contains('se compone EN NEGRO'));
    });
    test('volante/voz y tactil off intactos', () {
      expect(prefs, contains('getBoolean(PREF_TOUCH_ENABLED, false)'));
      expect(settings, contains('Botones del volante'));
      expect(settings, contains('Ok Google, pausa'));
      expect(car, contains('.take(6)'));
    });
    test('version beta.88', () {
      expect(File('pubspec.yaml').readAsStringSync(),
          contains('version: 3.60.320-beta.88+2026123005'));
    });
  });
}
