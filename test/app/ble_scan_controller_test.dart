import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:way/app/ble_scan_controller.dart';
import 'package:way/config/site_config.dart';
import 'package:way/infrastructure/ble/ble_scanner.dart';

void main() {
  late _Scanner scanner;
  late _Clock clock;
  late BleScanController controller;

  setUp(() {
    scanner = _Scanner();
    clock = _Clock();
    controller = BleScanController(
      beacons: [
        _beacon('aa:bb:cc:dd:ee:f1'),
        _beacon('WAY-Entry', referenceRssiDbm: -60),
        _beacon('WAY-End', referenceRssiDbm: -80),
      ],
      scanner: scanner,
      clock: clock,
    );
  });

  tearDown(() async {
    controller.dispose();
    await scanner.stream.close();
  });

  test(
    'uses a configured MAC for a stable ID and omits a disabled beacon',
    () async {
      final deploymentScanner = _Scanner();
      final deployment = BleScanController(
        beacons: const [
          BeaconConfig(
            id: 'B1',
            macAddress: '30:76:F5:60:21:9A',
            position: (x: 0, y: 0, z: null),
            calibration: null,
          ),
          BeaconConfig(
            id: 'B2',
            macAddress: '8C:94:DF:61:40:92',
            enabled: false,
            position: (x: 9.6, y: 0, z: null),
            calibration: null,
          ),
        ],
        scanner: deploymentScanner,
      );
      addTearDown(() async {
        deployment.dispose();
        await deploymentScanner.stream.close();
      });
      expect(deploymentScanner.filter.addresses, {'30:76:F5:60:21:9A': 'B1'});
      expect(deploymentScanner.filter.advertisedNames, isEmpty);
      deploymentScanner.resume(1, 100);
      deploymentScanner.advertise('B1', 1, 110);
      deploymentScanner.advertise('B2', 1, 120);
      expect(deployment.detectedBeaconCount, 1);
      expect(deployment.readingFor('B1')?.rssiDbm, -66);
      expect(deployment.readingFor('B2'), isNull);
    },
  );

  test(
    'normalizes address keys and preserves exact advertised names and IDs',
    () {
      expect(scanner.filter.addresses, {
        'AA:BB:CC:DD:EE:F1': 'aa:bb:cc:dd:ee:f1',
      });
      expect(scanner.filter.advertisedNames, {
        'WAY-Entry': 'WAY-Entry',
        'WAY-End': 'WAY-End',
      });
      scanner.resume(1, 100);
      scanner.advertise('aa:bb:cc:dd:ee:f1', 1, 110);
      scanner.advertise('WAY-Entry', 1, 110);
      scanner.advertise('way-end', 1, 110);
      scanner.advertise('unknown', 1, 110);

      expect(controller.readingFor('aa:bb:cc:dd:ee:f1')?.rssiDbm, -66);
      expect(controller.readingFor('WAY-Entry')?.rssiDbm, -66);
      expect(controller.readingFor('WAY-End'), isNull);
      expect(controller.readingFor('unknown'), isNull);
    },
  );

  test('expires the most recent reading using its observation time', () {
    scanner.resume(1, 200);
    scanner.advertise('WAY-Entry', 1, 210);
    clock.elapsedMicroseconds = 5000009;
    final reading = controller.readingFor('WAY-Entry')!;
    expect(reading.rssiDbm, -66);
    expect(reading.filteredRssiDbm, -66);
    expect(reading.age, const Duration(microseconds: 4999999));
    expect(reading.isFresh, isTrue);
    expect(reading.distance, isNotNull);
    clock.elapsedMicroseconds++;
    expect(controller.readingFor('WAY-Entry')?.isFresh, isFalse);
    expect(controller.readingFor('WAY-Entry')?.filteredRssiDbm, isNull);
    expect(controller.readingFor('WAY-Entry')?.distance, isNull);
  });

  test(
    'interleaved beacons keep independent histories and model coefficients',
    () {
      scanner.resume(1, 0);
      for (final micros in [1, 100000, 200000]) {
        scanner.advertise('WAY-Entry', 1, micros, rssi: -60);
        scanner.advertise('WAY-End', 1, micros, rssi: -80);
      }
      scanner.advertise('WAY-Entry', 1, 300000, rssi: -90);
      scanner.advertise('WAY-End', 1, 300000, rssi: -80);
      clock.elapsedMicroseconds = 300000;

      final entry = controller.readingFor('WAY-Entry')!;
      final end = controller.readingFor('WAY-End')!;
      expect(entry.rssiDbm, -90);
      expect(entry.isOutlier, isTrue);
      expect(entry.filteredRssiDbm, -60);
      expect(entry.distance?.metres, 1);
      expect(end.isOutlier, isFalse);
      expect(end.filteredRssiDbm, -80);
      expect(end.distance?.metres, 1);
    },
  );

  test('continues to report RSSI without calibration', () {
    const id = 'aa:bb:cc:dd:ee:f1';
    scanner.resume(1, 100);
    scanner.advertise(id, 1, 110);
    final reading = controller.readingFor(id)!;

    expect(controller.needsCalibration(id), isTrue);
    expect(reading.rssiDbm, -66);
    expect(reading.filteredRssiDbm, -66);
    expect(reading.distance, isNull);
  });

  test('a fresh rejected advertisement cannot keep a range estimate alive', () {
    scanner.resume(1, 0);
    for (final micros in [1, 100000, 200000]) {
      scanner.advertise('WAY-Entry', 1, micros, rssi: -60);
    }
    scanner.advertise('WAY-Entry', 1, 4900000, rssi: -90);
    clock.elapsedMicroseconds = 5300000;
    final reading = controller.readingFor('WAY-Entry')!;

    expect(reading.isFresh, isTrue);
    expect(reading.isOutlier, isTrue);
    expect(reading.filteredRssiDbm, isNull);
    expect(reading.distance, isNull);
  });

  test('restart expires the old estimate and uses a fresh baseline', () {
    scanner.resume(1, 0);
    for (final micros in [1, 100000, 200000]) {
      scanner.advertise('WAY-Entry', 1, micros, rssi: -60);
    }
    expect(controller.readingFor('WAY-Entry')?.distance?.metres, 1);
    scanner.stream.add(const BleScanState(BleScanStatus.inactive, 300000));
    scanner.resume(2, 8000000);
    scanner.advertise('WAY-Entry', 1, 8000010, rssi: -60);
    final stale = controller.readingFor('WAY-Entry')!;
    expect(stale.rssiDbm, -60);
    expect(stale.isFresh, isFalse);
    expect(stale.filteredRssiDbm, isNull);
    expect(stale.distance, isNull);

    scanner.advertise('WAY-Entry', 2, 8000020, rssi: -80);
    final fresh = controller.readingFor('WAY-Entry')!;
    expect(fresh.isFresh, isTrue);
    expect(fresh.isOutlier, isFalse);
    expect(fresh.filteredRssiDbm, -80);
    expect(fresh.distance?.metres, 10);
  });

  test('repeated pause and resume reject callbacks from retired sessions', () {
    scanner.resume(1, 100);
    scanner.advertise('WAY-Entry', 1, 110, rssi: -71);
    expect(controller.readingFor('WAY-Entry')?.isFresh, isTrue);

    for (var session = 2; session <= 8; session++) {
      final start = session * 100;
      scanner.stream.add(BleScanState(BleScanStatus.inactive, start - 1));
      scanner.resume(session - 1, start);
      scanner.advertise('WAY-Entry', session - 1, start);
      expect(controller.status, BleScanStatus.inactive);
      expect(controller.readingFor('WAY-Entry')?.isFresh, isFalse);

      scanner.resume(session, start);
      scanner.resume(session, start);
      scanner.advertise('WAY-Entry', session - 1, start + 1);
      scanner.advertise('WAY-Entry', session, start - 1);
      expect(controller.readingFor('WAY-Entry')?.rssiDbm, -71);
      expect(controller.readingFor('WAY-Entry')?.isFresh, isFalse);

      scanner.advertise('WAY-Entry', session, start + 1, rssi: -71);
      expect(controller.readingFor('WAY-Entry')?.isFresh, isTrue);
      expect(controller.readingFor('WAY-End'), isNull);
    }
    expect(scanner.subscriptions, 1);
  });

  test('ignores duplicate, out-of-order and invalid RSSI results', () {
    scanner.resume(1, 200);
    scanner.advertise('WAY-End', 1, 220);
    scanner.advertise('WAY-End', 1, 220, rssi: -89);
    scanner.advertise('WAY-End', 1, 210, rssi: -20);
    scanner.advertise('WAY-End', 1, 230, rssi: 127);
    scanner.advertise('WAY-End', 1, 240, rssi: -128);
    expect(controller.readingFor('WAY-End')?.rssiDbm, -66);
  });

  test('does not subscribe when the building has no beacons', () {
    final empty = BleScanController(beacons: [], scanner: scanner);
    addTearDown(empty.dispose);
    expect(empty.status, BleScanStatus.noBeacons);
    expect(scanner.subscriptions, 1);
  });
}

BeaconConfig _beacon(String id, {double? referenceRssiDbm}) => BeaconConfig(
  id: id,
  position: (x: 0, y: 0, z: 0),
  calibration: referenceRssiDbm == null
      ? null
      : LogDistanceCalibration(
          version: 'synthetic-unit-test',
          phoneModel: 'Test receiver',
          validationReference: 'synthetic-unit-test-only',
          referenceRssiDbm: referenceRssiDbm,
          pathLossExponent: 2,
          minDistanceMeters: 0.5,
          maxDistanceMeters: 12,
          rssiNoiseDb: 2,
        ),
);

class _Scanner implements BleScanner {
  final stream = StreamController<BleScanEvent>.broadcast(sync: true);
  late BleBeaconFilter filter;
  var subscriptions = 0;

  @override
  Stream<BleScanEvent> events(BleBeaconFilter filter) {
    this.filter = filter;
    subscriptions++;
    return stream.stream;
  }

  void resume(int session, int start) => stream.add(
    BleScanState(
      BleScanStatus.scanning,
      start,
      startMicros: start,
      session: session,
    ),
  );

  void advertise(String id, int session, int time, {int rssi = -66}) =>
      stream.add(
        BleAdvertisement(
          beaconId: id,
          rssiDbm: rssi,
          timestampMicros: time,
          session: session,
        ),
      );

  @override
  Future<void> perform(BleScanAction action) async {}
}

class _Clock extends Fake implements Stopwatch {
  @override
  int elapsedMicroseconds = 0;

  @override
  void start() {}

  @override
  void stop() {}
}
