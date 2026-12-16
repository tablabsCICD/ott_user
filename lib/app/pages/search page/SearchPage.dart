import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:ott/app/core/constant/api_constant.dart';
import 'package:ott/app/core/network/api_helper.dart';
import 'package:ott/app/core/utils/content_type.dart';
import 'package:ott/app/core/utils/release_date_formatter.dart';
import 'package:ott/app/pages/movie%20details%20page/MovieDetailsPage.dart';
import 'package:ott/app/pages/series%20details%20page/seriesdetailspage.dart';
import 'package:ott/app/provider/themeProvider.dart';
import 'package:ott/app/provider/videoProvider.dart';
import 'package:ott/app/widgets/api_error_view.dart';
import 'package:ott/app/widgets/ott_tv_focus.dart';
import 'package:ott/app/widgets/customtextfield.dart';
import 'package:ott/app/widgets/filmytell_poster_image.dart';
import 'package:ott/app/widgets/responsive_poster_image.dart';
import 'package:ott/app/widgets/shimmer%20loader/search_shimmer.dart';
import 'package:ott/app/widgets/tv/tv_design.dart';
import 'package:ott/data/models/cast_member.dart';
import 'package:ott/data/models/content.dart';
import 'package:ott/data/repositories/demo.dart';
import 'package:ott/device/utils/ResponsiveWidget.dart';
import 'package:ott/l10n/app_localizations.dart';
import 'package:provider/provider.dart';
import 'package:ott/app/widgets/filmytell_app_bar.dart';

class SearchPage extends StatefulWidget {
  const SearchPage({super.key});

  @override
  _SearchPageState createState() => _SearchPageState();
}

class _SearchPageState extends State<SearchPage> {
  bool isLoading = true;
  final FocusNode _searchFocusNode = FocusNode(debugLabel: 'search-field');
  final FocusNode _tvFilterFocusNode = FocusNode(debugLabel: 'search-filter');

  static const List<String> _genres = <String>[
    'Action',
    'Drama',
    'Comedy',
    'Thriller',
    'Horror',
    'Romance',
    'Sci-Fi',
    'Fantasy',
    'Mystery',
    'Documentary',
    'Animation',
    'Adventure',
    'Musical',
    'Historical',
    'Crime',
  ];

  @override
  void initState() {
    super.initState();
    Future.delayed(const Duration(milliseconds: 500), () async {
      if (!mounted) return;
      try {
        // Keep the shimmer until the first response (or failure) arrives so
        // "No content found" never shows before the search has run.
        await Provider.of<VideoProvider>(context, listen: false)
            .searchContent();
      } finally {
        if (mounted) {
          setState(() {
            isLoading = false;
          });
        }
      }
    });
  }

  Set<String> get _languages {
    final movies = featuredContent["movies"] as List<dynamic>? ?? [];
    return {
      for (final movie in movies)
        if (movie is Map && movie['language'] != null)
          movie['language'].toString()
    };
  }

  bool _hasActiveFilter(VideoProvider provider) =>
      provider.selectedGenre != null ||
      provider.selectedLanguage != null ||
      provider.selectedRating != null;

  @override
  void dispose() {
    _searchFocusNode.dispose();
    _tvFilterFocusNode.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final themeProvider = Provider.of<ThemeProvider>(context, listen: true);
    final theme = themeProvider.getTheme;
    final lang = AppLocalizations.of(context)!;
    final isDesktop = ResponsiveWidget.isDesktop(context);
    final genreSet = _genres.toSet();
    final languageSet = _languages;

    return Consumer<VideoProvider>(
      builder: (context, provider, child) {
        if (ResponsiveWidget.isAndroidTv(context)) {
          return _buildAndroidTv(
            context,
            provider,
            genreSet,
            languageSet,
            theme,
            lang,
          );
        }
        final results = provider.filteredContentList;

        // Tablets/TV-sized screens use the remote-friendly filter dialog;
        // phones use the bottom sheet.
        void openFilters() => ResponsiveWidget.isTabletOrTv(context)
            ? _showTvFilterDialog(
                context,
                provider,
                genreSet,
                languageSet,
                theme,
                lang,
              )
            : _openFilters(context, provider);

        return Scaffold(
          backgroundColor: theme.scaffoldBackgroundColor,
          appBar: AppBar(
            automaticallyImplyLeading:
                !(kIsWeb || ResponsiveWidget.isTv(context)),
            toolbarHeight: FilmytellAppBarMetrics.main,
            titleSpacing: 12,
            backgroundColor:
                isDesktop ? theme.scaffoldBackgroundColor : theme.primaryColor,
            foregroundColor: isDesktop ? theme.canvasColor : Colors.white,
            forceMaterialTransparency: isDesktop,
            title: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 640),
                child: Row(
                  children: [
                    Expanded(
                      child: _SearchField(
                        controller: provider.searchContentController,
                        hintText: lang.searchContent,
                        focusNode: _searchFocusNode,
                        autofocus: ResponsiveWidget.isTv(context),
                        onSubmitted: (_) => provider.searchContent(),
                      ),
                    ),
                    const SizedBox(width: 8),
                    _FilterButton(
                      tooltip: lang.filter,
                      active: _hasActiveFilter(provider),
                      onPressed: openFilters,
                    ),
                  ],
                ),
              ),
            ),
          ),
          body: _buildBody(context, theme, lang, provider, results),
        );
      },
    );
  }

  Widget _buildBody(
    BuildContext context,
    ThemeData theme,
    AppLocalizations lang,
    VideoProvider provider,
    List<Content> results,
  ) {
    final failure = provider.searchError;
    if (results.isEmpty) {
      if (isLoading || provider.isSearching) return const SearchShimmer();
      if (failure != null) {
        return ApiErrorView(failure: failure, onRetry: provider.retrySearch);
      }
      // Empty state only after a request completed successfully.
      if (!provider.hasSearchResult) return const SearchShimmer();
      final emptyState = _SearchEmptyState(
        title: lang.noContentFound,
        subtitle: lang.searchNoResultsHint,
      );
      if (ResponsiveWidget.isMobile(context)) return emptyState;
      // Tablet/TV: suggestion chips stay reachable above the empty state.
      return CustomScrollView(
        slivers: [
          _buildSearchSuggestionsSliver(
            context,
            provider,
            _genres.toSet(),
            _languages,
          ),
          SliverFillRemaining(hasScrollBody: false, child: emptyState),
        ],
      );
    }
    if (isLoading) return const SearchShimmer();
    final resultsView =
        _buildResults(context, theme, lang, provider, results);
    if (failure == null) return resultsView;
    // A failed refresh keeps the previous results with a retry row.
    return Column(
      children: [
        ApiErrorView(
          failure: failure,
          onRetry: provider.retrySearch,
          compact: true,
        ),
        Expanded(child: resultsView),
      ],
    );
  }

  Widget _buildResults(
    BuildContext context,
    ThemeData theme,
    AppLocalizations lang,
    VideoProvider provider,
    List<Content> results,
  ) {
    final isMobile = ResponsiveWidget.isMobile(context);
    final header = Padding(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
      child: Row(
        children: [
          Expanded(
            child: Text(
              lang.searchResultsCount(results.length),
              style: TextStyle(
                fontSize: 15,
                fontWeight: FontWeight.w700,
                color: theme.canvasColor,
              ),
            ),
          ),
          Icon(Icons.swap_vert_rounded,
              size: 16, color: theme.canvasColor.withValues(alpha: 0.6)),
          const SizedBox(width: 4),
          Text(
            lang.newestFirst,
            style: TextStyle(
              fontSize: 12,
              color: theme.canvasColor.withValues(alpha: 0.6),
            ),
          ),
        ],
      ),
    );

    return CustomScrollView(
      slivers: [
        // Tablet/TV: quick genre/language/title suggestion chips.
        if (!isMobile)
          _buildSearchSuggestionsSliver(
            context,
            provider,
            _genres.toSet(),
            _languages,
          ),
        SliverToBoxAdapter(child: header),
        SliverPadding(
          padding: const EdgeInsets.fromLTRB(12, 0, 12, 24),
          sliver: isMobile
              ? SliverList.separated(
                  itemCount: results.length,
                  separatorBuilder: (_, __) => const SizedBox(height: 10),
                  itemBuilder: (context, index) => SizedBox(
                    height: SearchMovieCard.cardHeight,
                    child: SearchMovieCard(movie: results[index]),
                  ),
                )
              : SliverGrid(
                  delegate: SliverChildBuilderDelegate(
                    (context, index) => SearchMovieCard(movie: results[index]),
                    childCount: results.length,
                  ),
                  gridDelegate: SliverGridDelegateWithMaxCrossAxisExtent(
                    maxCrossAxisExtent:
                        ResponsiveWidget.isDesktop(context) ? 560 : 520,
                    mainAxisExtent: SearchMovieCard.cardHeight,
                    mainAxisSpacing: 12,
                    crossAxisSpacing: 12,
                  ),
                ),
        ),
      ],
    );
  }


  Future<void> _openFilters(BuildContext context, VideoProvider provider) {
    final lang = AppLocalizations.of(context)!;
    final theme = Theme.of(context);
    final languages = _languages;

    return showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: theme.cardColor,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (sheetContext) {
        return StatefulBuilder(
          builder: (sheetContext, setSheetState) {
            Widget label(String text) => Padding(
                  padding: const EdgeInsets.only(top: 14, bottom: 6),
                  child: Text(
                    text,
                    style: TextStyle(
                      fontWeight: FontWeight.w600,
                      color: theme.canvasColor,
                    ),
                  ),
                );

            InputDecoration fieldDecoration(String hint) => InputDecoration(
                  hintText: hint,
                  isDense: true,
                  filled: true,
                  fillColor: theme.scaffoldBackgroundColor,
                  contentPadding:
                      const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(12),
                    borderSide: BorderSide(color: theme.dividerColor),
                  ),
                  enabledBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(12),
                    borderSide: BorderSide(
                        color: theme.dividerColor.withValues(alpha: 0.4)),
                  ),
                );

            return SafeArea(
              child: Padding(
                padding: EdgeInsets.fromLTRB(
                  20,
                  12,
                  20,
                  20 + MediaQuery.viewInsetsOf(sheetContext).bottom,
                ),
                child: Center(
                  heightFactor: 1,
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 520),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Center(
                          child: Container(
                            width: 40,
                            height: 4,
                            decoration: BoxDecoration(
                              color: theme.dividerColor,
                              borderRadius: BorderRadius.circular(2),
                            ),
                          ),
                        ),
                        const SizedBox(height: 14),
                        Text(
                          lang.filterOptions,
                          style: TextStyle(
                            fontSize: 18,
                            fontWeight: FontWeight.w700,
                            color: theme.primaryColor,
                          ),
                        ),
                        label(lang.genre),
                        DropdownButtonFormField<String>(
                          initialValue: provider.selectedGenre,
                          isExpanded: true,
                          dropdownColor: theme.cardColor,
                          decoration: fieldDecoration(lang.selectGenre),
                          items: _genres
                              .map((genre) => DropdownMenuItem<String>(
                                    value: genre,
                                    child: Text(_genreLabel(lang, genre)),
                                  ))
                              .toList(),
                          onChanged: (value) {
                            setSheetState(() => provider.selectedGenre = value);
                            provider.applyFilter(
                              value,
                              provider.selectedLanguage,
                              provider.selectedRating,
                            );
                          },
                        ),
                        label(lang.language),
                        DropdownButtonFormField<String>(
                          initialValue: provider.selectedLanguage,
                          isExpanded: true,
                          dropdownColor: theme.cardColor,
                          decoration: fieldDecoration(lang.selectLanguage),
                          items: languages
                              .map((language) => DropdownMenuItem<String>(
                                    value: language,
                                    child: Text(language),
                                  ))
                              .toList(),
                          onChanged: (value) {
                            setSheetState(
                                () => provider.selectedLanguage = value);
                            provider.applyFilter(
                              provider.selectedGenre,
                              value,
                              provider.selectedRating,
                            );
                          },
                        ),
                        label(lang.minimumRating),
                        DropdownButtonFormField<double>(
                          initialValue: provider.selectedRating,
                          isExpanded: true,
                          dropdownColor: theme.cardColor,
                          decoration: fieldDecoration(lang.selectRating),
                          items: const [3.0, 4.0, 4.5, 5.0]
                              .map((rating) => DropdownMenuItem<double>(
                                    value: rating,
                                    child: Text("$rating+"),
                                  ))
                              .toList(),
                          onChanged: (value) {
                            setSheetState(
                                () => provider.selectedRating = value);
                            provider.applyFilter(
                              provider.selectedGenre,
                              provider.selectedLanguage,
                              value,
                            );
                          },
                        ),
                        const SizedBox(height: 20),
                        Row(
                          children: [
                            Expanded(
                              child: OutlinedButton(
                                style: OutlinedButton.styleFrom(
                                  minimumSize: const Size.fromHeight(46),
                                  side: BorderSide(color: theme.primaryColor),
                                  shape: RoundedRectangleBorder(
                                    borderRadius: BorderRadius.circular(12),
                                  ),
                                ),
                                onPressed: () {
                                  provider.clearFilters();
                                  Navigator.pop(sheetContext);
                                },
                                child: Text(
                                  lang.clearFilter,
                                  style: TextStyle(color: theme.primaryColor),
                                ),
                              ),
                            ),
                            const SizedBox(width: 12),
                            Expanded(
                              child: ElevatedButton(
                                style: ElevatedButton.styleFrom(
                                  minimumSize: const Size.fromHeight(46),
                                  backgroundColor: theme.primaryColor,
                                  foregroundColor: Colors.white,
                                  shape: RoundedRectangleBorder(
                                    borderRadius: BorderRadius.circular(12),
                                  ),
                                ),
                                onPressed: () => Navigator.pop(sheetContext),
                                child: Text(lang.done),
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            );
          },
        );
      },
    );
  }

  Widget _buildSearchSuggestionsSliver(
    BuildContext context,
    VideoProvider provider,
    Set<String> genres,
    Set<String> languages,
  ) {
    final query = provider.searchContentController.text.trim().toLowerCase();
    final suggestions = query.isEmpty
        ? <String>[
            ...genres.take(8),
            ...languages.take(4),
          ]
        : provider.filteredContentList
            .map((item) => item.title?.trim() ?? '')
            .where((title) => title.isNotEmpty)
            .take(12)
            .toList();

    if (suggestions.isEmpty) return const SliverToBoxAdapter();

    final theme = Theme.of(context);
    // Android TV: compact pill row aligned to the page gutter.
    final isAndroidTv = ResponsiveWidget.isAndroidTv(context);
    return SliverToBoxAdapter(
      child: SizedBox(
        height: isAndroidTv ? 44 : 58,
        child: ListView.separated(
          padding: isAndroidTv
              ? const EdgeInsets.symmetric(
                  horizontal: TvDesign.pageGutter,
                  vertical: 8,
                )
              : const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
          scrollDirection: Axis.horizontal,
          itemCount: suggestions.length,
          separatorBuilder: (_, __) => SizedBox(width: isAndroidTv ? 8 : 10),
          itemBuilder: (context, index) {
            final suggestion = suggestions[index];
            if (isAndroidTv) {
              return OttTvFocus(
                borderRadius: 14,
                scale: 1.05,
                semanticLabel: suggestion,
                onTap: () => _applySuggestion(provider, suggestion),
                child: Container(
                  alignment: Alignment.center,
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  decoration: BoxDecoration(
                    color: theme.cardColor,
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(
                      color: theme.canvasColor.withValues(alpha: 0.10),
                    ),
                  ),
                  child: Text(
                    suggestion,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: theme.canvasColor,
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              );
            }
            return OttTvFocus(
              borderRadius: 18,
              scale: 1.06,
              semanticLabel: suggestion,
              onTap: () => _applySuggestion(provider, suggestion),
              child: Chip(
                backgroundColor: theme.cardColor,
                side: BorderSide(color: theme.primaryColor.withOpacity(0.45)),
                label: Text(
                  suggestion,
                  style: TextStyle(
                    color: theme.canvasColor,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            );
          },
        ),
      ),
    );
  }

  /// Puts a suggestion in the search box and runs the search (shared by the
  /// mobile/tablet chips and the Android TV pills).
  void _applySuggestion(VideoProvider provider, String suggestion) {
    provider.searchContentController.text = suggestion;
    provider.searchContentController.selection =
        TextSelection.collapsed(offset: suggestion.length);
    provider.searchContent();
  }

  // ===========================================================================
  // ANDROID TV LAYOUT
  // ===========================================================================

  /// Android TV: fixed header (title, search box, filter) above a scrolling
  /// area with the suggestion pills and a two-column grid of result cards.
  /// Uses the same controller, search, filter dialog and cards as the other
  /// layouts — only the presentation differs.
  Widget _buildAndroidTv(
    BuildContext context,
    VideoProvider provider,
    Set<String> genreSet,
    Set<String> languageSet,
    ThemeData theme,
    AppLocalizations lang,
  ) {
    final results = provider.filteredContentList;
    final failure = provider.searchError;
    // Shimmer until the first search answers (or fails), so "No content
    // found" never shows before the search has run.
    final showShimmer = isLoading ||
        (results.isEmpty &&
            failure == null &&
            (provider.isSearching || !provider.hasSearchResult));

    return Scaffold(
      backgroundColor: theme.scaffoldBackgroundColor,
      body: SafeArea(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(
                TvDesign.pageGutter,
                12,
                TvDesign.pageGutter,
                0,
              ),
              child: _buildTvHeader(
                context,
                provider,
                genreSet,
                languageSet,
                theme,
                lang,
              ),
            ),
            Expanded(
              child: showShimmer
                  ? const SearchShimmer()
                  : CustomScrollView(
                      slivers: [
                        _buildSearchSuggestionsSliver(
                          context,
                          provider,
                          genreSet,
                          languageSet,
                        ),
                        // A failed search: retry (OK on the focused button).
                        // With earlier results it is a compact row above
                        // them.
                        if (failure != null && results.isEmpty)
                          SliverFillRemaining(
                            hasScrollBody: false,
                            child: ApiErrorView(
                              failure: failure,
                              onRetry: provider.retrySearch,
                            ),
                          )
                        else if (failure != null)
                          SliverToBoxAdapter(
                            child: Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: TvDesign.pageGutter,
                              ),
                              child: ApiErrorView(
                                failure: failure,
                                onRetry: provider.retrySearch,
                                compact: true,
                              ),
                            ),
                          ),
                        if (failure == null && results.isEmpty)
                          SliverFillRemaining(
                            hasScrollBody: false,
                            child: Center(
                              child: Text(
                                lang.noContentFound,
                                style: TextStyle(
                                  color: theme.canvasColor
                                      .withValues(alpha: 0.7),
                                  fontSize: 13,
                                  fontWeight: FontWeight.w500,
                                ),
                              ),
                            ),
                          )
                        else if (results.isNotEmpty)
                          SliverPadding(
                            padding: const EdgeInsets.fromLTRB(
                              TvDesign.pageGutter,
                              8,
                              TvDesign.pageGutter,
                              TvDesign.pageGutter,
                            ),
                            // Compact 16:9 landscape tiles, four per row
                            // (aligned columns, so Down lands in the next
                            // row).
                            sliver: SliverLayoutBuilder(
                              builder: (context, constraints) {
                                const columns = 4;
                                const gap = 12.0;
                                final tileWidth = (constraints.crossAxisExtent -
                                        gap * (columns - 1)) /
                                    columns;
                                return SliverGrid(
                                  delegate: SliverChildBuilderDelegate(
                                    (context, index) =>
                                        SearchMovieCard(movie: results[index]),
                                    childCount: results.length,
                                  ),
                                  gridDelegate:
                                      SliverGridDelegateWithFixedCrossAxisCount(
                                    crossAxisCount: columns,
                                    mainAxisSpacing: gap + 4,
                                    crossAxisSpacing: gap,
                                    mainAxisExtent:
                                        tileWidth * 9 / 16 + _tvTileTextHeight,
                                  ),
                                );
                              },
                            ),
                          ),
                      ],
                    ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildTvHeader(
    BuildContext context,
    VideoProvider provider,
    Set<String> genreSet,
    Set<String> languageSet,
    ThemeData theme,
    AppLocalizations lang,
  ) {
    final activeFilters = [
      provider.selectedGenre,
      provider.selectedLanguage,
      provider.selectedRating,
    ].where((value) => value != null).length;

    void openFilters() => _showTvFilterDialog(
          context,
          provider,
          genreSet,
          languageSet,
          theme,
          lang,
        );

    final inputTheme = theme.copyWith(
      inputDecorationTheme: theme.inputDecorationTheme.copyWith(
        isDense: true,
        contentPadding:
            const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      ),
    );

    return Row(
      children: [
        Text(lang.search, style: TvDesign.pageTitle(theme)),
        const SizedBox(width: 20),
        Expanded(
          child: Align(
            alignment: Alignment.centerLeft,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 460),
              // Right at the end of the text moves on to Filter (a text
              // field otherwise keeps Left/Right for the caret).
              child: Focus(
                canRequestFocus: false,
                skipTraversal: true,
                onKeyEvent: (node, event) {
                  if (event is! KeyDownEvent ||
                      event.logicalKey != LogicalKeyboardKey.arrowRight ||
                      !_searchFocusNode.hasFocus) {
                    return KeyEventResult.ignored;
                  }
                  final value = provider.searchContentController.value;
                  final atEnd = !value.selection.isValid ||
                      (value.selection.isCollapsed &&
                          value.selection.baseOffset >= value.text.length);
                  if (!atEnd) return KeyEventResult.ignored;
                  _tvFilterFocusNode.requestFocus();
                  return KeyEventResult.handled;
                },
                child: Theme(
                  data: inputTheme,
                  child: CustomTextField(
                    controller: provider.searchContentController,
                    focusNode: _searchFocusNode,
                    autofocus: true,
                    hintText: lang.searchContent,
                    prefixIcon: const Icon(Icons.search, size: 18),
                    textInputType: TextInputType.text,
                    textInputAction: TextInputAction.search,
                    onFieldSubmitted: (_) => provider.searchContent(),
                  ),
                ),
              ),
            ),
          ),
        ),
        const SizedBox(width: 12),
        OttTvFocus(
          focusNode: _tvFilterFocusNode,
          borderRadius: 18,
          scale: 1.05,
          semanticLabel: lang.filter,
          onTap: openFilters,
          child: Container(
            height: 34,
            padding: const EdgeInsets.symmetric(horizontal: 14),
            decoration: BoxDecoration(
              color: activeFilters > 0 ? theme.primaryColor : theme.cardColor,
              borderRadius: BorderRadius.circular(18),
              border: Border.all(
                color: theme.canvasColor.withValues(alpha: 0.06),
              ),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  Icons.filter_list,
                  size: 16,
                  color: activeFilters > 0 ? Colors.white : theme.canvasColor,
                ),
                const SizedBox(width: 6),
                Text(
                  activeFilters > 0
                      ? '${lang.filter} ($activeFilters)'
                      : lang.filter,
                  style: TextStyle(
                    color:
                        activeFilters > 0 ? Colors.white : theme.canvasColor,
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  Future<void> _showTvFilterDialog(
    BuildContext context,
    VideoProvider provider,
    Set<String> genreSet,
    Set<String> languageSet,
    ThemeData selectedThemeData,
    AppLocalizations lang,
  ) async {
    await showDialog(
      context: context,
      builder: (dialogContext) {
        return StatefulBuilder(
          builder: (context, setDialogState) {
            return AlertDialog(
              backgroundColor: selectedThemeData.cardColor,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(16),
              ),
              title: Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text(
                    lang.filterOptions,
                    style: TextStyle(
                      fontWeight: FontWeight.bold,
                      color: selectedThemeData.primaryColor,
                    ),
                  ),
                  OttTvFocus(
                    borderRadius: 12,
                    scale: 1.05,
                    semanticLabel: MaterialLocalizations.of(context)
                        .closeButtonTooltip,
                    onTap: () => Navigator.pop(dialogContext),
                    child: IconButton(
                      icon: const Icon(Icons.close),
                      onPressed: () => Navigator.pop(dialogContext),
                    ),
                  ),
                ],
              ),
              content: SizedBox(
                width: 500,
                child: SingleChildScrollView(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        lang.genre,
                        style: const TextStyle(fontWeight: FontWeight.bold),
                      ),
                      const SizedBox(height: 8),
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: genreSet.map((genre) {
                          final isSelected = provider.selectedGenre == genre;
                          return OttTvFocus(
                            borderRadius: 16,
                            scale: 1.04,
                            semanticLabel: _genreLabel(lang, genre),
                            onTap: () {
                              setDialogState(() {
                                provider.selectedGenre =
                                    isSelected ? null : genre;
                              });
                              provider.applyFilter(
                                provider.selectedGenre,
                                provider.selectedLanguage,
                                provider.selectedRating,
                              );
                            },
                            child: FilterChip(
                              selected: isSelected,
                              label: Text(_genreLabel(lang, genre)),
                              selectedColor: selectedThemeData.primaryColor,
                              onSelected: (_) {
                                setDialogState(() {
                                  provider.selectedGenre =
                                      isSelected ? null : genre;
                                });
                                provider.applyFilter(
                                  provider.selectedGenre,
                                  provider.selectedLanguage,
                                  provider.selectedRating,
                                );
                              },
                            ),
                          );
                        }).toList(),
                      ),
                      const SizedBox(height: 16),
                      Text(
                        lang.language,
                        style: const TextStyle(fontWeight: FontWeight.bold),
                      ),
                      const SizedBox(height: 8),
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: languageSet.map((language) {
                          final isSelected =
                              provider.selectedLanguage == language;
                          return OttTvFocus(
                            borderRadius: 16,
                            scale: 1.04,
                            semanticLabel: language,
                            onTap: () {
                              setDialogState(() {
                                provider.selectedLanguage =
                                    isSelected ? null : language;
                              });
                              provider.applyFilter(
                                provider.selectedGenre,
                                provider.selectedLanguage,
                                provider.selectedRating,
                              );
                            },
                            child: FilterChip(
                              selected: isSelected,
                              label: Text(language),
                              selectedColor: selectedThemeData.primaryColor,
                              onSelected: (_) {
                                setDialogState(() {
                                  provider.selectedLanguage =
                                      isSelected ? null : language;
                                });
                                provider.applyFilter(
                                  provider.selectedGenre,
                                  provider.selectedLanguage,
                                  provider.selectedRating,
                                );
                              },
                            ),
                          );
                        }).toList(),
                      ),
                      const SizedBox(height: 16),
                      Text(
                        lang.minimumRating,
                        style: const TextStyle(fontWeight: FontWeight.bold),
                      ),
                      const SizedBox(height: 8),
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: [3.0, 4.0, 4.5, 5.0].map((rating) {
                          final isSelected =
                              provider.selectedRating == rating;
                          return OttTvFocus(
                            borderRadius: 16,
                            scale: 1.04,
                            semanticLabel: "$rating+ rating",
                            onTap: () {
                              setDialogState(() {
                                provider.selectedRating =
                                    isSelected ? null : rating;
                              });
                              provider.applyFilter(
                                provider.selectedGenre,
                                provider.selectedLanguage,
                                provider.selectedRating,
                              );
                            },
                            child: FilterChip(
                              selected: isSelected,
                              label: Text("$rating+"),
                              selectedColor: selectedThemeData.primaryColor,
                              onSelected: (_) {
                                setDialogState(() {
                                  provider.selectedRating =
                                      isSelected ? null : rating;
                                });
                                provider.applyFilter(
                                  provider.selectedGenre,
                                  provider.selectedLanguage,
                                  provider.selectedRating,
                                );
                              },
                            ),
                          );
                        }).toList(),
                      ),
                    ],
                  ),
                ),
              ),
              actions: [
                OttTvFocus(
                  borderRadius: 10,
                  scale: 1.05,
                  semanticLabel: lang.clearFilter,
                  onTap: () {
                    provider.clearFilters();
                    setDialogState(() {});
                  },
                  child: TextButton(
                    onPressed: () {
                      provider.clearFilters();
                      setDialogState(() {});
                    },
                    child: Text(
                      lang.clearFilter,
                      style:
                          TextStyle(color: selectedThemeData.primaryColor),
                    ),
                  ),
                ),
                OttTvFocus(
                  borderRadius: 10,
                  scale: 1.05,
                  semanticLabel: lang.done,
                  onTap: () => Navigator.pop(dialogContext),
                  child: ElevatedButton(
                    style: ElevatedButton.styleFrom(
                      backgroundColor: selectedThemeData.primaryColor,
                      foregroundColor: Colors.white,
                    ),
                    onPressed: () => Navigator.pop(dialogContext),
                    child: Text(lang.done),
                  ),
                ),
              ],
            );
          },
        );
      },
    );
  }
}


/// Android TV: height of the text block under a search tile's 16:9 image.
/// (Sized for three lines incl. taller Devanagari glyphs.)
const double _tvTileTextHeight = 70;


/// Localized display name for a genre filter value. The value itself (sent
/// to the filter API) stays in English.
String _genreLabel(AppLocalizations lang, String genre) {
  switch (genre) {
    case 'Action':
      return lang.genreAction;
    case 'Drama':
      return lang.cardDefaultGenre;
    case 'Comedy':
      return lang.genreComedy;
    case 'Thriller':
      return lang.genreThriller;
    case 'Horror':
      return lang.genreHorror;
    case 'Romance':
      return lang.genreRomance;
    case 'Sci-Fi':
      return lang.genreSciFi;
    case 'Fantasy':
      return lang.genreFantasy;
    case 'Mystery':
      return lang.genreMystery;
    case 'Documentary':
      return lang.genreDocumentary;
    case 'Animation':
      return lang.genreAnimation;
    case 'Adventure':
      return lang.genreAdventure;
    case 'Musical':
      return lang.genreMusical;
    case 'Historical':
      return lang.genreHistorical;
    case 'Crime':
      return lang.genreCrime;
    default:
      return genre;
  }
}

class _SearchField extends StatelessWidget {
  const _SearchField({
    required this.controller,
    required this.hintText,
    this.focusNode,
    this.autofocus = false,
    this.onSubmitted,
  });

  final TextEditingController controller;
  final String hintText;

  /// Owned by the page (TV/remote focus); null on plain mobile use.
  final FocusNode? focusNode;
  final bool autofocus;
  final ValueChanged<String>? onSubmitted;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final fill = theme.scaffoldBackgroundColor;
    final iconColor = theme.canvasColor.withValues(alpha: 0.7);

    return SizedBox(
      height: 46,
      child: ValueListenableBuilder<TextEditingValue>(
        valueListenable: controller,
        builder: (context, value, _) {
          return TextField(
            controller: controller,
            focusNode: focusNode,
            autofocus: autofocus,
            onSubmitted: onSubmitted,
            textInputAction: TextInputAction.search,
            style: TextStyle(color: theme.canvasColor, fontSize: 15),
            cursorColor: theme.primaryColor,
            decoration: InputDecoration(
              hintText: hintText,
              hintStyle: TextStyle(
                color: theme.canvasColor.withValues(alpha: 0.5),
                fontSize: 14,
              ),
              filled: true,
              fillColor: fill,
              contentPadding: EdgeInsets.zero,
              prefixIcon: Icon(Icons.search_rounded, color: iconColor),
              suffixIcon: value.text.isEmpty
                  ? null
                  : IconButton(
                      icon: Icon(Icons.close_rounded, color: iconColor),
                      onPressed: controller.clear,
                    ),
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(24),
                borderSide: BorderSide.none,
              ),
              focusedBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(24),
                borderSide: BorderSide(color: theme.primaryColor, width: 1.5),
              ),
            ),
          );
        },
      ),
    );
  }
}

class _FilterButton extends StatelessWidget {
  const _FilterButton({
    required this.tooltip,
    required this.active,
    required this.onPressed,
  });

  final String tooltip;
  final bool active;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Material(
      color: theme.scaffoldBackgroundColor,
      shape: const CircleBorder(),
      child: IconButton(
        tooltip: tooltip,
        onPressed: onPressed,
        icon: Badge(
          isLabelVisible: active,
          smallSize: 8,
          backgroundColor: theme.primaryColor,
          child: Icon(Icons.tune_rounded, color: theme.canvasColor),
        ),
      ),
    );
  }
}

class _SearchEmptyState extends StatelessWidget {
  const _SearchEmptyState({required this.title, required this.subtitle});

  final String title;
  final String subtitle;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              padding: const EdgeInsets.all(22),
              decoration: BoxDecoration(
                color: theme.primaryColor.withValues(alpha: 0.1),
                shape: BoxShape.circle,
              ),
              child: Icon(Icons.search_off_rounded,
                  size: 46, color: theme.primaryColor),
            ),
            const SizedBox(height: 18),
            Text(
              title,
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 17,
                fontWeight: FontWeight.w700,
                color: theme.canvasColor,
              ),
            ),
            const SizedBox(height: 6),
            Text(
              subtitle,
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 13,
                color: theme.canvasColor.withValues(alpha: 0.65),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class SearchMovieCard extends StatefulWidget {
  final Content movie;

  const SearchMovieCard({
    super.key,
    required this.movie,
  });

  /// Fixed card height so list and grid rows line up and never overflow.
  static const double cardHeight = 176;

  @override
  State<SearchMovieCard> createState() => _SearchMovieCardState();
}

class _SearchMovieCardState extends State<SearchMovieCard> {
  bool _isLoadingCast = false;
  List<CastMember> _apiCastAndCrew = [];

  Content get movie => widget.movie;

  @override
  void initState() {
    super.initState();
    _loadCastAndCrew();
  }

  @override
  void didUpdateWidget(covariant SearchMovieCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.movie.id != widget.movie.id) {
      _loadCastAndCrew();
    }
  }

  Future<void> _loadCastAndCrew() async {
    final contentId = widget.movie.id;
    if (contentId == null) return;

    setState(() {
      _isLoadingCast = true;
      _apiCastAndCrew = [];
    });

    // A late response for a previous movie must not overwrite this one.
    bool isStale() => !mounted || widget.movie.id != contentId;

    try {
      final response =
          await ApiHelper().getApi(ApiConstant.getCastByContentId(contentId));
      if (isStale()) return;

      if (response.statusCode == 200) {
        final responseBody = json.decode(response.body);
        final responseData =
            responseBody is Map<String, dynamic> ? responseBody['data'] : null;
        final castData =
            responseData is Map<String, dynamic> ? responseData['cast'] : null;

        setState(() {
          _apiCastAndCrew = castData is! List
              ? []
              : castData
                  .whereType<Map<String, dynamic>>()
                  .map(CastMember.fromJson)
                  .toList();
        });
      }
    } catch (error) {
      debugPrint('Search cast fetch error: $error');
    } finally {
      if (!isStale()) {
        setState(() => _isLoadingCast = false);
      }
    }
  }

  List<CastMember> get _castList {
    final apiCast = _apiCastAndCrew.where(_isCastMember).toList();
    if (apiCast.isNotEmpty) return apiCast;

    return (movie.castList ?? const [])
        .where((name) => name.trim().isNotEmpty)
        .map((name) => CastMember(name: name.trim(), role: 'Cast'))
        .toList();
  }

  List<CastMember> get _crewList {
    final apiCrew =
        _apiCastAndCrew.where((member) => !_isCastMember(member)).toList();
    if (apiCrew.isNotEmpty) return apiCrew;

    return (movie.directorList ?? const [])
        .where((name) => name.trim().isNotEmpty)
        .map((name) => CastMember(name: name.trim(), role: 'Director'))
        .toList();
  }

  bool _isCastMember(CastMember member) {
    final role = member.role?.toLowerCase().trim() ?? '';
    if (role.isEmpty) return true;

    const castRoles = {
      'actor',
      'actress',
      'cast',
      'lead actor',
      'lead actress',
      'supporting actor',
      'supporting actress',
      'artist',
      'character',
    };

    return castRoles.any(role.contains);
  }

  @override
  Widget build(BuildContext context) {
    final themeProvider = Provider.of<ThemeProvider>(context, listen: true);
    final theme = themeProvider.getTheme;
    final lang = AppLocalizations.of(context)!;
    final muted = theme.canvasColor.withValues(alpha: 0.7);
    final releaseText = formatReleaseDate(movie.releaseDate);
    final genres = (movie.genreList ?? const <String>[])
        .where((g) => g.trim().isNotEmpty)
        .join(' • ');

    void openDetails() {
      Navigator.push(
        context,
        MaterialPageRoute(
          builder: (context) => ContentType.isMovieLike(movie.type)
              ? MovieDetailsPage(
                  movieId: movie.id!,
                  contentType: movie.type,
                )
              : SeriesDetailsPage(
                  seriesId: movie.id!,
                  content: movie,
                ),
        ),
      );
    }

    if (ResponsiveWidget.isAndroidTv(context)) {
      return _buildTvCard(context, theme);
    }

    Widget peopleLine(String label, List<CastMember> members) {
      return Text.rich(
        TextSpan(
          style: TextStyle(color: muted, fontSize: 12),
          children: [
            TextSpan(
              text: '$label: ',
              style: TextStyle(
                color: theme.primaryColor,
                fontWeight: FontWeight.w600,
              ),
            ),
            TextSpan(text: _memberNames(members)),
          ],
        ),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      );
    }

    final card = Container(
      decoration: BoxDecoration(
        color: theme.cardColor,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: theme.dividerColor.withValues(alpha: 0.25)),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.08),
            blurRadius: 10,
            offset: const Offset(0, 3),
          ),
        ],
      ),
      padding: const EdgeInsets.all(10),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          AspectRatio(
            aspectRatio: 2 / 3,
            child: ResponsivePosterImage(
              imageUrl:
                  movie.posterUrlList != null && movie.posterUrlList!.isNotEmpty
                      ? movie.posterUrlList![0]
                      : null,
              imageUrls: movie.posterUrlList,
              fit: BoxFit.cover,
              alignment: Alignment.center,
              backgroundColor: Colors.black,
              borderRadius: BorderRadius.circular(10),
              enableAmbientBackdrop: false,
              fallbackBuilder: () => Container(
                decoration: BoxDecoration(
                  color: theme.dividerColor.withValues(alpha: 0.3),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: const Center(
                  child: Icon(Icons.movie, size: 40, color: Colors.grey),
                ),
              ),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  movie.title ?? lang.noTitle,
                  style: TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w700,
                    color: theme.canvasColor,
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                const SizedBox(height: 6),
                Wrap(
                  spacing: 6,
                  runSpacing: 4,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    if ((movie.type ?? '').trim().isNotEmpty)
                      Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 7, vertical: 2),
                        decoration: BoxDecoration(
                          color: theme.primaryColor.withValues(alpha: 0.12),
                          borderRadius: BorderRadius.circular(6),
                        ),
                        child: Text(
                          _localizedTypeLabel(lang, movie.type),
                          style: TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.w700,
                            color: theme.primaryColor,
                          ),
                        ),
                      ),
                    if (movie.ratings != null)
                      Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const Icon(Icons.star_rounded,
                              size: 14, color: Colors.amber),
                          const SizedBox(width: 2),
                          Text(
                            '${movie.ratings}',
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                              color: theme.canvasColor,
                            ),
                          ),
                        ],
                      ),
                    if (releaseText.isNotEmpty)
                      Text(
                        releaseText,
                        style: TextStyle(fontSize: 12, color: muted),
                      ),
                  ],
                ),
                if (genres.isNotEmpty) ...[
                  const SizedBox(height: 6),
                  Text(
                    genres,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 12, color: muted),
                  ),
                ],
                const SizedBox(height: 4),
                peopleLine(lang.director, _crewList),
                peopleLine(lang.cast, _castList),
                const Spacer(),
                Text(
                  movie.description ?? '',
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 12, color: muted, height: 1.3),
                ),
              ],
            ),
          ),
        ],
      ),
    );

    if (ResponsiveWidget.isMobile(context)) {
      return Material(
        color: Colors.transparent,
        child: InkWell(
          borderRadius: BorderRadius.circular(14),
          onTap: openDetails,
          child: card,
        ),
      );
    }

    return OttTvFocus(
      onTap: openDetails,
      borderRadius: 14,
      scale: 1.025,
      child: card,
    );
  }

  void _openDetails(BuildContext context) {
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (context) => ContentType.isMovieLike(movie.type)
            ? MovieDetailsPage(
                movieId: movie.id!,
                contentType: movie.type,
              )
            : SeriesDetailsPage(
                seriesId: movie.id!,
                content: movie,
              ),
      ),
    );
  }

  /// Android TV: the same horizontal card (the grid keeps its 7:3 size) with
  /// a 16:9 cover image on the left and compact, ellipsized details.
  Widget _buildTvCard(BuildContext context, ThemeData theme) {
    final lang = AppLocalizations.of(context)!;
    final muted = theme.canvasColor.withValues(alpha: 0.68);
    final bodyStyle = TextStyle(color: muted, fontSize: 10.5, height: 1.3);
    final labelStyle = TextStyle(
      color: theme.primaryColor,
      fontSize: 11,
      fontWeight: FontWeight.w600,
    );
    final posterUrl =
        movie.posterUrlList != null && movie.posterUrlList!.isNotEmpty
            ? movie.posterUrlList![0]
            : null;

    return OttTvFocus(
      onTap: () => _openDetails(context),
      borderRadius: TvDesign.cardRadius,
      scale: TvDesign.cardFocusScale,
      semanticLabel: movie.title,
      child: Container(
        clipBehavior: Clip.antiAlias,
        decoration: BoxDecoration(
          color: theme.cardColor,
          borderRadius: BorderRadius.circular(TvDesign.cardRadius),
          border: Border.all(
            color: theme.canvasColor.withValues(alpha: 0.06),
          ),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            AspectRatio(
              aspectRatio: TvDesign.imageAspectRatio,
              child: FilmytellPosterImage(
                posterUrl: posterUrl,
                fit: BoxFit.cover,
                fallbackIconSize: 28,
                fallbackIcon: Icons.movie,
              ),
            ),
            Expanded(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(9, 6, 9, 6),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Text(
                      movie.title ?? lang.noTitle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: theme.canvasColor,
                        fontSize: 12.5,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text.rich(
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      TextSpan(
                        style: TvDesign.caption(theme),
                        children: [
                          TextSpan(
                            text: '★ ${movie.ratings ?? '-'}',
                            style: const TextStyle(
                              color: Colors.amberAccent,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          const TextSpan(text: '  |  '),
                          TextSpan(
                            text: (movie.genreList != null &&
                                    movie.genreList!.isNotEmpty)
                                ? movie.genreList!.join(', ')
                                : lang.searchNotAvailable,
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 1),
                    Text.rich(
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      TextSpan(
                        style: bodyStyle,
                        children: [
                          TextSpan(
                              text: '${lang.director}: ', style: labelStyle),
                          TextSpan(text: _memberNames(_crewList)),
                          TextSpan(
                              text: '   ${lang.cast}: ', style: labelStyle),
                          TextSpan(text: _memberNames(_castList)),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  String _localizedTypeLabel(AppLocalizations lang, String? type) =>
      ContentType.localizedLabel(lang, type);

  String _memberNames(List<CastMember> members) {
    final names = members
        .map((member) => member.name?.trim() ?? '')
        .where((name) => name.isNotEmpty)
        .toList();
    return names.isEmpty
        ? AppLocalizations.of(context)!.searchNotAvailable
        : names.join(', ');
  }

  Widget _buildPeopleSection(BuildContext context) {
    final cast = _castList;
    final crew = _crewList;
    final lang = AppLocalizations.of(context)!;

    if (_isLoadingCast && cast.isEmpty && crew.isEmpty) {
      return const SizedBox(
        height: 18,
        width: 18,
        child: CircularProgressIndicator(strokeWidth: 2),
      );
    }

    if (cast.isEmpty && crew.isEmpty) {
      return const SizedBox.shrink();
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (cast.isNotEmpty) _buildPeopleChips(context, lang.cast, cast),
        if (cast.isNotEmpty && crew.isNotEmpty) const SizedBox(height: 4),
        if (crew.isNotEmpty) _buildPeopleChips(context, lang.searchCrew, crew),
      ],
    );
  }

  Widget _buildPeopleChips(
    BuildContext context,
    String label,
    List<CastMember> members,
  ) {
    final theme = Theme.of(context);
    final visibleMembers = members.take(4).toList();
    // Android TV: slimmer chip row so the card keeps its size.
    final isAndroidTv = ResponsiveWidget.isAndroidTv(context);

    return SizedBox(
      height: isAndroidTv ? 22 : 28,
      child: Row(
        children: [
          Text(
            '$label: ',
            style: TextStyle(
              color: theme.primaryColor,
              fontSize: isAndroidTv ? 10.5 : 11,
              fontWeight: FontWeight.w700,
            ),
          ),
          Expanded(
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              itemCount: visibleMembers.length,
              separatorBuilder: (_, __) => const SizedBox(width: 6),
              itemBuilder: (context, index) {
                return _buildPersonChip(context, visibleMembers[index]);
              },
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildPersonChip(BuildContext context, CastMember member) {
    final theme = Theme.of(context);
    final name =
        member.name?.trim() ?? AppLocalizations.of(context)!.searchNotAvailable;
    final role = member.role?.trim() ?? '';
    final isAndroidTv = ResponsiveWidget.isAndroidTv(context);

    return Container(
      constraints: const BoxConstraints(maxWidth: 140),
      padding: isAndroidTv
          ? const EdgeInsets.symmetric(horizontal: 7, vertical: 3)
          : const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: theme.cardColor.withOpacity(0.75),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: theme.canvasColor.withOpacity(0.12)),
      ),
      child: Text(
        role.isEmpty ? name : '$name ($role)',
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(
          color: theme.canvasColor.withOpacity(0.78),
          fontSize: isAndroidTv ? 10 : 11,
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }
}
