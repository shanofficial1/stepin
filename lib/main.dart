import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'app/way_app.dart';
import 'config/bundled_site_config.dart';
import 'infrastructure/ble/android_ble_scanner.dart';
import 'infrastructure/distance_calibration_store.dart';
import 'infrastructure/floor_plan_reference_store.dart';
import 'infrastructure/motion/android_motion_source.dart';
import 'infrastructure/navigation_store.dart';

void main() {
  const references = FloorPlanReferenceStore();
  runApp(
    WayApp(
      bleScanner: const AndroidBleScanner(),
      motionEvents: androidMotionEvents,
      loadConfig: () async => references.restore(
        await loadBundledSiteConfig(rootBundle, requireMapAsset: false),
      ),
      saveReferences: references.save,
      navigationStore: const NavigationStore(),
      calibrationStore: const DistanceCalibrationStore(),
    ),
  );
}
