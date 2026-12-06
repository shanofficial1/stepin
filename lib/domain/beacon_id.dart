final _bluetoothAddress = RegExp(
  r'^(?:[0-9a-f]{2}:){5}[0-9a-f]{2}$',
  caseSensitive: false,
);

bool isBluetoothAddress(String id) => _bluetoothAddress.hasMatch(id);

String beaconMatchKey(String id) =>
    isBluetoothAddress(id) ? id.toUpperCase() : id;
