import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:ott/app/core/constant/api_constant.dart';
import 'package:ott/app/core/network/api_helper.dart';
import 'package:ott/app/core/services/DeepLinkService.dart';
import 'package:ott/app/core/services/wallet_platform.dart';
import 'package:ott/app/core/utils/release_date_formatter.dart';
import 'package:ott/app/widgets/content_share_sheet.dart';
import 'package:ott/app/pages/watchlist%20page/component/DisplayTrailer.dart';
import 'package:ott/app/pages/wallet%20page/MovieBillingPage.dart';
import 'package:ott/app/pages/wallet%20page/SeriesBillingPage.dart';
import 'package:ott/app/pages/watchlist%20page/component/playMoviePage.dart';
import 'package:ott/app/pages/movie%20details%20page/component/actionButtonWidget.dart';
import 'package:ott/app/provider/themeProvider.dart';
import 'package:ott/app/provider/dashboardProvider.dart';
import 'package:ott/app/provider/offline_download_provider.dart';
import 'package:ott/app/provider/series_provider.dart';
import 'package:ott/app/provider/videoProvider.dart';
import 'package:ott/app/route/route_observer.dart';
import 'package:ott/app/widgets/StarRatingWidget.dart';
import 'package:ott/app/widgets/api_error_view.dart';
import 'package:ott/app/widgets/customtextfield.dart';
import 'package:ott/app/widgets/review_input_field.dart';
import 'package:ott/app/widgets/show_toast.dart';
import 'package:ott/data/models/cast_member.dart';
import 'package:ott/data/models/content.dart';
import 'package:ott/data/models/seriesModel.dart';
import 'package:ott/device/utils/ResponsiveWidget.dart';
import 'package:ott/l10n/app_localizations.dart';
import 'package:provider/provider.dart';

import '../../provider/playMediaProvider.dart';
import '../movie details page/component/displayStar.dart';
import '../movie details page/component/starRating.dart';
import 'package:ott/app/widgets/content_detail_app_bar.dart';

class SeriesDetailsPage extends StatefulWidget {
  final int seriesId;
  final Content content;

  const SeriesDetailsPage({
    super.key,
    required this.seriesId,
    required this.content,
  });

  @override
  State<SeriesDetailsPage> createState() => _SeriesDetailsPageState();
}

class _SeriesDetailsPageState extends State<SeriesDetailsPage>
    with RouteAware, WidgetsBindingObserver {
  /// Feature flag to control whether individual episode purchase is available.
  /// Temporarily set to false per business requirement.
  static const bool showEpisodePurchaseOption = false;

  /// Feature flag to control whether the Gallery section (and its trailer) is rendered.
  /// Temporarily set to false per business requirement.
  static const bool showGallerySection = false;
  int _selectedSeasonIndex = 0;
  final TrailerPreviewController _trailerController =
      TrailerPreviewController();
  final TrailerPreviewController _teaserController = TrailerPreviewController();
  final ScrollController _tvScrollController = ScrollController();
  final FocusNode _heroFocusNode = FocusNode(debugLabel: 'seriesHero');
  Timer? _heroTrailerTimer;
  bool _isHeroTrailerPlaying = false;
  bool _isEpisodePlaybackActive = false;
  final ApiHelper _apiHelper = ApiHelper();
  List<CastMember> _seasonCastList = [];
  List<CastMember> _seasonCrewList = [];
  bool _isLoadingSeasonCast = false;
  int? _loadedSeasonId;
  PageRoute<dynamic>? _route;

  /// Set once the trailer has been stopped because the user scrolled it out
  /// of view; cleared when the page is scrolled back to the top. Prevents
  /// repeated stop calls and stops queued autoplay while the trailer is hidden.
  bool _trailerStoppedByScroll = false;

  /// Layout chosen the last time this page was the visible route. The episode
  /// player forces landscape, which on most iPhones crosses the mobile width
  /// breakpoint; without this the covered page would rebuild into the TV
  /// layout and back, recreating the trailer (which then autoplays in the
  /// background) and losing the scroll position.
  bool? _useMobileLayout;
  bool _holdLayoutWhileCovered = false;
  Timer? _layoutHoldTimer;

  /// Checks whether the user is an eligible paid user for this series.
  /// Returns true if the series is rented/purchased, or if any season or episode is purchased.
  bool _isPaidUser(SeriesProvider provider) {
    if (widget.content.isRental == true) return true;
    final series = provider.series;
    if (series != null) {
      for (final season in series.seasons) {
        if (season.isSeasonPurchased) return true;
        for (final episode in season.episodes) {
          if (episode.isPurchased) return true;
        }
      }
    }
    return false;
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    Future.microtask(() {
      _loadInitialData();
      context.read<PlayMediaProvider>().loadLocalResumes();
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final route = ModalRoute.of(context);
    if (route is PageRoute<dynamic> && route != _route) {
      if (_route != null) {
        routeObserver.unsubscribe(this);
      }
      _route = route;
      routeObserver.subscribe(this, route);
    }
  }

  @override
  void didPushNext() {
    _pauseAllTrailerPreviews();
    _layoutHoldTimer?.cancel();
    _holdLayoutWhileCovered = true;
  }

  @override
  void didPopNext() {
    // Keep the frozen layout until the screen orientation has been restored
    // (see _resolveUseMobileLayout); release it after a short fallback in
    // case the device size genuinely changed while the page was covered.
    _layoutHoldTimer?.cancel();
    _layoutHoldTimer = Timer(const Duration(seconds: 2), () {
      if (mounted && _holdLayoutWhileCovered) {
        setState(() => _holdLayoutWhileCovered = false);
      }
    });
    if (!_isMobileLayout(context)) {
      _queueHeroTrailerAutoplay();
    }
  }

  bool _isMobileLayout(BuildContext context) =>
      _useMobileLayout ?? ResponsiveWidget.isMobile(context);

  bool _resolveUseMobileLayout(BuildContext context) {
    final isMobileNow = ResponsiveWidget.isMobile(context);
    if (_holdLayoutWhileCovered && _useMobileLayout != null) {
      final routeIsCurrent = ModalRoute.of(context)?.isCurrent ?? true;
      if (!routeIsCurrent || isMobileNow != _useMobileLayout) {
        return _useMobileLayout!;
      }
      _holdLayoutWhileCovered = false;
      _layoutHoldTimer?.cancel();
    }
    return _useMobileLayout = isMobileNow;
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.inactive ||
        state == AppLifecycleState.paused ||
        state == AppLifecycleState.detached) {
      _pauseAllTrailerPreviews();
    } else if (state == AppLifecycleState.resumed &&
        (ModalRoute.of(context)?.isCurrent ?? true) &&
        !_isMobileLayout(context)) {
      _queueHeroTrailerAutoplay();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    routeObserver.unsubscribe(this);
    _trailerController.pause?.call();
    _trailerController.stopAudio?.call();
    _teaserController.pause?.call();
    _teaserController.stopAudio?.call();
    _heroTrailerTimer?.cancel();
    _layoutHoldTimer?.cancel();
    _tvScrollController.dispose();
    _heroFocusNode.dispose();
    super.dispose();
  }

  void _pauseAllTrailerPreviews() {
    _stopHeroTrailer();
    _teaserController.pause?.call();
  }

  Future<void> _loadInitialData() async {
    final provider = context.read<SeriesProvider>();
    await provider.fetchSeriesDetails(widget.seriesId);
    await context
        .read<VideoProvider>()
        .getRatingReview(widget.content.id ?? widget.seriesId);

    if (!mounted) return;

    final seasons = provider.series?.seasons ?? [];
    if (seasons.isNotEmpty) {
      await _loadSeasonCast(seasons[_selectedSeasonIndex].seasonId);
    } else {
      await _loadSeasonCast(0);
    }
  }

  Future<void> _loadSeasonCast(int seasonId) async {
    if (_isLoadingSeasonCast && _loadedSeasonId == seasonId) {
      return;
    }

    setState(() {
      _isLoadingSeasonCast = true;
      _loadedSeasonId = seasonId;
    });

    try {
      final contentId = widget.content.id ?? widget.seriesId;
      List<CastMember> parsedCast = [];
      List<CastMember> parsedCrew = [];

      // 1. Primary: Try getCastByContentIdAndSeasonId if seasonId > 0
      if (seasonId > 0) {
        try {
          final response = await _apiHelper.getApi(
            ApiConstant.getCastByContentIdAndSeasonId(contentId, seasonId),
          );
          if (response.statusCode == 200) {
            final resBody = jsonDecode(response.body);
            final extracted = _extractCastAndCrew(resBody, seasonId: seasonId);
            parsedCast = extracted.cast;
            parsedCrew = extracted.crew;
          }
        } catch (_) {}
      }

      // 2. Fallback to getCastByContentId if both are empty
      if (parsedCast.isEmpty && parsedCrew.isEmpty) {
        try {
          final response = await _apiHelper.getApi(
            ApiConstant.getCastByContentId(contentId),
          );
          if (response.statusCode == 200) {
            final resBody = jsonDecode(response.body);
            final extracted = _extractCastAndCrew(resBody,
                seasonId: seasonId > 0 ? seasonId : null);
            parsedCast = extracted.cast;
            parsedCrew = extracted.crew;
          }
        } catch (_) {}
      }

      // 3. Fallbacks from Content metadata if still empty
      if (parsedCast.isEmpty) {
        parsedCast = (widget.content.castList ?? const [])
            .where((name) => name.trim().isNotEmpty)
            .map((name) => CastMember(name: name.trim(), role: 'Cast'))
            .toList();
      }
      if (parsedCrew.isEmpty) {
        parsedCrew = (widget.content.directorList ?? const [])
            .where((name) => name.trim().isNotEmpty)
            .map((name) => CastMember(name: name.trim(), role: 'Director'))
            .toList();
      }

      if (!mounted) return;
      setState(() {
        _seasonCastList = parsedCast;
        _seasonCrewList = parsedCrew;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _seasonCastList = [];
        _seasonCrewList = [];
      });
    } finally {
      if (!mounted) return;
      setState(() {
        _isLoadingSeasonCast = false;
      });
    }
  }

  _ParsedCastCrew _extractCastAndCrew(dynamic jsonBody, {int? seasonId}) {
    final allMembers = <CastMember>[];
    final explicitCast = <CastMember>[];
    final explicitCrew = <CastMember>[];

    if (jsonBody is Map) {
      final map = Map<String, dynamic>.from(jsonBody);
      final dynamic rawData = map['data'] ?? map;

      if (rawData is Map) {
        final dataMap = Map<String, dynamic>.from(rawData);

        if (dataMap['cast'] is List) {
          for (final item in dataMap['cast'] as List) {
            if (item is Map) explicitCast.add(CastMember.fromJson(item));
          }
        }
        if (dataMap['crew'] is List) {
          for (final item in dataMap['crew'] as List) {
            if (item is Map) explicitCrew.add(CastMember.fromJson(item));
          }
        }
        if (dataMap['castAndCrew'] is List) {
          for (final item in dataMap['castAndCrew'] as List) {
            if (item is Map) allMembers.add(CastMember.fromJson(item));
          }
        }
      } else if (rawData is List) {
        for (final item in rawData) {
          if (item is Map) allMembers.add(CastMember.fromJson(item));
        }
      }
    } else if (jsonBody is List) {
      for (final item in jsonBody) {
        if (item is Map) allMembers.add(CastMember.fromJson(item));
      }
    }

    bool matchesSeason(CastMember m) =>
        seasonId == null ||
        m.seasonId == null ||
        m.seasonId == 0 ||
        m.seasonId == seasonId;

    final filteredExplicitCast = explicitCast.where(matchesSeason).toList();
    final filteredExplicitCrew = explicitCrew.where(matchesSeason).toList();
    final filteredAll = allMembers.where(matchesSeason).toList();

    final resultCast = <CastMember>[...filteredExplicitCast];
    final resultCrew = <CastMember>[...filteredExplicitCrew];

    for (final member in filteredAll) {
      if (_isCastMember(member)) {
        resultCast.add(member);
      } else {
        resultCrew.add(member);
      }
    }

    return _ParsedCastCrew(resultCast, resultCrew);
  }

  static bool _isCastMember(CastMember member) {
    final role = member.role?.toLowerCase().trim() ?? '';
    if (role.isEmpty) return true;

    const crewKeywords = {
      'director',
      'producer',
      'writer',
      'cinematograph',
      'editor',
      'music',
      'composer',
      'singer',
      'sound',
      'creator',
      'screenplay',
      'dialogue',
      'story',
      'choreograph',
      'action',
      'stunt',
      'crew',
      'dop',
      'art director',
      'costume',
    };

    return !crewKeywords.any(role.contains);
  }

  @override
  Widget build(BuildContext context) {
    final theme = context.watch<ThemeProvider>().getTheme;
    // Series & Mini Series share this page. Phones / tablets: the shared
    // compact red detail app bar (same as Movie & Short Film). Large
    // landscape (TV / desktop) keeps the cinematic hero with its own back
    // button.
    final showDetailAppBar = !ResponsiveWidget.isTv(context);
    final loadedTitle =
        context.select<SeriesProvider, String?>((p) => p.series?.title);

    return Scaffold(
      backgroundColor: theme.scaffoldBackgroundColor,
      appBar: showDetailAppBar
          ? ContentDetailAppBar(
              title: loadedTitle ?? widget.content.title,
              rating: widget.content.ratings,
            )
          : null,
      body: NotificationListener<ScrollNotification>(
        onNotification: (notification) {
          _handleTrailerScrollNotification(notification);
          return false;
        },
        child: Consumer<SeriesProvider>(
        builder: (context, provider, _) {
          // A refetch (after a purchase) keeps the loaded page visible; the
          // spinner / error only replace the page when this series has not
          // been loaded yet (never shows a different, stale series).
          final loaded = provider.series;
          final hasThisSeries =
              loaded != null && loaded.id == widget.seriesId;

          if (provider.isLoading && !hasThisSeries) {
            return Center(
              child: CircularProgressIndicator(color: theme.primaryColor),
            );
          }

          final fetchFailure = provider.fetchFailure;
          if (fetchFailure != null && !hasThisSeries) {
            return ApiErrorView(
              failure: fetchFailure,
              onRetry: () => provider.fetchSeriesDetails(widget.seriesId),
            );
          }

          // Content that does not exist (or an unusable answer) for this
          // series: the existing "Content Unavailable" page.
          if (!hasThisSeries) {
            return Scaffold(
              backgroundColor: theme.scaffoldBackgroundColor,
              appBar: showDetailAppBar
                  ? null
                  : AppBar(
                leading: IconButton(
                  icon: const Icon(Icons.arrow_back_ios_new_rounded),
                  color: Colors.white,
                  onPressed: () => Navigator.of(context).maybePop(),
                ),
                backgroundColor: Colors.transparent,
                elevation: 0,
              ),
              body: Center(
                child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        LucideIcons.alertCircle,
                        color: theme.primaryColor,
                        size: 46,
                      ),
                      const SizedBox(height: 14),
                      Text(
                        'Content Unavailable',
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          color: theme.canvasColor,
                          fontSize: ResponsiveWidget.isMobile(context) ? 18 : 22,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      const SizedBox(height: 8),
                      Text(
                        provider.error ??
                            AppLocalizations.of(context)!
                                .detailsContentUnavailable,
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          color: theme.canvasColor.withValues(alpha: 0.7),
                          fontSize: ResponsiveWidget.isMobile(context) ? 14 : 16,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            );
          }

          final series = provider.series!;
          List<SeasonEntity> seasons = series.seasons;
          if (!_resolveUseMobileLayout(context)) {
            return _buildCinematicTvDetails(context, series, seasons, theme);
          }

          if (seasons.isEmpty) {
            return CustomScrollView(
              slivers: [
                _buildHero(series, theme),
                SliverToBoxAdapter(
                  child: Padding(
                    padding: EdgeInsets.symmetric(
                      horizontal: ResponsiveWidget.isDesktop(context) ? 64 : 16,
                      vertical: 20,
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        _buildTitleBlock(series, theme),
                        const SizedBox(height: 24),
                        Text(
                          AppLocalizations.of(context)!.detailsNoSeasonsYet,
                          style: TextStyle(
                            color: theme.canvasColor.withValues(alpha: 0.7),
                            fontSize: 16,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        const SizedBox(height: 26),
                        _buildDetailsSection(context, widget.content, theme),
                        if (showGallerySection) ...[
                          const SizedBox(height: 32),
                          _buildGallery(widget.content),
                        ],
                        if (_isPaidUser(provider)) ...[
                          const SizedBox(height: 32),
                          _buildRatingAndReviewsSection(context, widget.content),
                        ],
                      ],
                    ),
                  ),
                ),
              ],
            );
          }

          if (_selectedSeasonIndex >= seasons.length) {
            _selectedSeasonIndex = 0;
          }

          SeasonEntity season = seasons[_selectedSeasonIndex];

          if (_loadedSeasonId != season.seasonId && !_isLoadingSeasonCast) {
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (mounted) {
                _loadSeasonCast(season.seasonId);
              }
            });
          }

          return CustomScrollView(
            slivers: [
              _buildHero(series, theme),
              SliverToBoxAdapter(
                child: Padding(
                  padding: EdgeInsets.symmetric(
                    horizontal: ResponsiveWidget.isDesktop(context) ? 64 : 16,
                    vertical: 1,
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      _buildTitleBlock(series, theme),
                      const SizedBox(height: 20),
                      _buildSeasonSelector(seasons, theme),
                      const SizedBox(height: 20),
                      _buildSeasonInfo(context, season, theme),
                      if (_seasonCastList.isNotEmpty ||
                          _seasonCrewList.isNotEmpty ||
                          (widget.content.castList?.isNotEmpty ?? false) ||
                          (widget.content.directorList?.isNotEmpty ?? false) ||
                          (_isLoadingSeasonCast &&
                              _loadedSeasonId == season.seasonId)) ...[
                        const SizedBox(height: 16),
                        _buildCastSection(context, season, theme),
                      ],
                      const SizedBox(height: 16),
                      if (season.episodes.isEmpty)
                        Padding(
                          padding: const EdgeInsets.symmetric(vertical: 24.0),
                          child: Center(
                            child: Text(
                              AppLocalizations.of(context)!.detailsNoEpisodesYet,
                              style: TextStyle(
                                color: theme.canvasColor.withOpacity(0.68),
                                fontSize: 15,
                              ),
                            ),
                          ),
                        )
                      else
                        ...season.episodes
                            .map((e) => _episodeTile(context, season, e, theme)),
                      Divider(),
                      const SizedBox(height: 26),
                      _buildDetailsSection(context, widget.content, theme),
                      if (showGallerySection) ...[
                        const SizedBox(height: 32),
                        _buildGallery(widget.content),
                      ],
                      if (_isPaidUser(provider)) ...[
                        const SizedBox(height: 32),
                        _buildRatingAndReviewsSection(context, widget.content),
                      ],
                      const SizedBox(height: 60),
                    ],
                  ),
                ),
              ),
            ],
          );
        },
        ),
      ),
    );
  }

  Widget _buildCinematicTvDetails(
    BuildContext context,
    SeriesEntity series,
    List<SeasonEntity> seasons,
    ThemeData theme,
  ) {
    if (seasons.isNotEmpty && _selectedSeasonIndex >= seasons.length) {
      _selectedSeasonIndex = 0;
    }

    final season = seasons.isEmpty ? null : seasons[_selectedSeasonIndex];
    if (season != null &&
        _loadedSeasonId != season.seasonId &&
        !_isLoadingSeasonCast) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _loadSeasonCast(season.seasonId);
      });
    }

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted &&
          !_isEpisodePlaybackActive &&
          !_isHeroTrailerPlaying &&
          _heroTrailerTimer == null) {
        _queueHeroTrailerAutoplay();
      }
    });

    return Shortcuts(
      shortcuts: const {
        SingleActivator(LogicalKeyboardKey.select): ActivateIntent(),
        SingleActivator(LogicalKeyboardKey.enter): ActivateIntent(),
        SingleActivator(LogicalKeyboardKey.space): ActivateIntent(),
        SingleActivator(LogicalKeyboardKey.escape): DismissIntent(),
        SingleActivator(LogicalKeyboardKey.goBack): DismissIntent(),
        SingleActivator(LogicalKeyboardKey.browserBack): DismissIntent(),
      },
      child: Actions(
        actions: {
          DismissIntent: CallbackAction<DismissIntent>(
            onInvoke: (_) {
              if (Navigator.canPop(context)) Navigator.pop(context);
              return null;
            },
          ),
        },
        child: FocusTraversalGroup(
          policy: OrderedTraversalPolicy(),
          child: ColoredBox(
            color: theme.scaffoldBackgroundColor,
            child: CustomScrollView(
              controller: _tvScrollController,
              slivers: [
                SliverToBoxAdapter(
                  child: _buildCinematicHero(context, series, seasons, theme),
                ),
                SliverToBoxAdapter(
                  child: Padding(
                    padding: EdgeInsets.fromLTRB(
                      ResponsiveWidget.isDesktop(context) ? 64 : 32,
                      8,
                      ResponsiveWidget.isDesktop(context) ? 64 : 32,
                      56,
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        if (seasons.isEmpty)
                          _buildTvSectionTitle(
                              theme,
                              AppLocalizations.of(context)!
                                  .detailsEpisodesComingSoon)
                        else ...[
                          _buildTvSectionTitle(
                              theme,
                              AppLocalizations.of(context)!
                                  .detailsSeasonsAndEpisodes),
                          const SizedBox(height: 14),
                          _buildTvSeasonSelector(seasons, theme),
                          const SizedBox(height: 22),
                          _buildTvSeasonHeader(context, season!, theme),
                          const SizedBox(height: 18),
                          _buildTvEpisodeRail(context, season, theme),
                        ],
                        if (_seasonCastList.isNotEmpty ||
                            _seasonCrewList.isNotEmpty ||
                            (widget.content.castList?.isNotEmpty ?? false) ||
                            (widget.content.directorList?.isNotEmpty ??
                                false) ||
                            (_isLoadingSeasonCast &&
                                _loadedSeasonId == season?.seasonId)) ...[
                          const SizedBox(height: 34),
                          _buildTvCastSection(context, season, theme),
                        ],
                        const SizedBox(height: 34),
                        _buildTvRecommendationRails(context, theme),
                        const SizedBox(height: 34),
                        _buildDetailsSection(context, widget.content, theme),
                        if (showGallerySection) ...[
                          const SizedBox(height: 28),
                          _buildGallery(widget.content),
                        ],
                        if (_isPaidUser(context.watch<SeriesProvider>())) ...[
                          const SizedBox(height: 28),
                          _buildRatingAndReviewsSection(
                              context, widget.content),
                        ],
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildCinematicHero(
    BuildContext context,
    SeriesEntity series,
    List<SeasonEntity> seasons,
    ThemeData theme,
  ) {
    final size = MediaQuery.of(context).size;
    final heroHeight = (size.height * 0.78).clamp(560.0, 760.0);
    final resume = _findResumeEpisode(context, seasons);
    final trailerUrl = widget.content.teaserOrTrailerUrl;

    return Focus(
      focusNode: _heroFocusNode,
      autofocus: true,
      onFocusChange: (hasFocus) {
        if (hasFocus && !_isEpisodePlaybackActive) {
          _queueHeroTrailerAutoplay();
        } else {
          _stopHeroTrailer();
        }
      },
      child: SizedBox(
        height: heroHeight,
        child: Stack(
          fit: StackFit.expand,
          children: [
            Image.network(
              series.posterUrl,
              fit: BoxFit.cover,
              errorBuilder: (_, __, ___) => Container(color: Colors.black),
            ),
            Container(
              decoration: const BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.centerRight,
                  end: Alignment.centerLeft,
                  colors: [Colors.black12, Colors.black87, Colors.black],
                  stops: [0, 0.48, 1],
                ),
              ),
            ),
            Container(
              decoration: const BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [Colors.black54, Colors.transparent, Colors.black],
                  stops: [0, 0.45, 1],
                ),
              ),
            ),
            if (ResponsiveWidget.isTv(context))
              Positioned(
                left: ResponsiveWidget.isDesktop(context) ? 64 : 32,
                top: MediaQuery.of(context).padding.top + 24,
                child: _buildTvBackButton(theme),
              ),
            Positioned(
              left: ResponsiveWidget.isDesktop(context) ? 64 : 32,
              right: size.width * 0.42,
              bottom: 54,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    series.title,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: Colors.white,
                      fontSize: ResponsiveWidget.isDesktop(context) ? 56 : 42,
                      height: 1.02,
                      fontWeight: FontWeight.w900,
                    ),
                  ),
                  const SizedBox(height: 16),
                  _buildTvMetaRow(series, seasons, theme),
                  const SizedBox(height: 16),
                  Text(
                    series.description.isNotEmpty
                        ? series.description
                        : (widget.content.description ?? ''),
                    maxLines: 4,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: Colors.white.withValues(alpha: 0.82),
                      fontSize: 17,
                      height: 1.42,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                  const SizedBox(height: 24),
                  _buildTvActionButtons(context, seasons, resume, theme),
                ],
              ),
            ),
            Positioned(
              right: ResponsiveWidget.isDesktop(context) ? 64 : 32,
              bottom: 70,
              width: ResponsiveWidget.isDesktop(context) ? 470 : 380,
              child: AnimatedOpacity(
                duration: const Duration(milliseconds: 500),
                opacity: _isHeroTrailerPlaying ? 1 : 0.74,
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(8),
                    border:
                        Border.all(color: Colors.white.withValues(alpha: 0.14)),
                  ),
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(8),
                    child: TrailerPreview(
                      trailerUrl: trailerUrl,
                      content: widget.content,
                      controller: _trailerController,
                      autoPlay: false,
                      muted: true,
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildTvMetaRow(
    SeriesEntity series,
    List<SeasonEntity> seasons,
    ThemeData theme,
  ) {
    final totalEpisodes =
        seasons.fold<int>(0, (sum, season) => sum + season.episodes.length);
    final releaseYear = _releaseYearText(widget.content.releaseDate);
    final genres = (widget.content.genreList ?? const <String>[])
        .where((item) => item.trim().isNotEmpty)
        .take(2)
        .join(' / ');
    final languages = (widget.content.languageList ?? const <LanguageList>[])
        .map((item) => item.language)
        .whereType<String>()
        .where((item) => item.trim().isNotEmpty)
        .take(2)
        .join(' / ');

    final items = <String>[
      AppLocalizations.of(context)!
          .detailsRatingValue((widget.content.ratings ?? 0).toStringAsFixed(1)),
      if (releaseYear.isNotEmpty) releaseYear,
      if (genres.isNotEmpty) genres,
      if (languages.isNotEmpty) languages,
      if ((widget.content.ageRating ?? '').trim().isNotEmpty)
        widget.content.ageRating!.trim(),
      AppLocalizations.of(context)!.detailsSeasonsCount(seasons.length),
      AppLocalizations.of(context)!.detailsEpisodesCount(totalEpisodes),
    ];

    return Wrap(
      spacing: 10,
      runSpacing: 10,
      children: items.map((item) => _buildTvMetaPill(item, theme)).toList(),
    );
  }

  Widget _buildTvMetaPill(String text, ThemeData theme) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.09),
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: Colors.white.withValues(alpha: 0.12)),
      ),
      child: Text(
        text,
        style: const TextStyle(
          color: Colors.white,
          fontSize: 13,
          fontWeight: FontWeight.w700,
        ),
      ),
    );
  }

  Widget _buildTvBackButton(ThemeData theme) {
    return _TvFocusableScale(
      onPressed: () {
        if (Navigator.canPop(context)) Navigator.pop(context);
      },
      child: IconButton(
        onPressed: () {
          if (Navigator.canPop(context)) Navigator.pop(context);
        },
        style: IconButton.styleFrom(
          backgroundColor: theme.primaryColor,
          foregroundColor: Colors.white,
          fixedSize: const Size(52, 52),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(6)),
        ),
        icon: const Icon(Icons.arrow_back_rounded, size: 28),
      ),
    );
  }

  Widget _buildTvActionButtons(
    BuildContext context,
    List<SeasonEntity> seasons,
    _ResumeEpisode? resume,
    ThemeData theme,
  ) {
    final firstPlayable = _firstPlayableEpisode(seasons);
    return Wrap(
      spacing: 14,
      runSpacing: 14,
      children: [
        _tvActionButton(
          theme: theme,
          label: resume == null
              ? AppLocalizations.of(context)!.watchNow
              : AppLocalizations.of(context)!.detailsResumeWatching,
          icon: resume == null ? Icons.play_arrow_rounded : Icons.restart_alt,
          emphasized: true,
          onPressed: () {
            final target = resume ?? firstPlayable;
            if (target != null) {
              _playEpisode(context, target.season, target.episode);
            } else if (seasons.isNotEmpty &&
                seasons.first.episodes.isNotEmpty) {
              if (showEpisodePurchaseOption) {
                _purchaseEpisode(
                    context, seasons.first, seasons.first.episodes.first);
              } else if (!((widget.content.isRental == true) ||
                      seasons.first.isSeasonPurchased) &&
                  seasons.first.price > 0) {
                _purchaseSeason(context, seasons.first);
              }
            }
          },
        ),
        _tvActionButton(
          theme: theme,
          label: AppLocalizations.of(context)!.watchTrailer,
          icon: Icons.movie_creation_outlined,
          onPressed: _openTrailer,
        ),
        _buildDownloadButton(context, theme),
        _tvActionButton(
          theme: theme,
          label: AppLocalizations.of(context)!.cardShare,
          icon: Icons.ios_share_rounded,
          onPressed: () => showContentShareSheet(
            context,
            widget.content,
            contentType: DeepLinkContentType.series,
            unavailableMessage:
                AppLocalizations.of(context)!.detailsSeriesDetailsUnavailable,
          ),
        ),
        if (!WalletPlatform.isIOS)
          _tvActionButton(
            theme: theme,
            label: AppLocalizations.of(context)!.cardGift,
            icon: LucideIcons.gift,
            onPressed: () => _showGiftDialog(context, widget.content),
          ),
      ],
    );
  }

  Widget _buildDownloadButton(BuildContext context, ThemeData theme) {
    final contentId = widget.content.id;
    final canDownload = contentId != null &&
        widget.content.isDownloadable == true &&
        (widget.content.contentUrl?.trim().isNotEmpty ?? false);
    if (!canDownload) {
      return _tvActionButton(
        theme: theme,
        label: AppLocalizations.of(context)!.detailsDownload,
        icon: Icons.download_rounded,
        onPressed: () => CustomToast.show(
          context,
          AppLocalizations.of(context)!.detailsDownloadNotAvailableSeries,
          isSuccess: false,
        ),
      );
    }

    return Consumer<OfflineDownloadProvider>(
      builder: (context, offlineProvider, _) {
        final isDownloading = offlineProvider.isDownloading(contentId);
        final isDownloaded = offlineProvider.isDownloaded(contentId);
        final progress = offlineProvider.progressFor(contentId);
        return _tvActionButton(
          theme: theme,
          label: isDownloading
              ? AppLocalizations.of(context)!.detailsDownloadingPercent(
                  (progress * 100).clamp(0, 100).toStringAsFixed(0))
              : isDownloaded
                  ? AppLocalizations.of(context)!.detailsDownloaded
                  : AppLocalizations.of(context)!.detailsDownload,
          icon: isDownloaded ? Icons.download_done_rounded : Icons.download,
          onPressed: isDownloading
              ? null
              : () async {
                  final result = isDownloaded
                      ? await offlineProvider.deleteContent(widget.content)
                      : await offlineProvider.downloadContent(widget.content);
                  if (!context.mounted) return;
                  CustomToast.show(
                    context,
                    result['message']?.toString() ??
                        AppLocalizations.of(context)!.detailsDownloadUpdated,
                    isSuccess: result['success'] == true,
                  );
                },
        );
      },
    );
  }

  Widget _tvActionButton({
    required ThemeData theme,
    required String label,
    required IconData icon,
    required VoidCallback? onPressed,
    bool emphasized = false,
  }) {
    return _TvFocusableScale(
      onPressed: onPressed,
      child: ElevatedButton.icon(
        onPressed: onPressed,
        icon: Icon(icon, size: 24),
        label: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis),
        style: ElevatedButton.styleFrom(
          backgroundColor: emphasized
              ? theme.primaryColor
              : theme.primaryColor.withValues(alpha: 0.82),
          foregroundColor: Colors.white,
          disabledBackgroundColor: Colors.white.withValues(alpha: 0.08),
          disabledForegroundColor: Colors.white,
          padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 16),
          minimumSize: const Size(0, 56),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(6)),
          shadowColor: theme.primaryColor.withValues(alpha: 0.45),
          elevation: emphasized ? 12 : 4,
        ),
      ),
    );
  }

  Widget _buildTvSeasonSelector(List<SeasonEntity> seasons, ThemeData theme) {
    return SizedBox(
      height: 58,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        itemCount: seasons.length,
        separatorBuilder: (_, __) => const SizedBox(width: 12),
        itemBuilder: (context, index) {
          final selected = index == _selectedSeasonIndex;
          return _TvFocusableScale(
            onPressed: () {
              setState(() => _selectedSeasonIndex = index);
              _loadSeasonCast(seasons[index].seasonId);
            },
            child: ChoiceChip(
              selected: selected,
              label: Text(AppLocalizations.of(context)!
                  .detailsSeasonN(seasons[index].seasonNumber)),
              selectedColor: theme.primaryColor,
              backgroundColor: Colors.red.withValues(alpha: 0.1),
              labelStyle: TextStyle(
                color: selected
                    ? Colors.white
                    : theme.canvasColor.withOpacity(0.82),
                fontSize: 16,
                fontWeight: FontWeight.w800,
              ),
              padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 14),
              side: BorderSide(color: theme.canvasColor.withOpacity(0.14)),
              onSelected: (_) {
                setState(() => _selectedSeasonIndex = index);
                _loadSeasonCast(seasons[index].seasonId);
              },
            ),
          );
        },
      ),
    );
  }

  Widget _buildTvSeasonHeader(
    BuildContext context,
    SeasonEntity season,
    ThemeData theme,
  ) {
    final isSeasonPurchased =
        (widget.content.isRental == true) || season.isSeasonPurchased;
    final effectiveSeasonPrice = season.price > 0
        ? season.price.toDouble()
        : (widget.content.price != null
            ? widget.content.price!.toDouble()
            : 0.0);
    final canPurchaseSeason = !isSeasonPurchased && effectiveSeasonPrice > 0;
    final priceLabel =
        effectiveSeasonPrice.truncateToDouble() == effectiveSeasonPrice
            ? effectiveSeasonPrice.toInt().toString()
            : effectiveSeasonPrice.toStringAsFixed(2);

    return Row(
      crossAxisAlignment: CrossAxisAlignment.end,
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                AppLocalizations.of(context)!
                    .detailsSeasonTitle(season.seasonNumber, season.title),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: theme.canvasColor,
                  fontSize: 24,
                  fontWeight: FontWeight.w900,
                ),
              ),
              const SizedBox(height: 8),
              Text(
                season.description,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: theme.canvasColor.withOpacity(0.68),
                  fontSize: 15,
                  height: 1.35,
                ),
              ),
            ],
          ),
        ),
        if (widget.content.isFeatured == true)
          _buildReleaseDateHighlight(context, season)
        else if (canPurchaseSeason)
          _tvActionButton(
            theme: theme,
            label: AppLocalizations.of(context)!
                .detailsRentSeasonPrice(priceLabel),
            icon: Icons.lock_open_rounded,
            emphasized: true,
            onPressed: () => _purchaseSeason(context, season),
          ),
      ],
    );
  }

  Widget _buildTvEpisodeRail(
    BuildContext context,
    SeasonEntity season,
    ThemeData theme,
  ) {
    if (season.episodes.isEmpty) {
      return Text(
        AppLocalizations.of(context)!.detailsNoEpisodesYet,
        style:
            TextStyle(color: theme.canvasColor.withOpacity(0.7), fontSize: 16),
      );
    }

    return SizedBox(
      height: 320,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        itemCount: season.episodes.length,
        separatorBuilder: (_, __) => const SizedBox(width: 18),
        itemBuilder: (context, index) {
          return _buildTvEpisodeCard(
            context,
            season,
            season.episodes[index],
            theme,
          );
        },
      ),
    );
  }

  Widget _buildTvEpisodeCard(
    BuildContext context,
    SeasonEntity season,
    EpisodeEntity episode,
    ThemeData theme,
  ) {
    final isSeasonPurchased =
        (widget.content.isRental == true) || season.isSeasonPurchased;
    final canPlay = isSeasonPurchased || episode.isPurchased || episode.isFree;
    final progress = _episodeProgress(context, season, episode);
    final hasProgress = progress > 0.02;

    return _TvFocusableScale(
      width: 360,
      onPressed: () {
        if (canPlay) {
          _playEpisode(context, season, episode);
        } else if (showEpisodePurchaseOption) {
          _purchaseEpisode(context, season, episode);
        } else if (!isSeasonPurchased && season.price > 0) {
          _purchaseSeason(context, season);
        }
      },
      child: Container(
        width: 360,
        decoration: BoxDecoration(
          color: theme.cardColor,
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: theme.canvasColor.withOpacity(0.1)),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            ClipRRect(
              borderRadius:
                  const BorderRadius.vertical(top: Radius.circular(8)),
              child: Stack(
                children: [
                  Container(
                    height: 190,
                    width: 360,
                    color: Colors.black,
                    alignment: Alignment.center,
                    child: Image.network(
                      episode.posterUrl,
                      height: 190,
                      width: 360,
                      fit: BoxFit.contain,
                      alignment: Alignment.center,
                      errorBuilder: (_, __, ___) => Container(
                        height: 190,
                        width: 360,
                        color: Colors.grey.shade900,
                        child: const Icon(Icons.broken_image,
                            color: Colors.white54, size: 34),
                      ),
                    ),
                  ),
                  Positioned.fill(
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        gradient: LinearGradient(
                          begin: Alignment.topCenter,
                          end: Alignment.bottomCenter,
                          colors: [
                            Colors.transparent,
                            Colors.black.withValues(alpha: 0.68),
                          ],
                        ),
                      ),
                    ),
                  ),
                  Center(
                    heightFactor: 3.1,
                    child: Icon(
                      canPlay ? Icons.play_circle_fill : Icons.lock_rounded,
                      color: Colors.white,
                      size: 54,
                    ),
                  ),
                  if (hasProgress)
                    Positioned(
                      left: 0,
                      right: 0,
                      bottom: 0,
                      child: LinearProgressIndicator(
                        value: progress,
                        minHeight: 5,
                        backgroundColor: Colors.white24,
                        valueColor:
                            AlwaysStoppedAnimation<Color>(theme.primaryColor),
                      ),
                    ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.all(14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          episode.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: theme.canvasColor,
                            fontSize: 16,
                            fontWeight: FontWeight.w900,
                          ),
                        ),
                      ),
                      Text(
                        _formatRuntimeToHms(episode.runtime),
                        style: TextStyle(
                          color: theme.canvasColor.withOpacity(0.65),
                          fontSize: 12,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  Text(
                    hasProgress
                        ? AppLocalizations.of(context)!
                            .detailsContinueWatchingPercent(
                                (progress * 100).round())
                        : AppLocalizations.of(context)!
                            .detailsEpisodeN(episode.episodeNumber),
                    style: TextStyle(
                      color: hasProgress
                          ? theme.primaryColor
                          : theme.canvasColor.withOpacity(0.62),
                      fontSize: 12,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    episode.description,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: theme.canvasColor.withOpacity(0.64),
                      height: 1.25,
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

  Widget _buildTvCastSection(
    BuildContext context,
    SeasonEntity? season,
    ThemeData theme,
  ) {
    if (season == null) return const SizedBox.shrink();
    return _buildCastSection(context, season, theme);
  }

  Widget _buildTvRecommendationRails(BuildContext context, ThemeData theme) {
    final rows = context.watch<DashboardProvider>().dashboardData;
    final rails = rows
        .where((row) => (row.movies ?? const <Content>[]).isNotEmpty)
        .take(4)
        .toList();
    if (rails.isEmpty) return const SizedBox.shrink();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (final row in rails) ...[
          _buildTvSectionTitle(theme, _railTitle(row.category)),
          const SizedBox(height: 14),
          SizedBox(
            height: 250,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              itemCount: (row.movies ?? const <Content>[])
                  .where((item) => item.id != widget.content.id)
                  .length,
              separatorBuilder: (_, __) => const SizedBox(width: 16),
              itemBuilder: (context, index) {
                final items = (row.movies ?? const <Content>[])
                    .where((item) => item.id != widget.content.id)
                    .toList();
                return _buildTvRecommendationCard(context, items[index], theme);
              },
            ),
          ),
          const SizedBox(height: 28),
        ],
      ],
    );
  }

  Widget _buildTvRecommendationCard(
    BuildContext context,
    Content content,
    ThemeData theme,
  ) {
    final image = (content.posterUrlList ?? const <String>[]).isNotEmpty
        ? content.posterUrlList!.first
        : '';
    return _TvFocusableScale(
      width: 300,
      onPressed: () {
        if ((content.type ?? '').toLowerCase() == 'series' &&
            content.id != null) {
          Navigator.push(
            context,
            MaterialPageRoute(
              builder: (_) => SeriesDetailsPage(
                seriesId: content.id!,
                content: content,
              ),
            ),
          );
        }
      },
      child: SizedBox(
        width: 300,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            ClipRRect(
              borderRadius: BorderRadius.circular(8),
              child: Container(
                width: 300,
                height: 170,
                color: Colors.black,
                child: Image.network(
                  image,
                  width: 300,
                  height: 170,
                  fit: BoxFit.contain,
                  alignment: Alignment.center,
                  errorBuilder: (_, __, ___) => Container(
                    width: 300,
                    height: 170,
                    color: Colors.grey.shade900,
                    child: const Icon(Icons.movie, color: Colors.white54),
                  ),
                ),
              ),
            ),
            const SizedBox(height: 10),
            Text(
              content.title ?? AppLocalizations.of(context)!.detailsUntitled,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: theme.canvasColor,
                fontWeight: FontWeight.w800,
                fontSize: 15,
              ),
            ),
            const SizedBox(height: 4),
            Text(
              [
                if ((content.ageRating ?? '').isNotEmpty) content.ageRating,
                if ((content.genreList ?? const <String>[]).isNotEmpty)
                  content.genreList!.first,
              ].whereType<String>().join('  |  '),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(color: theme.canvasColor.withOpacity(0.58)),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildTvSectionTitle(ThemeData theme, String title) {
    return Text(
      title,
      style: TextStyle(
        color: theme.primaryColor,
        fontSize: 24,
        fontWeight: FontWeight.w900,
      ),
    );
  }

  String _railTitle(String? category) {
    final raw = category?.trim();
    final lang = AppLocalizations.of(context)!;
    if (raw == null || raw.isEmpty) return lang.detailsMoreLikeThis;
    if (raw.toLowerCase().contains('trending')) return lang.detailsTrending;
    if (raw.toLowerCase().contains('latest')) {
      return lang.detailsRecommendedSeries;
    }
    if (raw.toLowerCase().contains('upcoming')) {
      return lang.detailsRelatedContent;
    }
    return raw;
  }

  bool get _canAutoplayHeroTrailer =>
      !_isEpisodePlaybackActive &&
      !_trailerStoppedByScroll &&
      (_route?.isCurrent ?? true);

  void _queueHeroTrailerAutoplay() {
    if (!_canAutoplayHeroTrailer) return;
    _heroTrailerTimer?.cancel();
    _heroTrailerTimer = Timer(const Duration(seconds: 2), () {
      _heroTrailerTimer = null;
      // Re-check: the page may have been covered or scrolled meanwhile.
      if (!mounted || !_canAutoplayHeroTrailer) return;
      if (_trailerController.canAutoPlay?.call() != true) return;
      _trailerController.mute?.call();
      _trailerController.play?.call();
      setState(() => _isHeroTrailerPlaying = true);
    });
  }

  void _stopHeroTrailer() {
    _heroTrailerTimer?.cancel();
    _heroTrailerTimer = null;
    _trailerController.pause?.call();
    _trailerController.stopAudio?.call();
    _teaserController.pause?.call();
    _teaserController.stopAudio?.call();
    if (_isHeroTrailerPlaying) {
      setState(() => _isHeroTrailerPlaying = false);
    }
  }

  bool _isUpwardScrollNotification(ScrollNotification notification) {
    if (notification.metrics.axis != Axis.vertical) {
      return false;
    }
    if (notification is UserScrollNotification) {
      return notification.direction == ScrollDirection.reverse;
    }
    if (notification is ScrollUpdateNotification) {
      final delta = notification.scrollDelta;
      return delta != null && delta > 0;
    }
    if (notification is OverscrollNotification) {
      return notification.overscroll > 0;
    }
    return false;
  }

  void _handleTrailerScrollNotification(ScrollNotification notification) {
    if (_isUpwardScrollNotification(notification)) {
      _pauseTrailerOnScrollUp();
    } else if (_trailerStoppedByScroll &&
        notification.metrics.axis == Axis.vertical &&
        notification.depth == 0 &&
        notification.metrics.pixels <= notification.metrics.minScrollExtent) {
      // Back at the top: the hero trailer is fully visible again.
      _trailerStoppedByScroll = false;
      if (!_isMobileLayout(context)) _queueHeroTrailerAutoplay();
    }
  }

  void _pauseTrailerOnScrollUp() {
    final isPlaying = _trailerController.isPlaying?.call();
    final isPendingAutoplay = _heroTrailerTimer != null;
    // Once stopped, skip repeated stop calls on every scroll event unless
    // playback has started again in the meantime.
    if (_trailerStoppedByScroll &&
        isPlaying != true &&
        !isPendingAutoplay &&
        !_isHeroTrailerPlaying) {
      return;
    }
    if (_trailerController.pause == null &&
        !isPendingAutoplay &&
        !_isHeroTrailerPlaying) {
      return;
    }
    // Stop even if the trailer is still initializing (isPlaying == false):
    // pausing marks the preview so it will not autoplay once it loads.
    _trailerStoppedByScroll = true;
    _stopHeroTrailer();
  }

  _ResumeEpisode? _firstPlayableEpisode(List<SeasonEntity> seasons) {
    final isSeriesPurchased = widget.content.isRental == true;
    for (final season in seasons) {
      final isSeasonPurchased = isSeriesPurchased || season.isSeasonPurchased;
      for (final episode in season.episodes) {
        if (isSeasonPurchased || episode.isPurchased || episode.isFree) {
          return _ResumeEpisode(season, episode);
        }
      }
    }
    return null;
  }

  _ResumeEpisode? _findResumeEpisode(
    BuildContext context,
    List<SeasonEntity> seasons,
  ) {
    _ResumeEpisode? best;
    int bestSeconds = 0;
    final provider = context.watch<PlayMediaProvider>();
    for (final season in seasons) {
      for (final episode in season.episodes) {
        final seconds = provider.getLocalResume(
          contentId: widget.content.id ?? widget.seriesId,
          seasonId: season.seasonId,
          episodeId: episode.episodeId,
        );
        if (seconds > bestSeconds) {
          bestSeconds = seconds;
          best = _ResumeEpisode(season, episode);
        }
      }
    }
    return bestSeconds > 5 ? best : null;
  }

  double _episodeProgress(
    BuildContext context,
    SeasonEntity season,
    EpisodeEntity episode,
  ) {
    final resumeSeconds = context.watch<PlayMediaProvider>().getLocalResume(
          contentId: widget.content.id ?? widget.seriesId,
          seasonId: season.seasonId,
          episodeId: episode.episodeId,
        );
    return episode.runtime > 0
        ? (resumeSeconds / (episode.runtime * 60)).clamp(0.0, 1.0)
        : 0.0;
  }

  Future<void> _playEpisode(
    BuildContext context,
    SeasonEntity season,
    EpisodeEntity episode,
  ) async {
    final videoUrl = episode.videoUrl?.trim();
    if (videoUrl == null || videoUrl.isEmpty) {
      CustomToast.show(
        context,
        AppLocalizations.of(context)!.cardEpisodeVideoNotAvailable,
        isSuccess: false,
      );
      return;
    }

    if (_isEpisodePlaybackActive) return;
    _isEpisodePlaybackActive = true;

    // Immediately pause trailer and stop trailer audio before initiating episode playback
    _stopHeroTrailer();
    _trailerController.pause?.call();
    _trailerController.stopAudio?.call();
    _teaserController.pause?.call();
    _teaserController.stopAudio?.call();

    if (!context.mounted) {
      _isEpisodePlaybackActive = false;
      return;
    }

    final allSeasons =
        context.read<SeriesProvider>().series?.seasons ?? [season];
    try {
      final shouldRefresh = await Navigator.push<bool>(
        context,
        MaterialPageRoute(
          builder: (_) => PlayMediaPage(
            videoUrl: videoUrl,
            content: widget.content,
            seasonIndex: season.seasonId,
            episodeIndex: episode.episodeId,
            seasons: allSeasons,
          ),
        ),
      );

      if (shouldRefresh == true && context.mounted) {
        context
            .read<DashboardProvider>()
            .getContinueWatchedMovieList("SERIES", forceRefresh: true);
      }
    } finally {
      if (mounted) {
        setState(() {
          _isEpisodePlaybackActive = false;
        });
      } else {
        _isEpisodePlaybackActive = false;
      }
    }
  }

  Future<void> _purchaseEpisode(
    BuildContext context,
    SeasonEntity season,
    EpisodeEntity episode,
  ) async {
    _stopHeroTrailer();
    final result = await Navigator.push<bool>(
      context,
      MaterialPageRoute(
        builder: (_) => SeriesBillingPage(
          seriesId: widget.seriesId,
          episodeId: episode.episodeId,
          amount: episode.price.toDouble(),
          isSeason: false,
          seriesTitle: widget.content.title,
          itemTitle: episode.title,
          rentalDuration: widget.content.rentlDuration,
        ),
      ),
    );

    if (result == true && context.mounted) {
      CustomToast.show(
          context, AppLocalizations.of(context)!.detailsEpisodeUnlocked,
          isSuccess: true);
      final seriesProvider = context.read<SeriesProvider>();
      await seriesProvider.fetchSeriesDetails(widget.seriesId);
      // A failed refresh keeps the loaded page; tell the user (non-blocking).
      final failure = seriesProvider.fetchFailure;
      if (failure != null && context.mounted) {
        CustomToast.show(
            context, failure.message(AppLocalizations.of(context)!),
            isSuccess: false);
      }
    }
  }

  Future<void> _purchaseSeason(
    BuildContext context,
    SeasonEntity season,
  ) async {
    _stopHeroTrailer();
    final effectivePrice = season.price > 0
        ? season.price.toDouble()
        : (widget.content.price != null
            ? widget.content.price!.toDouble()
            : 0.0);
    final result = await Navigator.push<bool>(
      context,
      MaterialPageRoute(
        builder: (_) => SeriesBillingPage(
          seriesId: widget.seriesId,
          seasonId: season.seasonId,
          amount: effectivePrice,
          isSeason: true,
          seriesTitle: widget.content.title,
          itemTitle: season.title,
          rentalDuration: widget.content.rentlDuration,
        ),
      ),
    );

    if (result == true && context.mounted) {
      CustomToast.show(
          context, AppLocalizations.of(context)!.detailsSeasonUnlocked,
          isSuccess: true);
      final seriesProvider = context.read<SeriesProvider>();
      await seriesProvider.fetchSeriesDetails(widget.seriesId);
      // A failed refresh keeps the loaded page; tell the user (non-blocking).
      final failure = seriesProvider.fetchFailure;
      if (failure != null && context.mounted) {
        CustomToast.show(
            context, failure.message(AppLocalizations.of(context)!),
            isSuccess: false);
      }
    }
  }

  Future<void> _openTrailer() async {
    _stopHeroTrailer();
    await Navigator.push(
      context,
      MaterialPageRoute(
        builder: (context) => TrailerPage(
          trailerUrl: widget.content.teaserOrTrailerUrl,
          isTrailerUrl: true,
          content: widget.content,
        ),
      ),
    );
  }

  void _showGiftDialog(BuildContext context, Content seriesContent) {
    if (WalletPlatform.isIOS) return;
    final theme = Theme.of(context);
    final TextEditingController countController = TextEditingController();

    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (dialogContext) {
        return Dialog(
          backgroundColor: theme.cardColor,
          shape:
              RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
          insetPadding:
              const EdgeInsets.symmetric(horizontal: 24, vertical: 24),
          child: Padding(
            padding: const EdgeInsets.all(20),
            child: SizedBox(
              width: 420,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Icon(LucideIcons.gift,
                          color: theme.primaryColor, size: 28),
                      const SizedBox(width: 10),
                      Text(
                        AppLocalizations.of(context)!.detailsGiftThisSeries,
                        style: theme.textTheme.titleLarge
                            ?.copyWith(fontWeight: FontWeight.bold),
                      ),
                    ],
                  ),
                  const SizedBox(height: 16),
                  Text(
                    AppLocalizations.of(context)!
                        .detailsGiftSeriesRecipientsPrompt,
                    style: theme.textTheme.bodyMedium
                        ?.copyWith(color: theme.canvasColor),
                  ),
                  const SizedBox(height: 10),
                  CustomTextField(
                    backgroundColor: theme.scaffoldBackgroundColor,
                    isDigits: true,
                    controller: countController,
                    hintText:
                        AppLocalizations.of(context)!.detailsNumberOfRecipients,
                    textInputType: TextInputType.number,
                  ),
                  const SizedBox(height: 24),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.end,
                    children: [
                      TextButton(
                        onPressed: () => Navigator.pop(dialogContext),
                        child: Text(AppLocalizations.of(context)!.cancel,
                            style: TextStyle(color: theme.canvasColor)),
                      ),
                      const SizedBox(width: 12),
                      ElevatedButton(
                        style: ElevatedButton.styleFrom(
                          backgroundColor: theme.primaryColor,
                          shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(12)),
                          padding: const EdgeInsets.symmetric(
                              horizontal: 24, vertical: 12),
                        ),
                        onPressed: () {
                          final count = int.tryParse(countController.text);
                          if (count == null || count <= 0) {
                            CustomToast.show(
                              dialogContext,
                              AppLocalizations.of(context)!
                                  .detailsEnterValidNumber,
                              isSuccess: false,
                            );
                            return;
                          }

                          Navigator.pop(dialogContext);
                          _stopHeroTrailer();
                          Navigator.push(
                            context,
                            MaterialPageRoute(
                              builder: (context) => MovieBillingPage(
                                movie: seriesContent,
                                giftCount: count,
                              ),
                            ),
                          );
                        },
                        child: Text(
                            AppLocalizations.of(context)!.homeContinue,
                            style: const TextStyle(color: Colors.white)),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        );
      },
    ).whenComplete(countController.dispose);
  }

  String _releaseYearText(dynamic releaseDate) {
    if (releaseDate == null) return '';
    if (releaseDate is DateTime) return releaseDate.year.toString();
    final numeric = releaseDate is int
        ? releaseDate
        : int.tryParse(releaseDate.toString().trim());
    if (numeric != null && numeric > 1000000000) {
      final dt = numeric > 100000000000
          ? DateTime.fromMillisecondsSinceEpoch(numeric)
          : DateTime.fromMillisecondsSinceEpoch(numeric * 1000);
      return dt.year.toString();
    }
    final text = releaseDate.toString().trim();
    if (text.length >= 4) return text.substring(0, 4);
    return text;
  }

  // ---------------- HERO ----------------

  Widget _buildHero(series, ThemeData theme) {
    final bool isMobile = _isMobileLayout(context);
    final bool isTablet = ResponsiveWidget.isTablet(context);

    // Poster band with the trailer, laid out below the shared detail app bar
    // (which stays fixed). Mobile height = 16:9 trailer inset 12pt on each
    // side + 12pt above and below.
    final mobileTrailerHeight =
        (MediaQuery.sizeOf(context).width - 24) * 9 / 16;
    final heroHeight = isMobile
        ? mobileTrailerHeight + 24
        : isTablet
            ? 420.0
            : 560.0;

    return SliverToBoxAdapter(
      key: const ValueKey('seriesDetailHero'),
      child: SizedBox(
        height: heroHeight,
        child: Stack(
          fit: StackFit.expand,
          children: [
            /// 🎬 Background Poster
            Image.network(
              series.posterUrl,
              fit: BoxFit.cover,
              errorBuilder: (_, __, ___) => Container(color: Colors.black),
            ),

            /// 🌗 Gradient overlay
            Container(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: theme.brightness == Brightness.dark
                      ? const [
                          Colors.black87,
                          Colors.black87,
                          Colors.black,
                        ]
                      : [
                          Colors.black54,
                          theme.scaffoldBackgroundColor.withOpacity(0.7),
                          theme.scaffoldBackgroundColor,
                        ],
                ),
              ),
            ),

            /// ▶ Trailer Preview (Responsive)
            if (isMobile)
              _buildMobileTrailer()
            else
              _buildDesktopTabletTrailer(),
          ],
        ),
      ),
    );
  }

  Widget _buildMobileTrailer() {
    return Positioned(
      left: 0,
      right: 0,
      bottom: 12,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(14),
          child: AspectRatio(
            aspectRatio: 16 / 9,
            child: TrailerPreview(
              trailerUrl: widget.content.teaserOrTrailerUrl,
              content: widget.content,
              controller: _trailerController,
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildDesktopTabletTrailer() {
    return Positioned(
      right: 16,
      bottom: 16,
      child: Container(
        height: ResponsiveWidget.isTablet(context) ? 240 : 300,
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(15),
          border: Border.all(
            color: Colors.grey.withValues(alpha: 0.4),
            width: 0.5,
          ),
        ),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(15),
          child: AspectRatio(
            aspectRatio: 16 / 9,
            child: TrailerPreview(
              trailerUrl: widget.content.teaserOrTrailerUrl,
              content: widget.content,
              controller: _trailerController,
            ),
          ),
        ),
      ),
    );
  }

  // ---------------- TITLE BLOCK ----------------

  Widget _buildTitleBlock(series, ThemeData theme) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          series.title,
          style: TextStyle(
            fontSize: ResponsiveWidget.isDesktop(context) ? 32 : 24,
            fontWeight: FontWeight.bold,
            color: theme.primaryColor,
          ),
        ),
        const SizedBox(height: 8),
        Row(
          mainAxisAlignment: MainAxisAlignment.start,
          children: [
            StarRatingWidget(
              rating: double.parse(
                (widget.content.ratings ?? 0.0).toStringAsFixed(2),
              ),
            ),
            Text(
              " (${widget.content.ratingCount ?? 0})",
              maxLines: 5,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                  color: theme.canvasColor.withValues(alpha: 0.7), height: 1.4),
            ),
          ],
        ),
        const SizedBox(height: 8),
        Text(
          series.description,
          maxLines: 5,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
              color: theme.canvasColor.withValues(alpha: 0.7), height: 1.4),
        ),
        const SizedBox(height: 14),
        Wrap(
          spacing: 12,
          runSpacing: 12,
          children: [
            ActionButtonWidget(
              label: AppLocalizations.of(context)!.cardShare,
              icon: Icons.qr_code_2_rounded,
              onTap: () => showContentShareSheet(
                context,
                widget.content,
                contentType: DeepLinkContentType.series,
                unavailableMessage: AppLocalizations.of(context)!
                    .detailsSeriesDetailsUnavailable,
              ),
            ),
            _buildGifting(context, widget.content),
          ],
        ),
      ],
    );
  }

  Widget _buildGifting(BuildContext context, Content seriesContent) {
    if (WalletPlatform.isIOS) return const SizedBox.shrink();
    final theme = Theme.of(context);
    final TextEditingController countController = TextEditingController();

    return ActionButtonWidget(
      label: AppLocalizations.of(context)!.detailsGiftSeries,
      icon: LucideIcons.gift,
      onTap: () {
        showDialog(
          context: context,
          barrierDismissible: false,
          builder: (dialogContext) {
            return Dialog(
              backgroundColor: theme.cardColor,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(16),
              ),
              insetPadding: const EdgeInsets.symmetric(
                horizontal: 24,
                vertical: 24,
              ),
              child: Padding(
                padding: const EdgeInsets.all(20),
                child: SizedBox(
                  width: ResponsiveWidget.isMobile(dialogContext)
                      ? double.infinity
                      : 400,
                  child: Stack(
                    children: [
                      Positioned.fill(
                        child: Icon(
                          LucideIcons.gift,
                          size: 200,
                          color: theme.canvasColor.withValues(alpha: 0.1),
                        ),
                      ),
                      Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Icon(
                                LucideIcons.gift,
                                color: theme.primaryColor,
                                size: 28,
                              ),
                              const SizedBox(width: 10),
                              Text(
                                AppLocalizations.of(context)!
                                    .detailsGiftThisSeries,
                                style: theme.textTheme.titleLarge?.copyWith(
                                  fontWeight: FontWeight.bold,
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 16),
                          Text(
                            AppLocalizations.of(context)!
                                .detailsGiftSeriesRecipientsPrompt,
                            style: theme.textTheme.bodyMedium?.copyWith(
                              color: theme.canvasColor,
                            ),
                          ),
                          const SizedBox(height: 4),
                          CustomTextField(
                            backgroundColor: theme.scaffoldBackgroundColor,
                            isDigits: true,
                            controller: countController,
                            hintText: AppLocalizations.of(context)!
                                .detailsNumberOfRecipients,
                            textInputType: TextInputType.number,
                          ),
                          const SizedBox(height: 24),
                          Row(
                            mainAxisAlignment: MainAxisAlignment.end,
                            children: [
                              TextButton(
                                onPressed: () => Navigator.pop(dialogContext),
                                child: Text(
                                  AppLocalizations.of(context)!.cancel,
                                  style: TextStyle(color: theme.canvasColor),
                                ),
                              ),
                              const SizedBox(width: 12),
                              ElevatedButton(
                                style: ElevatedButton.styleFrom(
                                  backgroundColor: theme.primaryColor,
                                  shape: RoundedRectangleBorder(
                                    borderRadius: BorderRadius.circular(12),
                                  ),
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 24,
                                    vertical: 12,
                                  ),
                                ),
                                onPressed: () {
                                  final count =
                                      int.tryParse(countController.text);
                                  if (count == null || count <= 0) {
                                    CustomToast.show(
                                      dialogContext,
                                      AppLocalizations.of(context)!
                                          .detailsEnterValidNumber,
                                      isSuccess: false,
                                    );
                                    return;
                                  }

                                  Navigator.pop(dialogContext);
                                  _trailerController.pause?.call();
                                  Navigator.push(
                                    context,
                                    MaterialPageRoute(
                                      builder: (context) => MovieBillingPage(
                                        movie: seriesContent,
                                        giftCount: count,
                                      ),
                                    ),
                                  );
                                },
                                child: Text(
                                  AppLocalizations.of(context)!.homeContinue,
                                  style: const TextStyle(color: Colors.white),
                                ),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            );
          },
        ).whenComplete(countController.dispose);
      },
    );
  }

  // ---------------- SEASON SELECTOR ----------------

  Widget _buildSeasonSelector(List seasons, ThemeData theme) {
    return SizedBox(
      height: 40,
      child: ListView.builder(
        scrollDirection: Axis.horizontal,
        itemCount: seasons.length,
        itemBuilder: (context, i) {
          final selected = i == _selectedSeasonIndex;
          return GestureDetector(
            onTap: () {
              setState(() => _selectedSeasonIndex = i);
              _loadSeasonCast(seasons[i].seasonId);
            },
            child: Container(
              margin: const EdgeInsets.only(right: 12),
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
              decoration: BoxDecoration(
                color: selected ? theme.primaryColor : theme.cardColor,
                borderRadius: BorderRadius.circular(10),
              ),
              child: Text(
                AppLocalizations.of(context)!
                    .detailsSeasonN(seasons[i].seasonNumber),
                style: TextStyle(
                  color: selected
                      ? Colors.white
                      : theme.canvasColor.withValues(alpha: 0.7),
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  // ---------------- SEASON INFO ----------------

  Widget _buildSeasonInfo(
      BuildContext context, SeasonEntity season, ThemeData theme) {
    final isSeasonPurchased =
        (widget.content.isRental == true) || season.isSeasonPurchased;
    final effectiveSeasonPrice = season.price > 0
        ? season.price.toDouble()
        : (widget.content.price != null
            ? widget.content.price!.toDouble()
            : 0.0);
    final canPurchaseSeason = !isSeasonPurchased && effectiveSeasonPrice > 0;
    final priceLabel =
        effectiveSeasonPrice.truncateToDouble() == effectiveSeasonPrice
            ? effectiveSeasonPrice.toInt().toString()
            : effectiveSeasonPrice.toStringAsFixed(2);

    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                AppLocalizations.of(context)!
                    .detailsSeasonTitle(season.seasonNumber, season.title),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: theme.canvasColor,
                  fontSize: 18,
                  fontWeight: FontWeight.bold,
                ),
              ),
              const SizedBox(height: 6),
              Text(
                season.description,
                maxLines: 3,
                overflow: TextOverflow.ellipsis,
                style:
                    TextStyle(color: theme.canvasColor.withValues(alpha: 0.7)),
              ),
              const SizedBox(height: 6),
              widget.content.isFeatured == true
                  ? _buildReleaseDateHighlight(context, season)
                  : canPurchaseSeason
                      ? Center(
                          child: ElevatedButton(
                            style: ElevatedButton.styleFrom(
                              backgroundColor: theme.primaryColor,
                              disabledBackgroundColor:
                                  theme.canvasColor.withOpacity(0.2),
                              disabledForegroundColor:
                                  theme.canvasColor.withOpacity(0.6),
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(10),
                              ),
                            ),
                            onPressed: () => _purchaseSeason(context, season),
                            child: FittedBox(
                              fit: BoxFit.scaleDown,
                              child: Text(
                                AppLocalizations.of(context)!
                                    .detailsRentCompleteSeasonPrice(priceLabel),
                                style: const TextStyle(
                                  color: Colors.white,
                                  fontWeight: FontWeight.bold,
                                ),
                              ),
                            ),
                          ),
                        )
                      : const SizedBox()
              //: SizedBox(),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildReleaseDateHighlight(
    BuildContext context,
    dynamic item, {
    bool centered = false,
  }) {
    final theme = Theme.of(context);
    dynamic rawDate;
    if (item is SeasonEntity) {
      rawDate =
          item.releaseDate > 0 ? item.releaseDate : widget.content.releaseDate;
    } else if (item is Content) {
      rawDate = item.releaseDate;
    } else {
      rawDate = item ?? widget.content.releaseDate;
    }

    final releaseDateText = formatReleaseDate(rawDate).trim();
    final displayText = (releaseDateText.isNotEmpty)
        ? AppLocalizations.of(context)!.detailsReleaseOn(releaseDateText)
        : AppLocalizations.of(context)!.detailsReleaseOnComingSoon;

    final child = Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      decoration: BoxDecoration(
        color: theme.primaryColor.withValues(alpha: 0.18),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: theme.primaryColor.withValues(alpha: 0.65),
        ),
      ),
      child: Text(
        displayText,
        style: TextStyle(
          color: theme.primaryColor,
          fontWeight: FontWeight.bold,
          fontSize: 14,
        ),
      ),
    );

    if (!centered) {
      return child;
    }

    return Row(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [child],
    );
  }

  Widget _buildCastSection(
    BuildContext context,
    SeasonEntity season,
    ThemeData theme,
  ) {
    if (_isLoadingSeasonCast &&
        _loadedSeasonId == season.seasonId &&
        _seasonCastList.isEmpty &&
        _seasonCrewList.isEmpty &&
        (widget.content.castList == null || widget.content.castList!.isEmpty) &&
        (widget.content.directorList == null ||
            widget.content.directorList!.isEmpty)) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 8),
          child: SizedBox(
            height: 24,
            width: 24,
            child: CircularProgressIndicator(
              strokeWidth: 2,
              color: theme.primaryColor,
            ),
          ),
        ),
      );
    }

    final fallbackCast = (widget.content.castList ?? const [])
        .where((name) => name.trim().isNotEmpty)
        .map((name) => CastMember(name: name.trim(), role: 'Cast'))
        .toList();
    final effectiveCast =
        _seasonCastList.isNotEmpty ? _seasonCastList : fallbackCast;

    final fallbackCrew = (widget.content.directorList ?? const [])
        .where((name) => name.trim().isNotEmpty)
        .map((name) => CastMember(name: name.trim(), role: 'Director'))
        .toList();
    final effectiveCrew =
        _seasonCrewList.isNotEmpty ? _seasonCrewList : fallbackCrew;

    final hasCast = effectiveCast.isNotEmpty;
    final hasCrew = effectiveCrew.isNotEmpty;

    if (!hasCast && !hasCrew) {
      return const SizedBox.shrink();
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (hasCast)
          _buildCastOrCrewRow(context, AppLocalizations.of(context)!.cast,
              effectiveCast, theme),
        if (hasCast && hasCrew) const SizedBox(height: 16),
        if (hasCrew)
          _buildCastOrCrewRow(context,
              AppLocalizations.of(context)!.searchCrew, effectiveCrew, theme),
      ],
    );
  }

  Widget _buildCastOrCrewRow(
    BuildContext context,
    String title,
    List<CastMember> members,
    ThemeData theme,
  ) {
    if (members.isEmpty) return const SizedBox.shrink();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          title,
          style: TextStyle(
            color: ResponsiveWidget.isMobile(context)
                ? theme.canvasColor
                : theme.primaryColor,
            fontSize: 18,
            fontWeight: FontWeight.bold,
          ),
        ),
        const SizedBox(height: 10),
        SizedBox(
          height: 130,
          child: ListView.separated(
            scrollDirection: Axis.horizontal,
            itemCount: members.length,
            separatorBuilder: (_, __) => const SizedBox(width: 14),
            itemBuilder: (context, index) {
              return _buildCastCard(context, members[index]);
            },
          ),
        ),
      ],
    );
  }

  Widget _buildCastCard(BuildContext context, CastMember cast) {
    final theme = Theme.of(context);
    final imageUrl = cast.image?.trim() ?? '';
    final displayName =
        (cast.name?.trim().isNotEmpty ?? false) ? cast.name!.trim() : 'N/A';
    final role =
        (cast.role?.trim().isNotEmpty ?? false) ? cast.role!.trim() : '';

    return SizedBox(
      width: 84,
      child: Column(
        children: [
          Container(
            height: 60,
            width: 60,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: theme.cardColor,
            ),
            child: ClipOval(
              child: imageUrl.isNotEmpty
                  ? Image.network(
                      imageUrl,
                      fit: BoxFit.cover,
                      errorBuilder: (_, __, ___) =>
                          _buildCastInitial(theme, displayName),
                    )
                  : _buildCastInitial(theme, displayName),
            ),
          ),
          const SizedBox(height: 8),
          Text(
            displayName,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            textAlign: TextAlign.center,
            style: const TextStyle(
              fontWeight: FontWeight.w600,
              fontSize: 11,
            ),
          ),
          if (role.isNotEmpty)
            Text(
              "($role)",
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 10,
                color: theme.canvasColor.withOpacity(0.7),
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildCastInitial(ThemeData theme, String displayName) {
    final initial = displayName.trim().isNotEmpty
        ? displayName.trim()[0].toUpperCase()
        : '?';
    return Center(
      child: Text(
        initial,
        style: TextStyle(
          color: theme.primaryColor,
          fontWeight: FontWeight.bold,
          fontSize: 22,
        ),
      ),
    );
  }

  // ---------------- EPISODE TILE ----------------

  Widget _episodeTile(
    BuildContext context,
    SeasonEntity season,
    EpisodeEntity ep,
    ThemeData theme,
  ) {
    final isSeasonPurchased =
        (widget.content.isRental == true) || season.isSeasonPurchased;
    final canPlay = isSeasonPurchased || ep.isPurchased || ep.isFree;
    final resumeSeconds = context.watch<PlayMediaProvider>().getLocalResume(
          contentId: widget.content.id ?? widget.seriesId,
          seasonId: season.seasonId,
          episodeId: ep.episodeId,
        );

    final progress = ep.runtime > 0
        ? (resumeSeconds / (ep.runtime * 60)).clamp(0.0, 1.0)
        : 0.0;

    return GestureDetector(
      onTap: () {
        if (canPlay) {
          _playEpisode(context, season, ep);
        } else if (showEpisodePurchaseOption) {
          _purchaseEpisode(context, season, ep);
        } else if (!isSeasonPurchased && season.price > 0) {
          _purchaseSeason(context, season);
        }
      },
      child: Container(
        margin: const EdgeInsets.only(bottom: 14),
        decoration: BoxDecoration(
          color: theme.cardColor,
          borderRadius: BorderRadius.circular(12),
        ),
        child: Column(
          children: [
            /// ================= MAIN CONTENT =================
            Padding(
              padding: const EdgeInsets.all(10),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  /// 🎬 POSTER
                  ClipRRect(
                    borderRadius: BorderRadius.circular(8),
                    child: Stack(
                      alignment: Alignment.center,
                      children: [
                        Container(
                          width: 120,
                          height: 80,
                          color: Colors.black,
                          alignment: Alignment.center,
                          child: Image.network(
                            ep.posterUrl,
                            width: 120,
                            height: 80,
                            fit: BoxFit.contain,
                            alignment: Alignment.center,
                            errorBuilder: (_, __, ___) => Container(
                              width: 120,
                              height: 80,
                              color: Colors.grey.shade800,
                              child: const Icon(
                                Icons.broken_image,
                                color: Colors.white54,
                                size: 30,
                              ),
                            ),
                          ),
                        ),
                        const Icon(
                          Icons.play_circle_fill,
                          color: Colors.white70,
                          size: 28,
                        ),
                      ],
                    ),
                  ),

                  const SizedBox(width: 12),

                  /// 📄 DETAILS
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          ep.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: theme.canvasColor,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          AppLocalizations.of(context)!.detailsEpisodeRuntime(
                              ep.episodeNumber,
                              _formatRuntimeToHms(ep.runtime)),
                          style: TextStyle(
                            fontSize: 12,
                            color: theme.canvasColor.withValues(alpha: 0.7),
                          ),
                        ),
                        const SizedBox(height: 6),
                        Text(
                          ep.description,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 12,
                            color: theme.canvasColor.withValues(alpha: 0.7),
                          ),
                        ),
                      ],
                    ),
                  ),

                  /// 🔐 PRICE BUTTON (if locked)
                  if (!canPlay && showEpisodePurchaseOption)
                    Padding(
                      padding: const EdgeInsets.only(left: 8),
                      child: ElevatedButton(
                        style: ElevatedButton.styleFrom(
                          backgroundColor: theme.primaryColor,
                          padding: const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 6,
                          ),
                          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(10),
                          ),
                        ),
                        onPressed: () => _purchaseEpisode(context, season, ep),
                        child: Text(
                          "₹${ep.price}",
                          style: const TextStyle(
                            color: Colors.white,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),

            /// ================= WATCH PROGRESS =================
            if (progress > 0)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: LinearProgressIndicator(
                  value: progress,
                  minHeight: 3,
                  backgroundColor: Colors.grey.withValues(alpha: 0.3),
                  valueColor: AlwaysStoppedAnimation(theme.primaryColor),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildDetailsSection(
      BuildContext context, Content movie, ThemeData theme) {
    final lang = AppLocalizations.of(context)!;
    TextStyle titleStyle = TextStyle(
      color: theme.canvasColor,
      fontWeight: FontWeight.bold,
    );
    TextStyle contentStyle = TextStyle(
      color: theme.canvasColor.withValues(alpha: 0.7),
    );

    return Container(
      width: double.infinity,
      decoration: BoxDecoration(
        //  border: Border.all(color: theme.canvasColor.withOpacity(0.3)),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Table(
        columnWidths: const {
          0: IntrinsicColumnWidth(),
          1: FlexColumnWidth(),
        },
        defaultVerticalAlignment: TableCellVerticalAlignment.middle,
        children: [
          /*   _buildTableRow(
              lang.cast,
              (movie.castList != null && movie.castList!.isNotEmpty)
                  ? movie.castList!.join(', ')
                  : 'N/A',
              titleStyle,
              contentStyle), */
          _buildTableRow(
              lang.genres,
              (movie.genreList != null && movie.genreList!.isNotEmpty)
                  ? movie.genreList!.join(', ')
                  : 'N/A',
              titleStyle,
              contentStyle),
          _buildTableRow(lang.runtime, _formatRuntimeToHms(movie.runtime),
              titleStyle, contentStyle),
          () {
            final seasons = context.read<SeriesProvider>().series?.seasons;
            final selectedSeason =
                (seasons != null && _selectedSeasonIndex < seasons.length)
                    ? seasons[_selectedSeasonIndex]
                    : (seasons != null && seasons.isNotEmpty
                        ? seasons.first
                        : null);
            final double? seasonPrice =
                selectedSeason?.price != null && selectedSeason!.price > 0
                    ? selectedSeason.price.toDouble()
                    : null;
            final num? effectivePrice =
                (movie.price != null && movie.price! > 0)
                    ? movie.price
                    : seasonPrice;
            final String priceString = effectivePrice != null &&
                    effectivePrice > 0
                ? '₹${effectivePrice.toStringAsFixed(effectivePrice.truncateToDouble() == effectivePrice ? 0 : 2)}'
                : (movie.price != null && movie.price! > 0
                    ? '₹${movie.price}'
                    : (movie.price?.toString() ?? 'N/A'));
            return _buildTableRow(
                lang.price, priceString, titleStyle, contentStyle);
          }(),
          _buildTableRow(
              lang.rentDuration,
              movie.rentlDuration?.toString() ?? 'N/A',
              titleStyle,
              contentStyle),
          _buildTableRow(
              lang.mediaHouse,
              movie.mediaHouseName?.toString() ?? 'N/A',
              titleStyle,
              contentStyle),
          _buildTableRow(
              lang.releaseDate,
              formatReleaseDate(movie.releaseDate).isNotEmpty
                  ? formatReleaseDate(movie.releaseDate)
                  : (movie.releaseDate?.toString() ?? 'N/A'),
              titleStyle,
              contentStyle),
          _buildTableRow(
              lang.languages,
              (movie.languageList?.map((e) => e.language) ?? []).join(', '),
              titleStyle,
              contentStyle),
          _buildTableRow(
              lang.rating,
              '${double.parse(
                (movie.ratings ?? 0.0).toStringAsFixed(1),
              )} ⭐',
              titleStyle,
              contentStyle),
          _buildTableRow(lang.ageRating, movie.ageRating ?? 'N/A', titleStyle,
              contentStyle),
        ],
      ),
    );
  }

  TableRow _buildTableRow(String title, String content, TextStyle titleStyle,
      TextStyle contentStyle) {
    return TableRow(
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 12),
          child: Text('$title:', style: titleStyle),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 12),
          child: Text(content, style: contentStyle),
        ),
      ],
    );
  }

  Widget _buildRatingAndReviewsSection(BuildContext context, Content content) {
    final seriesProvider = context.watch<SeriesProvider>();
    if (!_isPaidUser(seriesProvider)) {
      return const SizedBox.shrink();
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _buildRatingReviewSection(context, content),
        const SizedBox(height: 16),
        _buildReviewList(),
      ],
    );
  }

  Widget _buildRatingReviewSection(BuildContext context, Content content) {
    final selectedThemeData =
        Provider.of<ThemeProvider>(context, listen: true).getTheme;

    return Consumer<VideoProvider>(
      builder: (context, provider, child) => Column(
        children: [
          Text(
            AppLocalizations.of(context)!.detailsRateYourExperience,
            style: TextStyle(
              fontWeight: FontWeight.bold,
              fontSize: 18,
              color: Theme.of(context).canvasColor,
            ),
          ),
          StarRating(
            rating: provider.rating,
            onRatingChanged: (rating) =>
                setState(() => provider.rating = rating),
          ),
          const SizedBox(height: 7),
          ReviewInputField(
            controller: provider.reviewController,
            hintText: AppLocalizations.of(context)!.detailsYourFeedback,
            inputFormatters: [CapitalizeSentencesTextInputFormatter()],
          ),
          const SizedBox(height: 7),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor: selectedThemeData.primaryColor,
              padding: const EdgeInsets.symmetric(vertical: 14),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(6),
              ),
            ),
            onPressed: () async {
              final contentId = content.id ?? widget.seriesId;
              if (provider.rating == 0) {
                CustomToast.show(context,
                    AppLocalizations.of(context)!.detailsPleaseSelectRating,
                    isSuccess: false);
                return;
              }

              final result = await provider.saveRatingReview(contentId);
              if (!mounted) return;

              final message = result['message']?.toString().trim();
              if (result['success'] != true) {
                CustomToast.show(
                  context,
                  message != null && message.isNotEmpty
                      ? message
                      : AppLocalizations.of(context)!.detailsReviewSubmitFailed,
                  isSuccess: false,
                );
                return;
              }

              CustomToast.show(
                context,
                message != null && message.isNotEmpty
                    ? message
                    : AppLocalizations.of(context)!.detailsReviewSubmitted,
                isSuccess: true,
              );
              await context.read<VideoProvider>().getRatingReview(contentId);
            },
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8.0),
              child: Text(AppLocalizations.of(context)!.detailsSubmitReview,
                  style: const TextStyle(color: Colors.white)),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildReviewList() {
    return Consumer<VideoProvider>(
      builder: (context, provider, child) {
        if (provider.reviewList.isEmpty) {
          return const SizedBox.shrink();
        }

        return ListView.builder(
          shrinkWrap: true,
          physics: const NeverScrollableScrollPhysics(),
          itemCount: provider.reviewList.length,
          itemBuilder: (BuildContext context, int index) {
            DateTime date = DateTime.now();
            if (provider.reviewList[index].createdAt != null) {
              date = DateTime.fromMillisecondsSinceEpoch(
                  provider.reviewList[index].createdAt!);
            }
            final formattedDate =
                DateFormat('yyyy-MM-dd HH:mm:ss').format(date);
            final username = provider.reviewList[index].username;
            final displayName = username == null || username == "null null"
                ? AppLocalizations.of(context)!.detailsAnonymousUser
                : username;

            return Container(
              margin: const EdgeInsets.symmetric(vertical: 0),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      SizedBox(
                        height: 40,
                        width: 40,
                        child: CircleAvatar(
                          backgroundImage:
                              provider.reviewList[index].userProfile != null
                                  ? NetworkImage(
                                      provider.reviewList[index].userProfile!)
                                  : null,
                          radius: 50,
                          child: provider.reviewList[index].userProfile == null
                              ? const Icon(Icons.person, size: 25)
                              : null,
                        ),
                      ),
                      const SizedBox(width: 15),
                      Expanded(
                        child: Text(
                          displayName,
                          style: TextStyle(
                            fontWeight: FontWeight.bold,
                            fontSize: 15,
                            color: Theme.of(context).canvasColor,
                          ),
                        ),
                      ),
                    ],
                  ),
                  Row(
                    children: [
                      StarDisplay(
                          value: provider.reviewList[index].rating ?? 5),
                      const SizedBox(width: 10),
                      Flexible(
                        child: Text(
                          formattedDate,
                          style: TextStyle(
                            fontWeight: FontWeight.normal,
                            fontSize: 12,
                            color: Theme.of(context).canvasColor,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  Text(
                    provider.reviewList[index].title.toString(),
                    style: TextStyle(
                      fontWeight: FontWeight.normal,
                      fontSize: 12,
                      color: Theme.of(context).canvasColor,
                    ),
                  ),
                  const SizedBox(height: 10),
                  const Divider(thickness: 2),
                ],
              ),
            );
          },
        );
      },
    );
  }

  // ---------------- GALLERY ----------------

  Widget _buildGallery(Content content) {
    if (!showGallerySection) return const SizedBox.shrink();
    final theme = Theme.of(context);
    final posters = content.posterUrlList ?? [];
    final teaserUrl = _galleryVideoUrl(content);
    final hasPosters = posters.isNotEmpty;
    final hasTeaser = teaserUrl.isNotEmpty;

    if (!hasPosters && !hasTeaser) return const SizedBox.shrink();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          AppLocalizations.of(context)!.detailsGallery,
          style: TextStyle(
            color: theme.primaryColor,
            fontSize: 18,
            fontWeight: FontWeight.bold,
          ),
        ),
        const SizedBox(height: 12),
        SizedBox(
          height: 180,
          child: ListView.separated(
            scrollDirection: Axis.horizontal,
            itemCount: posters.length + (hasTeaser ? 1 : 0),
            separatorBuilder: (_, __) => const SizedBox(width: 12),
            itemBuilder: (context, index) {
              if (hasTeaser && index == 0) {
                return SizedBox(
                  width: 320,
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(12),
                    child: TrailerPreview(
                      trailerUrl: teaserUrl,
                      content: content,
                      controller: _teaserController,
                    ),
                  ),
                );
              }

              final posterIndex = hasTeaser ? index - 1 : index;
              return ClipRRect(
                borderRadius: BorderRadius.circular(12),
                child: Container(
                  width: 320,
                  height: 180,
                  color: Colors.black,
                  alignment: Alignment.center,
                  child: Image.network(
                    posters[posterIndex],
                    width: 320,
                    height: 180,
                    fit: BoxFit.contain,
                    alignment: Alignment.center,
                    errorBuilder: (_, __, ___) => Container(
                      width: 320,
                      color: Colors.black26,
                      child: Icon(
                        Icons.broken_image,
                        color: theme.canvasColor.withOpacity(0.5),
                      ),
                    ),
                  ),
                ),
              );
            },
          ),
        ),
      ],
    );
  }

  String _galleryVideoUrl(Content content) {
    final teaserUrl = content.teaserUrl?.trim() ?? '';
    if (teaserUrl.isNotEmpty) return teaserUrl;

    return content.trailerUrl?.trim() ?? '';
  }

  /// Formats episode or movie runtime to hh:mm:ss format.
  /// Handles minutes (standard Filmytell convention), seconds, and formatted strings.
  static String _formatRuntimeToHms(dynamic rawRuntime) {
    if (rawRuntime == null) return "00:00:00";
    final str = rawRuntime.toString().trim();
    if (str.isEmpty || str == "0") return "00:00:00";

    // If already in hh:mm:ss format (e.g. 01:23:45 or 1:23:45)
    final parts = str.split(':');
    if (parts.length == 3 && parts.every((p) => int.tryParse(p) != null)) {
      final h = int.parse(parts[0]).toString().padLeft(2, '0');
      final m = int.parse(parts[1]).toString().padLeft(2, '0');
      final s = int.parse(parts[2]).toString().padLeft(2, '0');
      return "$h:$m:$s";
    }

    // If in mm:ss format (e.g. 45:30)
    if (parts.length == 2 && parts.every((p) => int.tryParse(p) != null)) {
      final totalMin = int.parse(parts[0]);
      final s = int.parse(parts[1]).toString().padLeft(2, '0');
      final h = (totalMin ~/ 60).toString().padLeft(2, '0');
      final m = (totalMin % 60).toString().padLeft(2, '0');
      return "$h:$m:$s";
    }

    // Parse numeric value (handles e.g. "45 min", "45", 45)
    final cleaned = str.replaceAll(RegExp(r'[^0-9.]'), '');
    final numVal = num.tryParse(cleaned);
    if (numVal == null || numVal <= 0) return "00:00:00";

    int totalSeconds;
    // In Filmytell, episode/movie runtime is stored in minutes (e.g., 30, 45, 120).
    // If a value is unusually large (> 360, i.e. > 6 hours), it is passed in seconds.
    if (numVal > 360) {
      totalSeconds = numVal.toInt();
    } else {
      totalSeconds = (numVal * 60).round();
    }

    final h = (totalSeconds ~/ 3600).toString().padLeft(2, '0');
    final m = ((totalSeconds % 3600) ~/ 60).toString().padLeft(2, '0');
    final s = (totalSeconds % 60).toString().padLeft(2, '0');
    return "$h:$m:$s";
  }
}

class _ResumeEpisode {
  const _ResumeEpisode(this.season, this.episode);

  final SeasonEntity season;
  final EpisodeEntity episode;
}

class _TvFocusableScale extends StatefulWidget {
  const _TvFocusableScale({
    required this.child,
    required this.onPressed,
    this.width,
  });

  final Widget child;
  final VoidCallback? onPressed;
  final double? width;

  @override
  State<_TvFocusableScale> createState() => _TvFocusableScaleState();
}

class _TvFocusableScaleState extends State<_TvFocusableScale> {
  bool _focused = false;
  bool _hovered = false;

  bool get _active => _focused || _hovered;

  @override
  Widget build(BuildContext context) {
    return FocusableActionDetector(
      enabled: widget.onPressed != null,
      mouseCursor: widget.onPressed == null
          ? SystemMouseCursors.basic
          : SystemMouseCursors.click,
      onShowFocusHighlight: (value) {
        if (value) {
          Scrollable.ensureVisible(
            context,
            duration: const Duration(milliseconds: 220),
            curve: Curves.easeOutCubic,
            alignmentPolicy: ScrollPositionAlignmentPolicy.keepVisibleAtEnd,
          );
        }
        if (mounted) setState(() => _focused = value);
      },
      onShowHoverHighlight: (value) {
        if (mounted) setState(() => _hovered = value);
      },
      actions: {
        ActivateIntent: CallbackAction<ActivateIntent>(
          onInvoke: (_) {
            widget.onPressed?.call();
            return null;
          },
        ),
      },
      child: AnimatedScale(
        scale: _active ? 1.055 : 1,
        duration: const Duration(milliseconds: 160),
        curve: Curves.easeOutCubic,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 160),
          width: widget.width,
          decoration: BoxDecoration(borderRadius: BorderRadius.circular(10)),
          child: widget.child,
        ),
      ),
    );
  }
}

class _ParsedCastCrew {
  final List<CastMember> cast;
  final List<CastMember> crew;

  const _ParsedCastCrew(this.cast, this.crew);
}
