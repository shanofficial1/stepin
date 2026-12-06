import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:way/app/way_app.dart';
import 'package:way/config/site_config_parser.dart';

void main() {
  late String fixture;
  final floorLayer = find.byKey(const Key('floor-plan-layer'));
  final destinationLayer = find.byKey(const Key('destination-layer'));
  final positionLayer = find.byKey(const Key('position-and-route-layer'));
  final search = find.text('Search rooms');

  setUpAll(() async {
    fixture = await File('test/fixtures/synthetic_site.json').readAsString();
  });

  Future<void> openHome(
    WidgetTester tester, {
    ValueNotifier<double?>? position,
    String? config,
    AssetBundle? bundle,
  }) async {
    final app = WayApp(
      loadConfig: () async => parseSiteConfig(config ?? fixture),
      reliablePositionMeters: position,
    );
    await tester.pumpWidget(
      bundle == null ? app : DefaultAssetBundle(bundle: bundle, child: app),
    );
    await tester.pumpAndSettle();
  }

  Future<void> openSearch(WidgetTester tester) async {
    await tester.tap(search);
    await tester.pumpAndSettle();
  }

  Future<void> selectEnd(WidgetTester tester) async {
    await openSearch(tester);
    await tester.tap(find.text('Test End'));
    await tester.pumpAndSettle();
  }

  testWidgets('opens room search and lists the configured destinations', (
    tester,
  ) async {
    await openHome(tester);
    await openSearch(tester);

    expect(find.byType(TextField), findsOneWidget);
    expect(find.text('Test Entry'), findsOneWidget);
    expect(find.text('Test End'), findsOneWidget);
  });

  testWidgets('filters room names by a trimmed, case-insensitive query', (
    tester,
  ) async {
    await openHome(tester);
    await openSearch(tester);

    final field = find.byType(TextField);
    await tester.enterText(field, '  eNd  ');
    await tester.pump();
    expect(find.text('Test Entry'), findsNothing);
    expect(find.text('Test End'), findsOneWidget);

    await tester.enterText(field, 'Lobby');
    await tester.pump();
    expect(find.text('No matching rooms'), findsOneWidget);
  });

  testWidgets('selects a room, closes search and highlights its entrance', (
    tester,
  ) async {
    await openHome(tester);
    final end = _entranceCenter(destinationLayer, first: false);
    await selectEnd(tester);

    expect(find.byType(TextField), findsNothing);
    expect(find.text('Test End'), findsOneWidget);
    expect(
      destinationLayer,
      paints
        ..circle(radius: 3)
        ..circle(x: end.dx, y: end.dy, radius: 10),
    );
  });

  testWidgets('clears the selected destination and its highlight', (
    tester,
  ) async {
    await openHome(tester);
    await selectEnd(tester);
    await tester.tap(find.byTooltip('Clear selection'));
    await tester.pumpAndSettle();

    expect(find.text('Test End'), findsNothing);
    expect(find.byTooltip('Clear selection'), findsNothing);
    expect(destinationLayer, paintsExactlyCountTimes(#drawCircle, 2));
    expect(find.text('Current position unavailable'), findsOneWidget);
  });

  testWidgets('keeps a pre-fix selection visible without drawing a route', (
    tester,
  ) async {
    await openHome(tester);
    await selectEnd(tester);

    expect(find.text('Test End'), findsOneWidget);
    expect(find.text('Current position unavailable'), findsOneWidget);
    expect(find.textContaining('m remaining'), findsNothing);
    expect(
      destinationLayer,
      paints
        ..circle(radius: 3)
        ..circle(radius: 10),
    );
    expect(positionLayer, paintsNothing);
  });

  testWidgets('updates route and distance for reliable positions only', (
    tester,
  ) async {
    final position = ValueNotifier<double?>(null);
    addTearDown(position.dispose);
    await openHome(tester, position: position);
    await selectEnd(tester);
    final staticPainter = tester.widget<CustomPaint>(floorLayer).painter;
    final start = _entranceCenter(destinationLayer, first: true);
    final end = _entranceCenter(destinationLayer, first: false);

    position.value = 3;
    await tester.pump();
    expect(find.text('7.0 m remaining'), findsOneWidget);
    expect(
      positionLayer,
      paints
        ..line(p1: Offset.lerp(start, end, 0.3), p2: end)
        ..circle(radius: 8)
        ..circle(radius: 6),
    );
    expect(tester.widget<CustomPaint>(floorLayer).painter, same(staticPainter));

    position.value = double.nan;
    await tester.pump();
    expect(find.text('Current position unavailable'), findsOneWidget);
    expect(positionLayer, paintsNothing);
    expect(
      destinationLayer,
      paints
        ..circle(radius: 3)
        ..circle(radius: 10),
    );

    position.value = 11;
    await tester.pump();
    expect(positionLayer, paintsNothing);
  });

  testWidgets('animates marker display separately from the accepted position', (
    tester,
  ) async {
    final position = ValueNotifier<double?>(3);
    addTearDown(position.dispose);
    await openHome(tester, position: position);
    await selectEnd(tester);
    final staticPainter = tester.widget<CustomPaint>(floorLayer).painter;
    final before = _entranceCenter(positionLayer, first: true);
    final end = _entranceCenter(destinationLayer, first: false);
    final target = Offset.lerp(before, end, 1 / 7)!;

    position.value = 4;
    await tester.pump();
    expect(find.text('6.0 m remaining'), findsOneWidget);
    await tester.pump(const Duration(milliseconds: 60));
    final animated = _entranceCenter(positionLayer, first: true);
    expect(animated.dy, greaterThan(before.dy));
    expect(animated.dy, lessThan(target.dy));
    expect(position.value, 4);

    await tester.pumpAndSettle();
    expect(
      _entranceCenter(positionLayer, first: true).dy,
      closeTo(target.dy, 1e-6),
    );
    expect(tester.widget<CustomPaint>(floorLayer).painter, same(staticPainter));
  });

  testWidgets('fits start above end and pans and zooms with fixed search', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(412, 880);
    tester.view.padding = const FakeViewPadding(top: 32, bottom: 24);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetPadding);
    await openHome(tester);
    final top = _entranceCenter(destinationLayer, first: true);
    final bottom = _entranceCenter(destinationLayer, first: false);
    final searchLocation = tester.getCenter(search);
    expect(tester.getTopLeft(search).dy, greaterThan(32));
    expect(top.dx, closeTo(bottom.dx, 1e-9));
    expect(top.dy, lessThan(bottom.dy));
    expect(top.dy, greaterThan(searchLocation.dy));

    final midpoint = Offset.lerp(top, bottom, 0.5)!;
    await tester.dragFrom(midpoint, const Offset(24, 20));
    await tester.pumpAndSettle();
    final pannedTop = _entranceCenter(destinationLayer, first: true);
    expect(pannedTop.dx, greaterThan(top.dx));
    expect(tester.getCenter(search), searchLocation);

    final first = await tester.startGesture(midpoint - const Offset(40, 0));
    final second = await tester.startGesture(midpoint + const Offset(40, 0));
    for (var i = 0; i < 4; i++) {
      await first.moveBy(const Offset(-20, 0));
      await second.moveBy(const Offset(20, 0));
      await tester.pump();
    }
    await first.up();
    await second.up();
    await tester.pumpAndSettle();

    final zoomedTop = _entranceCenter(destinationLayer, first: true);
    final zoomedBottom = _entranceCenter(destinationLayer, first: false);
    expect(zoomedBottom.dy - zoomedTop.dy, greaterThan(bottom.dy - top.dy));
    expect(floorLayer, paints..line(p1: zoomedTop, p2: zoomedBottom));
    expect(tester.getCenter(search), searchLocation);
  });

  testWidgets('draws a correctly proportioned SVG from a local asset bundle', (
    tester,
  ) async {
    final svgConfig = fixture.replaceFirst(
      'synthetic-test-floor.png',
      'test.svg',
    );
    await tester.runAsync(() async {
      await openHome(tester, config: svgConfig, bundle: _SvgBundle());
      for (
        var i = 0;
        i < 100 && find.text('Development preview').evaluate().isNotEmpty;
        i++
      ) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
        await tester.pump();
      }
    });

    expect(find.text('Development preview'), findsNothing);
    expect(floorLayer, paintsExactlyCountTimes(#drawPicture, 1));
  });

  testWidgets('keeps rooms searchable when the configured SVG is missing', (
    tester,
  ) async {
    final svgConfig = fixture.replaceFirst(
      'synthetic-test-floor.png',
      'missing.svg',
    );
    final bundle = _SvgBundle();
    await openHome(tester, config: svgConfig, bundle: bundle);

    expect(bundle.requestedMissingAsset, isTrue);
    expect(find.text('Development preview'), findsOneWidget);
    expect(floorLayer, paints..line());
    await selectEnd(tester);
    expect(find.text('Test End'), findsOneWidget);
  });
}

Offset _entranceCenter(Finder layer, {required bool first}) {
  final points = <Offset>[];
  expect(
    layer,
    paints..everything((method, args) {
      if (method == #drawCircle) points.add(args.first as Offset);
      return true;
    }),
  );
  return first ? points.first : points.last;
}

class _SvgBundle extends CachingAssetBundle {
  bool requestedMissingAsset = false;

  @override
  Future<ByteData> load(String key) async {
    if (key == 'assets/maps/missing.svg') {
      requestedMissingAsset = true;
      throw FlutterError('Missing asset: $key');
    }
    if (key != 'assets/maps/test.svg') return rootBundle.load(key);
    return ByteData.sublistView(
      utf8.encode('''
<svg xmlns="http://www.w3.org/2000/svg" width="256" height="256">
  <rect x="10" y="20" width="40" height="60" fill="#445555"/>
</svg>
'''),
    );
  }
}
