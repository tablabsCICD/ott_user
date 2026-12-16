// Android TV Movie Detail page: below the poster hero the page follows the
// theme, so its text must be dark on the light theme and stay white on the
// dark theme. (The hero keeps white text: it sits on a dark poster overlay.)
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ott/app/flavor/app_flavor.dart';
import 'package:ott/app/pages/movie%20details%20page/MovieDetailsPage.dart';
import 'package:ott/app/provider/bookmarkProvider.dart';
import 'package:ott/app/provider/dashboardProvider.dart';
import 'package:ott/app/provider/offline_download_provider.dart';
import 'package:ott/app/provider/playMediaProvider.dart';
import 'package:ott/app/provider/themeProvider.dart';
import 'package:ott/app/provider/videoProvider.dart';
import 'package:ott/data/models/content.dart';
import 'package:ott/data/models/response/getRatingsAndReview.dart';
import 'package:ott/data/models/response/get_dashboard_data.dart';
import 'package:ott/data/themes/custom_theme.dart';
import 'package:ott/l10n/app_localizations.dart';
import 'package:provider/provider.dart';

class _Dashboard extends DashboardProvider {
  _Dashboard(this._content);
  final Content _content;
  @override
  Content get content => _content;
  @override
  Future<Content?> getContentById(int id) async => _content;
  @override
  Future<void> getCastByContentId(int id) async {}
  // One row so the "more like this" rails render.
  @override
  List<DashboardData> get dashboardData => [
        DashboardData(category: 'Trending', movies: [
          Content(id: 201, title: 'Second Film', type: 'MOVIE', ageRating: 'U'),
          Content(id: 202, title: 'Third Film', type: 'MOVIE', ageRating: 'A'),
        ]),
      ];
  @override
  Future<void> getContinueWatchedMovieList(String type,
      {bool forceRefresh = false}) async {}
}

class _Video extends VideoProvider {
  @override
  List<Review> get reviewList =>
      [Review(reviewId: 1, username: 'Priya', rating: 4, comment: 'Lovely')];
  @override
  Future<Map<String, Object>> getRatingReview(int movieId) async =>
      <String, Object>{'success': true, 'data': []};
}

class _Offline extends OfflineDownloadProvider {
  @override
  Future<void> refreshStatus(Content content) async {}
}

class _Bookmarks extends BookmarkProvider {
  @override
  Future<void> getUserBookmarks() async {}
}

void main() {
  late FlavorConfig previous;
  setUp(() {
    previous = FlavorConfig.current;
    FlavorConfig.current = const FlavorConfig.forFlavor(FilmytellFlavor.tv);
  });
  tearDown(() => FlavorConfig.current = previous);

  Future<void> pumpPage(WidgetTester tester, {required bool dark}) async {
    tester.view.physicalSize = const Size(1920, 1080);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    // Layout is not under test here (the test font is wider than the app's).
    final previousOnError = FlutterError.onError;
    FlutterError.onError = (d) {
      if (d.exceptionAsString().contains('overflowed')) return;
      previousOnError?.call(d);
    };
    addTearDown(() => FlutterError.onError = previousOnError);

    final content = Content(
      id: 101,
      title: 'Cinematic Movie',
      description: 'A story.',
      type: 'MOVIE',
      ratings: 4.2,
      ageRating: 'U/A',
      genreList: const ['Drama'],
      castList: const ['Asha'],
      directorList: const ['Ravi'],
      runtime: 120,
      price: 49,
    );
    await tester.pumpWidget(MultiProvider(
      providers: [
        ChangeNotifierProvider<DashboardProvider>.value(
            value: _Dashboard(content)),
        ChangeNotifierProvider<VideoProvider>(create: (_) => _Video()),
        ChangeNotifierProvider<OfflineDownloadProvider>(
            create: (_) => _Offline()),
        ChangeNotifierProvider<BookmarkProvider>(create: (_) => _Bookmarks()),
        ChangeNotifierProvider<ThemeProvider>(
            create: (_) => ThemeProvider(isDark: dark)),
        ChangeNotifierProvider<PlayMediaProvider>(
            create: (_) => PlayMediaProvider()),
      ],
      child: MaterialApp(
        theme: dark ? AppTheme.darkTheme : AppTheme.lightTheme,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: const MovieDetailsPage(movieId: 101),
      ),
    ));
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 200));
    }
  }


  /// Visible page texts (not on a button / chip with its own background).
  List<(String, Color)> pageTexts(WidgetTester tester) {
    final screen = tester.view.physicalSize / tester.view.devicePixelRatio;
    final out = <(String, Color)>[];
    for (final element in find.byType(RichText).evaluate()) {
      final inButton = element.findAncestorWidgetOfExactType<ElevatedButton>() !=
              null ||
          element.findAncestorWidgetOfExactType<TextButton>() != null ||
          element.findAncestorWidgetOfExactType<FilledButton>() != null;
      // Icons (rating stars) and avatar initials have their own colours.
      final ownColour = element.findAncestorWidgetOfExactType<Icon>() != null ||
          element.findAncestorWidgetOfExactType<CircleAvatar>() != null;
      if (inButton || ownColour) continue;
      final box = element.renderObject! as RenderParagraph;
      if (!box.hasSize || box.size.isEmpty) continue;
      final rect = box.localToGlobal(Offset.zero) & box.size;
      if (rect.top < 0 || rect.bottom > screen.height) continue;
      final text = box.text.toPlainText().trim();
      final color = box.text.style?.color;
      // Single letters are avatar initials (drawn on their own colour).
      if (text.length <= 1 || color == null || color.a < 0.3) continue;
      out.add((text, color));
    }
    return out;
  }

  /// Scrolls below the poster hero one screen at a time and collects the
  /// visible page texts at every step.
  Future<List<(String, Color)>> collectBelowHero(WidgetTester tester) async {
    final screenHeight =
        tester.view.physicalSize.height / tester.view.devicePixelRatio;
    final scroll = find.byType(CustomScrollView).first;
    final seen = <String, (String, Color)>{};
    for (var step = 0; step < 6; step++) {
      await tester.drag(scroll, Offset(0, -screenHeight * 0.9));
      for (var i = 0; i < 3; i++) {
        await tester.pump(const Duration(milliseconds: 200));
      }
      for (final t in pageTexts(tester)) {
        seen['${t.$1}|${t.$2}'] = t;
      }
    }
    return seen.values.toList();
  }

  bool isWhitish(Color c) => c.r > 0.9 && c.g > 0.9 && c.b > 0.9;

  testWidgets('light theme: page texts below the hero are dark',
      (tester) async {
    await pumpPage(tester, dark: false);
    final texts = await collectBelowHero(tester);
    expect(texts, isNotEmpty);
    final white = texts.where((t) => isWhitish(t.$2)).map((t) => t.$1).toList();
    expect(white, isEmpty, reason: 'white text on the light page: $white');
    // The sections fixed for the light theme are really checked.
    expect(texts.map((t) => t.$1), contains('Second Film'));
  });

  testWidgets('dark theme: page texts below the hero stay white',
      (tester) async {
    await pumpPage(tester, dark: true);
    final texts = await collectBelowHero(tester);
    expect(texts, isNotEmpty);
    final notWhite =
        texts.where((t) => !isWhitish(t.$2)).map((t) => t.$1).toList();
    expect(notWhite, isEmpty, reason: 'dark-theme texts changed: $notWhite');
  });
}
