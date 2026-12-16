import 'package:flutter/material.dart';
import 'package:ott/app/pages/watchlist%20page/component/DisplayTrailer.dart';
import 'package:ott/app/core/utils/content_type.dart';
import 'package:ott/app/pages/movie%20details%20page/MovieDetailsPage.dart';
import 'package:ott/app/pages/series%20details%20page/seriesdetailspage.dart';
import 'package:ott/app/pages/shorts%20page/component/ShortsPlayerPage.dart';
import 'package:ott/app/provider/bookmarkProvider.dart';
import 'package:ott/app/provider/shorts_provider.dart';
import 'package:ott/app/core/utils/sharepreferences.dart';
import 'package:ott/app/widgets/StarRatingWidget.dart';
import 'package:ott/app/widgets/filmytell_poster_image.dart';
import 'package:ott/app/widgets/ott_tv_focus.dart';
import 'package:ott/app/widgets/responsive_poster_image.dart';
import 'package:ott/app/widgets/show_toast.dart';
import 'package:ott/app/widgets/tv/tv_design.dart';
import 'package:ott/device/utils/ResponsiveWidget.dart';
import 'package:ott/data/models/content.dart';
import 'package:ott/data/models/shorts.dart';
import 'package:ott/l10n/app_localizations.dart';
import 'package:provider/provider.dart';

class BookmarkPosterCard extends StatelessWidget {
  final Content movie;

  const BookmarkPosterCard({super.key, required this.movie});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final provider = context.watch<BookmarkProvider>();
    final bool isBookmarked = provider.isBookmarkedLocally(movie.id ?? 0);

    final posterUrl = movie.posterUrlList?.isNotEmpty == true
        ? movie.posterUrlList!.first
        : "";

    void openDetails() {
      Navigator.push(
        context,
        MaterialPageRoute(
          builder: (context) => movie.isFeatured ?? true
              ? TrailerPage(
                  trailerUrl: movie.trailerUrl ?? "",
                  isTrailerUrl: true,
                  content: movie,
                )
              : ContentType.isMovieLike(movie.type)
                  ? MovieDetailsPage(
                      movieId: movie.id ?? 0,
                      contentType: movie.type,
                    )
                  : SeriesDetailsPage(seriesId: movie.id ?? 0, content: movie),
        ),
      );
    }

    Future<void> toggleBookmark() async {
      final failure = await provider.toggleBookmark(movie);
      if (!context.mounted) return;
      final lang = AppLocalizations.of(context)!;
      CustomToast.show(
        context,
        failure != null
            ? failure.message(lang)
            : isBookmarked
                ? lang.cardRemovedFromBookmarks('${movie.title}')
                : lang.cardAddedToBookmarks('${movie.title}'),
        isSuccess: failure == null,
        duration: Duration(seconds: failure == null ? 1 : 3),
      );
    }

    if (ResponsiveWidget.isAndroidTv(context)) {
      return _buildAndroidTv(
        context,
        theme: theme,
        posterUrl: posterUrl,
        isBookmarked: isBookmarked,
        openDetails: openDetails,
        toggleBookmark: toggleBookmark,
      );
    }

    return Material(
      color: Colors.transparent,
      borderRadius: BorderRadius.circular(12),
      // TV: Down from the card selects the bookmark button (which the remote
      // can't otherwise reach), OK toggles it, Up returns to the card.
      child: OttTvActionCard(
        borderRadius: 12,
        onTap: openDetails,
        onAction: toggleBookmark,
        actionDirection: TraversalDirection.down,
        semanticLabel: movie.title,
        builder: (context, actionSelected) => Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            /// 🎬 Poster
            ClipRRect(
              borderRadius: BorderRadius.circular(12),
              child: AspectRatio(
                aspectRatio: 16 / 9,
                child: FilmytellPosterImage(
                  posterUrl: posterUrl,
                  fallbackIconSize: 40,
                  fallbackIcon: Icons.movie,
                ),
              ),
            ),

            /// ⭐ Rating
            Row(
              children: [
                SizedBox(
                  width: 8,
                ),
                StarRatingWidget(
                  rating: movie.ratings ?? 0,
                ),
                Text(
                  " (${movie.ratingCount ?? 0})",
                  style: TextStyle(
                    fontSize: 12,
                    color: theme.canvasColor.withValues(alpha: 0.7),
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                Spacer(),
                OttTvActionHighlight(
                  selected: actionSelected,
                  child: IconButton(
                  tooltip: isBookmarked
                      ? "Remove ${movie.title} from bookmarks"
                      : "Add ${movie.title} to bookmarks",
                    visualDensity: VisualDensity.compact,
                    padding: EdgeInsets.zero,
                    icon: Icon(
                      isBookmarked ? Icons.bookmark : Icons.bookmark_border,
                      size: 22,
                      color: theme.primaryColor,
                    ),
                    onPressed: toggleBookmark,
                  ),
                ),
              ],
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8.0),
              child: Text(
                movie.title ?? "",
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.bodyMedium?.copyWith(
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// Android TV: same card (the grid keeps its 1.3 cell) with a 16:9 cover
  /// image, a one-line title + bookmark button row and a compact rating row.
  /// Down from the card selects the bookmark button, OK toggles it, Up
  /// returns to the card — same handlers as the other layouts.
  Widget _buildAndroidTv(
    BuildContext context, {
    required ThemeData theme,
    required String posterUrl,
    required bool isBookmarked,
    required VoidCallback openDetails,
    required VoidCallback toggleBookmark,
  }) {
    return OttTvActionCard(
      borderRadius: TvDesign.cardRadius,
      scale: TvDesign.cardFocusScale,
      onTap: openDetails,
      onAction: toggleBookmark,
      actionDirection: TraversalDirection.down,
      semanticLabel: movie.title,
      builder: (context, actionSelected) => Container(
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
                padding: const EdgeInsets.fromLTRB(8, 2, 4, 2),
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            movie.title ?? "",
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: theme.canvasColor,
                              fontSize: 12,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                        OttTvActionHighlight(
                          selected: actionSelected,
                          borderRadius: 12,
                          child: SizedBox(
                            width: 22,
                            height: 22,
                            child: Icon(
                              isBookmarked
                                  ? Icons.bookmark
                                  : Icons.bookmark_border,
                              size: 16,
                              color: actionSelected
                                  ? Colors.white
                                  : theme.primaryColor,
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 2),
                    Row(
                      children: [
                        StarRatingWidget(
                          rating: movie.ratings ?? 0,
                          starSize: 10,
                          textSize: 10,
                        ),
                        Flexible(
                          child: Text(
                            " (${movie.ratingCount ?? 0})",
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TvDesign.caption(theme),
                          ),
                        ),
                      ],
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
}

class ShortBookmarkPosterCard extends StatelessWidget {
  final ShortModel short;

  const ShortBookmarkPosterCard({super.key, required this.short});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final bookmarkProvider = context.watch<BookmarkProvider>();
    final bool isBookmarked =
        bookmarkProvider.isShortBookmarkedLocally(short.id);
    final isAndroidTv = ResponsiveWidget.isAndroidTv(context);

    Future<void> openShort() async {
      final user = await LocalSharePreferences.localSharePreferences.getUser();
      if (!context.mounted) return;

      await context
          .read<ShortProvider>()
          .fetchShortDetail(short.id, user?.id ?? 1);
      if (!context.mounted) return;

      if (context.read<ShortProvider>().shortDetail != null) {
        Navigator.push(
          context,
          MaterialPageRoute(
            builder: (_) => ShortsPlayerPage(
              short: context.read<ShortProvider>().shortDetail!,
            ),
          ),
        );
      }
    }

    Future<void> toggleShortBookmark() async {
      final failure = await bookmarkProvider.toggleBookmarkShort(short);
      if (!context.mounted) return;
      final lang = AppLocalizations.of(context)!;
      CustomToast.show(
        context,
        failure != null
            ? failure.message(lang)
            : isBookmarked
                ? lang.cardRemovedFromBookmarks(short.title)
                : lang.cardAddedToBookmarks(short.title),
        isSuccess: failure == null,
        duration: Duration(seconds: failure == null ? 1 : 3),
      );
    }

    return Material(
      color: Colors.transparent,
      borderRadius: BorderRadius.circular(12),
      // TV: Up from the card selects the bookmark button, OK toggles it.
      child: OttTvActionCard(
        borderRadius: 12,
        scale: isAndroidTv ? TvDesign.cardFocusScale : 1.04,
        onTap: () {
          openShort();
        },
        onAction: toggleShortBookmark,
        actionDirection: TraversalDirection.up,
        semanticLabel: short.title,
        builder: (context, actionSelected) => Stack(
          children: [
            ClipRRect(
              borderRadius: BorderRadius.circular(12),
              child: AspectRatio(
                aspectRatio: 9 / 16,
                child: ResponsivePosterImage(
                  imageUrl: short.posterUrl,
                  fit: BoxFit.contain,
                  alignment: Alignment.center,
                  backgroundColor: Colors.black,
                  fallbackBuilder: () => Container(
                    color: theme.dividerColor,
                    child: const Icon(Icons.movie, size: 40),
                  ),
                ),
              ),
            ), // Bottom gradient
            Container(
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(12),
                gradient: LinearGradient(
                  colors: [
                    Colors.black.withValues(alpha: 0.55),
                    Colors.transparent,
                  ],
                  begin: Alignment.bottomCenter,
                  end: Alignment.center,
                ),
              ),
            ),
            Positioned(
              top: 5,
              right: 5,
              child: OttTvActionHighlight(
                selected: actionSelected,
                child: IconButton(
                tooltip: isBookmarked
                    ? "Remove ${short.title} from bookmarks"
                    : "Add ${short.title} to bookmarks",
                  visualDensity: VisualDensity.compact,
                  padding: EdgeInsets.zero,
                  icon: Icon(
                    isBookmarked ? Icons.bookmark : Icons.bookmark_border,
                    size: 22,
                    color: theme.primaryColor,
                  ),
                  onPressed: toggleShortBookmark,
                ),
              ),
            ),
            Positioned(
              bottom: 3,
              left: 5,
              // Android TV: keep long titles inside the narrow tile.
              right: isAndroidTv ? 5 : null,
              child: Text(
                short.title,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: isAndroidTv ? 11 : null,
                  fontWeight: FontWeight.w500,
                  color: Colors.white,
                  shadows: [
                    Shadow(
                      offset: Offset(2, 2), // x, y
                      blurRadius: 4,
                      color: Colors.black.withValues(alpha: 0.3),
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
}
