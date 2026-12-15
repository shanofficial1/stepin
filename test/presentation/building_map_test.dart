import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:way/app/navigation_controller.dart';
import 'package:way/config/bundled_site_config.dart';
import 'package:way/config/site_config.dart';
import 'package:way/config/site_config_parser.dart';
import 'package:way/engine/navigation/navigation_service.dart';
import 'package:way/presentation/developer/map_coordinate_inspector.dart';
import 'package:way/presentation/map/corridor_camera.dart';
import 'package:way/presentation/map/corridor_map.dart';
import 'package:way/presentation/map/floor_plan_projection.dart';
import 'package:way/presentation/map/map_home.dart';

void main() {
  final planLayer = find.byKey(const Key('floor-plan-layer'));
  final positionLayer = find.byKey(const Key('user-position-layer'));
  final routeLayer = find.byKey(const Key('navigation-route-layer'));
  final destinationLayer = find.byKey(const Key('destination-layer'));

  Future<SiteConfig> openPlan(
    WidgetTester tester,
    Widget Function(SiteConfig) page,
  ) async {
    final site = await tester.runAsync(() => loadBundledSiteConfig(rootBundle));
    await tester.pumpWidget(MaterialApp(home: page(site!)));
    await tester.runAsync(() async {
      for (
        var i = 0;
        i < 100 && find.text('Floor plan unavailable').evaluate().isNotEmpty;
        i++
      ) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
        await tester.pump();
      }
    });
    expect(find.text('Floor plan unavailable'), findsNothing);
    expect(planLayer, paintsExactlyCountTimes(#drawPicture, 1));
    return site;
  }

  testWidgets(
    'renders the measured SVG and highlights a searchable room without routing geometry',
    (tester) async {
      final position = ValueNotifier<double?>(9.6);
      addTearDown(position.dispose);
      await openPlan(
        tester,
        (site) => MapHome(site: site, reliablePositionMeters: position),
      );
      expect(find.text('Map alignment pending'), findsOneWidget);
      expect(positionLayer, paintsNothing);
      await tester.tap(find.text('Search rooms'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'ai lab');
      await tester.pump();
      await tester.tap(find.text('AI LAB'));
      await tester.pumpAndSettle();
      expect(
        find.text('Align the corridor to start this route'),
        findsOneWidget,
      );
      expect(destinationLayer, paintsExactlyCountTimes(#drawPath, 2));
      expect(positionLayer, paintsNothing);
    },
  );

  testWidgets(
    'ties the marker, room threshold, and route to the same fitted map and interrupts motion',
    (tester) async {
      final position = ValueNotifier<double?>(7.5);
      final held = ValueNotifier<Duration?>(null);
      addTearDown(position.dispose);
      addTearDown(held.dispose);
      late SiteConfig aligned;
      late DestinationConfig room;
      late NavigationController navigation;
      void update() => navigation.update((
        metres: position.value,
        held: held.value != null,
        confidence: 0.9,
        uncertaintyMetres: 0.2,
        walking: false,
        reanchored: false,
        nowNanos: 0,
        positionNanos: null,
        radioNanos: null,
      ));
      await openPlan(tester, (site) {
        aligned = applyFloorPlanReferences(
          site,
          FloorPlanReferences(
            start: (x: 6150, y: 5100),
            end: (x: 6150, y: 24300),
            entrances: {
              'area_cqfwrlufe2': segmentMidpoint(
                site.floorPlan!.openings['door_csrncx3766']!,
              ),
            },
          ),
        );
        room = aligned.destinations.singleWhere(
          (room) => room.id == 'area_cqfwrlufe2',
        );
        navigation = NavigationController(aligned)..select(room.id);
        update();
        position.addListener(update);
        held.addListener(update);
        addTearDown(navigation.dispose);
        return Scaffold(
          body: CorridorMap(
            site: aligned,
            destination: room,
            destinationAccess: navigation.access,
            route: navigation.route,
            reliablePositionMeters: position,
            heldPositionAge: held,
            showBeacons: true,
          ),
        );
      });
      final projection = FloorPlanProjection(aligned);
      final camera = CorridorCamera(
        tester.getSize(planLayer),
        EdgeInsets.zero,
        19.2,
        fitBounds: projection.imageBounds,
      );
      final pose = camera.initialPose;
      final threshold = camera.screenPoint(
        projection.sceneAtSvg(room.entranceSvg!),
        pose,
      );
      final routeEnd = camera.corridorPoint(room.distanceMeters!, pose);
      final from = camera.corridorPoint(7.5, pose);
      final beaconLayer = find.byKey(const Key('map-configuration-layer'));
      final beaconPoints = <Offset>[];
      expect(
        beaconLayer,
        paints..everything((method, args) {
          if (method == #drawCircle) beaconPoints.add(args.first as Offset);
          return true;
        }),
      );
      expect(beaconPoints, hasLength(3));
      for (final (index, metres) in [0.0, 9.6, 19.2].indexed) {
        expect(
          (beaconPoints[index] - camera.corridorPoint(metres, pose)).distance,
          lessThan(1e-7),
        );
      }
      final selectedThresholds = <Offset>[];
      expect(
        destinationLayer,
        paints..everything((method, args) {
          if (method == #drawCircle && args[1] == 10) {
            selectedThresholds.add(args[0] as Offset);
          }
          return true;
        }),
      );
      expect(selectedThresholds, [threshold, threshold]);
      expect(
        positionLayer,
        paints
          ..circle(radius: 8)
          ..circle(x: from.dx, y: from.dy, radius: 6),
      );
      final routePoints = <Offset>[];
      expect(
        routeLayer,
        paints..everything((method, args) {
          if (method == #drawLine) {
            routePoints.addAll(args.take(2).cast<Offset>());
          }
          return true;
        }),
      );
      expect(routePoints, hasLength(2));
      expect((routePoints.first - from).distance, lessThan(1e-6));
      expect((routePoints.last - routeEnd).distance, lessThan(1e-6));

      final staticPainter = tester.widget<CustomPaint>(planLayer).painter;
      position.value = 8.5;
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 55));
      final interrupted = _marker(positionLayer);
      expect(interrupted.dy, greaterThan(from.dy));
      position.value = 9.2;
      await tester.pump();
      expect(_marker(positionLayer).dy, closeTo(interrupted.dy, 1e-7));
      await tester.pumpAndSettle();
      expect(_marker(positionLayer), camera.corridorPoint(9.2, pose));
      expect(
        tester.widget<CustomPaint>(planLayer).painter,
        same(staticPainter),
      );

      held.value = const Duration(seconds: 3);
      await tester.pump();
      expect(routeLayer, paintsExactlyCountTimes(#drawLine, 1));
      expect(
        positionLayer,
        paints
          ..circle(radius: 8)
          ..circle(color: const Color(0xFF666E77)),
      );
      expect(navigation.session.state, NavigationState.positionUncertain);
    },
  );

  testWidgets(
    'inspects original geometry and previews a corridor before saving',
    (tester) async {
      SiteConfig? changed;
      final site = await openPlan(
        tester,
        (site) => MapCoordinateInspector(
          site: site,
          onReferencesChanged: (value) async {
            changed = value;
          },
        ),
      );
      final projection = FloorPlanProjection(site);
      final camera = CorridorCamera(
        tester.getSize(planLayer),
        EdgeInsets.zero,
        19.2,
        fitBounds: projection.imageBounds,
      );
      final door = segmentMidpoint(
        site.floorPlan!.openings['door_p46k0c1qag']!,
      );
      final centre =
          tester.getTopLeft(planLayer) +
          camera.screenPoint(projection.sceneAtSvg(door), camera.initialPose);
      await tester.tapAt(centre);
      await tester.pumpAndSettle();
      expect(find.text('Geometry ID · door_p46k0c1qag'), findsOneWidget);
      final suggest = find.text('Preview suggested corridor');
      await tester.ensureVisible(suggest);
      await tester.tap(suggest);
      await tester.pumpAndSettle();
      expect(changed, isNull);
      final save = find.text('Save corridor');
      await tester.scrollUntilVisible(
        save,
        80,
        scrollable: find.byType(Scrollable).last,
      );
      await tester.tap(save);
      await tester.pumpAndSettle();
      expect(changed?.hasCorridorAlignment, isTrue);
      expect(changed?.references.visualAlignment, isTrue);
      expect(changed?.alignmentNotice, contains('19.2 m'));
    },
  );

  testWidgets(
    'taps both corridor endpoints and can discard or persist a reset',
    (tester) async {
      final saved = <SiteConfig>[];
      final site = await openPlan(
        tester,
        (site) => MapCoordinateInspector(
          site: site,
          onReferencesChanged: (value) async => saved.add(value),
        ),
      );
      final projection = FloorPlanProjection(site);
      final camera = CorridorCamera(
        tester.getSize(planLayer),
        EdgeInsets.zero,
        19.2,
        fitBounds: projection.imageBounds,
      );
      Future<void> tapPoint(MapPixel point) async {
        await tester.tapAt(
          tester.getTopLeft(planLayer) +
              camera.screenPoint(
                projection.sceneAtSvg(point),
                camera.initialPose,
              ),
        );
        await tester.pumpAndSettle();
      }

      Future<void> press(String label) async {
        final button = find.text(label);
        final scrollable = find
            .descendant(
              of: find.byType(ListView),
              matching: find.byType(Scrollable),
            )
            .first;
        if (button.evaluate().isEmpty) {
          await tester.scrollUntilVisible(button, 80, scrollable: scrollable);
        }
        await tester.ensureVisible(button);
        await tester.tap(button);
        await tester.pumpAndSettle();
      }

      await tapPoint((x: 6150, y: 5100));
      await press('Use endpoint');
      expect(saved, isEmpty);
      await tapPoint((x: 6150, y: 24300));
      await press('Use endpoint');
      expect(saved, isEmpty);
      await press('Save corridor');
      expect(saved.single.hasCorridorAlignment, isTrue);
      expect(saved.single.references.start?.y, closeTo(5100, 0.001));
      expect(saved.single.references.end?.y, closeTo(24300, 0.001));
      await press('Reset corridor');
      expect(saved, hasLength(1));
      await press('Discard preview');
      expect(saved, hasLength(1));
      await press('Reset corridor');
      await press('Save reset');
      expect(saved.last.hasCorridorAlignment, isFalse);
      expect(saved.last.references.start, isNull);
      expect(saved.last.references.end, isNull);
    },
  );
}

Offset _marker(Finder layer) {
  Offset? point;
  expect(
    layer,
    paints..everything((method, arguments) {
      if (method == #drawCircle) point = arguments.first as Offset;
      return true;
    }),
  );
  return point!;
}
