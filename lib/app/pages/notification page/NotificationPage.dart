import 'dart:convert';

import 'package:flutter/foundation.dart';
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
    if (_isLoading) {
      return Center(
        child: CircularProgressIndicator(color: theme.primaryColor),
      );
    }

    final failure = _failure;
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
    final list = ListView.separated(
      physics: const AlwaysScrollableScrollPhysics(),
      padding: const EdgeInsets.all(12),
      itemCount: _notifications.length + (_hasMore ? 1 : 0),
      separatorBuilder: (_, __) => const SizedBox(height: 10),
      itemBuilder: (context, index) {
        if (index == _notifications.length) {
          final loadMoreFailure = _loadMoreFailure;
          if (loadMoreFailure != null && !_isLoadingMore) {
            // Only the next page failed; loaded notifications stay.
            return ApiErrorView(
              failure: loadMoreFailure,
              compact: true,
              onRetry: () => _loadNotifications(loadMore: true),
            );
          }
          return Center(
            child: TextButton(
              onPressed: _isLoadingMore
                  ? null
                  : () => _loadNotifications(loadMore: true),
              child: _isLoadingMore
                  ? const SizedBox(
                      width: 20,
                      height: 20,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : Text(AppLocalizations.of(context)!.loadMore),
            ),
          );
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
                  ? Colors.orange.withValues(alpha: 0.2)
                  : theme.primaryColor.withValues(alpha: 0.2),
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
                style:
                    TextStyle(color: theme.canvasColor.withValues(alpha: 0.7)),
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
}
