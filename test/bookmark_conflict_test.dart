// POST /bookmarks/add answering 409 Conflict: the bookmark is kept only when
// the server's status API confirms it; repeated presses send one request.
import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:ott/app/provider/bookmarkProvider.dart';
import 'package:ott/data/models/content.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{
      'loggedUser': jsonEncode({'id': 42, 'firstName': 'T'}),
      'authToken': 'token',
    });
  });

  Future<T> withServer<T>(
    Future<T> Function() body,
    FutureOr<http.Response> Function(http.Request r) answer,
    List<String> log,
  ) {
    final client = MockClient((request) async {
      log.add('${request.method} ${request.url.path}');
      return answer(request);
    });
    return http.runWithClient(body, () => client);
  }

  http.Response json(int status, Object body) =>
      http.Response(jsonEncode(body), status);

  test('409 + status "bookmarked": treated as synced, stays bookmarked',
      () async {
    final log = <String>[];
    final p = BookmarkProvider();
    final failure = await withServer(
      () => p.toggleBookmark(Content(id: 7, title: 'Dawn')),
      (r) => r.url.path.endsWith('/bookmarks/add')
          ? json(409, {'isSuccess': false, 'message': 'Already bookmarked'})
          : json(200, {'success': true, 'data': {'isBookmarked': true}}),
      log,
    );
    expect(failure, isNull);
    expect(p.isBookmarkedLocally(7), isTrue);
    expect(log, ['POST /ott/bookmarks/add', 'GET /ott/bookmarks/status']);
  });

  test('409 + status "not bookmarked": a real failure, rolled back', () async {
    final log = <String>[];
    final p = BookmarkProvider();
    final failure = await withServer(
      () => p.toggleBookmark(Content(id: 8, title: 'Dusk')),
      (r) => r.url.path.endsWith('/bookmarks/add')
          ? json(409, {'isSuccess': false, 'message': 'Conflict'})
          : json(200, {'success': true, 'data': {'isBookmarked': false}}),
      log,
    );
    expect(failure, isNotNull);
    expect(failure!.statusCode, 409);
    expect(p.isBookmarkedLocally(8), isFalse);
  });

  test('a second press while syncing sends no second request', () async {
    final log = <String>[];
    final gate = Completer<void>();
    final p = BookmarkProvider();
    await withServer(() async {
      final first = p.toggleBookmark(Content(id: 9, title: 'Noon'));
      final second = p.toggleBookmark(Content(id: 9, title: 'Noon'));
      gate.complete();
      await Future.wait([first, second]);
    }, (r) async {
      await gate.future;
      return json(200, {'isSuccess': true});
    }, log);
    expect(log.where((l) => l.contains('/bookmarks/')).length, 1);
    expect(p.isBookmarkedLocally(9), isTrue);
  });
}
