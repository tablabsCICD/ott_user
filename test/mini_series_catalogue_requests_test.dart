// Mini-Series library: the backend takes one language per request, so each
// language needs a Latest and a Trending call. They now run a few at a time
// (not one after another), keep their order, and an identical load already
// in flight is reused.
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:ott/app/provider/shorts_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  setUp(() => SharedPreferences.setMockInitialValues(<String, Object>{}));

  test('2 calls per language, at most 4 in flight, order kept, deduped',
      () async {
    var inFlight = 0;
    var maxInFlight = 0;
    final calls = <String>[];
    final client = MockClient((request) async {
      final type = request.url.path.endsWith('trending') ? 'trending' : 'latest';
      final lang = request.url.queryParameters['lang'];
      calls.add('$type/$lang');
      inFlight++;
      maxInFlight = inFlight > maxInFlight ? inFlight : maxInFlight;
      await Future<void>.delayed(const Duration(milliseconds: 20));
      inFlight--;
      final id = '$type-$lang'.hashCode.abs() % 100000 + 1;
      return http.Response(
        jsonEncode({
          'success': true,
          'data': {
            'content': [
              {'id': id, 'title': '$type $lang'}
            ],
            'totalElements': 1,
            'number': 0,
            'size': 10,
          },
        }),
        200,
      );
    });

    final languages = ['Hindi', 'Marathi', 'English', 'Tamil', 'Bengali'];
    final provider = ShortProvider();
    await http.runWithClient(() async {
      final first = provider.fetchShortsByLanguages(languages);
      final duplicate = provider.fetchShortsByLanguages(languages);
      await Future.wait([first, duplicate]);
    }, () => client);

    expect(calls, hasLength(10)); // not 20: the duplicate load was reused
    expect(maxInFlight, inInclusiveRange(2, 4)); // parallel, but bounded
    final sections = provider.shortSections;
    expect(sections.map((s) => s.language).toList(), [
      for (final l in languages) ...[l, l],
    ]);
    for (var i = 0; i < sections.length; i++) {
      final expectedType = i.isEven ? 'latest' : 'trending';
      expect(sections[i].shorts.single.title,
          '$expectedType ${sections[i].language}');
    }
  });
}
