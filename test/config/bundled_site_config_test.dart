import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:way/config/bundled_site_config.dart';

void main() {
  late String fixture;
  const mapAsset = 'assets/maps/synthetic-test-floor.png';

  setUpAll(() async {
    fixture = await File('test/fixtures/synthetic_site.json').readAsString();
  });

  test('returns no site when the bundle lacks a production config', () async {
    expect(await loadBundledSiteConfig(_SiteBundle({})), isNull);
  });

  test('loads a declared site config with a declared map asset', () async {
    final bundle = _SiteBundle({bundledSiteConfigAsset: fixture, mapAsset: ''});
    final config = await loadBundledSiteConfig(bundle);

    expect(config?.siteId, 'synthetic-test-site');
  });

  test('rejects a config whose map asset is missing from the bundle', () async {
    final bundle = _SiteBundle({bundledSiteConfigAsset: fixture});

    await expectLater(loadBundledSiteConfig(bundle), throwsFormatException);
  });

  test(
    'preview mode keeps a valid config when the map asset is missing',
    () async {
      final bundle = _SiteBundle({bundledSiteConfigAsset: fixture});
      final config = await loadBundledSiteConfig(
        bundle,
        requireMapAsset: false,
      );

      expect(config?.map.asset, mapAsset);
      expect(config?.destinations, hasLength(2));
    },
  );

  test('surfaces a corrupt config as an error', () async {
    final bundle = _SiteBundle({bundledSiteConfigAsset: '{'});

    await expectLater(loadBundledSiteConfig(bundle), throwsFormatException);
  });

  test('reports a missing member of the measured map deployment', () async {
    final bundle = _SiteBundle({buildingJsonAsset: '{}'});
    await expectLater(loadBundledSiteConfig(bundle), throwsFormatException);
  });

  test('optional vector loading preserves the measured room list without a vector asset', () async {
    final bundle = _SiteBundle({
      buildingJsonAsset: await File(buildingJsonAsset).readAsString(),
      beaconConfigAsset: await File(beaconConfigAsset).readAsString(),
    });
    await expectLater(loadBundledSiteConfig(bundle), throwsFormatException);
    final preview = await loadBundledSiteConfig(bundle, requireMapAsset: false);
    expect(preview?.destinations, hasLength(9));
  });
}

class _SiteBundle extends CachingAssetBundle {
  _SiteBundle(this.assets);

  final Map<String, String> assets;

  @override
  Future<ByteData> load(String key) async {
    if (key == 'AssetManifest.bin') {
      return const StandardMessageCodec().encodeMessage({
        for (final path in assets.keys)
          path: [
            {'asset': path},
          ],
      })!;
    }

    final source = assets[key];
    if (source == null) throw StateError('Unexpected asset read: $key');
    return ByteData.sublistView(utf8.encode(source));
  }
}
