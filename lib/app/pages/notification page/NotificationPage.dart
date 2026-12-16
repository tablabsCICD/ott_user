import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:ott/app/core/constant/api_constant.dart';
import 'package:ott/app/core/network/api_error.dart';
import 'package:ott/app/core/network/api_helper.dart';
import 'package:ott/app/core/utils/app_l10n.dart';
import 'package:ott/app/core/utils/sharepreferences.dart';
import 'package:ott/app/pages/notification%20page/NotificationDetailPage.dart';
import 'package:ott/app/provider/themeProvider.dart';
import 'package:ott/app/widgets/api_error_view.dart';
import 'package:ott/app/widgets/ott_tv_focus.dart';
import 'package:ott/app/widgets/tv/tv_design.dart';
import 'package:ott/data/models/response/push_notification_response.dart';
import 'package:ott/device/utils/ResponsiveWidget.dart';
import 'package:ott/l10n/app_localizations.dart';
import 'package:provider/provider.dart';
import 'package:ott/app/widgets/filmytell_app_bar.dart';

class NotificationPage extends StatefulWidget {
  const NotificationPage({super.key});

  @override
  State<NotificationPage> createState() => _NotificationPageState();
}

class _NotificationPageState extends State<NotificationPage> {
  static const int _pageSize = 20;

  final List<PushNotificationItem> _notifications = [];
  bool _isLoading = true;
  bool _isLoadingMore = false;
  bool _isRefreshing = false;

  /// First load failed (nothing to show): full-screen error with retry.
  ApiFailure? _failure;

  /// A refresh failed while notifications are shown: compact notice on top.
  ApiFailure? _refreshFailure;

  /// Loading the next page failed: compact notice in the list footer.
  ApiFailure? _loadMoreFailure;
  int _pageNo = 0;
  bool _hasMore = false;

  @override
  void initState() {
    super.initState();
    _loadNotifications();
  }

  Future<void> _loadNotifications({bool loadMore = false}) async {
    if (loadMore && (_isLoadingMore || _isRefreshing || !_hasMore)) return;
    if (!loadMore && _isRefreshing) return;

    // Existing notifications stay on screen until a successful response
    // replaces them.
    setState(() {
      if (loadMore) {
        _isLoadingMore = true;
        _loadMoreFailure = null;
      } else {
        _isRefreshing = true;
        _isLoading = _notifications.isEmpty;
        _failure = null;
      }
    });

    try {
      final user = await LocalSharePreferences.localSharePreferences.getUser();
      final userId = user?.id;
      if (userId == null) {
        throw ApiException(ApiFailure(
          kind: ApiErrorKind.unauthorized,
          backendMessage: appL10n().notifLoginAgain,
        ));
      }

      final response = await ApiHelper().getApi(
        ApiConstant.userPushNotifications(
          userId,
          loadMore ? _pageNo + 1 : 0,
          _pageSize,
        ),
      );

      final httpFailure =
          ApiErrors.fromResponse(response, source: 'notifications');
      if (httpFailure != null || response.statusCode != 200) {
        throw ApiException(httpFailure ??
            ApiFailure(
              kind: ApiErrorKind.otherHttp,
              statusCode: response.statusCode,
              backendMessage: ApiErrors.extractMessage(response.body),
            ));
      }

      final responseBody = _decodeBody(response.body);
      final parsed = PushNotificationResponse.fromJson(responseBody);
      if (parsed.success != true) {
        throw ApiException(ApiFailure(
          kind: ApiErrorKind.businessFailure,
          statusCode: response.statusCode,
          backendMessage: ApiErrors.safeMessage(parsed.message),
        ));
      }

      final pageData = parsed.data;
      if (pageData == null) {
        throw ApiException(ApiFailure(
          kind: ApiErrorKind.invalidResponse,
          backendMessage: ApiErrors.safeMessage(parsed.message),
        ));
      }

      if (!mounted) return;
      setState(() {
        if (loadMore) {
          _pageNo = _pageNo + 1;
        } else {
          _pageNo = 0;
          _notifications.clear();
          _refreshFailure = null;
          _loadMoreFailure = null;
        }
        _notifications.addAll(pageData.content);
        _hasMore = pageData.last == false;
        _failure = null;
      });
    } catch (error) {
      if (!mounted) return;
      final failure = ApiException.failureOf(error, source: 'notifications');
      setState(() {
        if (loadMore) {
          _loadMoreFailure = failure;
        } else if (_notifications.isEmpty) {
          _failure = failure;
        } else {
          _refreshFailure = failure;
        }
      });
    } finally {
      if (loadMore) {
        _isLoadingMore = false;
      } else {
        _isRefreshing = false;
        _isLoading = false;
      }
      if (mounted) setState(() {});
    }
  }

  Map<String, dynamic> _decodeBody(String body) {
    try {
      final decoded = json.decode(body);
      return decoded is Map<String, dynamic> ? decoded : <String, dynamic>{};
    } catch (_) {
      return <String, dynamic>{};
    }
  }

  void _openNotification(PushNotificationItem item) {
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => NotificationDetailPage(notification: item),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final selectedThemeData =
        Provider.of<ThemeProvider>(context, listen: true).getTheme;
    final lang = AppLocalizations.of(context)!;

    if (ResponsiveWidget.isAndroidTv(context)) {
      // Android TV: full-screen page with a compact title instead of the red
      // app bar (the remote's Back key closes it) and ~48 px list rows.
      return Scaffold(
        backgroundColor: selectedThemeData.scaffoldBackgroundColor,
        body: SafeArea(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(
                  TvDesign.pageGutter,
                  16,
                  TvDesign.pageGutter,
                  10,
                ),
                child: Text(
                  lang.notification,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TvDesign.pageTitle(selectedThemeData),
                ),
              ),
              Expanded(
                child: RefreshIndicator(
                  onRefresh: () => _loadNotifications(),
                  child: _body(selectedThemeData),
                ),
              ),
            ],
          ),
        ),
      );
    }

    return Scaffold(
      backgroundColor: selectedThemeData.scaffoldBackgroundColor,
      appBar: FilmytellAppBar(title: lang.notification),
      body: RefreshIndicator(
        onRefresh: () => _loadNotifications(),
        child: _body(selectedThemeData),
      ),
    );
  }

  Widget _body(ThemeData theme) {
    final isAndroidTv = ResponsiveWidget.isAndroidTv(context);

    if (_isLoading) {
      return Center(
        child: CircularProgressIndicator(color: theme.primaryColor),
      );
    }

    final failure = _failure;
    if (failure != null && _notifications.isEmpty && isAndroidTv) {
      // Android TV: compact error with an autofocused Retry so the remote has
      // a starting point.
      final lang = AppLocalizations.of(context)!;
      return ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        children: [
          SizedBox(height: MediaQuery.of(context).size.height * 0.18),
          Icon(
            Icons.error_outline,
            size: 48,
            color: theme.primaryColor,
          ),
          const SizedBox(height: 14),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 24),
            child: Text(
              failure.message(lang),
              textAlign: TextAlign.center,
              style: TextStyle(
                color: theme.canvasColor,
                fontSize: 13,
              ),
            ),
          ),
          const SizedBox(height: 18),
          Center(
            child: ElevatedButton(
              autofocus: true,
              onPressed: () => _loadNotifications(),
              child: Text(lang.retry),
            ),
          ),
        ],
      );
    }

    if (failure != null && _notifications.isEmpty) {
      // Scrollable so pull-to-refresh still works.
      return LayoutBuilder(
        builder: (context, constraints) => ListView(
          physics: const AlwaysScrollableScrollPhysics(),
          children: [
            SizedBox(
              height: constraints.maxHeight,
              child: ApiErrorView(
                failure: failure,
                onRetry: () => _loadNotifications(),
              ),
            ),
          ],
        ),
      );
    }

    if (_notifications.isEmpty && isAndroidTv) {
      return ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        children: [
          const SizedBox(height: 110),
          Icon(
            Icons.notifications_off,
            size: 48,
            color: theme.canvasColor.withValues(alpha: 0.45),
          ),
          const SizedBox(height: 10),
          Center(
            child: Text(
              AppLocalizations.of(context)!.notifNoNotifications,
              style: TextStyle(
                fontSize: 14,
                color: theme.canvasColor.withValues(alpha: 0.6),
              ),
            ),
          ),
        ],
      );
    }

    if (_notifications.isEmpty) {
      return ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        children: [
          const SizedBox(height: 220),
          const Icon(Icons.notifications_off, size: 80, color: Colors.grey),
          const SizedBox(height: 10),
          Center(
            child: Text(
              AppLocalizations.of(context)!.notifNoNotifications,
              style: const TextStyle(fontSize: 18, color: Colors.grey),
            ),
          ),
        ],
      );
    }

    final refreshFailure = _refreshFailure;
    if (isAndroidTv) {
      final tvList = _tvList(theme);
      if (refreshFailure == null) return tvList;
      // Failed refresh: the loaded notifications stay; non-blocking notice.
      return Column(
        children: [
          ApiErrorView(
            failure: refreshFailure,
            compact: true,
            onRetry: () => _loadNotifications(),
          ),
          Expanded(child: tvList),
        ],
      );
    }

    final list = ListView.separated(
      physics: const AlwaysScrollableScrollPhysics(),
      padding: const EdgeInsets.all(12),
      itemCount: _notifications.length + (_hasMore ? 1 : 0),
      separatorBuilder: (_, __) => const SizedBox(height: 10),
      itemBuilder: (context, index) {
        if (index == _notifications.length) {
          return _loadMoreFooter();
        }

        final item = _notifications[index];
        final isPending = item.deliveryStatus?.toUpperCase() == 'PENDING';

        final card = Card(
          color: theme.cardColor,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
          child: ListTile(
            onTap: ResponsiveWidget.isMobile(context)
                ? () => _openNotification(item)
                : null,
            leading: CircleAvatar(
              backgroundColor: isPending
                  ? Colors.orange.withOpacity(0.2)
                  : theme.primaryColor.withOpacity(0.2),
              child: Icon(
                isPending ? Icons.schedule : Icons.notifications_active,
                color: isPending ? Colors.orange : theme.primaryColor,
              ),
            ),
            title: Text(
              item.title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: theme.canvasColor,
                fontWeight: FontWeight.w700,
              ),
            ),
            subtitle: Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text(
                item.body,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(color: theme.canvasColor.withOpacity(0.7)),
              ),
            ),
            trailing: const Icon(Icons.chevron_right),
          ),
        );

        if (ResponsiveWidget.isMobile(context)) return card;

        return OttTvFocus(
          onTap: () => _openNotification(item),
          borderRadius: 8,
          scale: 1.02,
          child: card,
        );
      },
    );
    if (refreshFailure == null) return list;
    // Failed refresh: the loaded notifications stay; non-blocking notice.
    return Column(
      children: [
        ApiErrorView(
          failure: refreshFailure,
          compact: true,
          onRetry: () => _loadNotifications(),
        ),
        Expanded(child: list),
      ],
    );
  }

  // ===========================================================================
  // ANDROID TV
  // ===========================================================================

  /// List footer: the Load more button, or a compact retry notice when only
  /// the next page failed (loaded notifications stay).
  Widget _loadMoreFooter() {
    final loadMoreFailure = _loadMoreFailure;
    if (loadMoreFailure != null && !_isLoadingMore) {
      return ApiErrorView(
        failure: loadMoreFailure,
        compact: true,
        onRetry: () => _loadNotifications(loadMore: true),
      );
    }
    return Center(child: _loadMoreButton());
  }

  Widget _loadMoreButton() {
    return TextButton(
      onPressed:
          _isLoadingMore ? null : () => _loadNotifications(loadMore: true),
      child: _isLoadingMore
          ? const SizedBox(
              width: 20,
              height: 20,
              child: CircularProgressIndicator(strokeWidth: 2),
            )
          : Text(AppLocalizations.of(context)!.loadMore),
    );
  }

  /// Android TV: compact rows (icon, title + one-line preview, time) inside a
  /// readable column; the first row takes the initial focus.
  Widget _tvList(ThemeData theme) {
    return Align(
      alignment: Alignment.topLeft,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 820),
        child: ListView.separated(
          padding: const EdgeInsets.fromLTRB(
            TvDesign.pageGutter,
            4,
            TvDesign.pageGutter,
            TvDesign.pageGutter,
          ),
          itemCount: _notifications.length + (_hasMore ? 1 : 0),
          separatorBuilder: (_, __) => const SizedBox(height: 6),
          itemBuilder: (context, index) {
            if (index == _notifications.length) {
              return _loadMoreFooter();
            }
            return _tvRow(theme, _notifications[index], autofocus: index == 0);
          },
        ),
      ),
    );
  }

  Widget _tvRow(
    ThemeData theme,
    PushNotificationItem item, {
    bool autofocus = false,
  }) {
    final isPending = item.deliveryStatus?.toUpperCase() == 'PENDING';
    final accent = isPending ? Colors.orange : theme.primaryColor;
    final time = item.displayDate;

    return OttTvFocus(
      onTap: () => _openNotification(item),
      autofocus: autofocus,
      borderRadius: TvDesign.cardRadius,
      scale: 1.02,
      semanticLabel: item.title,
      child: Container(
        height: 48,
        padding: const EdgeInsets.symmetric(horizontal: 12),
        decoration: BoxDecoration(
          color: theme.cardColor,
          borderRadius: BorderRadius.circular(TvDesign.cardRadius),
          border: Border.all(
            color: theme.canvasColor.withValues(alpha: 0.06),
          ),
        ),
        child: Row(
          children: [
            Container(
              width: 28,
              height: 28,
              decoration: BoxDecoration(
                color: accent.withValues(alpha: 0.18),
                shape: BoxShape.circle,
              ),
              child: Icon(
                isPending ? Icons.schedule : Icons.notifications_active,
                color: accent,
                size: 15,
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    item.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: theme.canvasColor,
                      fontSize: 13,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    item.body,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: theme.canvasColor.withValues(alpha: 0.65),
                      fontSize: 11,
                    ),
                  ),
                ],
              ),
            ),
            if (time != null) ...[
              const SizedBox(width: 12),
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 160),
                child: Text(
                  time,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TvDesign.caption(theme),
                ),
              ),
            ],
            const SizedBox(width: 6),
            Icon(
              Icons.chevron_right,
              size: 18,
              color: theme.canvasColor.withValues(alpha: 0.5),
            ),
          ],
        ),
      ),
    );
  }
}
