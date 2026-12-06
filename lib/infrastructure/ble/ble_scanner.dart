import '../../domain/beacon_id.dart';

enum BleScanStatus {
  noBeacons,
  starting,
  inactive,
  permissionRequired,
  bluetoothOff,
  locationOff,
  unsupported,
  scanning,
  cooldown,
  failed,
}

enum BleScanAction {
  requestPermissions,
  appSettings,
  bluetoothSettings,
  locationSettings,
  retry,
}

/// The Android adapter matches addresses first, then exact advertised names.
/// Values preserve the IDs supplied by site configuration.
final class BleBeaconFilter {
  BleBeaconFilter(
    Iterable<String> ids, {
    Map<String, String> macAddresses = const {},
  }) {
    final addresses = <String, String>{};
    final names = <String, String>{};
    for (final id in ids) {
      final mac = macAddresses[id];
      if (mac != null) {
        addresses[beaconMatchKey(mac)] = id;
        continue;
      }
      final matches = isBluetoothAddress(id) ? addresses : names;
      matches[beaconMatchKey(id)] = id;
    }
    this.addresses = Map.unmodifiable(addresses);
    advertisedNames = Map.unmodifiable(names);
  }

  late final Map<String, String> addresses;
  late final Map<String, String> advertisedNames;
}

sealed class BleScanEvent {
  const BleScanEvent();
}

final class BleScanState extends BleScanEvent {
  const BleScanState(
    this.status,
    this.clockMicros, {
    this.session,
    this.startMicros,
    this.errorCode,
  });

  final BleScanStatus status;
  final int clockMicros;
  final int? session;
  final int? startMicros;
  final int? errorCode;
}

final class BleAdvertisement extends BleScanEvent {
  const BleAdvertisement({
    required this.beaconId,
    required this.rssiDbm,
    required this.timestampMicros,
    required this.session,
  });

  final String beaconId;
  final int rssiDbm;
  final int timestampMicros;
  final int session;
}

abstract interface class BleScanner {
  Stream<BleScanEvent> events(BleBeaconFilter filter);
  Future<void> perform(BleScanAction action);
}
