import 'package:flutter/services.dart';

import 'ble_scanner.dart';

final class AndroidBleScanner implements BleScanner {
  const AndroidBleScanner();

  static const _events = EventChannel('com.way.indoornav.way/ble/events');
  static const _actions = MethodChannel('com.way.indoornav.way/ble/actions');

  @override
  Stream<BleScanEvent> events(BleBeaconFilter filter) => _events
      .receiveBroadcastStream({
        'addresses': filter.addresses,
        'advertisedNames': filter.advertisedNames,
      })
      .map((event) => _decode(event as Map<Object?, Object?>));

  static BleScanEvent _decode(Map<Object?, Object?> event) => switch (event) {
    {
      'kind': 'advertisement',
      'beaconId': final String id,
      'rssiDbm': final int rssi,
      'timestampMicros': final int timestamp,
      'session': final int session,
    } =>
      BleAdvertisement(
        beaconId: id,
        rssiDbm: rssi,
        timestampMicros: timestamp,
        session: session,
      ),
    {
      'kind': 'state',
      'status': final String status,
      'clockMicros': final int clock,
    } =>
      BleScanState(
        BleScanStatus.values.byName(status),
        clock,
        session: event['session'] as int?,
        startMicros: event['startMicros'] as int?,
        errorCode: event['errorCode'] as int?,
      ),
    _ => throw const FormatException('Invalid BLE scanner event'),
  };

  @override
  Future<void> perform(BleScanAction action) =>
      _actions.invokeMethod(action.name);
}
