import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:ott/presentation/web_landing/models/web_landing_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// The web title page's fallback for signed-out visitors: find a published
/// title in the public catalogue (mocked HTTP, no network).
void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  http.Response page(List<Map<String, Object?>> items, {bool hasNext = false}) =>
      http.Response(
          jsonEncode({
            'success': true,
            'data': {'LatestContent': items, 'hasNext': hasNext},
          }),
          200);

  test('finds a title on a later page and maps it to Content', () async {
    final requested = <Uri>[];
    final client = MockClient((request) async {
      requested.add(request.url);
      final pageNo = request.url.queryParameters['page'];
      return pageNo == '0'
          ? page([
              {'id': 7, 'title': 'Other', 'contentType': 'MOVIE'},
            ], hasNext: true)
          : page([
              {
                'id': 39,
                'title': 'NIRBHAYA',
                'contentType': 'MOVIE',
                'description': 'Based on a true event.',
                'posterUrlList': "['https://cdn.example/p39.jpg']",
              },
            ]);
    });
    final provider = WebLandingProvider();
    final found =
        await http.runWithClient(() => provider.findPublicContent(39), () => client);
    provider.dispose();
    expect(found?.id, 39);
    expect(found?.title, 'NIRBHAYA');
    expect(requested.every((u) => u.path.endsWith('/public/Content/Latest')), isTrue,
        reason: 'only the public catalogue is used');
    expect(requested.first.queryParameters.containsKey('type'), isFalse);
  });

  test('mini-series are looked up in the mini-series catalogue', () async {
    String? type;
    final client = MockClient((request) async {
      type = request.url.queryParameters['type'];
      return page([
        {'id': '1', 'title': 'Yeshu', 'posterUrl': 'https://cdn.example/m1.jpg'},
      ]);
    });
    final provider = WebLandingProvider();
    final found = await http.runWithClient(
        () => provider.findPublicContent(1, miniSeries: true), () => client);
    provider.dispose();
    expect(type, 'MINI SERIES');
    expect(found?.title, 'Yeshu');
  });

  test('a mini-series that is not approved is never shown', () async {
    final client = MockClient((_) async => page([
          {'id': '2', 'title': 'Under review', 'approvalStatus': 'PENDING'},
        ]));
    final provider = WebLandingProvider();
    final found = await http.runWithClient(
        () => provider.findPublicContent(2, miniSeries: true), () => client);
    provider.dispose();
    expect(found, isNull);
  });

  test('unknown title, HTTP error or bad JSON: null, never a wrong title',
      () async {
    for (final response in [
      page([
        {'id': 5, 'title': 'Not it', 'contentType': 'MOVIE'},
      ]),
      http.Response('<html>502</html>', 502),
      http.Response('not json', 200),
    ]) {
      final provider = WebLandingProvider();
      final found = await http.runWithClient(
          () => provider.findPublicContent(39), () => MockClient((_) async => response));
      provider.dispose();
      expect(found, isNull);
    }
  });
}
