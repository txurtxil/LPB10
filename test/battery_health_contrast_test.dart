// Fix #38: las etiquetas de las graficas de salud de bateria iban en
// grey[700]/grey.shade600 a 9 px sobre tema oscuro (contraste ~2,4:1).
// Este test fija el minimo WCAG AA (4,5:1) para los colores de valor y
// etiqueta sobre el fondo de tarjeta oscura de la app.
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lmb10/battery_health_screen.dart';

double _luminancia(Color c) {
  double canal(double v) =>
      v <= 0.03928 ? v / 12.92 : math.pow((v + 0.055) / 1.055, 2.4).toDouble();
  return 0.2126 * canal(c.r) + 0.7152 * canal(c.g) + 0.0722 * canal(c.b);
}

double _contraste(Color frente, Color fondo) {
  // Compone el alfa del frente sobre el fondo antes de medir.
  final compuesto = Color.alphaBlend(frente, fondo);
  final l1 = _luminancia(compuesto);
  final l2 = _luminancia(fondo);
  final claro = math.max(l1, l2);
  final oscuro = math.min(l1, l2);
  return (claro + 0.05) / (oscuro + 0.05);
}

void main() {
  // Tarjeta del tema oscuro de la app (ThemeData.dark, scaffold negro).
  const fondoTarjeta = Color(0xFF212121);

  test('color de valores de grafica supera WCAG AA sobre tarjeta oscura', () {
    expect(_contraste(kSaludValorColor, fondoTarjeta),
        greaterThanOrEqualTo(4.5));
  });

  test('color de etiquetas de grafica supera WCAG AA sobre tarjeta oscura',
      () {
    expect(_contraste(kSaludEtiquetaColor, fondoTarjeta),
        greaterThanOrEqualTo(4.5));
  });

  test('el gris anterior (grey[700]) no llegaba a WCAG AA', () {
    expect(_contraste(Colors.grey.shade700, fondoTarjeta), lessThan(4.5));
  });
}
