import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:way/app/way_app.dart';
import 'package:way/config/site_config.dart';
import 'package:way/config/site_config_parser.dart';
import 'package:way/main.dart' as app;

void main() {
  late String fixture;

  setUpAll(() async {
    fixture = await File('test/fixtures/synthetic_site.json').readAsString();
  });

  testWidgets('launch loads the measured building with alignment pending', (
    tester,
  ) async {
    await tester.runAsync(() async {
      app.main();
      await tester.pump();
      for (
        var i = 0;
        i < 100 && find.text('Map alignment pending').evaluate().isEmpty;
        i++
      ) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
        await tester.pump();
      }
    });

    expect(find.byKey(const Key('floor-plan-layer')), findsOneWidget);
    expect(find.text('No building configured'), findsNothing);
    expect(find.text('Map alignment pending'), findsOneWidget);
  });

  testWidgets('loads once and reports the configured building', (tester) async {
    final config = Completer<SiteConfig?>();
    var loads = 0;
    Future<SiteConfig?> load() {
      loads++;
      return config.future;
    }

    await tester.pumpWidget(WayApp(loadConfig: load));
    expect(
      find.bySemanticsLabel('Loading building configuration'),
      findsOneWidget,
    );
    await tester.pumpWidget(WayApp(loadConfig: load));
    config.complete(parseSiteConfig(fixture));
    await tester.pumpAndSettle();

    expect(loads, 1);
    expect(find.text('Development preview'), findsOneWidget);
    expect(find.byKey(const Key('floor-plan-layer')), findsOneWidget);
    expect(find.text('Current position unavailable'), findsOneWidget);
  });

  testWidgets('reports an invalid config without presenting a position', (
    tester,
  ) async {
    await tester.pumpWidget(
      WayApp(
        loadConfig: () async => throw const FormatException('Invalid config'),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Building configuration unavailable'), findsOneWidget);
    expect(find.text('No building configured'), findsNothing);
  });
}
