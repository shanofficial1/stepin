import 'package:flutter/material.dart';

import '../../app/ble_scan_controller.dart';
import '../../app/fusion_controller.dart';
import '../../config/bundled_site_config.dart';
import '../../config/site_config.dart';
import '../map/floor_plan_projection.dart';

class MapConfigurationPage extends StatelessWidget {
  const MapConfigurationPage({
    required this.site,
    required this.scanner,
    this.fusion,
    super.key,
  });

  final SiteConfig site;
  final BleScanController scanner;
  final FusionController? fusion;

  @override
  Widget build(BuildContext context) {
    final map = site.map;
    final floor = site.floorPlan;
    final viewBox = floor?.viewBox;
    final enabled = site.beacons.where((beacon) => beacon.enabled).length;
    final projection = FloorPlanProjection(site);
    return Scaffold(
      appBar: AppBar(title: const Text('Map and Beacon Configuration')),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            Text('SVG · ${map.asset}'),
            Text('Map JSON · ${floor?.jsonAsset ?? bundledSiteConfigAsset}'),
            if (floor != null) const Text('Beacon JSON · $beaconConfigAsset'),
            Text(
              'Dimensions · ${map.widthPixels} × ${map.heightPixels} ${floor?.units ?? 'map units'}',
            ),
            if (viewBox != null)
              Text(
                'SVG viewBox · ${viewBox.x} ${viewBox.y} ${viewBox.width} ${viewBox.height}',
              ),
            Text('Corridor · ${site.corridor.lengthMeters} m'),
            if (floor != null)
              Text(
                'Roomino origin in mm · ${floor.roominoOriginMm.x}, ${floor.roominoOriginMm.y}',
              ),
            if (site.alignmentIssue case final issue?)
              Text(issue)
            else ...[
              if (site.alignmentNotice case final notice?) Text(notice),
              Text(
                'Local SVG origin · ${map.originPixels.x}, ${map.originPixels.y}',
              ),
              Text(
                'SVG transform · ${map.longitudinalPixelsPerMeter.toStringAsFixed(1)} longitudinal units/m · rotation ${map.rotationRadians.toStringAsFixed(4)} rad',
              ),
              Text(
                'Display rotation · ${projection.rotation.toStringAsFixed(4)} rad',
              ),
            ],
            const Divider(),
            Text('${site.beacons.length} configured · $enabled enabled'),
            _LiveMapDetails(
              scanner: scanner,
              fusion: fusion,
              projection: projection,
            ),
            for (final beacon in site.beacons) _BeaconDetails(beacon: beacon),
          ],
        ),
      ),
    );
  }
}

class _LiveMapDetails extends StatefulWidget {
  const _LiveMapDetails({
    required this.scanner,
    required this.fusion,
    required this.projection,
  });

  final BleScanController scanner;
  final FusionController? fusion;
  final FloorPlanProjection projection;

  @override
  State<_LiveMapDetails> createState() => _LiveMapDetailsState();
}

class _LiveMapDetailsState extends State<_LiveMapDetails> {
  final _refresh = Stream<void>.periodic(const Duration(milliseconds: 500));

  @override
  Widget build(BuildContext context) => StreamBuilder<void>(
    stream: _refresh,
    builder: (context, snapshot) {
      final fusion = widget.fusion;
      final displayed = fusion?.displayedMetres.value;
      final hold = fusion?.heldAge.value;
      final svg = displayed == null
          ? null
          : widget.projection.svgAtSite(
              widget.projection.site.corridor.pointAt(displayed),
            );
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '${widget.scanner.detectedBeaconCount} detected in the active scan window',
          ),
          Text('BLE · ${_metres(fusion?.rawBleMetres)}'),
          Text('PDR · ${_metres(fusion?.pdr.positionMeters)}'),
          Text(
            'Fused · ${_metres(displayed)}${hold == null ? '' : ' · held ${hold.inSeconds}s'}',
          ),
          Text(
            'Fused SVG · ${svg == null ? '—' : '${svg.x.toStringAsFixed(1)}, ${svg.y.toStringAsFixed(1)}'}',
          ),
          Text(
            'Confidence · ${fusion?.service.confidence.toStringAsFixed(2) ?? '—'}',
          ),
          Text('Uncertainty · ${_metres(fusion?.service.uncertainty)}'),
        ],
      );
    },
  );
}

class _BeaconDetails extends StatelessWidget {
  const _BeaconDetails({required this.beacon});

  final BeaconConfig beacon;

  @override
  Widget build(BuildContext context) {
    final fit = beacon.calibration;
    final longitudinal = beacon.longitudinalMeters ?? beacon.position.x;
    return ListTile(
      contentPadding: EdgeInsets.zero,
      title: Text(
        '${beacon.name ?? beacon.id} · ${beacon.enabled ? 'Enabled' : 'Disabled'}',
      ),
      subtitle: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '${beacon.macAddress ?? beacon.id} · ${_metres(longitudinal)} longitudinal',
          ),
          Text(
            'Height · ${beacon.position.z == null ? 'Missing' : _metres(beacon.position.z)}',
          ),
          Text(
            'Lateral coordinate · ${beacon.hasHorizontalCoordinates ? _metres(beacon.position.y) : 'Missing · longitudinal reference only'}',
          ),
          if (fit == null)
            const Text('Calibration missing or invalid')
          else ...[
            Text(
              fit.provisional
                  ? 'Provisional demo calibration · measured range unavailable'
                  : 'Distance model · ${fit.version}',
            ),
            Text(
              'A ${fit.referenceRssiDbm} dBm · n ${fit.pathLossExponent} · RSSI noise prior ${fit.rssiNoiseDb} dB',
            ),
            if (fit.fitRmseDb case final rmse?) Text('Fit RMSE · $rmse dB'),
            if (fit.rSquared case final rSquared?) Text('R² · $rSquared'),
            if (!fit.provisional)
              Text(
                '${fit.phoneModel} · ${fit.minDistanceMeters}–${fit.maxDistanceMeters} m · ${fit.validationReference}',
              ),
          ],
        ],
      ),
    );
  }
}

String _metres(double? value) =>
    value == null ? '—' : '${value.toStringAsFixed(2)} m';
