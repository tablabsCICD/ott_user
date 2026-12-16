import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:ott/app/core/network/api_error.dart';
import 'package:ott/app/core/utils/app_l10n.dart';
import 'package:ott/app/core/utils/content_type.dart';
import 'package:ott/app/pages/movie%20details%20page/MovieDetailsPage.dart';
import 'package:ott/app/pages/series%20details%20page/seriesdetailspage.dart';
import 'package:ott/app/pages/watchlist%20page/component/playMoviePage.dart';
import 'package:ott/app/provider/dashboardProvider.dart';
import 'package:ott/app/provider/offline_download_provider.dart';
import 'package:ott/app/provider/playMediaProvider.dart';
import 'package:ott/app/provider/purchaseContentProvider.dart';
import 'package:ott/app/widgets/api_error_view.dart';
import 'package:ott/app/widgets/filmytell_poster_image.dart';
import 'package:ott/app/widgets/ott_tv_focus.dart';
import 'package:ott/app/widgets/responsive_poster_image.dart';
import 'package:ott/app/widgets/show_toast.dart';
import 'package:ott/app/widgets/shimmer%20loader/comming_soon_shimmer.dart';
import 'package:ott/app/widgets/tv/tv_design.dart';
import 'package:ott/data/models/content.dart';
import 'package:ott/device/utils/ResponsiveWidget.dart';
import 'package:ott/l10n/app_localizations.dart';
import 'package:provider/provider.dart';
import 'package:ott/app/widgets/filmytell_app_bar.dart';
import 'package:ott/app/widgets/movieCard.dart';
import 'package:ott/app/core/services/gifted_content_info_service.dart';

enum WatchlistFilter { available, gifted, expired, downloaded }

class WatchlistPage extends StatefulWidget {
  const WatchlistPage({
    super.key,
    this.initialFilter = WatchlistFilter.available,
  }) : giftedOnly = false;

  /// Profile -> "Gifted To You": the Watchlist "Gifted" list on its own
  /// screen. Same API, provider, cards and routing; only the filter chips are
  /// hidden and it gets its own title, empty, error and retry states.
  const WatchlistPage.giftedToYou({super.key})
      : initialFilter = WatchlistFilter.gifted,
        giftedOnly = true;

  final WatchlistFilter initialFilter;
  final bool giftedOnly;

  @override
  State<WatchlistPage> createState() => _WatchlistPageState();
}

class _WatchlistPageState extends State<WatchlistPage> {
  bool isLoading = true;
  bool isOffline = false;
  late WatchlistFilter selectedFilter;

  /// Gifted To You only: message of the last failed fetch (null = no error).
  String? _giftedLoadError;
  Future<void>? _giftedLoad;

  /// Watchlist tabs: the last fetch for [selectedFilter] failed (null = ok).
  ApiFailure? _loadFailure;

  /// Gifted To You only: a card was tapped and its screen is opening / open.
  /// Ignores repeat taps so the player is not pushed twice.
  bool _openingContent = false;

  /// Profile sub-pages are hosted in a nested Navigator inside the
  /// NavigationPage tab body (ProfileDetailShell). The player and details
  /// must go on the root Navigator: inside the tab body the player's
  /// landscape lock switches NavigationPage to its wide layout, which rebuilds
  /// that nested Navigator and drops the player, and system back skips it.
  /// The Watchlist tab itself already uses the root Navigator.
  NavigatorState get _contentNavigator =>
      Navigator.of(context, rootNavigator: widget.giftedOnly);
  StreamSubscription<List<ConnectivityResult>>? _connectivitySubscription;

  @override
  void initState() {
    super.initState();
    selectedFilter = widget.initialFilter;
    _connectivitySubscription =
        Connectivity().onConnectivityChanged.listen(_onConnectivityChanged);
    _load();
  }

  Future<void> _load() {
    if (!widget.giftedOnly) return _loadWatchlist();
    // Gifted To You: never run two fetches at once (connectivity change,
    // retry and pull-to-refresh can overlap).
    return _giftedLoad ??= _loadGifted().whenComplete(() => _giftedLoad = null);
  }

  Future<void> _loadGifted() async {
    final purchaseProvider = context.read<PurchaseContentProvider>();
    final offlineProvider = context.read<OfflineDownloadProvider>();
    // No context lookups here: this also runs from initState.
    final lang = appL10n();
    String? error;
    try {
      await context.read<PlayMediaProvider>().loadLocalResumes();
      await _updateConnectionStatus();
      // Keeps the "Offline" badge on gifted cards that are also downloaded.
      await offlineProvider.loadDownloadedContents();
      if (isOffline) {
        error = lang.msgNoInternetConnection;
      } else {
        final result = await _fetchWatchlistContent(
          purchaseProvider,
          WatchlistFilter.gifted,
        );
        if (result['success'] != true) {
          error = result['message']?.toString();
          if (error == null || error.trim().isEmpty) {
            error = lang.msgSomethingWentWrongTryAgain;
          }
        }
      }
    } catch (e) {
      error =
          ApiErrors.fromException(e, source: 'watchlistGifted').message(lang);
    } finally {
      if (mounted) {
        setState(() {
          _giftedLoadError = error;
          isLoading = false;
        });
      }
    }
  }

  Future<void> _retryGifted() async {
    setState(() {
      _giftedLoadError = null;
      isLoading = true;
    });
    await _load();
  }

  Future<void> _loadWatchlist() async {
    final purchaseProvider =
        Provider.of<PurchaseContentProvider>(context, listen: false);
    final offlineProvider =
        Provider.of<OfflineDownloadProvider>(context, listen: false);
    final filter = selectedFilter;
    try {
      await context.read<PlayMediaProvider>().loadLocalResumes();
      await _updateConnectionStatus();
      await offlineProvider.loadDownloadedContents();
      _applyFetchResult(
        filter,
        isOffline
            ? null
            : await _fetchWatchlistContent(purchaseProvider, filter),
      );
    } catch (e) {
      _applyFetchResult(filter, _exceptionResult(e));
    } finally {
      if (mounted && selectedFilter == filter) {
        setState(() => isLoading = false);
      }
    }
  }

  Map<String, Object> _exceptionResult(Object e) => {
        'success': false,
        'failure': ApiErrors.fromException(e, source: 'watchlist'),
      };

  /// Records the outcome of a fetch for [filter] — ignored when the user has
  /// already switched to another tab. A null [result] means no request was
  /// made (offline: downloads only).
  void _applyFetchResult(WatchlistFilter filter, Map<String, Object>? result) {
    if (!mounted || selectedFilter != filter) return;
    ApiFailure? failure;
    if (result != null && result['success'] != true) {
      final carried = result['failure'];
      failure = carried is ApiFailure
          ? carried
          : ApiFailure(
              kind: ApiErrorKind.unexpected,
              backendMessage:
                  ApiErrors.safeMessage(result['message']?.toString()),
            );
    }
    setState(() => _loadFailure = failure);
  }

  /// Try Again: repeats only the list request for the visible tab.
  Future<void> _retryWatchlist() async {
    final filter = selectedFilter;
    final purchaseProvider = context.read<PurchaseContentProvider>();
    setState(() {
      _loadFailure = null;
      isLoading = true;
    });
    try {
      _applyFetchResult(
        filter,
        await _fetchWatchlistContent(purchaseProvider, filter),
      );
    } catch (e) {
      _applyFetchResult(filter, _exceptionResult(e));
    } finally {
      if (mounted && selectedFilter == filter) {
        setState(() => isLoading = false);
      }
    }
  }

  @override
  void dispose() {
    _connectivitySubscription?.cancel();
    super.dispose();
  }

  Future<void> _updateConnectionStatus() async {
    _setConnectionStatus(await Connectivity().checkConnectivity());
  }

  void _onConnectivityChanged(List<ConnectivityResult> results) {
    final wasOffline = isOffline;
    _setConnectionStatus(results);
    if (wasOffline != isOffline) {
      _load();
    }
  }

  void _setConnectionStatus(List<ConnectivityResult> connectivityResults) {
    isOffline = !connectivityResults.any(
      (result) => result != ConnectivityResult.none,
    );
  }

  Future<void> _onFilterSelected(WatchlistFilter filter) async {
    if (selectedFilter == filter) return;

    setState(() {
      selectedFilter = filter;
      isLoading = true;
      _loadFailure = null;
    });

    final purchaseProvider =
        Provider.of<PurchaseContentProvider>(context, listen: false);
    final offlineProvider =
        Provider.of<OfflineDownloadProvider>(context, listen: false);
    try {
      await _updateConnectionStatus();
      await offlineProvider.loadDownloadedContents();
      _applyFetchResult(
        filter,
        isOffline
            ? null
            : await _fetchWatchlistContent(purchaseProvider, filter),
      );
    } catch (e) {
      _applyFetchResult(filter, _exceptionResult(e));
    } finally {
      // A newer tab selection owns the loading flag.
      if (mounted && selectedFilter == filter) {
        setState(() => isLoading = false);
      }
    }
  }

  Future<Map<String, Object>> _fetchWatchlistContent(
    PurchaseContentProvider purchaseProvider,
    WatchlistFilter filter,
  ) {
    final isGifted = filter == WatchlistFilter.gifted;
    final isExpired = filter == WatchlistFilter.expired;

    return purchaseProvider.getPurchaseContent(
      isGifted: isGifted,
      isExpired: isExpired,
    );
  }

  /// Gifted items are routed by content type: movies and short films play
  /// directly, series and mini-series open their detail screen (they have no
  /// single video to play). Other tabs keep their existing behavior.
  void _openContent(Content item) {
    if (widget.giftedOnly) {
      unawaited(_openGiftedContent(item));
      return;
    }
    if (selectedFilter == WatchlistFilter.gifted && item.id != null) {
      final type = ContentType.normalize(item.type);
      if (type == ContentType.series ||
          type == ContentType.miniSeries ||
          type == 'MINI_SERIES') {
        Navigator.push(
          context,
          MaterialPageRoute(
            builder: (_) =>
                SeriesDetailsPage(seriesId: item.id!, content: item),
          ),
        );
        return;
      }
    }
    _playContent(item);
  }

  /// Gifted To You: same routing as the Watchlist Gifted tab, opened on the
  /// root Navigator, once per tap.
  Future<void> _openGiftedContent(Content item) async {
    if (_openingContent || item.id == null) return;
    _openingContent = true;
    try {
      final type = ContentType.normalize(item.type);
      if (type == ContentType.series ||
          type == ContentType.miniSeries ||
          type == 'MINI_SERIES') {
        await _contentNavigator.push(
          MaterialPageRoute(
            builder: (_) =>
                SeriesDetailsPage(seriesId: item.id!, content: item),
          ),
        );
      } else {
        await _playContent(item);
      }
    } finally {
      _openingContent = false;
    }
  }

  /// Gifted To You card tap: the content's details page (Movie / Short Film
  /// -> MovieDetailsPage, Series / Mini Series -> SeriesDetailsPage), same as
  /// the Home card, on the root Navigator so it survives the player's
  /// landscape switch and Back returns here. Once per tap.
  Future<void> _openGiftedDetails(Content item) async {
    if (_openingContent || item.id == null) return;
    _openingContent = true;
    try {
      await _contentNavigator.push(
        MaterialPageRoute(
          builder: (_) => ContentType.isMovieLike(item.type)
              ? MovieDetailsPage(movieId: item.id!, contentType: item.type)
              : SeriesDetailsPage(seriesId: item.id!, content: item),
        ),
      );
    } finally {
      _openingContent = false;
    }
  }

  Future<void> _playContent(Content item) async {
    if (item.id == null) return;

    Content contentToPlay = item;
    var contentUrl = contentToPlay.contentUrl;
    final localResumeSeconds = context.read<PlayMediaProvider>().getLocalResume(
          contentId: item.id!,
          seasonId: item.seasonId,
          episodeId: item.episodeId,
        );
    final latestResumeSeconds = (item.watchedSeconds ?? 0) > localResumeSeconds
        ? item.watchedSeconds ?? 0
        : localResumeSeconds;

    // Watchlist items come from the purchase API, which can already contain
    // a playable URL but not the latest continue-watching fields. Refresh the
    // content before playback so watchlist behaves like Continue Watching.
    if (!isOffline) {
      final fetchedContent =
          await context.read<DashboardProvider>().getContentById(item.id!);
      if (!mounted) return;

      if (fetchedContent != null) {
        // Downloaded copies often keep the progress value that existed when
        // the file was saved (usually 0). Prefer the newest local resume when
        // it is ahead of the server/offline snapshot.
        if ((fetchedContent.watchedSeconds ?? 0) < latestResumeSeconds) {
          fetchedContent.watchedSeconds = latestResumeSeconds;
        }
        fetchedContent.watchedPercentage ??= item.watchedPercentage;
        contentToPlay = fetchedContent;
        contentUrl = contentToPlay.contentUrl;
      }
    }

    if ((contentToPlay.watchedSeconds ?? 0) < latestResumeSeconds) {
      contentToPlay.watchedSeconds = latestResumeSeconds;
    }
    contentToPlay.watchedPercentage ??= item.watchedPercentage;

    final offlinePath = await context
        .read<OfflineDownloadProvider>()
        .getOfflinePath(contentToPlay);
    if (offlinePath != null && offlinePath.trim().isNotEmpty) {
      contentUrl = offlinePath;
    }

    if (contentUrl == null || contentUrl.trim().isEmpty) {
      CustomToast.show(
        context,
        AppLocalizations.of(context)!.cardVideoNotAvailable,
        isSuccess: false,
      );
      return;
    }

    // Awaited so the Gifted To You tap guard stays set while the player is
    // open; the Watchlist tab does not wait on it.
    await _contentNavigator.push(
      MaterialPageRoute(
        builder: (_) => PlayMediaPage(
          content: contentToPlay,
          seasons: null,
          videoUrl: contentUrl!,
          seasonIndex: 0,
          episodeIndex: 0,
        ),
      ),
    );
  }

  Future<void> _deleteDownload(Content item) async {
    final lang = AppLocalizations.of(context)!;
    final title = item.title?.trim().isNotEmpty == true
        ? item.title!.trim()
        : lang.giftThisMovie;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(lang.watchlistDeleteDownloadTitle),
        content: Text(
          lang.watchlistDeleteDownloadMessage(title),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: Text(lang.cancel),
          ),
          FilledButton.icon(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            icon: const Icon(Icons.delete_outline),
            label: Text(lang.profileDelete),
          ),
        ],
      ),
    );

    if (confirmed != true || !mounted) return;

    try {
      final result =
          await context.read<OfflineDownloadProvider>().deleteContent(item);
      if (!mounted) return;
      CustomToast.show(
        context,
        result['message']?.toString() ?? lang.watchlistDownloadDeleted,
        isSuccess: result['success'] == true,
      );
    } catch (error) {
      if (!mounted) return;
      CustomToast.show(
        context,
        lang.watchlistCouldNotDeleteDownload('$error'),
        isSuccess: false,
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final lang = AppLocalizations.of(context)!;
    // Android TV: in-tab page without the red app bar; a compact title row
    // holds the filters and the grid shows four 16:9 tiles per row.
    final isAndroidTv = ResponsiveWidget.isAndroidTv(context);

    if (widget.giftedOnly) return _buildGiftedToYou(context);

    return Scaffold(
      backgroundColor: theme.scaffoldBackgroundColor,
      appBar: isAndroidTv
          ? null
          : FilmytellAppBar.main(title: lang.watchlist),
      body: Column(
        children: [
          if (isAndroidTv)
            SafeArea(bottom: false, child: _tvHeader(theme, lang))
          else
            _segmentedToggle(theme),
          Expanded(
            child: isLoading
                ? const ComingSoonShimmer(
                    showSegmentedToggle: false,
                    showActionButton: false,
                  )
                : Consumer2<PurchaseContentProvider, OfflineDownloadProvider>(
                    builder: (_, purchaseProvider, offlineProvider, __) {
                      final items = _buildEntries(
                        purchaseProvider: purchaseProvider,
                        offlineProvider: offlineProvider,
                      );

                      final failure = _loadFailure;
                      if (items.isEmpty) {
                        // Empty only after a successful fetch.
                        if (failure != null) {
                          return ApiErrorView(
                            failure: failure,
                            onRetry: _retryWatchlist,
                          );
                        }
                        return _emptyState(theme, showSegmentedToggle: false);
                      }

                      final grid = isAndroidTv
                          ? GridView.builder(
                              padding: const EdgeInsets.fromLTRB(
                                TvDesign.pageGutter,
                                10,
                                TvDesign.pageGutter,
                                TvDesign.pageGutter,
                              ),
                              itemCount: items.length,
                              gridDelegate:
                                  const SliverGridDelegateWithFixedCrossAxisCount(
                                crossAxisCount: 4,
                                mainAxisSpacing: 16,
                                crossAxisSpacing: 14,
                                childAspectRatio: TvDesign.imageAspectRatio,
                              ),
                              itemBuilder: (_, i) =>
                                  _netflixCard(context, items[i]),
                            )
                          : GridView.builder(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 16, vertical: 8),
                        itemCount: items.length,
                        gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                          crossAxisCount:
                              ResponsiveWidget.isMobile(context) ? 1 : 3,
                          mainAxisSpacing: 16,
                          crossAxisSpacing: 16,
                          childAspectRatio: 16 / 9,
                        ),
                        itemBuilder: (_, i) => _netflixCard(context, items[i]),
                      );
                      if (failure == null) return grid;
                      // Failed refresh: keep this tab's data, compact notice.
                      return Column(
                        children: [
                          ApiErrorView(
                            failure: failure,
                            compact: true,
                            onRetry: _retryWatchlist,
                          ),
                          Expanded(child: grid),
                        ],
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }

  /// Profile -> Gifted To You. Reuses the gifted fetch, entry building and
  /// cards of the Watchlist "Gifted" tab.
  Widget _buildGiftedToYou(BuildContext context) {
    final theme = Theme.of(context);
    final lang = AppLocalizations.of(context)!;

    Widget body;
    if (isLoading) {
      body = const ComingSoonShimmer(
        showSegmentedToggle: false,
        showActionButton: false,
      );
    } else if (_giftedLoadError != null) {
      body = _giftedMessage(
        theme,
        icon: isOffline ? Icons.wifi_off_rounded : Icons.error_outline_rounded,
        title: _giftedLoadError!,
        action: OutlinedButton.icon(
          onPressed: _retryGifted,
          icon: const Icon(Icons.refresh_rounded),
          label: Text(lang.retry),
          style: OutlinedButton.styleFrom(
            foregroundColor: theme.primaryColor,
            side: BorderSide(color: theme.primaryColor),
          ),
        ),
      );
    } else {
      body = Consumer2<PurchaseContentProvider, OfflineDownloadProvider>(
        builder: (_, purchaseProvider, offlineProvider, __) {
          final items = _buildEntries(
            purchaseProvider: purchaseProvider,
            offlineProvider: offlineProvider,
          );
          if (items.isEmpty) {
            return _giftedMessage(
              theme,
              icon: Icons.card_giftcard_rounded,
              title: lang.giftedToYouEmptyTitle,
              message: lang.giftedToYouEmptyMessage,
            );
          }
          return _giftedGrid(items);
        },
      );
    }

    // Android TV: no app bar (the remote's Back key closes the page); the
    // title sits in a compact header row, like the Watchlist tab.
    final isAndroidTv = ResponsiveWidget.isAndroidTv(context);
    final refreshable = RefreshIndicator(
      color: theme.primaryColor,
      onRefresh: _load,
      child: body,
    );

    return Scaffold(
      backgroundColor: theme.scaffoldBackgroundColor,
      appBar: isAndroidTv ? null : FilmytellAppBar(title: lang.giftedToYou),
      body: isAndroidTv
          ? Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                SafeArea(
                  bottom: false,
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(
                      TvDesign.pageGutter,
                      14,
                      TvDesign.pageGutter,
                      8,
                    ),
                    child: Text(
                      lang.giftedToYou,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TvDesign.pageTitle(theme),
                    ),
                  ),
                ),
                Expanded(child: refreshable),
              ],
            )
          : refreshable,
    );
  }

  /// Gifted cards use the Home page [MovieCard] in the same responsive grid
  /// as the Home category pages (fixed card width / height, centered).
  /// Tapping opens the content directly (player / series details).
  Widget _giftedGrid(List<_WatchlistEntry> items) {
    const double gap = 12;
    const double horizontalPadding = 12;

    return LayoutBuilder(
      builder: (context, constraints) {
        final availableWidth = constraints.maxWidth - horizontalPadding * 2;
        // Columns from the standard card width, then cards widen to fill the
        // row exactly (no empty space beside them).
        final baseWidth = MovieCard.cardWidthFor(context);
        final crossAxisCount =
            math.max(1, ((availableWidth + gap) / (baseWidth + gap)).floor());
        final cardWidth =
            (availableWidth - (crossAxisCount - 1) * gap) / crossAxisCount;
        // Same title/details area as the standard card; the 16:9 poster grows
        // with the width.
        final detailsHeight = MovieCard.standardHeight -
            baseWidth / MovieCard.standardPosterAspectRatio;
        final cardHeight =
            cardWidth / MovieCard.standardPosterAspectRatio + detailsHeight;

        return GridView.builder(
          physics: const AlwaysScrollableScrollPhysics(),
          padding: const EdgeInsets.fromLTRB(
              horizontalPadding, 12, horizontalPadding, 24),
          itemCount: items.length,
          gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: crossAxisCount,
            mainAxisSpacing: gap,
            crossAxisSpacing: gap,
            mainAxisExtent: cardHeight,
          ),
          itemBuilder: (_, i) {
            final entry = items[i];
            return Center(
              child: MovieCard(
                key: ValueKey('giftedCard-${entry.movie.id}'),
                movie: entry.movie,
                cardWidth: cardWidth,
                cardHeight: cardHeight,
                cardMargin: 0,
                isGifted: true,
                giftInfo: entry.giftInfo,
                // Card tap -> details page; Watch Now -> player.
                onOpen: () => unawaited(_openGiftedDetails(entry.movie)),
                onWatchNow: () => _onGiftedWatchNow(entry),
              ),
            );
          },
        );
      },
    );
  }

  void _onGiftedWatchNow(_WatchlistEntry entry) {
    if (!entry.active) {
      CustomToast.show(
        context,
        AppLocalizations.of(context)!.watchlistExpired,
        isSuccess: false,
      );
      return;
    }
    _openContent(entry.movie);
  }

  /// Scrollable (so pull-to-refresh works) centered empty / error message.
  Widget _giftedMessage(
    ThemeData theme, {
    required IconData icon,
    required String title,
    String? message,
    Widget? action,
  }) {
    return LayoutBuilder(
      builder: (context, constraints) => SingleChildScrollView(
        physics: const AlwaysScrollableScrollPhysics(),
        child: ConstrainedBox(
          constraints: BoxConstraints(minHeight: constraints.maxHeight),
          child: Center(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 32, vertical: 24),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(icon,
                      size: 72,
                      color: theme.canvasColor.withValues(alpha: 0.6)),
                  const SizedBox(height: 16),
                  Text(
                    title,
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      color: theme.canvasColor,
                      fontSize: 18,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  if (message != null) ...[
                    const SizedBox(height: 8),
                    Text(
                      message,
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        color: theme.canvasColor.withValues(alpha: 0.7),
                        fontSize: 14,
                        height: 1.4,
                      ),
                    ),
                  ],
                  if (action != null) ...[
                    const SizedBox(height: 20),
                    action,
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  List<({WatchlistFilter value, String label})> get _filterItems {
    final lang = AppLocalizations.of(context)!;
    return [
      (value: WatchlistFilter.available, label: lang.billingAvailable),
      (value: WatchlistFilter.downloaded, label: lang.detailsDownloaded),
      (value: WatchlistFilter.gifted, label: lang.watchlistGifted),
      (value: WatchlistFilter.expired, label: lang.watchlistExpired),
    ];
  }

  // 🔁 Segmented Toggle
  Widget _segmentedToggle(ThemeData theme) {
    final items = _filterItems;

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      child: SizedBox(
        height: 35,
        child: ListView.separated(
          scrollDirection: Axis.horizontal,
          itemCount: items.length,
          separatorBuilder: (_, __) => const SizedBox(width: 7),
          itemBuilder: (_, index) {
            final item = items[index];
            return _filterChip(
              theme,
              item.value,
              item.label,
            );
          },
        ),
      ),
    );
  }

  /// Android TV: page title on the left, compact filter pills on the right.
  Widget _tvHeader(ThemeData theme, AppLocalizations lang) {
    final items = _filterItems;
    final title = widget.initialFilter == WatchlistFilter.downloaded
        ? lang.downloads
        : lang.watchlist;

    return Padding(
      padding: const EdgeInsets.fromLTRB(
        TvDesign.pageGutter,
        14,
        TvDesign.pageGutter,
        8,
      ),
      child: Row(
        children: [
          Expanded(
            child: Text(
              title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TvDesign.pageTitle(theme),
            ),
          ),
          for (var i = 0; i < items.length; i++) ...[
            if (i > 0) const SizedBox(width: 8),
            _filterChip(theme, items[i].value, items[i].label),
          ],
        ],
      ),
    );
  }

  Widget _filterChip(
    ThemeData theme,
    WatchlistFilter value,
    String label,
  ) {
    final selected = selectedFilter == value;
    final isAndroidTv = ResponsiveWidget.isAndroidTv(context);

    final chip = AnimatedContainer(
      duration: const Duration(milliseconds: 250),
      curve: Curves.easeInOut,
      padding: isAndroidTv
          ? const EdgeInsets.symmetric(horizontal: 14, vertical: 5)
          : const EdgeInsets.symmetric(horizontal: 18, vertical: 5),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(isAndroidTv ? 14 : 10),

        // ✅ Selected state (like your image)
        color: selected
            ? theme.primaryColor
            : isAndroidTv
                ? theme.cardColor
                : Colors.transparent,

        border: Border.all(
          color: selected
              ? theme.primaryColor
              : isAndroidTv
                  ? theme.canvasColor.withValues(alpha: 0.06)
                  : theme.canvasColor.withOpacity(0.6),
        ),

        boxShadow: selected && !isAndroidTv
            ? [
                BoxShadow(
                  color: theme.primaryColor.withOpacity(0.25),
                  blurRadius: 8,
                  offset: const Offset(0, 3),
                )
              ]
            : [],
      ),
      child: Text(
        label,
        style: TextStyle(
          fontSize: isAndroidTv ? 12 : 14,
          fontWeight: FontWeight.w600,
          color: selected
              ? Colors.white
              : isAndroidTv
                  ? theme.canvasColor.withValues(alpha: 0.8)
                  : theme.primaryColor,
        ),
      ),
    );

    if (ResponsiveWidget.isMobile(context)) {
      return GestureDetector(
        onTap: () => _onFilterSelected(value),
        child: chip,
      );
    }

    return OttTvFocus(
      onTap: () => _onFilterSelected(value),
      borderRadius: isAndroidTv ? 14 : 10,
      scale: 1.04,
      // Android TV: start on the active filter so the remote has a cursor
      // even while the grid is still loading.
      autofocus: isAndroidTv && selected,
      semanticLabel: isAndroidTv ? label : null,
      child: chip,
    );
  }

  List<_WatchlistEntry> _buildEntries({
    required PurchaseContentProvider purchaseProvider,
    required OfflineDownloadProvider offlineProvider,
  }) {
    final entriesById = <int, _WatchlistEntry>{};

    // Never show a list that was loaded for a different tab.
    final bool listMatchesTab = purchaseProvider.hasListFor(
      isGifted: selectedFilter == WatchlistFilter.gifted,
      isExpired: selectedFilter == WatchlistFilter.expired,
    );
    for (final userContent in (listMatchesTab || isOffline)
        ? purchaseProvider.userContentList
        : const <Never>[]) {
      final movie = userContent.movie;
      final movieId = movie?.id;
      if (movie == null || movieId == null) continue;

      entriesById[movieId] = _WatchlistEntry(
        movie: movie
          ..watchedPercentage ??= userContent.contentPercentage?.round(),
        isActive: userContent.active ?? false,
        isGifted: userContent.isGifted ?? false,
        isDownloaded: offlineProvider.isDownloaded(movieId),
        giftInfo: userContent.isGifted == true
            ? GiftedContentInfo.fromUserContent(userContent)
            : null,
      );
    }

    if (isOffline || selectedFilter == WatchlistFilter.downloaded) {
      for (final movie in offlineProvider.downloadedContents) {
        final movieId = movie.id;
        if (movieId == null) continue;
        final existingMovie = entriesById[movieId]?.movie;

        if ((movie.watchedSeconds ?? 0) <
            (existingMovie?.watchedSeconds ?? 0)) {
          movie.watchedSeconds = existingMovie?.watchedSeconds;
        }
        if ((movie.watchedPercentage ?? 0) <
            (existingMovie?.watchedPercentage ?? 0)) {
          movie.watchedPercentage = existingMovie?.watchedPercentage;
        }

        entriesById[movieId] = _WatchlistEntry(
          movie: movie,
          isActive: true,
          isGifted: entriesById[movieId]?.isGifted ?? false,
          isDownloaded: true,
          giftInfo: entriesById[movieId]?.giftInfo,
        );
      }
    }

    return entriesById.values.where((entry) {
      if (isOffline) {
        return entry.isDownloaded;
      }

      switch (selectedFilter) {
        case WatchlistFilter.available:
          return true;
        case WatchlistFilter.downloaded:
          return entry.isDownloaded;
        case WatchlistFilter.gifted:
          return true;
        case WatchlistFilter.expired:
          return true;
      }
    }).toList();
  }

  Widget _netflixCard(BuildContext context, _WatchlistEntry content) {
    final theme = Theme.of(context);
    final lang = AppLocalizations.of(context)!;
    final item = content.movie;
    // Android TV: compact 16:9 tile type and badges for the 4-column grid.
    final isAndroidTv = ResponsiveWidget.isAndroidTv(context);
    final double radius = isAndroidTv ? TvDesign.cardRadius : 16;
    final double inset = isAndroidTv ? 10 : 12;

    // `deleteSelected`: Android TV remote has the Delete button selected.
    Widget buildCard({bool deleteSelected = false}) => ClipRRect(
      borderRadius: BorderRadius.circular(radius),
      child: Stack(
        children: [
          Positioned.fill(
            child: _posterBackground(item, cover: isAndroidTv),
          ),
          Positioned.fill(
            child: Container(
              decoration: const BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [
                    Colors.transparent,
                    Colors.black54,
                    Colors.black87,
                  ],
                ),
              ),
            ),
          ),
          Positioned(
            left: inset,
            right: inset,
            bottom: inset,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  item.title ?? '',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: Colors.white,
                    fontSize: isAndroidTv ? 12.5 : 14,
                    fontWeight: isAndroidTv ? FontWeight.w700 : FontWeight.w600,
                  ),
                ),
                SizedBox(height: isAndroidTv ? 2 : 4),
                Row(
                  children: [
                    Icon(Icons.schedule,
                        size: isAndroidTv ? 11 : 12, color: Colors.white70),
                    const SizedBox(width: 4),
                    if (isAndroidTv)
                      Flexible(
                        child: Text(
                          item.rentlDuration ?? lang.cardNotApplicable,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            color: Colors.white70,
                            fontSize: 10.5,
                          ),
                        ),
                      )
                    else
                      Text(
                        item.rentlDuration ?? lang.cardNotApplicable,
                        style: const TextStyle(
                          color: Colors.white70,
                          fontSize: 12,
                        ),
                      ),
                  ],
                ),
              ],
            ),
          ),

          // ❌ Expired overlay
          if (content.active == false)
            Positioned.fill(
              child: Container(
                color: Colors.black.withOpacity(0.55),
                alignment: Alignment.center,
                child: Text(
                  lang.watchlistExpired,
                  style: TextStyle(
                    color: Colors.redAccent,
                    fontSize: isAndroidTv ? 13 : 16,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
            ),

          // 🎁 Gifted badge
          if (content.isGifted == true)
            Positioned(
              top: 8,
              left: 8,
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                  color: theme.primaryColor,
                  borderRadius: BorderRadius.circular(4),
                ),
                child: Text(
                  lang.watchlistGifted,
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 11,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ),
          if (content.isDownloaded)
            Positioned(
              top: 8,
              right: 8,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                    decoration: BoxDecoration(
                      color: Colors.black87,
                      borderRadius: BorderRadius.circular(6),
                      border: Border.all(color: Colors.white24),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Icon(Icons.download_done_rounded,
                            color: Colors.white, size: 12),
                        const SizedBox(width: 4),
                        Text(
                          lang.watchlistOffline,
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 11,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 6),
                  Tooltip(
                    message: lang.watchlistDeleteDownload,
                    child: OttTvActionHighlight(
                      selected: deleteSelected,
                      child: Material(
                      color: Colors.black87,
                      shape: const CircleBorder(
                        side: BorderSide(color: Colors.white24),
                      ),
                      child: IconButton(
                        visualDensity: VisualDensity.compact,
                        constraints: isAndroidTv
                            ? const BoxConstraints.tightFor(
                                width: 26, height: 26)
                            : const BoxConstraints.tightFor(
                                width: 32, height: 32),
                        padding: EdgeInsets.zero,
                        icon: Icon(Icons.delete_outline,
                            color: Colors.white, size: isAndroidTv ? 15 : 18),
                        onPressed: () => _deleteDownload(item),
                      ),
                    ),
                    ),
                  ),
                ],
              ),
            ),
          if ((item.watchedPercentage ?? 0) > 0 &&
              (item.watchedPercentage ?? 0) < 95)
            Positioned(
              left: 0,
              right: 0,
              bottom: 0,
              child: LinearProgressIndicator(
                value: (item.watchedPercentage! / 100).clamp(0.0, 1.0),
                minHeight: isAndroidTv ? 3 : 4,
                backgroundColor: Colors.white24,
                valueColor: AlwaysStoppedAnimation<Color>(theme.primaryColor),
              ),
            ),
        ],
      ),
    );
    final card = buildCard();

    if (ResponsiveWidget.isMobile(context)) {
      return GestureDetector(
        onTap: content.active == true ? () => _openContent(item) : null,
        child: card,
      );
    }

    final VoidCallback? onTap = content.active == true
        ? () => _openContent(item)
        // Android TV: keep expired titles focusable so the remote can still
        // scroll past them, and explain why they don't play.
        : isAndroidTv
            ? () => CustomToast.show(
                  context,
                  lang.watchlistExpired,
                  isSuccess: false,
                )
            : null;

    if (isAndroidTv && content.isDownloaded) {
      // Android TV: Up from the card selects the top-right Delete button
      // (which the remote otherwise can't reach), OK deletes, Down returns.
      return OttTvActionCard(
        onTap: onTap,
        onAction: () => _deleteDownload(item),
        actionDirection: TraversalDirection.up,
        borderRadius: radius,
        scale: TvDesign.cardFocusScale,
        builder: (context, actionSelected) =>
            buildCard(deleteSelected: actionSelected),
      );
    }

    return OttTvFocus(
      onTap: onTap,
      borderRadius: radius,
      scale: TvDesign.cardFocusScale,
      semanticLabel: isAndroidTv ? item.title : null,
      child: card,
    );
  }

  Widget _posterBackground(Content item, {bool cover = false}) {
    final posterUrl =
        item.posterUrlList?.isNotEmpty == true ? item.posterUrlList!.first : '';

    if (cover) {
      // Android TV: keep the titled fallback for downloads without art.
      if (posterUrl.isEmpty) return _offlinePosterFallback(item);
      return FilmytellPosterImage(
        posterUrl: posterUrl,
        // Android TV: fill the 16:9 tile edge to edge.
        fit: BoxFit.cover,
        fallbackIconSize: 42,
        fallbackIcon: Icons.movie_creation_outlined,
      );
    }

    return ResponsivePosterImage(
      imageUrl: posterUrl,
      imageUrls: item.posterUrlList,
      fit: BoxFit.contain,
      alignment: Alignment.center,
      backgroundColor: Colors.black,
      fallbackBuilder: () => _offlinePosterFallback(item),
    );
  }

  Widget _offlinePosterFallback(Content item) {
    return Container(
      color: Colors.black26,
      alignment: Alignment.center,
      padding: const EdgeInsets.all(24),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          const Icon(Icons.movie_creation_outlined,
              color: Colors.white70, size: 42),
          const SizedBox(height: 10),
          Text(
            item.title ?? AppLocalizations.of(context)!.cardTypeMovie,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            textAlign: TextAlign.center,
            style: const TextStyle(
              color: Colors.white,
              fontWeight: FontWeight.w600,
            ),
          ),
        ],
      ),
    );
  }

  Widget _emptyState(ThemeData theme, {bool showSegmentedToggle = true}) {
    final lang = AppLocalizations.of(context)!;
    final emptyTitle = isOffline || selectedFilter == WatchlistFilter.downloaded
        ? lang.watchlistNoDownloadedContentFound
        : lang.noContentFound;
    final isAndroidTv = ResponsiveWidget.isAndroidTv(context);
    return Column(
      children: [
        if (showSegmentedToggle) _segmentedToggle(theme),
        const Spacer(),
        Icon(Icons.video_library_outlined,
            size: isAndroidTv ? 48 : 80,
            color: theme.canvasColor.withOpacity(0.6)),
        const SizedBox(height: 12),
        Text(
          emptyTitle,
          style: TextStyle(
            color: theme.canvasColor,
            fontSize: isAndroidTv ? 13 : 16,
          ),
        ),
        const Spacer(),
      ],
    );
  }
}

class _WatchlistEntry {
  const _WatchlistEntry({
    required this.movie,
    required this.isActive,
    required this.isGifted,
    required this.isDownloaded,
    this.giftInfo,
  });

  final Content movie;
  final bool isActive;
  final bool isGifted;
  final bool isDownloaded;

  /// Gift dates / status (gifted items only), shown on Gifted To You cards.
  final GiftedContentInfo? giftInfo;

  bool get active => isActive;
}
