import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:way/app/way_app.dart';
import 'package:way/config/site_config_parser.dart';
import 'package:way/engine/navigation/navigation_service.dart';
import 'package:way/presentation/map/map_home.dart';

void main() {
  late String fixture;
  final floorLayer = find.byKey(const Key('floor-plan-layer'));
  final destinationLayer = find.byKey(const Key('destination-layer'));
  final positionLayer = find.byKey(const Key('user-position-layer'));
  final routeLayer = find.byKey(const Key('navigation-route-layer'));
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

  testWidgets(
    'shows corrective guidance, changes destination and announces arrival after fresh evidence',
    (tester) async {
      final fixes = ValueNotifier<NavigationFix>(noNavigationFix);
      final position = ValueNotifier<double?>(null);
      addTearDown(fixes.dispose);
      addTearDown(position.dispose);
      await tester.pumpWidget(
        MaterialApp(
          home: MapHome(
            site: parseSiteConfig(fixture),
            reliablePositionMeters: position,
            navigationFix: fixes,
          ),
        ),
      );
      await selectEnd(tester);

      Future<void> report(
        double value,
        int millis, {
        bool walking = false,
        bool held = false,
        bool radio = false,
      }) async {
        final nanos = millis * 1000000;
        position.value = value;
        fixes.value = (
          metres: value,
          confidence: held ? 0.2 : 0.8,
          uncertaintyMetres: 0.3,
          held: held,
          walking: walking,
          reanchored: false,
          nowNanos: nanos,
          positionNanos: nanos,
          radioNanos: radio ? nanos : null,
        );
        await tester.pumpAndSettle();
      }

      await report(7, 500, walking: true);
      expect(find.text('Continue toward the corridor end'), findsOneWidget);
      await report(6.4, 900, walking: true);
      expect(find.textContaining('Moving away'), findsNothing);
      await report(5.7, 1400, walking: true);
      expect(
        find.text('Moving away · turn back toward the corridor end'),
        findsOneWidget,
      );
      await openSearch(tester);
      await tester.tap(find.text('Test Entry'));
      await tester.pumpAndSettle();
      expect(find.text('Continue toward the corridor start'), findsOneWidget);
      final lastReliable = _entranceCenter(positionLayer, first: true);
      await report(5.7, 2000, held: true);
      expect(find.text('Position signal reduced'), findsOneWidget);
      expect(find.text('5.7 m remaining'), findsOneWidget);
      expect(_entranceCenter(positionLayer, first: true), lastReliable);
      expect(routeLayer, paintsExactlyCountTimes(#drawLine, 1));
      await report(0.4, 2600, radio: true);
      expect(find.text('Approaching your destination'), findsOneWidget);
      expect(find.text('Destination reached'), findsNothing);
      await report(0.4, 3200, radio: true);
      await report(0.4, 3800, radio: true);
      expect(find.text('Destination reached'), findsOneWidget);
      expect(routeLayer, paintsNothing);
    },
  );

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
    await tester.tap(find.byTooltip('Cancel navigation'));
    await tester.pumpAndSettle();

    expect(find.text('Test End'), findsNothing);
    expect(find.byTooltip('Cancel navigation'), findsNothing);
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
    expect(routeLayer, paintsNothing);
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
    _expectRoute(routeLayer, Offset.lerp(start, end, 0.3)!, end);
    expect(
      positionLayer,
      paints
        ..circle(radius: 8)
        ..circle(radius: 6),
    );
    expect(tester.widget<CustomPaint>(floorLayer).painter, same(staticPainter));

    position.value = double.nan;
    await tester.pump();
    expect(find.text('Position signal reduced'), findsOneWidget);
    expect(positionLayer, paintsNothing);
    _expectRoute(routeLayer, Offset.lerp(start, end, 0.3)!, end);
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
    final position = ValueNotifier<double?>(5);
    addTearDown(position.dispose);
    await openHome(tester, position: position);
    final top = _entranceCenter(destinationLayer, first: true);
    final bottom = _entranceCenter(destinationLayer, first: false);
    await selectEnd(tester);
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
    _expectRoute(
      routeLayer,
      _entranceCenter(positionLayer, first: true),
      _entranceCenter(destinationLayer, first: false),
    );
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
    _expectRoute(
      routeLayer,
      _entranceCenter(positionLayer, first: true),
      zoomedBottom,
    );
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

void _expectRoute(Finder layer, Offset start, Offset end) {
  final points = <Offset>[];
  expect(
    layer,
    paints..everything((method, args) {
      if (method == #drawLine) points.addAll(args.take(2).cast<Offset>());
      return true;
    }),
  );
  expect(points, hasLength(2));
  expect((points[0] - start).distance, lessThan(1e-6));
  expect((points[1] - end).distance, lessThan(1e-6));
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
