import 'package:flutter/services.dart';
import 'package:xml/xml.dart';

import 'site_config.dart';
import 'site_config_parser.dart';

const bundledSiteConfigAsset = 'assets/map/map.json';
const buildingJsonAsset = 'assets/maps/map.json';
const buildingSvgAsset = 'assets/maps/map.svg';
const beaconConfigAsset = 'assets/config/beacon_config.json';

Future<SiteConfig?> loadBundledSiteConfig(
  AssetBundle bundle, {
  bool requireMapAsset = true,
}) async {
  final manifest = await AssetManifest.loadFromAssetBundle(bundle);
  final assets = manifest.listAssets();
  if (assets.contains(buildingJsonAsset) ||
      assets.contains(beaconConfigAsset)) {
    for (final required in [buildingJsonAsset, beaconConfigAsset]) {
      if (!assets.contains(required)) {
        throw FormatException('Configuration asset is missing: $required');
      }
    }
    final config = parseBuildingSite(
      floorPlanJson: await bundle.loadString(buildingJsonAsset),
      beaconJson: await bundle.loadString(beaconConfigAsset),
      jsonAsset: buildingJsonAsset,
      svgAsset: buildingSvgAsset,
    );
    if (assets.contains(buildingSvgAsset)) {
      validateBuildingSvg(
        await bundle.loadString(buildingSvgAsset),
        config.floorPlan!.viewBox,
      );
    } else if (requireMapAsset) {
      throw const FormatException(
        'Map asset is absent from the bundle: $buildingSvgAsset',
      );
    }
    return config;
  }
  if (!assets.contains(bundledSiteConfigAsset)) return null;

  final config = parseSiteConfig(
    await bundle.loadString(bundledSiteConfigAsset),
  );
  if (requireMapAsset && !assets.contains(config.map.asset)) {
    throw FormatException(
      'Map asset is absent from the bundle: ${config.map.asset}',
    );
  }
  return config;
}

void validateBuildingSvg(String source, SvgViewBox expected) {
  final XmlElement root;
  try {
    root = XmlDocument.parse(source).rootElement;
  } on XmlException catch (error) {
    throw FormatException('Invalid SVG: ${error.message}');
  }
  final numbers = root.getAttribute('viewBox')?.trim().split(RegExp(r'[\s,]+'));
  final viewBox = numbers?.map(double.tryParse).toList();
  if (root.name.local != 'svg' ||
      viewBox == null ||
      viewBox.length != 4 ||
      viewBox[0] != expected.x ||
      viewBox[1] != expected.y ||
      viewBox[2] != expected.width ||
      viewBox[3] != expected.height) {
    throw const FormatException(
      'SVG viewBox does not match the floor-plan JSON',
    );
  }
  double dimension(String key, double fallback) {
    final text = root.getAttribute(key);
    final value = text == null
        ? fallback
        : double.tryParse(text.replaceFirst(RegExp(r'px$'), ''));
    if (value == null || !value.isFinite || value <= 0) {
      throw FormatException('Invalid SVG $key');
    }
    return value;
  }

  final widthScale = dimension('width', expected.width) / expected.width;
  final heightScale = dimension('height', expected.height) / expected.height;
  if ((widthScale / heightScale - 1).abs() > 1e-6) {
    throw const FormatException(
      'SVG viewport aspect ratio differs from its viewBox',
    );
  }
}
