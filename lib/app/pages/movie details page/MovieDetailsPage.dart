import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:ott/app/core/network/api_error.dart';
import 'package:ott/app/core/services/DeepLinkService.dart';
import 'package:ott/app/core/utils/content_type.dart';
import 'package:ott/app/core/utils/release_date_formatter.dart';
import 'package:ott/app/core/constant/image_constant.dart';
import 'package:ott/app/core/utils/text_capitalization_formatter.dart';
import 'package:ott/app/pages/watchlist%20page/component/DisplayTrailer.dart';
import 'package:ott/app/pages/wallet%20page/MovieBillingPage.dart';
import 'package:ott/app/pages/movie%20details%20page/component/actionButtonWidget.dart';
import 'package:ott/app/provider/bookmarkProvider.dart';
import 'package:ott/app/provider/themeProvider.dart';
import 'package:ott/app/provider/dashboardProvider.dart';
import 'package:ott/app/provider/offline_download_provider.dart';
import 'package:ott/app/provider/videoProvider.dart';
import 'package:ott/app/widgets/StarRatingWidget.dart';
import 'package:ott/app/widgets/api_error_view.dart';
import 'package:ott/app/widgets/content_share_sheet.dart';
import 'package:ott/app/widgets/customtextfield.dart';
import 'package:ott/app/widgets/filmytell_poster_image.dart';
import 'package:ott/app/widgets/review_input_field.dart';
import 'package:ott/app/widgets/tv/tv_design.dart';
import 'package:ott/data/models/cast_member.dart';
import 'package:ott/data/models/content.dart';
import 'package:ott/device/utils/ResponsiveWidget.dart';
import 'package:ott/l10n/app_localizations.dart';
import 'package:provider/provider.dart';
import '../../widgets/show_toast.dart';
import '../watchlist page/component/playMoviePage.dart';
import 'component/review_list_card.dart';
import 'component/starRating.dart';
import 'package:ott/app/widgets/filmytell_app_bar.dart';
import 'package:ott/app/widgets/content_detail_app_bar.dart';

class MovieDetailsPage extends StatefulWidget {
  final int movieId;
  final String? contentType;

  const MovieDetailsPage({
    super.key,
    required this.movieId,
    this.contentType,
  });

  @override
  State<MovieDetailsPage> createState() => _MovieDetailsPageState();
}

class _MovieDetailsPageState extends State<MovieDetailsPage> {
  static const double _mediaPlayerBottomMargin = 24;

  String get _contentType {
    final loadedType = context.read<DashboardProvider>().content.type;
    final resolved = ContentType.normalize(loadedType ?? widget.contentType);
    return resolved.isEmpty ? ContentType.movie : resolved;
  }

  bool isLoading = true;
  bool _contentLoadCompleted = false;
  bool _contentLoadFailed = false;
  bool _isDescriptionExpanded = false;
  final TrailerPreviewController _trailerController =
      TrailerPreviewController();
  final TrailerPreviewController _teaserController = TrailerPreviewController();
  final ScrollController _tvScrollController = ScrollController();
  final FocusNode _heroFocusNode = FocusNode(debugLabel: 'movieHero');
  Timer? _heroTrailerTimer;
  bool _isHeroTrailerPlaying = false;

  @override
  void initState() {
    super.initState();
    FocusManager.instance.addListener(_tvFollowFocus);
    _fetchData();
    Future.delayed(const Duration(seconds: 2), () {
      if (!mounted) return;
      setState(() {
        isLoading = false;
      });
    });
  }

  /// Why the first content load failed (network / HTTP / backend error).
  /// Null with [_contentLoadFailed] means the title genuinely does not exist.
  ApiFailure? _contentLoadFailure;

  Future<void> _retryContentLoad() async {
    setState(() {
      _contentLoadFailed = false;
      _contentLoadFailure = null;
      _contentLoadCompleted = false;
    });
    await _fetchData();
  }

  Future<void> _fetchData() async {
    final dashboardProvider =
        Provider.of<DashboardProvider>(context, listen: false);
    // A refetch (after purchase / review) keeps the loaded page on failure.
    final isRefresh = _contentLoadCompleted && !_contentLoadFailed;
    var contentLoaded = false;
    try {
      final content = await dashboardProvider.getContentById(widget.movieId);
      final hasValidContent = content?.id == widget.movieId;

      if (!hasValidContent) {
        final failure = dashboardProvider.contentErrorFor(widget.movieId);
        if (!mounted) return;
        if (isRefresh) {
          if (failure != null) _showRefreshFailure(failure);
          return;
        }
        setState(() {
          _contentLoadFailed = true;
          _contentLoadFailure = failure;
          _contentLoadCompleted = true;
          isLoading = false;
        });
        return;
      }
      contentLoaded = true;
      final loadedContent = content!;

      await dashboardProvider.getCastByContentId(widget.movieId);
      if (!mounted) return;
      await Provider.of<VideoProvider>(context, listen: false)
          .getRatingReview(widget.movieId);
      if (mounted) {
        await Provider.of<OfflineDownloadProvider>(context, listen: false)
            .refreshStatus(loadedContent);
        await Provider.of<BookmarkProvider>(context, listen: false)
            .getUserBookmarks();
        await dashboardProvider.getContinueWatchedMovieList(
          ContentType.normalize(loadedContent.type ?? widget.contentType),
        );
      }
    } catch (error) {
      // Secondary data (cast, reviews, bookmarks...) failing must not hide
      // content that already loaded.
      if (mounted && !contentLoaded && !isRefresh) {
        setState(() {
          _contentLoadFailed = true;
          _contentLoadFailure = ApiErrors.fromException(error,
              source: 'MovieDetailsPage._fetchData');
        });
      } else if (mounted && !contentLoaded && isRefresh) {
        _showRefreshFailure(ApiErrors.fromException(error,
            source: 'MovieDetailsPage._fetchData'));
      }
    } finally {
      if (mounted) {
        setState(() {
          _contentLoadCompleted = true;
          isLoading = false;
        });
      }
    }
  }

  void _showRefreshFailure(ApiFailure failure) {
    if (!mounted) return;
    CustomToast.show(
      context,
      failure.message(AppLocalizations.of(context)!),
      isSuccess: false,
    );
  }

  @override
  void dispose() {
    FocusManager.instance.removeListener(_tvFollowFocus);
    _trailerController.pause?.call();
    _teaserController.pause?.call();
    _heroTrailerTimer?.cancel();
    _tvScrollController.dispose();
    _heroFocusNode.dispose();
    super.dispose();
  }

  /// Android TV: keep the page scrolled to whatever holds the remote focus.
  void _tvFollowFocus() {
    if (!mounted || !ResponsiveWidget.isAndroidTv(context)) return;
    TvDesign.scrollPageToFocus(context, _tvScrollController);
  }

  Future<void> _playMovie(Content movie) async {
    if (movie.id == null) return;

    Content contentToPlay = movie;
    var contentUrl = contentToPlay.contentUrl?.trim();

    if (contentUrl == null || contentUrl.isEmpty) {
      final fetchedContent =
          await context.read<DashboardProvider>().getContentById(movie.id!);
      if (!mounted) return;

      if (fetchedContent != null) {
        fetchedContent.watchedSeconds ??= movie.watchedSeconds;
        fetchedContent.watchedPercentage ??= movie.watchedPercentage;
        contentToPlay = fetchedContent;
        contentUrl = contentToPlay.contentUrl?.trim();
      }
    }

    if (contentUrl == null || contentUrl.isEmpty) {
      CustomToast.show(
        context,
        AppLocalizations.of(context)!.detailsMovieVideoUnavailable,
        isSuccess: false,
      );
      return;
    }

    final sanitizedUrl = Uri.encodeFull(contentUrl);

    _stopHeroTrailer();
    _trailerController.pause?.call();
    _trailerController.stopAudio?.call();
    _teaserController.pause?.call();
    _teaserController.stopAudio?.call();
    await _trailerController.disposePlayer?.call();
    await _teaserController.disposePlayer?.call();
    if (!mounted) return;

    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => PlayMediaPage(
          seasons: null,
          seasonIndex: 0,
          episodeIndex: 0,
          videoUrl: sanitizedUrl,
          content: contentToPlay,
        ),
      ),
    ).then((_) {
      if (!mounted) return;
      context
          .read<DashboardProvider>()
          .getContinueWatchedMovieList(_contentType);
    });
  }

  @override
  Widget build(BuildContext context) {
    var selectedThemeData =
        Provider.of<ThemeProvider>(context, listen: true).getTheme;

    Content? movieContent =
        Provider.of<DashboardProvider>(context, listen: true).content;

    if (isLoading || !_contentLoadCompleted) {
      return Scaffold(
        body: Center(
          child: CircularProgressIndicator(
            color: Theme.of(context).primaryColor,
          ),
        ),
      );
    }

    if (_contentLoadFailed) {
      final failure = _contentLoadFailure;
      if (failure != null) {
        return Scaffold(
          backgroundColor: selectedThemeData.scaffoldBackgroundColor,
          appBar: const ContentDetailAppBar(),
          body: ApiErrorView(failure: failure, onRetry: _retryContentLoad),
        );
      }
      return _buildContentUnavailableScaffold(selectedThemeData);
    }

    return Scaffold(
      backgroundColor: selectedThemeData.scaffoldBackgroundColor,
      // Movie & Short Film share this page. Phones / tablets: the shared
      // compact red detail app bar (same as Series & Mini Series), with the
      // body laid out below it. Large landscape (TV / desktop) keeps the
      // transparent bar over the cinematic hero.
      extendBodyBehindAppBar: ResponsiveWidget.isTv(context),
      appBar: !ResponsiveWidget.isTv(context)
          ? ContentDetailAppBar(
              title: movieContent.title,
              rating: movieContent.ratings,
            )
          : AppBar(
            automaticallyImplyLeading: !(kIsWeb || ResponsiveWidget.isTv(context)),
            toolbarHeight: FilmytellAppBarMetrics.compact,
            forceMaterialTransparency: true,
            foregroundColor: Colors.white,
            title: !ResponsiveWidget.isMobile(context)
                ? const Text('')
                : StarRatingWidget(
                    rating: double.parse(
                      (Provider.of<DashboardProvider>(context).content.ratings ??
                              0.0)
                          .toStringAsFixed(1),
                    ),
                    starSize: 20,
                    textSize: 16,
                  ),
            actions: [
              _ageRating(movieContent.ageRating),
              SizedBox(
                width: 5,
              )
            ],
            backgroundColor: Colors.transparent,
            centerTitle: true,
            elevation: 0,
          ),
      body: NotificationListener<ScrollNotification>(
        onNotification: (notification) {
          _handleTrailerScrollNotification(notification);
          return false;
        },
        child: SafeArea(
          top: false,
          bottom: true,
          child: Consumer<DashboardProvider>(
            builder: (context, provider, child) {
              final content = provider.content;

              return Stack(
                children: [
                  !ResponsiveWidget.isMobile(context)
                      ? _buildCinematicTvView(content, selectedThemeData)
                      : _buildMobileView(content, selectedThemeData),
                ],
              );
            },
          ),
        ),
      ),
    );
  }

  Widget _buildContentUnavailableScaffold(ThemeData selectedThemeData) {
    final lang = AppLocalizations.of(context)!;

    return Scaffold(
      backgroundColor: selectedThemeData.scaffoldBackgroundColor,
      appBar: const ContentDetailAppBar(),
      body: Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                LucideIcons.alertCircle,
                color: selectedThemeData.primaryColor,
                size: 46,
              ),
              const SizedBox(height: 14),
              Text(
                lang.noContentAvailable,
                textAlign: TextAlign.center,
                style: TextStyle(
                  color: selectedThemeData.canvasColor,
                  fontSize: ResponsiveWidget.isMobile(context) ? 18 : 22,
                  fontWeight: FontWeight.bold,
                ),
              ),
              const SizedBox(height: 8),
              Text(
                AppLocalizations.of(context)!.detailsContentUnavailable,
                textAlign: TextAlign.center,
                style: TextStyle(
                  color: selectedThemeData.canvasColor.withOpacity(0.7),
                  fontSize: ResponsiveWidget.isMobile(context) ? 14 : 16,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  bool get _isAndroidTv => ResponsiveWidget.isAndroidTv(context);

  double get _tvSidePadding => _isAndroidTv
      ? TvDesign.pageGutter
      : ResponsiveWidget.isDesktop(context)
          ? 64
          : 32;

  Widget _buildCinematicTvView(Content content, ThemeData selectedThemeData) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && !_isHeroTrailerPlaying && _heroTrailerTimer == null) {
        _queueHeroTrailerAutoplay();
      }
    });

    return Shortcuts(
      shortcuts: const {
        SingleActivator(LogicalKeyboardKey.select): ActivateIntent(),
        SingleActivator(LogicalKeyboardKey.enter): ActivateIntent(),
        SingleActivator(LogicalKeyboardKey.numpadEnter): ActivateIntent(),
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
            color: selectedThemeData.scaffoldBackgroundColor,
            child: CustomScrollView(
              controller: _tvScrollController,
              slivers: [
                SliverToBoxAdapter(
                  child: _buildTvHero(content, selectedThemeData),
                ),
                SliverToBoxAdapter(
                  child: Padding(
                    padding: EdgeInsets.fromLTRB(
                      _tvSidePadding,
                      10,
                      _tvSidePadding,
                      _isAndroidTv ? 32 : 56,
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        _buildTvCastRail(context, content, selectedThemeData),
                        SizedBox(height: _isAndroidTv ? 20 : 34),
                        _buildTvRecommendationRails(
                          context,
                          content,
                          selectedThemeData,
                        ),
                        SizedBox(height: _isAndroidTv ? 20 : 34),
                        _buildDetailsSection(context, content),
                        SizedBox(height: _isAndroidTv ? 18 : 28),
                        _buildGallery(context, content, previewAutoPlay: false),
                        SizedBox(height: _isAndroidTv ? 18 : 28),
                        _buildRatingAndReviewsSection(context, content),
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

  Widget _buildTvHero(Content content, ThemeData theme) {
    final size = MediaQuery.of(context).size;
    final tv = _isAndroidTv;
    // Android TV: the hero fills the first screen (with a hint of the next
    // section) instead of being taller than the screen.
    final heroHeight = tv
        ? size.height * 0.92
        : (size.height * 0.78).clamp(560.0, 760.0);
    final backdrop = _heroImage(content);
    final hasResume = (content.watchedSeconds ?? 0) > 5 ||
        (content.watchedPercentage ?? 0) > 0;

    return Focus(
      focusNode: _heroFocusNode,
      canRequestFocus: false,
      onFocusChange: (hasFocus) {
        if (hasFocus) {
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
            _buildBackground(backdrop),
            AnimatedOpacity(
              duration: const Duration(milliseconds: 520),
              opacity: _isHeroTrailerPlaying ? 0.74 : 1,
              child: const SizedBox.expand(),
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
                  stops: [0, 0.46, 1],
                ),
              ),
            ),
            // Back button (same as the series details page). On TV it is
            // reached with Up from the action buttons; Back on the remote
            // still works too.
            Positioned(
              left: _tvSidePadding,
              top: MediaQuery.of(context).padding.top + (tv ? 16 : 24),
              child: _buildTvBackButton(theme),
            ),
            Positioned(
              left: _tvSidePadding,
              right: kIsWeb ? size.width * 0.52 : size.width * 0.43,
              bottom: tv ? 28 : 54,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    content.title ?? '',
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: Colors.white,
                      fontSize: tv
                          ? 30
                          : ResponsiveWidget.isDesktop(context)
                              ? 56
                              : 42,
                      height: 1.02,
                      fontWeight: FontWeight.w900,
                    ),
                  ),
                  SizedBox(height: tv ? 10 : 16),
                  _buildTvMetaRow(content, theme),
                  SizedBox(height: tv ? 10 : 16),
                  _buildExpandableDescription(
                    content.description ?? 'N/A',
                    theme,
                    maxCollapsedLines: tv ? 3 : 4,
                  ),
                  SizedBox(height: tv ? 14 : 24),
                  content.isFeatured == true
                      ? _buildReleaseDateHighlight(context, content)
                      : _buildTvActionButtons(context, content, theme,
                          hasResume: hasResume),
                ],
              ),
            ),
            Positioned(
              right: _tvSidePadding,
              bottom: tv ? 40 : 70,
              width: kIsWeb
                  ? 620
                  : tv
                      ? size.width * 0.34
                      : ResponsiveWidget.isDesktop(context)
                          ? 500
                          : 390,
              child: _buildTvTrailerPanel(content, theme),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildTvBackButton(ThemeData theme) {
    void goBack() {
      _stopHeroTrailer();
      if (Navigator.canPop(context)) Navigator.pop(context);
    }

    return _MovieTvFocusableScale(
      onPressed: goBack,
      tvBorderRadius: 6,
      child: IconButton(
        onPressed: goBack,
        tooltip: 'Back',
        style: IconButton.styleFrom(
          backgroundColor: theme.primaryColor,
          foregroundColor: Colors.white,
          fixedSize: Size.square(_isAndroidTv ? 38 : 52),
          tapTargetSize:
              _isAndroidTv ? MaterialTapTargetSize.shrinkWrap : null,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(6)),
        ),
        icon: Icon(Icons.arrow_back_rounded, size: _isAndroidTv ? 20 : 28),
      ),
    );
  }

  Widget _buildTvTrailerPanel(Content content, ThemeData theme) {
    return AnimatedOpacity(
      duration: const Duration(milliseconds: 500),
      opacity: _isHeroTrailerPlaying ? 1 : 0.76,
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: Colors.white.withOpacity(0.08),
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: Colors.white.withOpacity(0.16)),
        ),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(8),
          child: Stack(
            children: [
              AspectRatio(
                aspectRatio: 16 / 9,
                child: TrailerPreview(
                  trailerUrl: content.teaserOrTrailerUrl,
                  content: content,
                  controller: _trailerController,
                  autoPlay: false,
                  muted: true,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildTvMetaRow(Content content, ThemeData theme) {
    final genres = (content.genreList ?? const <String>[])
        .where((item) => item.trim().isNotEmpty)
        .take(2)
        .join(' / ');
    final languages = (content.languageList ?? const <LanguageList>[])
        .map((item) => item.language)
        .whereType<String>()
        .where((item) => item.trim().isNotEmpty)
        .take(2)
        .join(' / ');
    final items = <String>[
      AppLocalizations.of(context)!
          .detailsRatingValue((content.ratings ?? 0).toStringAsFixed(1)),
      if (_releaseYearText(content.releaseDate).isNotEmpty)
        _releaseYearText(content.releaseDate),
      if ((content.runtime ?? 0) > 0)
        AppLocalizations.of(context)!.detailsRuntimeMinutes(content.runtime!),
      if (genres.isNotEmpty) genres,
      if (languages.isNotEmpty) languages,
      _qualityBadge(content),
      if ((content.ageRating ?? '').trim().isNotEmpty)
        content.ageRating!.trim(),
    ];

    return Wrap(
      spacing: _isAndroidTv ? 6 : 10,
      runSpacing: _isAndroidTv ? 6 : 10,
      children: items.map((item) => _buildTvMetaPill(item)).toList(),
    );
  }

  Widget _buildTvMetaPill(String text) {
    final tv = _isAndroidTv;
    return Container(
      padding: tv
          ? const EdgeInsets.symmetric(horizontal: 8, vertical: 4)
          : const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
      decoration: BoxDecoration(
        color: Colors.white.withOpacity(0.09),
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: Colors.white.withOpacity(0.12)),
      ),
      child: Text(
        text,
        style: TextStyle(
          color: Colors.white,
          fontSize: tv ? 11 : 13,
          fontWeight: FontWeight.w800,
        ),
      ),
    );
  }

  Widget _buildTvActionButtons(
    BuildContext context,
    Content content,
    ThemeData theme, {
    required bool hasResume,
  }) {
    final buttons = Wrap(
      spacing: _isAndroidTv ? 10 : 14,
      runSpacing: _isAndroidTv ? 10 : 14,
      children: [
        _tvActionButton(
          theme: theme,
          label: content.isRental == true
              ? (hasResume
                  ? AppLocalizations.of(context)!.cardResume
                  : AppLocalizations.of(context)!.watchNow)
              : AppLocalizations.of(context)!
                  .detailsRentPrice('${content.price ?? 0}'),
          icon: content.isRental == true
              ? (hasResume ? Icons.restart_alt : Icons.play_arrow_rounded)
              : Icons.lock_open_rounded,
          emphasized: true,
          // Initial remote focus on Android TV.
          autofocus: _isAndroidTv,
          onPressed: () {
            if (content.isRental == true) {
              _playMovie(content);
            } else {
              showDialog(
                context: context,
                builder: (_) => _buildConfirmationBox(context, content),
              );
            }
          },
        ),
        _tvActionButton(
          theme: theme,
          label: AppLocalizations.of(context)!.watchTrailer,
          icon: Icons.movie_creation_outlined,
          onPressed: () => _openTrailer(content),
        ),
        // Android TV: the remote has no other way to add to the watchlist.
        if (_isAndroidTv) _buildTvBookmarkButton(context, content, theme),
        _buildTvDownloadButton(context, content, theme),
        _tvActionButton(
          theme: theme,
          label: AppLocalizations.of(context)!.cardShare,
          icon: Icons.ios_share_rounded,
          onPressed: () => showContentShareSheet(
            context,
            content,
            contentType: _contentType == ContentType.shortFilm
                ? DeepLinkContentType.shortFilm
                : DeepLinkContentType.movie,
            unavailableMessage:
                AppLocalizations.of(context)!.detailsMovieDetailsUnavailable,
          ),
        ),
        _tvActionButton(
          theme: theme,
          label: AppLocalizations.of(context)!.cardGift,
          icon: LucideIcons.gift,
          onPressed: () => _showGiftDialog(context, content),
        ),
      ],
    );
    if (!_isAndroidTv) return buttons;
    // When the remote comes back up to the hero buttons, show the whole hero
    // again instead of leaving it half scrolled.
    return Focus(
      canRequestFocus: false,
      skipTraversal: true,
      onFocusChange: (hasFocus) {
        if (hasFocus && _tvScrollController.hasClients) {
          _tvScrollController.animateTo(
            0,
            duration: const Duration(milliseconds: 260),
            curve: Curves.easeOutCubic,
          );
        }
      },
      child: buttons,
    );
  }

  Widget _buildTvBookmarkButton(
    BuildContext context,
    Content content,
    ThemeData theme,
  ) {
    final bookmarkProvider = context.watch<BookmarkProvider>();
    final id = content.id ?? 0;
    final isBookmarked = bookmarkProvider.isBookmarkedLocally(id);

    return _tvActionButton(
      theme: theme,
      label: isBookmarked
          ? AppLocalizations.of(context)!.detailsWatchlisted
          : AppLocalizations.of(context)!.detailsAddToWatchlist,
      icon: isBookmarked ? Icons.bookmark : Icons.bookmark_border,
      onPressed: id == 0
          ? null
          : () async {
              final wasBookmarked =
                  context.read<BookmarkProvider>().isBookmarkedLocally(id);
              final failure = await context.read<BookmarkProvider>().toggleBookmark(content);
              if (!mounted) return;
              // A failed change is rolled back: say so, not "added".
              CustomToast.show(
                context,
                failure != null
                    ? failure.message(AppLocalizations.of(context)!)
                    : wasBookmarked
                        ? AppLocalizations.of(context)!
                            .cardRemovedFromBookmarks('${content.title}')
                        : AppLocalizations.of(context)!
                            .cardAddedToBookmarks('${content.title}'),
                isSuccess: failure == null,
              );
            },
    );
  }

  Widget _buildTvDownloadButton(
    BuildContext context,
    Content content,
    ThemeData theme,
  ) {
    if (!_canDownloadOffline(content)) {
      return _tvActionButton(
        theme: theme,
        label: AppLocalizations.of(context)!.detailsDownload,
        icon: Icons.download_rounded,
        onPressed: () => CustomToast.show(
          context,
          AppLocalizations.of(context)!.detailsDownloadNotAvailable,
          isSuccess: false,
        ),
      );
    }

    final contentId = content.id;
    if (contentId == null) return const SizedBox.shrink();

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
                      ? await offlineProvider.deleteContent(content)
                      : await offlineProvider.downloadContent(content);
                  if (!mounted) return;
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
    bool autofocus = false,
  }) {
    final tv = _isAndroidTv;
    return _MovieTvFocusableScale(
      onPressed: onPressed,
      autofocus: autofocus,
      tvBorderRadius: 6,
      child: ElevatedButton.icon(
        onPressed: onPressed,
        icon: Icon(icon, size: tv ? 17 : 24),
        label: Text(
          label,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: tv
              ? const TextStyle(fontSize: 13, fontWeight: FontWeight.w700)
              : null,
        ),
        style: ElevatedButton.styleFrom(
          // Android TV: brand red for the primary action only; secondary
          // actions are translucent so the primary one stands out.
          backgroundColor: emphasized
              ? theme.primaryColor
              : tv
                  ? Colors.white.withOpacity(0.16)
                  : theme.primaryColor.withOpacity(0.82),
          foregroundColor: Colors.white,
          disabledBackgroundColor: Colors.white.withOpacity(0.08),
          disabledForegroundColor: Colors.white,
          padding: tv
              ? const EdgeInsets.symmetric(horizontal: 14, vertical: 6)
              : const EdgeInsets.symmetric(horizontal: 22, vertical: 16),
          minimumSize: Size(0, tv ? 36 : 56),
          // Android TV: no touch target padding, so the focus ring hugs
          // the visible button.
          tapTargetSize: tv ? MaterialTapTargetSize.shrinkWrap : null,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(6)),
          shadowColor: tv
              ? Colors.black54
              : theme.primaryColor.withOpacity(0.45),
          elevation: tv ? (emphasized ? 6 : 0) : (emphasized ? 12 : 4),
        ),
      ),
    );
  }

  Widget _buildTvCastRail(
    BuildContext context,
    Content content,
    ThemeData theme,
  ) {
    final provider = context.watch<DashboardProvider>();
    final fallbackCastList = (content.castList ?? const [])
        .where((name) => name.trim().isNotEmpty)
        .map((name) => CastMember(name: name.trim()))
        .toList();
    final castList =
        provider.castList.isNotEmpty ? provider.castList : fallbackCastList;

    if (provider.isLoadingCast) {
      return Center(
        child: CircularProgressIndicator(color: theme.primaryColor),
      );
    }

    if (castList.isEmpty) return const SizedBox.shrink();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _buildTvSectionTitle(AppLocalizations.of(context)!.detailsCastAndCrew),
        SizedBox(height: _isAndroidTv ? 2 : 14),
        SizedBox(
          // Avatar + name + role, plus focus headroom.
          height: _isAndroidTv ? 132 : 172,
          child: ListView.separated(
            scrollDirection: Axis.horizontal,
            // Android TV: room for the focus lift so it is never clipped.
            padding: _isAndroidTv ? _tvRailPadding : null,
            itemCount: castList.length,
            separatorBuilder: (_, __) =>
                SizedBox(width: _isAndroidTv ? 10 : 16),
            itemBuilder: (context, index) =>
                _buildTvCastCard(context, castList[index], theme),
          ),
        ),
      ],
    );
  }

  Widget _buildTvCastCard(
    BuildContext context,
    CastMember cast,
    ThemeData theme,
  ) {
    final imageUrl = cast.image?.trim() ?? '';
    final displayName =
        (cast.name?.trim().isNotEmpty ?? false) ? cast.name!.trim() : 'N/A';
    final role =
        (cast.role?.trim().isNotEmpty ?? false) ? cast.role!.trim() : '';

    final tv = _isAndroidTv;
    final cardWidth = tv ? 88.0 : 132.0;
    final avatarSize = tv ? 66.0 : 104.0;
    // Page text colour (black on the light theme, white on the dark one).
    final textColor = theme.canvasColor;
    final avatar = Container(
      height: avatarSize,
      width: avatarSize,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: tv ? textColor.withOpacity(0.08) : theme.cardColor,
        border: Border.all(color: textColor.withOpacity(0.14)),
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
    );

    Widget buildCard(Widget avatarChild) => SizedBox(
          width: cardWidth,
          child: Column(
            children: [
              avatarChild,
              SizedBox(height: tv ? 6 : 10),
              Text(
                displayName,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.center,
                style: TextStyle(
                  color: textColor,
                  fontWeight: FontWeight.w800,
                  fontSize: tv ? 12 : null,
                ),
              ),
              if (role.isNotEmpty)
                Text(
                  role,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    color: textColor.withOpacity(0.58),
                    fontSize: tv ? 10 : 12,
                  ),
                ),
            ],
          ),
        );

    return _MovieTvFocusableScale(
      width: cardWidth,
      onPressed: () {},
      tvRevealInRail: true,
      // Android TV: the focus ring follows the round avatar.
      tvBuilder: (focused) => buildCard(
        TvFocusFrame(
          focused: focused,
          borderRadius: avatarSize / 2,
          scale: 1.06,
          child: avatar,
        ),
      ),
      child: buildCard(avatar),
    );
  }

  Widget _buildTvRecommendationRails(
    BuildContext context,
    Content current,
    ThemeData theme,
  ) {
    final dashboard = context.watch<DashboardProvider>();
    final rows = dashboard.dashboardData
        .where((row) => (row.movies ?? const <Content>[]).isNotEmpty)
        .take(3)
        .toList();
    final continueItems = dashboard.continueWatchedMovies
        .where((item) => item.id != null && item.id != current.id)
        .toList();

    if (rows.isEmpty && continueItems.isEmpty) return const SizedBox.shrink();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (continueItems.isNotEmpty) ...[
          _buildTvContentRail(
            context,
            AppLocalizations.of(context)!.continueWatching,
            continueItems,
            theme,
          ),
          SizedBox(height: _isAndroidTv ? 16 : 28),
        ],
        for (final row in rows) ...[
          _buildTvContentRail(
            context,
            _railTitle(row.category),
            (row.movies ?? const <Content>[])
                .where((item) => item.id != current.id)
                .toList(),
            theme,
          ),
          SizedBox(height: _isAndroidTv ? 16 : 28),
        ],
      ],
    );
  }

  Widget _buildTvContentRail(
    BuildContext context,
    String title,
    List<Content> items,
    ThemeData theme,
  ) {
    if (items.isEmpty) return const SizedBox.shrink();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _buildTvSectionTitle(title),
        SizedBox(height: _isAndroidTv ? 2 : 14),
        SizedBox(
          height: _isAndroidTv ? 186 : 250,
          child: ListView.separated(
            scrollDirection: Axis.horizontal,
            // Android TV: room for the focus lift so it is never clipped.
            padding: _isAndroidTv ? _tvRailPadding : null,
            itemCount: items.length,
            separatorBuilder: (_, __) =>
                SizedBox(width: _isAndroidTv ? 10 : 16),
            itemBuilder: (context, index) =>
                _buildTvMovieCard(context, items[index], theme),
          ),
        ),
      ],
    );
  }

  Widget _buildTvMovieCard(
    BuildContext context,
    Content content,
    ThemeData theme,
  ) {
    final image = _heroImage(content) ?? '';
    final tv = _isAndroidTv;
    // Same card proportions, smaller on Android TV.
    final cardWidth = tv ? 200.0 : 300.0;
    final imageHeight = tv ? 113.0 : 170.0;
    final meta = [
      if ((content.ageRating ?? '').isNotEmpty) content.ageRating,
      if ((content.genreList ?? const <String>[]).isNotEmpty)
        content.genreList!.first,
    ].whereType<String>().join('  |  ');
    return _MovieTvFocusableScale(
      width: cardWidth,
      tvRevealInRail: true,
      tvBorderRadius: TvDesign.cardRadius,
      tvColor: theme.canvasColor.withOpacity(0.07),
      onPressed: content.id == null
          ? null
          : () {
              _stopHeroTrailer();
              Navigator.push(
                context,
                MaterialPageRoute(
                  builder: (_) => MovieDetailsPage(
                    movieId: content.id!,
                    contentType: content.type,
                  ),
                ),
              );
            },
      child: tv
          ? _buildTvRailCardBody(image, content.title, meta)
          : SizedBox(
        width: cardWidth,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            ClipRRect(
              borderRadius: BorderRadius.circular(8),
              child: SizedBox(
                width: cardWidth,
                height: imageHeight,
                child: FilmytellPosterImage(
                  posterUrl: image,
                  width: cardWidth,
                  height: imageHeight,
                  fallbackIconSize: tv ? 32 : 48,
                  fallbackIcon: Icons.movie,
                ),
              ),
            ),
            SizedBox(height: tv ? 6 : 10),
            Text(
              content.title ?? AppLocalizations.of(context)!.detailsUntitled,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: theme.canvasColor,
                fontWeight: FontWeight.w800,
                fontSize: tv ? 12 : 15,
              ),
            ),
            const SizedBox(height: 4),
            Text(
              meta,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: theme.canvasColor.withOpacity(0.58),
                fontSize: tv ? 10 : null,
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// Android TV: rail padding that leaves room for the focus lift/shadow;
  /// the 6 px side inset matches [_buildTvSectionTitle].
  static const EdgeInsets _tvRailPadding =
      EdgeInsets.fromLTRB(6, 10, 6, 14);

  /// Android TV rail card: 16:9 artwork with the title and meta underneath,
  /// framed as one card by [TvFocusFrame] (see [_MovieTvFocusableScale]).
  Widget _buildTvRailCardBody(String image, String? title, String meta) {
    // Below the hero the page background follows the theme.
    final textColor = Theme.of(context).canvasColor;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        AspectRatio(
          aspectRatio: TvDesign.imageAspectRatio,
          child: FilmytellPosterImage(
            posterUrl: image,
            fit: BoxFit.cover,
            fallbackIconSize: 32,
            fallbackIcon: Icons.movie,
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(9, 6, 9, 0),
          child: Text(
            title ?? 'Untitled',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: textColor,
              fontWeight: FontWeight.w700,
              fontSize: 12.5,
            ),
          ),
        ),
        if (meta.isNotEmpty)
          Padding(
            padding: const EdgeInsets.fromLTRB(9, 2, 9, 0),
            child: Text(
              meta,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: textColor.withOpacity(0.6),
                fontSize: 10.5,
              ),
            ),
          ),
      ],
    );
  }

  Widget _buildTvSectionTitle(String title) {
    final theme = Theme.of(context);
    if (_isAndroidTv) {
      return Padding(
        padding: const EdgeInsets.only(left: 6),
        child: Text(
          title,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            color: theme.canvasColor,
            fontSize: 16,
            fontWeight: FontWeight.w700,
          ),
        ),
      );
    }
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
    if (raw.toLowerCase().contains('latest')) return lang.detailsRecommended;
    if (raw.toLowerCase().contains('upcoming')) return lang.detailsMoreLikeThis;
    return raw;
  }

  void _queueHeroTrailerAutoplay() {
    _heroTrailerTimer?.cancel();
    _heroTrailerTimer = Timer(const Duration(seconds: 3), () {
      if (!mounted) return;
      _heroTrailerTimer = null;
      // Only autoplay while this page is on screen. This page rebuilds while
      // covered (e.g. when the player saves progress) and used to start the
      // trailer underneath the movie; its player took audio focus and made
      // the movie pause/resume on its own.
      final route = ModalRoute.of(context);
      if (route != null && !route.isCurrent) return;
      _trailerController.mute?.call();
      _trailerController.play?.call();
      setState(() => _isHeroTrailerPlaying = true);
    });
  }

  void _stopHeroTrailer() {
    _heroTrailerTimer?.cancel();
    _heroTrailerTimer = null;
    _trailerController.pause?.call();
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
    }
  }

  void _pauseTrailerOnScrollUp() {
    final isPlaying = _trailerController.isPlaying?.call();
    final isPendingAutoplay = _heroTrailerTimer != null;
    if (isPlaying == false && !isPendingAutoplay && !_isHeroTrailerPlaying) {
      return;
    }
    if (_trailerController.pause == null &&
        !isPendingAutoplay &&
        !_isHeroTrailerPlaying) {
      return;
    }
    _stopHeroTrailer();
  }

  Future<void> _openTrailer(Content content) async {
    _stopHeroTrailer();
    // Movie-detail responses can expose the playable promotional video as
    // either teaserUrl or trailerUrl. Use the model's established resolver;
    // both fields are promotional media and neither enters secure playback.
    final trailerUrl = content.teaserOrTrailerUrl?.trim() ?? '';
    if (kDebugMode) {
      debugPrint('TRAILER_FLOW: Trailer button clicked');
      debugPrint('TRAILER_FLOW: Trailer URL resolved');
    }
    if (trailerUrl.isEmpty) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
            content: Text(AppLocalizations.of(context)!.trailerNotAvailable)),
      );
      return;
    }
    await Navigator.push(
      context,
      MaterialPageRoute(
        builder: (context) => TrailerPage(
          trailerUrl: trailerUrl,
          isTrailerUrl: true,
          content: content,
        ),
      ),
    );
  }

  void _showGiftDialog(BuildContext context, Content movie) {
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
                        AppLocalizations.of(context)!.detailsGiftThisMovie,
                        style: theme.textTheme.titleLarge
                            ?.copyWith(fontWeight: FontWeight.bold),
                      ),
                    ],
                  ),
                  const SizedBox(height: 16),
                  Text(
                    AppLocalizations.of(context)!.detailsGiftRecipientsPrompt,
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
                                movie: movie,
                                giftCount: count,
                              ),
                            ),
                          );
                        },
                        child: Text(AppLocalizations.of(context)!.homeContinue,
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

  String? _heroImage(Content content) {
    final posters = content.posterUrlList ?? const <String>[];
    if (posters.isNotEmpty) return posters.first;
    return null;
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

  String _qualityBadge(Content content) {
    final formats = [
      ...(content.audioFormatList ?? const <String>[]),
      ...(content.subtitleLanguageList ?? const <String>[]),
    ].join(' ').toLowerCase();
    if (formats.contains('4k') || formats.contains('uhd')) return '4K';
    return 'HD';
  }

  // Kept as the legacy non-mobile layout reference; TV/tablet now use
  // _buildCinematicTvView while mobile remains on _buildMobileView.
  // ignore: unused_element
  Widget _buildDesktopView(Content content, ThemeData selectedThemeData) {
    return Stack(
      fit: StackFit.expand,
      children: [
        _buildBackground(
          content.posterUrlList != null && content.posterUrlList!.isNotEmpty
              ? content.posterUrlList![0]
              : null,
        ),
        Container(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: selectedThemeData.brightness == Brightness.dark
                  ? [
                      Colors.black.withOpacity(0.8),
                      Colors.black.withOpacity(0.9),
                    ]
                  : [
                      selectedThemeData.scaffoldBackgroundColor
                          .withOpacity(0.85),
                      selectedThemeData.scaffoldBackgroundColor
                          .withOpacity(0.95),
                    ],
            ),
          ),
        ),
        Row(
          children: [
            Expanded(
              flex: 3,
              child: SingleChildScrollView(
                padding: const EdgeInsets.all(16.0),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const SizedBox(height: 20),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Container(
                          decoration: BoxDecoration(
                            border: Border.all(
                              width: 1,
                              color: selectedThemeData.canvasColor
                                  .withOpacity(0.5),
                            ),
                            borderRadius: BorderRadius.circular(10),
                          ),
                          child: Padding(
                            padding: const EdgeInsets.only(
                              left: 10,
                              right: 10,
                              top: 6,
                              bottom: 6,
                            ),
                            child: Text(
                              content.title ?? "",
                              style: TextStyle(
                                fontWeight: FontWeight.bold,
                                fontSize: 22,
                                color: selectedThemeData.primaryColor,
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 10),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        StarRatingWidget(
                          rating: double.parse(
                            (content.ratings ?? 0.0).toStringAsFixed(1),
                          ),
                          starSize: 20,
                          textSize: 16,
                        ),
                        const SizedBox(width: 4),
                        Text(
                          AppLocalizations.of(context)!
                              .detailsReviewsCount(content.ratingCount ?? 0),
                          style: TextStyle(
                            fontSize: 14,
                            color:
                                selectedThemeData.canvasColor.withOpacity(0.7),
                          ),
                        ),
                        const Spacer(),
                        _ageRating(content.ageRating ?? ""),
                      ],
                    ),
                    const SizedBox(height: 10),
                    const SizedBox(height: 16),
                    content.isFeatured == true
                        ? _buildReleaseDateHighlight(
                            context,
                            content,
                            centered: true,
                          )
                        : Wrap(
                            alignment: WrapAlignment.center,
                            spacing: 12,
                            runSpacing: 12,
                            children: [
                              _buildButtons(context, content),
                            ],
                          ),
                    const SizedBox(height: 16),
                    _buildCastSection(context, content),
                    const SizedBox(height: 16),
                    Text(
                      "  ${content.description ?? 'N/A'}",
                      textAlign: TextAlign.left,
                      style: TextStyle(
                        color: selectedThemeData.canvasColor.withOpacity(0.7),
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    const SizedBox(height: 16),
                    _buildDetailsSection(context, content),
                    const SizedBox(height: 16),
                    _buildGallery(context, content),
                    const SizedBox(height: 16),
                    _buildRatingAndReviewsSection(context, content),
                    const SizedBox(height: 24),
                  ],
                ),
              ),
            ),
            const SizedBox(width: 24),
            Expanded(
              flex: 4,
              child: SingleChildScrollView(
                padding: const EdgeInsets.only(top: 20, right: 24),
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.start,
                  children: [
                    ClipRRect(
                      borderRadius: BorderRadius.circular(14),
                      child: SizedBox(
                        width: 500,
                        height: 500,
                        child: TrailerPreview(
                          trailerUrl: content.teaserOrTrailerUrl,
                          content: content,
                          controller: _trailerController,
                        ),
                      ),
                    ),
                    /*  SizedBox(
                      height: 100,
                    ),
                    if (content.posterUrlList != null &&
                        content.posterUrlList!.isNotEmpty) ...[
                      Text(
                        "Gallery",
                        style: TextStyle(
                          color: selectedThemeData.primaryColor,
                          fontSize: 18,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      const SizedBox(height: 12),
                      SizedBox(
                        height: 160,
                        child: ListView.separated(
                          scrollDirection: Axis.horizontal,
                          itemCount: content.posterUrlList!.length,
                          separatorBuilder: (_, __) =>
                              const SizedBox(width: 12),
                          itemBuilder: (context, index) {
                            return ClipRRect(
                              borderRadius: BorderRadius.circular(12),
                              child: Image.network(
                                content.posterUrlList![index],
                                width: 320,
                                fit: BoxFit.cover,
                              ),
                            );
                          },
                        ),
                      ),
                    ], */
                  ],
                ),
              ),
            ),
          ],
        ),
      ],
    );
  }

  Widget _buildMobileView(Content content, ThemeData selectedThemeData) {
    final backgroundImage =
        content.posterUrlList != null && content.posterUrlList!.isNotEmpty
            ? content.posterUrlList!.first
            : null;

    return Stack(
      fit: StackFit.expand,
      children: [
        _buildBackground(backgroundImage),
        Container(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: selectedThemeData.brightness == Brightness.dark
                  ? [
                      Colors.black.withOpacity(0.8),
                      Colors.black.withOpacity(0.9),
                    ]
                  : [
                      selectedThemeData.scaffoldBackgroundColor
                          .withOpacity(0.85),
                      selectedThemeData.scaffoldBackgroundColor
                          .withOpacity(0.95),
                    ],
            ),
          ),
        ),
        // The app bar is transparent and the body extends behind it, so the
        // Scaffold reports the app bar's bottom edge (status bar + toolbar) as
        // the body's top padding. Start the scroll view there and clip it so
        // scrolled content never slides under the back button / rating /
        // age rating, on every iPhone safe-area size.
        Builder(
          builder: (context) => Padding(
            padding: EdgeInsets.only(top: MediaQuery.paddingOf(context).top),
            child: ClipRect(
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(8, 4, 8, 8),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    ClipRRect(
                      borderRadius: BorderRadius.circular(14),
                      child: AspectRatio(
                        aspectRatio: 16 / 9,
                        child: TrailerPreview(
                          trailerUrl: content.teaserOrTrailerUrl,
                          content: content,
                          controller: _trailerController,
                        ),
                      ),
                    ),
                    const SizedBox(height: _mediaPlayerBottomMargin),
                    Text(
                      content.title ?? "",
                      style: TextStyle(
                        fontSize: 22,
                        fontWeight: FontWeight.bold,
                        color: selectedThemeData.primaryColor,
                      ),
                    ),
                    Row(
                      children: [
                        Text(
                          (content.genreList != null &&
                                  content.genreList!.isNotEmpty)
                              ? content.genreList!.join(' | ')
                              : 'N/A',
                          style: TextStyle(
                            fontWeight: FontWeight.bold,
                            fontSize: 10,
                            color:
                                selectedThemeData.canvasColor.withOpacity(0.7),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 9),
                    _buildExpandableDescription(
                      content.description ?? 'N/A',
                      selectedThemeData,
                      maxCollapsedLines: 3,
                    ),
                    const SizedBox(height: 8),
                    content.isFeatured == true
                        ? _buildReleaseDateHighlight(context, content)
                        : Wrap(
                            spacing: 12,
                            runSpacing: 12,
                            alignment: WrapAlignment.center,
                            children: [
                              _buildButtons(context, content),
                            ],
                          ),
                    const SizedBox(height: 12),
                    _buildCastSection(context, content),
                    const SizedBox(height: 10),
                    _buildDetailsSection(context, content),
                    const SizedBox(height: 16),
                    _buildGallery(context, content),
                    const SizedBox(height: 16),
                    _buildRatingAndReviewsSection(context, content),
                    const SizedBox(height: 24),
                    /*   const SizedBox(height: 35),
              if (content.posterUrlList != null &&
                  content.posterUrlList!.isNotEmpty) ...[
                Text(
                  "Gallery",
                  style: TextStyle(
                    color: selectedThemeData.primaryColor,
                    fontSize: 18,
                    fontWeight: FontWeight.bold,
                  ),
                ),
                const SizedBox(height: 12),
                SizedBox(
                  height: 160,
                  child: ListView.separated(
                    scrollDirection: Axis.horizontal,
                    itemCount: content.posterUrlList!.length,
                    separatorBuilder: (_, __) => const SizedBox(width: 12),
                    itemBuilder: (context, index) {
                      return ClipRRect(
                        borderRadius: BorderRadius.circular(12),
                        child: Image.network(
                          content.posterUrlList![index],
                          width: 320,
                          fit: BoxFit.cover,
                        ),
                      );
                    },
                  ),
                ),
                const SizedBox(height: 35),
                content.isRental == true
                    ? _buildRatingReviewSection(context, content)
                    : SizedBox.shrink(),
                const SizedBox(height: 35),
              ], */
                  ],
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildBackground(String? imageUrl) {
    return imageUrl != null && imageUrl.isNotEmpty
        ? Image.network(
            imageUrl,
            fit: BoxFit.cover,
            errorBuilder: (context, error, stackTrace) =>
                Container(color: Colors.grey),
          )
        : Container(color: Colors.black);
  }

  Widget _buildGallery(
    BuildContext context,
    Content content, {
    bool previewAutoPlay = true,
  }) {
    final theme = Theme.of(context);
    final posters = content.posterUrlList ?? [];

    if (posters.isEmpty) return const SizedBox.shrink();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _isAndroidTv
            ? _buildTvSectionTitle(AppLocalizations.of(context)!.detailsGallery)
            : Text(
                AppLocalizations.of(context)!.detailsGallery,
                style: TextStyle(
                  color: theme.primaryColor,
                  fontSize: 18,
                  fontWeight: FontWeight.bold,
                ),
              ),
        SizedBox(height: _isAndroidTv ? 8 : 12),
        SizedBox(
          height: _isAndroidTv ? 120 : 180,
          child: ListView.separated(
            scrollDirection: Axis.horizontal,
            padding:
                _isAndroidTv ? const EdgeInsets.symmetric(horizontal: 6) : null,
            itemCount: posters.length,
            separatorBuilder: (_, __) =>
                SizedBox(width: _isAndroidTv ? 10 : 12),
            itemBuilder: (context, index) {
              return ClipRRect(
                borderRadius: BorderRadius.circular(
                    _isAndroidTv ? TvDesign.cardRadius : 12),
                child: Container(
                  width: _isAndroidTv ? 213 : 320,
                  height: _isAndroidTv ? 120 : 180,
                  color: Colors.black,
                  alignment: Alignment.center,
                  child: Image.network(
                    posters[index],
                    width: _isAndroidTv ? 213 : 320,
                    height: _isAndroidTv ? 120 : 180,
                    fit: BoxFit.contain,
                    alignment: Alignment.center,
                    errorBuilder: (_, __, ___) => Container(
                      width: _isAndroidTv ? 213 : 320,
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

  Widget _buildReleaseDateHighlight(
    BuildContext context,
    Content content, {
    bool centered = false,
  }) {
    final theme = Theme.of(context);
    final releaseDateText = formatReleaseDate(content.releaseDate).trim();
    final displayText = (releaseDateText.isNotEmpty)
        ? AppLocalizations.of(context)!.detailsReleaseOn(releaseDateText)
        : AppLocalizations.of(context)!.detailsReleaseOnComingSoon;

    final child = Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: theme.primaryColor,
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

  Widget _ageRating(String? ageRating) {
    return ageRating != null && ageRating.isNotEmpty
        ? Tooltip(
            preferBelow: false,
            showDuration: const Duration(seconds: 2),
            waitDuration: const Duration(seconds: 1),
            message: ageRating == 'U'
                ? AppLocalizations.of(context)!.detailsUniversalAge
                : ageRating == 'U/A'
                    ? AppLocalizations.of(context)!.detailsParentalGuidance
                    : AppLocalizations.of(context)!.detailsAdultsOnly,
            child: Image.asset(
              height: 40,
              width: 60,
              ageRating == 'U'
                  ? ImageConstant.ageUniversal
                  : ageRating == 'U/A'
                      ? ImageConstant.ageParentalGuidance
                      : ImageConstant.ageAdultsOnly,
              fit: BoxFit.cover,
              errorBuilder: (context, error, stackTrace) =>
                  Container(color: Colors.grey),
            ),
          )
        : Container(color: Colors.black);
  }

  Widget _buildGifting(BuildContext context, Content movie,
      {bool iconOnly = false}) {
    final theme = Theme.of(context);
    final TextEditingController countController = TextEditingController();

    return Center(
      child: ActionButtonWidget(
        label: AppLocalizations.of(context)!.cardGiftMovie,
        icon: LucideIcons.gift,
        iconOnly: iconOnly,
        onTap: () {
          showDialog(
            context: context,
            barrierDismissible: false,
            builder: (context) {
              return Dialog(
                backgroundColor: theme.cardColor,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(16),
                ),
                insetPadding:
                    const EdgeInsets.symmetric(horizontal: 24, vertical: 24),
                child: Padding(
                  padding: const EdgeInsets.all(20),
                  child: SizedBox(
                    width: ResponsiveWidget.isMobile(context)
                        ? double.infinity
                        : 400,
                    child: Stack(
                      children: [
                        Positioned(
                          top: 1,
                          left: 1,
                          right: 1,
                          bottom: 1,
                          child: Icon(
                            LucideIcons.gift,
                            size: 200,
                            color: theme.canvasColor.withOpacity(0.1),
                          ),
                        ),
                        Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            // Header
                            Row(
                              children: [
                                Icon(LucideIcons.gift,
                                    color: theme.primaryColor, size: 28),
                                const SizedBox(width: 10),
                                Text(
                                  AppLocalizations.of(context)!
                                      .detailsGiftThisMovie,
                                  style: theme.textTheme.titleLarge?.copyWith(
                                    fontWeight: FontWeight.bold,
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 16),

                            // Description
                            Text(
                              AppLocalizations.of(context)!
                                  .detailsGiftRecipientsPrompt,
                              style: theme.textTheme.bodyMedium?.copyWith(
                                color: theme.canvasColor,
                              ),
                            ),
                            const SizedBox(height: 4),

                            // Input field
                            CustomTextField(
                              backgroundColor: theme.scaffoldBackgroundColor,
                              isDigits: true,
                              controller: countController,
                              hintText: AppLocalizations.of(context)!
                                  .detailsNumberOfRecipients,
                              textInputType: TextInputType.number,
                            ),
                            const SizedBox(height: 24),

                            // Action buttons
                            Row(
                              mainAxisAlignment: MainAxisAlignment.end,
                              children: [
                                TextButton(
                                  onPressed: () => Navigator.pop(context),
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
                                          context,
                                          AppLocalizations.of(context)!
                                              .detailsEnterValidNumber,
                                          isSuccess: false);
                                      return;
                                    }

                                    Navigator.pop(context);
                                    _trailerController.pause?.call();
                                    Navigator.push(
                                      context,
                                      MaterialPageRoute(
                                        builder: (context) => MovieBillingPage(
                                          movie: movie,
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
          );
        },
      ),
    );
  }

  Widget _buildButtons(BuildContext context, Content movie) {
    final lang = AppLocalizations.of(context)!;
    final contentType = (movie.type ?? '').toLowerCase();

    final canPlay = contentType.isNotEmpty;

    final canDownloadOffline = _canDownloadOffline(movie);
    final showIconOnlyButtons = canDownloadOffline;

    /// 👉 First Row Buttons
    final buttons = <Widget>[
      Expanded(
        child: movie.isRental == false
            ? ActionButtonWidget(
                label: '${lang.rent} ₹${movie.price}',
                icon: Icons.movie,
                iconOnly: showIconOnlyButtons,
                onTap: () {
                  showDialog(
                    context: context,
                    builder: (_) => _buildConfirmationBox(context, movie),
                  );
                },
              )
            : ActionButtonWidget(
                label: contentType == "movie"
                    ? lang.watchMovie
                    : contentType == "series"
                        ? lang.watchSeries
                        : lang.watchNow,
                icon: Icons.play_circle_fill,
                iconOnly: showIconOnlyButtons,
                onTap: () {
                  if (!canPlay) {
                    CustomToast.show(
                      context,
                      lang.cardVideoNotAvailable,
                      isSuccess: false,
                    );
                    return;
                  }

                  _playMovie(movie);
                },
              ),
      ),
      if (canDownloadOffline) ...[
        const SizedBox(width: 12),
        Expanded(
          child: _buildDownloadActionButton(
            context,
            movie,
            iconOnly: showIconOnlyButtons,
          ),
        ),
      ],
    ];

    /// 👉 Second Row Buttons
    buttons.addAll([
      const SizedBox(width: 12),
      Expanded(
        child: _buildGifting(
          context,
          movie,
          iconOnly: showIconOnlyButtons,
        ),
      ),
      const SizedBox(width: 12),
      Expanded(
        child: _buildShareActionButton(
          context,
          movie,
          iconOnly: showIconOnlyButtons,
        ),
      ),
    ]);

    return Row(children: buttons);
  }

  bool _canDownloadOffline(Content movie) {
    final contentType = ContentType.normalize(movie.type ?? widget.contentType);
    return movie.isRental == true &&
        movie.isDownloadable == true &&
        (ContentType.isMovieLike(contentType) ||
            ContentType.isSeries(contentType)) &&
        (movie.contentUrl?.trim().isNotEmpty ?? false);
  }

  Widget _buildDownloadActionButton(BuildContext context, Content movie,
      {bool iconOnly = false}) {
    final contentId = movie.id;
    if (contentId == null) {
      return const SizedBox.shrink();
    }

    return Consumer<OfflineDownloadProvider>(
      builder: (context, offlineProvider, _) {
        final isDownloading = offlineProvider.isDownloading(contentId);
        final isDownloaded = offlineProvider.isDownloaded(contentId);
        final progress = offlineProvider.progressFor(contentId);

        return ActionButtonWidget(
          label: isDownloading
              ? AppLocalizations.of(context)!.detailsDownloadingPercent(
                  (progress * 100).clamp(0, 100).toStringAsFixed(0))
              : isDownloaded
                  ? AppLocalizations.of(context)!.detailsRemoveOffline
                  : AppLocalizations.of(context)!.detailsDownload,
          icon: isDownloaded ? Icons.delete_outline : Icons.download_rounded,
          iconOnly: iconOnly,
          onTap: () async {
            if (isDownloading) return;

            final result = isDownloaded
                ? await offlineProvider.deleteContent(movie)
                : await offlineProvider.downloadContent(movie);

            if (!mounted) return;
            CustomToast.show(
              context,
              result['message']?.toString() ??
                  AppLocalizations.of(context)!.detailsActionCompleted,
              isSuccess: result['success'] == true,
            );
          },
        );
      },
    );
  }

  Widget _buildCastSection(BuildContext context, Content content) {
    final theme = Theme.of(context);
    final provider = Provider.of<DashboardProvider>(context);
    final apiCastList = provider.castList;
    final fallbackCastList = (content.castList ?? const [])
        .where((name) => name.trim().isNotEmpty)
        .map((name) => CastMember(name: name.trim()))
        .toList();
    final castList = apiCastList.isNotEmpty ? apiCastList : fallbackCastList;

    if (provider.isLoadingCast) {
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

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          AppLocalizations.of(context)!.detailsCastAndCrewText,
          style: TextStyle(
            color: theme.canvasColor,
            fontSize: 18,
            fontWeight: FontWeight.bold,
          ),
        ),
        const SizedBox(height: 10),
        castList.isEmpty
            ? SizedBox.shrink()
            : SizedBox(
                height: 120,
                child: ListView.separated(
                  scrollDirection: Axis.horizontal,
                  itemCount: castList.length,
                  separatorBuilder: (_, __) => const SizedBox(width: 12),
                  itemBuilder: (context, index) {
                    if (castList.isEmpty) {
                      return const SizedBox.shrink();
                    }

                    final cast = castList[index];
                    return _buildCastCard(context, cast);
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
            style: TextStyle(
                fontWeight: FontWeight.w600,
                fontSize: 11,
                color: theme.canvasColor),
          ),
          if (role.isNotEmpty)
            Text(
              "($role)",
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              textAlign: TextAlign.center,
              style: TextStyle(
                  fontSize: 10, color: theme.canvasColor.withOpacity(0.7)),
            ),
        ],
      ),
    );
  }

  Widget _buildCastInitial(ThemeData theme, String displayName) {
    return Center(
      child: Text(
        displayName[0].toUpperCase(),
        style: TextStyle(
          color: theme.primaryColor,
          fontWeight: FontWeight.bold,
          fontSize: 22,
        ),
      ),
    );
  }

  // Widget _buildShareButton(BuildContext context, Content movie) {
  //   return ActionButtonWidget(
  //     label: "Share",
  //     icon: Icons.share,
  //     onTap: () => _shareMovie(context, movie),
  //   );
  // }

  Widget _buildShareActionButton(BuildContext context, Content movie,
      {bool iconOnly = false}) {
    return ActionButtonWidget(
      label: AppLocalizations.of(context)!.cardShare,
      icon: Icons.qr_code_2_rounded,
      iconOnly: iconOnly,
      onTap: () => showContentShareSheet(
        context,
        movie,
        contentType: _contentType == ContentType.shortFilm
            ? DeepLinkContentType.shortFilm
            : DeepLinkContentType.movie,
        unavailableMessage:
            AppLocalizations.of(context)!.detailsMovieDetailsUnavailable,
      ),
    );
  }

  Widget _buildExpandableDescription(
    String text,
    ThemeData theme, {
    int maxCollapsedLines = 3,
  }) {
    final cleanText = text.trim();
    if (cleanText.isEmpty || cleanText == 'N/A') {
      return Text(
        'N/A',
        style: TextStyle(
          color: theme.canvasColor.withOpacity(0.7),
          fontWeight: FontWeight.normal,
        ),
      );
    }

    final isLongText = cleanText.length > 130;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          cleanText,
          textAlign: TextAlign.left,
          // Android TV: the hero has a fixed height, so even the expanded
          // description is capped (ellipsized) instead of overflowing it.
          maxLines: _isDescriptionExpanded
              ? (_isAndroidTv ? 8 : null)
              : maxCollapsedLines,
          overflow: _isDescriptionExpanded && !_isAndroidTv
              ? TextOverflow.visible
              : TextOverflow.ellipsis,
          style: TextStyle(
            color: theme.canvasColor.withOpacity(0.75),
            fontWeight: FontWeight.normal,
            fontSize: _isAndroidTv ? 13 : 14,
            height: 1.4,
          ),
        ),
        if (isLongText)
          InkWell(
            onTap: () {
              setState(() {
                _isDescriptionExpanded = !_isDescriptionExpanded;
              });
            },
            borderRadius: BorderRadius.circular(4),
            child: Padding(
              padding: const EdgeInsets.only(top: 4, bottom: 2),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    _isDescriptionExpanded
                        ? AppLocalizations.of(context)!.readLess
                        : AppLocalizations.of(context)!.readMore,
                    style: TextStyle(
                      color: theme.primaryColor,
                      fontWeight: FontWeight.bold,
                      fontSize: 13,
                    ),
                  ),
                  const SizedBox(width: 4),
                  Icon(
                    _isDescriptionExpanded
                        ? Icons.keyboard_arrow_up
                        : Icons.keyboard_arrow_down,
                    color: theme.primaryColor,
                    size: 16,
                  ),
                ],
              ),
            ),
          ),
      ],
    );
  }

  Widget _buildConfirmationBox(BuildContext context, Content movie) {
    var selectedThemeData =
        Provider.of<ThemeProvider>(context, listen: true).getTheme;
    final lang = AppLocalizations.of(context)!;
    return AlertDialog(
      backgroundColor: selectedThemeData.cardColor,
      title: Center(
        child: Text(
          movie.title ?? "",
          style: TextStyle(
            fontSize: 18,
            fontWeight: FontWeight.bold,
            color:
                selectedThemeData.primaryColor, // Apply text color from theme
          ),
        ),
      ),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          movie.discountedPrice != null &&
                  movie.discountedPrice! < (movie.price ?? 0)
              ? Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Text(
                      '${lang.price}: ',
                      style: TextStyle(
                        fontSize: 14,
                        color: selectedThemeData.secondaryHeaderColor,
                      ),
                    ),
                    Text(
                      '₹${movie.price ?? 0.0}',
                      style: TextStyle(
                        fontSize: 13,
                        decoration: TextDecoration.lineThrough,
                        color: Colors.grey,
                      ),
                    ),
                    const SizedBox(width: 6),
                    Text(
                      '₹${movie.discountedPrice!.toStringAsFixed(2)}',
                      style: TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.bold,
                        color: selectedThemeData.primaryColor,
                      ),
                    ),
                  ],
                )
              : Text(
                  '${lang.price}: ₹${movie.price ?? 0.0}',
                  style: TextStyle(
                    fontSize: 14,
                    color: selectedThemeData.secondaryHeaderColor,
                  ),
                ),
          const SizedBox(height: 4),
          Text(
            '${lang.rentDuration}: ${movie.rentlDuration ?? ''}',
            style: TextStyle(
              fontSize: 14,
              color: selectedThemeData.secondaryHeaderColor, // Theme text color
            ),
          ),
          const SizedBox(height: 8),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
            decoration: BoxDecoration(
              color: selectedThemeData.primaryColor.withOpacity(0.08),
              borderRadius: BorderRadius.circular(6),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  Icons.local_offer_outlined,
                  size: 13,
                  color: selectedThemeData.primaryColor,
                ),
                const SizedBox(width: 4),
                Text(
                  'Apply eligible coupon during checkout',
                  style: TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w500,
                    color: selectedThemeData.primaryColor,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 10),
          Text(
            lang.detailsRentConfirm(
              ContentType.normalize(movie.type) == ContentType.shortFilm
                  ? lang.shortFilm
                  : ContentType.isSeries(movie.type)
                      ? lang.seriesLabel
                      : lang.cardTypeMovie,
            ),
            style: TextStyle(
              fontSize: 14,
              color: selectedThemeData.primaryColor, // Theme text color
            ),
            textAlign: TextAlign.center,
          ),
        ],
      ),
      actions: [
        TextButton(
          style: TextButton.styleFrom(
            backgroundColor: selectedThemeData.cardColor,
            foregroundColor: selectedThemeData.canvasColor,
            padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 12),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(12),
            ),
          ),
          onPressed: () {
            //_trailerController.pause?.call();
            Navigator.of(context).pop(); // Close the dialog
          },
          child: Text(lang.cancel),
        ),
        TextButton(
          style: TextButton.styleFrom(
            backgroundColor: selectedThemeData.primaryColor,
            foregroundColor: Colors.white,
            padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 12),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(12),
            ),
          ),
          onPressed: () async {
            _trailerController.pause?.call();
            Navigator.of(context).pop(); // Close the dialog
            final result = await Navigator.push<bool>(
              context,
              MaterialPageRoute(
                builder: (context) => MovieBillingPage(
                  movie: movie,
                ),
              ),
            );

            if (result == true && mounted) {
              await _fetchData();
            }
          },
          child: Text(AppLocalizations.of(context)!.homeContinue),
        ),
      ],
    );
  }

  Widget _buildDetailsSection(BuildContext context, Content movie) {
    final lang = AppLocalizations.of(context)!;
    final theme = Theme.of(context);
    final languages = (movie.languageList ?? const [])
        .map((e) => e.language?.trim())
        .where((language) => language != null && language.isNotEmpty)
        .cast<String>()
        .join(', ');
    TextStyle titleStyle = TextStyle(
      color: theme.canvasColor,
      fontWeight: FontWeight.bold,
    );
    TextStyle contentStyle = TextStyle(
      color: theme.canvasColor.withOpacity(0.7),
    );

    return Container(
      width: double.infinity,
      decoration: BoxDecoration(
          //  border: Border.all(color: Colors.white24),
          // borderRadius: BorderRadius.circular(8),
          ),
      child: Table(
        columnWidths: const {
          0: IntrinsicColumnWidth(),
          1: FlexColumnWidth(),
        },
        /*   border: TableBorder.symmetric(
          inside: BorderSide(color: Colors.white12, width: 0.5),
        ), */
        defaultVerticalAlignment: TableCellVerticalAlignment.middle,
        children: [
          /*    _buildTableRow(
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
          _buildTableRow(lang.runtime, movie.runtime?.toString() ?? 'N/A',
              titleStyle, contentStyle),
          _buildTableRow(lang.price, movie.price?.toString() ?? 'N/A',
              titleStyle, contentStyle),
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
          _buildTableRow(lang.releaseDate, movie.releaseDate ?? 'N/A',
              titleStyle, contentStyle),
          _buildTableRow(
              lang.languages,
              languages.isNotEmpty ? languages : 'N/A',
              titleStyle,
              contentStyle),
          _buildTableRow(
              lang.rating,
              '${double.parse(
                (movie.ratings ?? 0.0).toStringAsFixed(1),
              )} ⭐',
              titleStyle,
              contentStyle),
          /*    _buildTableRow(
              lang.audioFormat,
              (movie.audioFormatList ?? []).join(', '),
              titleStyle,
              contentStyle),
          _buildTableRow(
              lang.subtitle,
              (movie.subtitleLanguageList ?? []).join(', '),
              titleStyle,
              contentStyle), */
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
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 8),
          child: Text('$title:', style: titleStyle),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 8),
          child: Text(content, style: contentStyle),
        ),
      ],
    );
  }

  Widget _buildRatingAndReviewsSection(BuildContext context, Content content) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (content.isRental == true) ...[
          _buildRatingReviewSection(context, content),
          const SizedBox(height: 16),
        ],
        getChatList(),
      ],
    );
  }

  Widget _buildRatingReviewSection(BuildContext context, Content content) {
    var selectedThemeData =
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
          SizedBox(
            height: 7,
          ),
          ReviewInputField(
            controller: provider.reviewController,
            hintText: AppLocalizations.of(context)!.detailsYourFeedback,
            inputFormatters: [CapitalizeSentencesTextInputFormatter()],
          ),
          SizedBox(
            height: 7,
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor: selectedThemeData.primaryColor,
              padding: const EdgeInsets.symmetric(vertical: 14),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(6),
              ),
            ),
            onPressed: () async {
              if (content.id == null) {
                CustomToast.show(
                    context,
                    AppLocalizations.of(context)!
                        .detailsMovieDetailsUnavailable,
                    isSuccess: false);
                return;
              }

              // if (provider.reviewController.text.isNotEmpty) {
              if (provider.rating == 0) {
                CustomToast.show(context,
                    AppLocalizations.of(context)!.detailsPleaseSelectRating,
                    isSuccess: false);
              } else {
                var result = await provider.saveRatingReview(content.id!);
                if (result['success'] != true) {
                  final message = result['message']?.toString().trim();
                  CustomToast.show(
                      context,
                      message != null && message.isNotEmpty
                          ? message
                          : AppLocalizations.of(context)!
                              .detailsReviewSubmitFailed,
                      isSuccess: false);
                } else {
                  final message = result['message']?.toString().trim();
                  CustomToast.show(
                      context,
                      message != null && message.isNotEmpty
                          ? message
                          : AppLocalizations.of(context)!
                              .detailsReviewSubmitted,
                      isSuccess: true);
                  await _fetchData();
                }
              }
              /* } else {
                CustomToast.show(context, "Please give some comments",
                    isSuccess: false);
              } */
            },
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8.0),
              child: Text(AppLocalizations.of(context)!.detailsSubmitReview,
                  style: const TextStyle(color: Colors.white)),
            ),
          ),
          /*  Row(
            mainAxisAlignment: MainAxisAlignment.spaceAround,
            children: [
              getChatList(),
            ],
          ), */
        ],
      ),
    );
  }

  Widget getChatList() {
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
            final review = provider.reviewList[index];
            return ReviewListCard(
              key: ValueKey(review.reviewId ?? index),
              review: review,
            );
          },
        );
      },
    );
  }
}

class _MovieTvFocusableScale extends StatefulWidget {
  const _MovieTvFocusableScale({
    required this.child,
    required this.onPressed,
    this.width,
    this.autofocus = false,
    this.tvBorderRadius = TvDesign.cardRadius,
    this.tvColor,
    this.tvRevealInRail = false,
    this.tvBuilder,
  });

  final Widget child;
  final VoidCallback? onPressed;
  final double? width;
  final bool autofocus;

  /// Android TV only: corner radius of the white focus ring (match the
  /// child's shape).
  final double tvBorderRadius;

  /// Android TV only: card surface painted under [child] by [TvFocusFrame].
  final Color? tvColor;

  /// Android TV only: rail cards scroll into view like TV launchers
  /// ([TvDesign.revealFocused]) instead of just being kept on screen.
  final bool tvRevealInRail;

  /// Android TV only: builds the content from the focus state for cards that
  /// frame only part of themselves (e.g. a round avatar). When null, the
  /// whole [child] is wrapped in a [TvFocusFrame].
  final Widget Function(bool focused)? tvBuilder;

  @override
  State<_MovieTvFocusableScale> createState() => _MovieTvFocusableScaleState();
}

class _MovieTvFocusableScaleState extends State<_MovieTvFocusableScale> {
  bool _focused = false;
  bool _hovered = false;

  bool get _active => _focused || _hovered;

  void _keepVisible() {
    Scrollable.ensureVisible(
      context,
      duration: const Duration(milliseconds: 220),
      curve: Curves.easeOutCubic,
      alignmentPolicy: ScrollPositionAlignmentPolicy.keepVisibleAtEnd,
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isAndroidTv = ResponsiveWidget.isAndroidTv(context);
    return FocusableActionDetector(
      enabled: widget.onPressed != null,
      autofocus: widget.autofocus,
      mouseCursor: widget.onPressed == null
          ? SystemMouseCursors.basic
          : SystemMouseCursors.click,
      // Android TV: follow real focus (not the keyboard-highlight mode) so the
      // initially focused Watch/Rent button shows its ring before any key
      // has been pressed.
      onFocusChange: isAndroidTv
          ? (value) {
              // The page scrolls vertically to follow focus (see
              // _tvFollowFocus); here only the rail scrolls sideways.
              if (value) TvDesign.revealInRow(context);
              if (mounted) setState(() => _focused = value);
            }
          : null,
      onShowFocusHighlight: isAndroidTv
          ? null
          : (value) {
              if (value) _keepVisible();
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
      child: isAndroidTv
          // Android TV: white ring + soft lift (TvFocusFrame), no red border.
          ? SizedBox(
              width: widget.width,
              // The wrapper owns focus/activation; without this the inner
              // button was a second focus stop for every remote press.
              child: ExcludeFocus(
                child: widget.tvBuilder?.call(_active) ??
                    TvFocusFrame(
                      focused: _active,
                      borderRadius: widget.tvBorderRadius,
                      color: widget.tvColor,
                      child: widget.child,
                    ),
              ),
            )
          : AnimatedScale(
              scale: _active ? 1.055 : 1,
              duration: const Duration(milliseconds: 160),
              curve: Curves.easeOutCubic,
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 160),
                width: widget.width,
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(10),
                  border: _active
                      ? Border.all(
                          color: theme.primaryColor,
                          width: 2.5,
                        )
                      : Border.all(
                          color: Colors.transparent,
                          width: 2.5,
                        ),
                  boxShadow: _active
                      ? [
                          BoxShadow(
                            color: theme.primaryColor.withOpacity(0.45),
                            blurRadius: 10,
                            spreadRadius: 1,
                          ),
                        ]
                      : null,
                ),
                // The wrapper owns focus/activation; without this the inner
                // button was a second focus stop for every remote press.
                child: ExcludeFocus(child: widget.child),
              ),
            ),
    );
  }
}
