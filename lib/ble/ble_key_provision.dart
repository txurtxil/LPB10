// Modelos de provisionamiento BLE desde la nube Leapmotor
class BleVehicleMetadata {
  final String mac;
  final String version;
  BleVehicleMetadata(this.mac, this.version);
}

class BleCertData {
  final String vin;
  final int keyType; // 1 = SM2, 2 = EC
  final String ecdhPublicKey;
  final String passwordCard;
  final String plainText;
  final String signResult;
  BleCertData({required this.vin, required this.keyType, required this.ecdhPublicKey, required this.passwordCard, required this.plainText, required this.signResult});
}

/// Extrae config["4"] = {mac, version} de la respuesta de commonConfig.
BleVehicleMetadata parseBleMetadata(Map<String, dynamic> data) {
  final cfg = data['config'];
  Map<String, dynamic>? ble;
  if (cfg is Map) {
    ble = (cfg['4'] ?? cfg[4]) as Map<String, dynamic>?;
    ble ??= cfg.values.whereType<Map<String, dynamic>>().cast<Map<String, dynamic>?>().firstWhere(
      (m) => m != null && (m.containsKey('mac') || m.containsKey('version')),
      orElse: () => null,
    );
  } else if (cfg is String && cfg.contains('{')) {
    // JSON-string embebido: mejor esfuerzo
    final m = RegExp(r'"mac"\s*:\s*"([^"]+)"').firstMatch(cfg);
    final v = RegExp(r'"version"\s*:\s*"([^"]+)"').firstMatch(cfg);
    if (m != null) return BleVehicleMetadata(m.group(1)!, v?.group(1) ?? '');
  }
  if (ble == null) throw ArgumentError('commonConfig sin config[4]');
  return BleVehicleMetadata(
    (ble['mac'] ?? ble['macAddress'] ?? '').toString(),
    (ble['version'] ?? ble['protocolVersion'] ?? '').toString(),
  );
}

/// Extrae data.bluetoothKey de la respuesta de syncBluetoothKeys.
BleCertData parseBleCertificate(Map<String, dynamic> data) {
  // Envoltorios: data.bluetoothKey, bluetoothKey en raiz, o el material
  // directamente en el mapa recibido (LeapControl fromResponse).
  Map<String, dynamic>? bk;
  final nodo = data['bluetoothKey'] ?? data['bluetooth_key'];
  if (nodo is Map) {
    bk = Map<String, dynamic>.from(nodo);
  } else if (data.containsKey('ecdhPublicKey') ||
      data.containsKey('ecdh_public_key')) {
    bk = data;
  } else if (data['data'] is Map) {
    return parseBleCertificate(Map<String, dynamic>.from(data['data'] as Map));
  }
  if (bk == null) throw ArgumentError('syncBluetoothKeys sin bluetoothKey');
  return BleCertData(
    vin: (bk['vin'] ?? '').toString(),
    keyType: int.tryParse('${bk['keyType'] ?? bk['key_type'] ?? 2}') ?? 2,
    ecdhPublicKey: (bk['ecdhPublicKey'] ?? bk['ecdh_public_key'] ?? '').toString(),
    passwordCard: (bk['passwordCard'] ?? bk['password_card'] ?? '').toString(),
    plainText: (bk['plainText'] ?? bk['plain_text'] ?? '').toString(),
    signResult: (bk['signResult'] ?? bk['sign_result'] ?? '').toString(),
  );
}
