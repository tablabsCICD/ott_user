// iOS shared content links: URL generation, Universal Link (AASA) coverage,
// pending-link lifetime and the "open only on top of the main shell" rule.
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ott/app/core/constant/prefrense_constant.dart';
import 'package:ott/app/core/services/DeepLinkService.dart';
import 'package:ott/app/route/navigation_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _contentTypes = <DeepLinkContentType>[
  DeepLinkContentType.movie,
  DeepLinkContentType.shortFilm,
  DeepLinkContentType.series,
  DeepLinkContentType.miniSeries,
  DeepLinkContentType.short,
];

Map<String, dynamic> _aasa() => jsonDecode(
      File('web/.well-known/apple-app-site-association').readAsStringSync(),
    ) as Map<String, dynamic>;

/// AASA component matching for the patterns used here ('*' wildcard only).
bool _covered(String path, List<String> patterns) => patterns.any((p) {
      final re = RegExp(
        '^${RegExp.escape(p).replaceAll(r'\*', '.*')}\$',
      );
      return re.hasMatch(path);
    });

void main() {
  final service = DeepLinkService.instance;

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    service.resetForTest();
  });

  group('shared content URLs', () {
    for (final type in _contentTypes) {
      for (final host in <String>['filmytell.com', 'filmytell.in']) {
        test('${type.name} link on $host opens the same content', () {
          final link = service.buildAppLink(type: type, id: 37, customHost: host);
          expect(link.scheme, 'https');
          expect(link.host, host);
          final target = service.parseTarget(link);
          expect(target?.type, type);
          expect(target?.id, 37);
        });
      }
    }

    test('canonical share URLs use the filmytell.com domain', () {
      expect(
        service.buildAppLink(type: DeepLinkContentType.movie, id: 37).toString(),
        'https://filmytell.com/movie/37',
      );
      expect(
        service
            .buildAppLink(type: DeepLinkContentType.miniSeries, id: 5)
            .toString(),
        'https://filmytell.com/miniseries/5',
      );
    });

    test('links from other domains or without a valid id are ignored', () {
      expect(service.parseTarget(Uri.parse('https://evil.example/movie/37')),
          isNull);
      expect(
          service.parseTarget(Uri.parse('https://filmytell.com.evil.example/movie/37')),
          isNull);
      expect(service.parseTarget(Uri.parse('https://filmytell.com/movie/abc')),
          isNull);
      expect(service.parseTarget(Uri.parse('https://filmytell.com/movie/0')),
          isNull);
      expect(service.parseTarget(Uri.parse('https://filmytell.com/admin/37')),
          isNull);
    });
  });

  group('apple-app-site-association (repository copy)', () {
    test('names the signed app: <Team ID>.<bundle id> from the Xcode project',
        () {
      final pbx =
          File('ios/Runner.xcodeproj/project.pbxproj').readAsStringSync();
      final team =
          RegExp(r'DEVELOPMENT_TEAM = (\w+);').firstMatch(pbx)!.group(1);
      final details =
          (_aasa()['applinks'] as Map)['details'] as List<dynamic>;
      final ids = details
          .map((d) => (d as Map)['appID'] ?? (d['appIDs'] as List).first)
          .toSet();
      expect(ids, <String>{'$team.com.filmytell.ott'});
      // The App Store app id (6783863260) is not a Team ID.
      expect(ids.single.startsWith('6783863260.'), isFalse);
    });

    test('covers every shared content path; gift links stay on the web', () {
      final details =
          (_aasa()['applinks'] as Map)['details'] as List<dynamic>;
      final components = ((details.single as Map)['components'] as List)
          .map((c) => (c as Map)['/'] as String)
          .toList();
      for (final type in _contentTypes) {
        final path = service.buildAppLink(type: type, id: 37).path;
        expect(_covered(path, components), isTrue, reason: path);
      }
      expect(_covered('/register', components), isTrue);
      expect(_covered('/gift/GF00233665671E55', components), isFalse);
      expect(_covered('/privacy-policy.html', components), isFalse);
      expect(_covered('/account-delete.html', components), isFalse);
    });

    test('both served copies are identical', () {
      expect(
        File('web/apple-app-site-association').readAsStringSync(),
        File('web/.well-known/apple-app-site-association').readAsStringSync(),
      );
    });
  });

  group('pending shared link', () {
    const target = DeepLinkTarget(type: DeepLinkContentType.movie, id: 37);

    test('survives a restart (persisted with its received time)', () async {
      await service.savePendingDeepLinkTarget(target);
      service.resetForTest();
      expect(await service.getPendingDeepLinkTarget(), target);
      final prefs = await SharedPreferences.getInstance();
      final raw = jsonDecode(
        prefs.getString(SharedPreferencesConstant.pendingDeepLinkUri)!,
      ) as Map<String, dynamic>;
      expect(raw['receivedAt'], isA<int>());
    });

    test('a link older than 7 days is dropped, not reopened', () async {
      final old = DateTime.now()
          .subtract(const Duration(days: 8))
          .millisecondsSinceEpoch;
      SharedPreferences.setMockInitialValues(<String, Object>{
        SharedPreferencesConstant.pendingDeepLinkUri:
            jsonEncode(<String, dynamic>{...target.toJson(), 'receivedAt': old}),
      });
      expect(await service.getPendingDeepLinkTarget(), isNull);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString(SharedPreferencesConstant.pendingDeepLinkUri),
          isNull);
    });

    test('a link saved by an earlier app version (no time) is kept', () async {
      SharedPreferences.setMockInitialValues(<String, Object>{
        SharedPreferencesConstant.pendingDeepLinkUri:
            jsonEncode(target.toJson()),
      });
      expect(await service.getPendingDeepLinkTarget(), target);
    });
  });

  group('iOS: content opens only on top of the main shell', () {
    testWidgets('a link received on the splash is queued, not pushed',
        (tester) async {
      SharedPreferences.setMockInitialValues(<String, Object>{
        SharedPreferencesConstant.isUserLoggedIn: true,
      });
      final pushes = <Route<dynamic>>[];
      await tester.pumpWidget(MaterialApp(
        navigatorKey: navigatorKey,
        navigatorObservers: <NavigatorObserver>[_Observer(pushes)],
        home: const Text('splash'),
      ));
      pushes.clear();

      await tester.runAsync(() => service.handleUri(
            Uri.parse('https://filmytell.com/movie/37'),
            source: 'uri_stream',
          ));
      await tester.pump();

      expect(pushes, isEmpty);
      expect(find.text('splash'), findsOneWidget);
      expect(service.pendingTarget,
          const DeepLinkTarget(type: DeepLinkContentType.movie, id: 37));
      final saved =
          await tester.runAsync(() => service.getPendingDeepLinkTarget());
      expect(saved?.id, 37);
    }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));

    testWidgets('a logged-out link is kept for after login and OTP',
        (tester) async {
      SharedPreferences.setMockInitialValues(<String, Object>{
        SharedPreferencesConstant.isUserLoggedIn: false,
      });
      final pushes = <Route<dynamic>>[];
      await tester.pumpWidget(MaterialApp(
        navigatorKey: navigatorKey,
        navigatorObservers: <NavigatorObserver>[_Observer(pushes)],
        home: const Text('login'),
      ));
      pushes.clear();
      service.attachNavigationShell();

      await tester.runAsync(() => service.handleUri(
            Uri.parse('https://filmytell.com/series/9'),
            source: 'uri_stream',
          ));
      await tester.runAsync(() => service.consumePendingNavigation());
      await tester.pump();

      expect(pushes, isEmpty);
      final saved =
          await tester.runAsync(() => service.getPendingDeepLinkTarget());
      expect(saved,
          const DeepLinkTarget(type: DeepLinkContentType.series, id: 9));
    }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));

    test('shell attach / detach is counted', () {
      expect(service.isNavigationShellReady, isFalse);
      service
        ..attachNavigationShell()
        ..attachNavigationShell()
        ..detachNavigationShell();
      expect(service.isNavigationShellReady, isTrue);
      service
        ..detachNavigationShell()
        ..detachNavigationShell();
      expect(service.isNavigationShellReady, isFalse);
    });
  });
}

class _Observer extends NavigatorObserver {
  _Observer(this.pushes);
  final List<Route<dynamic>> pushes;

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) =>
      pushes.add(route);
}
