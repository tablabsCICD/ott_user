import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:ott/app/core/services/DeepLinkService.dart';
import 'package:ott/app/core/services/public_catalogue_service.dart';
import 'package:ott/app/provider/dashboardProvider.dart';
import 'package:ott/app/provider/shorts_provider.dart';
import 'package:ott/app/provider/themeProvider.dart';
import 'package:ott/presentation/web_landing/screens/content_web_fallback_screen.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Shared title links (`/movie/7`, `/miniseries/7`) with mocked HTTP.
void main() {
  late List<Uri> requests;

  Future<void> open(
    WidgetTester tester,
    DeepLinkContentType type,
    int id,
    http.Response Function(Uri url) answer,
  ) async {
    await http.runWithClient(() async {
      await tester.pumpWidget(MultiProvider(
        providers: [
          ChangeNotifierProvider(create: (_) => ThemeProvider(isDark: true)),
          ChangeNotifierProvider(create: (_) => DashboardProvider()),
          ChangeNotifierProvider(create: (_) => ShortProvider()),
        ],
        child: MaterialApp(
          home: ContentWebFallbackScreen(contentId: id, contentType: type),
        ),
      ));
      for (var i = 0; i < 20; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 5)));
        await tester.pump();
      }
    }, () => MockClient((request) async {
          requests.add(request.url);
          return answer(request.url);
        }));
  }

  bool isDetail(Uri u) => u.path.endsWith('/public/Content/Detail');

  setUp(() {
    // final_tv: landscape windows >= 800 px use the Android TV layout
    // (ResponsiveWidget.isTv); this web-only screen is tested at a phone size.
    final view =
        TestWidgetsFlutterBinding.instance.platformDispatcher.implicitView!;
    view.physicalSize = const Size(1080, 2400);
    view.devicePixelRatio = 3;
    addTearDown(view.resetPhysicalSize);
    addTearDown(view.resetDevicePixelRatio);
    SharedPreferences.setMockInitialValues({}); // signed out
    PublicCatalogueService.instance.clear();
    requests = [];
  });

  testWidgets('signed-out movie link: one public detail call, title shown',
      (tester) async {
    await open(tester, DeepLinkContentType.movie, 7, (url) {
      return http.Response(
          jsonEncode({
            'id': 7,
            'type': 'MOVIE',
            'title': 'Dawn',
            'description': 'A journey home.',
            'posterUrlList': [],
            'releaseDate': null,
            'lastModified': null,
          }),
          200);
    });
    expect(find.text('Dawn'), findsWidgets);
    expect(find.text('A journey home.'), findsOneWidget);
    expect(requests.where(isDetail), hasLength(1));
    expect(requests.where((u) => u.path.contains('/Content/Latest')), isEmpty,
        reason: 'no catalogue scan to show one title');
    expect(requests.first.queryParameters, {'type': 'MOVIE', 'id': '7'});
  });

  testWidgets('unavailable title shows a not-available state, no retries',
      (tester) async {
    await open(tester, DeepLinkContentType.series, 404,
        (_) => http.Response(jsonEncode({'message': 'Content unavailable'}), 404));
    expect(find.text('This title is not available right now.'), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsNothing);
    // SERIES, then MOVIE and SHORT_FILM (same content_list id space), never MINI_SERIES.
    final types = requests.where(isDetail).map((u) => u.queryParameters['type']).toList();
    expect(types, ['SERIES', 'MOVIE', 'SHORT_FILM']);
    expect(requests.where((u) => !isDetail(u)), isEmpty);
  });

  testWidgets('mini-series link never falls back to the movie lookups',
      (tester) async {
    // Detail API not deployed (as in production on 14 Dec 2026), signed-in
    // lookups refused, legacy scan finds no Mini-Series 7.
    await open(tester, DeepLinkContentType.miniSeries, 7, (url) {
      if (isDetail(url)) {
        return http.Response(
            jsonEncode({'message': 'Unauthorized access. Please login again.', 'success': false}),
            401);
      }
      if (url.path.contains('/Content/Latest')) {
        return http.Response(
            jsonEncode({
              'success': true,
              'data': {'LatestContent': [], 'hasNext': false},
            }),
            200);
      }
      return http.Response(jsonEncode({'message': 'Unauthorized'}), 401);
    });
    expect(find.text('Content could not be loaded.'), findsOneWidget);
    expect(
      requests.where((u) =>
          u.path.contains('getContentByIdAndUserId') || u.path.contains('/ContentList/')),
      isEmpty,
      reason: 'MOVIE 7 is a different title',
    );
    final scans = requests.where((u) => u.path.contains('/Content/Latest'));
    expect(scans.every((u) => u.queryParameters['type'] == 'MINI_SERIES'), isTrue);
  });
}
