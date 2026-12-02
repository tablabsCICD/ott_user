import 'dart:async';

import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:ott/app/core/services/gift_deep_link_service.dart';
import 'package:ott/app/core/utils/content_type.dart';
import 'package:ott/app/pages/movie%20details%20page/MovieDetailsPage.dart';
import 'package:ott/app/pages/series%20details%20page/seriesdetailspage.dart';
import 'package:ott/app/provider/dashboardProvider.dart';
import 'package:ott/app/provider/giftProvider.dart';
import 'package:ott/data/models/content.dart';
import 'package:ott/app/widgets/customtextfield.dart';
import 'package:ott/app/widgets/ott_tv_focus.dart';
import 'package:ott/app/widgets/show_toast.dart';
import 'package:ott/device/utils/ResponsiveWidget.dart';
import 'package:ott/l10n/app_localizations.dart';
import 'package:ott/app/core/services/mini_series_commerce_service.dart';
import 'package:ott/app/core/utils/sharepreferences.dart';
import 'package:ott/app/pages/shorts%20page/component/ShortsPlayerPage.dart';
import 'package:ott/app/provider/shorts_provider.dart';
import 'package:ott/data/models/mini_series_commerce_models.dart';
import 'package:provider/provider.dart';

Future<bool?> showGiftClaimDialog(
  BuildContext context, {
  String? initialCouponCode,
  bool isFromDeepLink = false,
}) {
  return showDialog<bool>(
    context: context,
    barrierDismissible: false,
    builder: (dialogContext) {
      return GiftClaimDialog(
        initialCouponCode: initialCouponCode,
        isFromDeepLink: isFromDeepLink,
      );
    },
  );
}

class GiftClaimDialog extends StatefulWidget {
  final String? initialCouponCode;
  final bool isFromDeepLink;

  const GiftClaimDialog({
    super.key,
    this.initialCouponCode,
    this.isFromDeepLink = false,
  });

  @override
  State<GiftClaimDialog> createState() => _GiftClaimDialogState();
}

class _GiftClaimDialogState extends State<GiftClaimDialog> {
  late final TextEditingController _couponCodeController;
  // TV: explicit focus nodes so the remote can move between the code field
  // and the Redeem button.
  final FocusNode _couponFocusNode = FocusNode(debugLabel: 'gift-card-input');
  final FocusNode _redeemFocusNode = FocusNode(debugLabel: 'gift-card-redeem');
  bool _isClaiming = false;

  @override
  void initState() {
    super.initState();
    _couponCodeController = TextEditingController(
      text: _normalizeCouponCode(widget.initialCouponCode ?? ''),
    );
    // Rebuild so the Redeem button enables/disables as the code is typed.
    _couponCodeController.addListener(_onCodeChanged);
  }

  void _onCodeChanged() {
    if (mounted) setState(() {});
  }

  bool get _isCodeValid =>
      isValidGiftCardCodeLength(_couponCodeController.text) ||
      isMiniSeriesGiftCode(_couponCodeController.text);

  @override
  void dispose() {
    _couponCodeController.removeListener(_onCodeChanged);
    _couponCodeController.dispose();
    _couponFocusNode.dispose();
    _redeemFocusNode.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    // Falls back to English when the host app has no localization delegates.
    final lang = AppLocalizations.of(context) ??
        lookupAppLocalizations(const Locale('en'));
    final isTvOrTablet = ResponsiveWidget.isTabletOrTv(context);

    void cancel() {
      if (_isClaiming) return;
      Navigator.pop(context);
    }

    return PopScope(
      // Block back-button dismissal while a redemption request is in flight.
      canPop: !_isClaiming,
      child: Dialog(
        backgroundColor: theme.cardColor,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
        ),
        insetPadding: const EdgeInsets.symmetric(
          horizontal: 24,
          vertical: 24,
        ),
        child: SingleChildScrollView(
          child: Padding(
            padding: const EdgeInsets.all(20),
            child: SizedBox(
              width: ResponsiveWidget.isMobile(context) ? double.infinity : 400,
              child: Stack(
                children: [
                  Positioned.fill(
                    child: IgnorePointer(
                      child: Center(
                        child: Icon(
                          LucideIcons.gift,
                          size: 200,
                          color: theme.canvasColor.withOpacity(0.1),
                        ),
                      ),
                    ),
                  ),
                  Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        lang.giftEnterGiftCardNumber,
                        style: theme.textTheme.bodyMedium?.copyWith(
                          color: theme.canvasColor,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      const SizedBox(height: 6),
                      CustomTextField(
                        backgroundColor: theme.scaffoldBackgroundColor,
                        focusNode: _couponFocusNode,
                        isDigits: false,
                        controller: _couponCodeController,
                        autofocus: !widget.isFromDeepLink && isTvOrTablet,
                        // TV: keyboard "Done" moves the remote to Redeem.
                        onFieldSubmitted: (_) {
                          if (isTvOrTablet && _isCodeValid) {
                            _redeemFocusNode.requestFocus();
                          }
                        },
                        textInputAction: TextInputAction.done,
                        hintText: lang.giftEnter16DigitNumber,
                        textInputType: TextInputType.text,
                        capitalization: TextCapitalization.characters,
                        readOnly: widget.isFromDeepLink,
                      ),
                      const SizedBox(height: 24),
                      Row(
                        mainAxisAlignment: MainAxisAlignment.end,
                        children: [
                          // TV: remote-focusable; OK cancels. Stays
                          // focusable while claiming (the tap is ignored) so
                          // focus never drops out of the dialog.
                          OttTvFocus(
                            borderRadius: 8,
                            onTap: cancel,
                            child: TextButton(
                              onPressed: _isClaiming ? null : cancel,
                              child: Text(
                                lang.cancel,
                                style: TextStyle(
                                  color: theme.canvasColor.withOpacity(0.7),
                                ),
                              ),
                            ),
                          ),
                          const SizedBox(width: 12),
                          // TV: remote-focusable once a valid code is entered
                          // (OK redeems). From a gift link the code is
                          // prefilled, so Redeem gets initial focus.
                          OttTvFocus(
                            borderRadius: 12,
                            focusNode: _redeemFocusNode,
                            enabled: _isCodeValid,
                            autofocus: widget.isFromDeepLink && isTvOrTablet,
                            onTap: _handleRedeem,
                            child: ElevatedButton(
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
                              onPressed: _isClaiming || !_isCodeValid
                                  ? null
                                  : _handleRedeem,
                              child: _isClaiming
                                  ? const SizedBox(
                                      width: 20,
                                      height: 20,
                                      child: CircularProgressIndicator(
                                        strokeWidth: 2,
                                        valueColor:
                                            AlwaysStoppedAnimation<Color>(
                                          Colors.white,
                                        ),
                                      ),
                                    )
                                  : Text(
                                      lang.giftRedeem,
                                      style:
                                          const TextStyle(color: Colors.white),
                                    ),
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
        ),
      ),
    );
  }

  Future<void> _handleRedeem() async {
    if (_isClaiming) return;

    final couponCode = _normalizeCouponCode(_couponCodeController.text);

    // Mini Series gift codes (MSG- + 32 chars) use their own claim API; movie
    // gift codes (exactly 16 characters) keep the existing flow below.
    if (isMiniSeriesGiftCode(couponCode)) {
      await _claimMiniSeriesGift(couponCode);
      return;
    }

    // Never call the API unless the code is exactly 16 characters.
    if (!isValidGiftCardCodeLength(couponCode)) return;

    setState(() => _isClaiming = true);

    try {
      final provider = Provider.of<GiftProvider>(context, listen: false);
      final result = await provider.useGiftByCoupon(couponCode);
      if (!mounted) return;

      if (result["success"] == true) {
        await GiftDeepLinkService.instance.markGiftCodeClaimed(couponCode);
        if (!mounted) return;
        // Show exactly the backend's success message.
        final successMessage = result["message"]?.toString().trim() ?? "";
        if (successMessage.isNotEmpty) {
          CustomToast.show(context, successMessage, isSuccess: true);
        }
        final navigator = Navigator.of(context);
        Navigator.pop(context, true);
        // Gift link (WhatsApp) flow: open the gifted content's details once,
        // only after a confirmed successful claim.
        if (widget.isFromDeepLink) {
          unawaited(openGiftedContentDetails(navigator, result["data"]));
        }
      } else {
        final rawMsg = result["message"]?.toString().trim() ?? "";
        // Show exactly the backend's error message; the generic fallback is
        // used only when the response carried no message at all.
        final errorMessage = rawMsg.isNotEmpty
            ? rawMsg
            : resolveClaimErrorMessage(
                statusCode: result["statusCode"] as int?,
                error: result["error"],
                l10n: AppLocalizations.of(context),
              );

        final lower = rawMsg.toLowerCase();
        if (lower.contains('already') ||
            lower.contains('redeemed') ||
            lower.contains('claimed') ||
            lower.contains('used')) {
          await GiftDeepLinkService.instance.markGiftCodeClaimed(couponCode);
        }
        if (!mounted) return;
        CustomToast.show(
          context,
          errorMessage,
          isSuccess: false,
        );
      }
    } catch (error) {
      if (!mounted) return;
      final errorMessage = resolveClaimErrorMessage(
        error: error,
        l10n: AppLocalizations.of(context),
      );
      CustomToast.show(
        context,
        errorMessage,
        isSuccess: false,
      );
    } finally {
      if (mounted) {
        setState(() => _isClaiming = false);
      }
    }
  }

  /// `POST api/mini-series/gift/claim`. Access is granted only after the
  /// backend confirms (HTTP 2xx and `success: true`); then the claimed Mini
  /// Series opens when the claim came from a gift link.
  Future<void> _claimMiniSeriesGift(String giftCode) async {
    setState(() => _isClaiming = true);
    try {
      final result = await MiniSeriesCommerceService().claimGift(giftCode);
      if (!mounted) return;
      final l10n = AppLocalizations.of(context);
      if (result.success) {
        await GiftDeepLinkService.instance.markGiftCodeClaimed(giftCode);
        if (!mounted) return;
        CustomToast.show(context, result.message, isSuccess: true);
        final claim = MiniSeriesGiftClaimResult.fromJson(result.data);
        final navigator = Navigator.of(context);
        Navigator.pop(context, true);
        if (widget.isFromDeepLink && claim.miniSeriesId != null) {
          unawaited(openClaimedMiniSeries(navigator, claim.miniSeriesId!));
        }
        return;
      }
      // 409 "already claimed" and 410 "expired" can never succeed later, so
      // stop offering this code from gift links on this device.
      if (result.statusCode == 410 ||
          (result.statusCode == 409 &&
              result.message.toLowerCase().contains('claimed'))) {
        await GiftDeepLinkService.instance.markGiftCodeClaimed(giftCode);
        if (!mounted) return;
      }
      // Backend messages per Swagger: 403 own gift, 404 invalid code,
      // 409 already claimed / unavailable, 410 expired.
      CustomToast.show(
        context,
        result.message.isNotEmpty
            ? result.message
            : resolveClaimErrorMessage(
                statusCode: result.statusCode, l10n: l10n),
        isSuccess: false,
      );
    } finally {
      if (mounted) setState(() => _isClaiming = false);
    }
  }
}

String resolveClaimErrorMessage({
  dynamic error,
  String? rawMessage,
  int? statusCode,
  AppLocalizations? l10n,
}) {
  // Frontend fallback texts (used only when the backend sent no usable
  // message). English when no localizations are supplied.
  final lang = l10n ?? lookupAppLocalizations(const Locale('en'));
  if (error != null) {
    final errStr = error.toString().toLowerCase();
    if (errStr.contains('socket') ||
        errStr.contains('network') ||
        errStr.contains('connection') ||
        errStr.contains('host lookup') ||
        errStr.contains('timed out') ||
        errStr.contains('clientexception')) {
      return lang.msgGiftClaimNetworkError;
    }
    return lang.msgGiftClaimFailed;
  }

  if (statusCode != null && statusCode >= 500) {
    return lang.msgGiftClaimFailed;
  }

  final msg = rawMessage?.trim() ?? '';
  final lower = msg.toLowerCase();

  if (lower.contains('socket') ||
      lower.contains('network') ||
      lower.contains('connection') ||
      lower.contains('host lookup') ||
      lower.contains('timed out') ||
      lower.contains('unable to claim')) {
    return lang.msgGiftClaimNetworkError;
  }

  if (lower.contains('already') ||
      lower.contains('claimed') ||
      lower.contains('redeemed') ||
      lower.contains('used')) {
    return lang.giftClaimAlreadyClaimed;
  }

  if (lower.contains('expire') ||
      lower.contains('validity') ||
      lower.contains('outdated')) {
    return lang.giftClaimExpired;
  }

  if (lower.contains('invalid') ||
      lower.contains('not found') ||
      lower.contains('not exist') ||
      lower.contains('does not exist') ||
      lower.contains('incorrect') ||
      lower.contains('wrong')) {
    return lang.giftClaimInvalidCode;
  }

  if (lower.contains('server error') ||
      lower.contains('internal server') ||
      lower.contains('something went wrong')) {
    return lang.msgGiftClaimFailed;
  }

  if (msg.isNotEmpty &&
      !lower.contains('failed to save gift') &&
      !lower.contains('failed to claim')) {
    return msg;
  }

  return lang.msgGiftClaimFailed;
}

/// A gift card code is redeemable only when, after normalization, it is
/// exactly 16 characters long (empty, shorter or longer codes are rejected).
bool isValidGiftCardCodeLength(String value) =>
    _normalizeCouponCode(value).length == 16;

/// Mini Series gift code format (Swagger): `MSG-` followed by 32 characters.
bool isMiniSeriesGiftCode(String value) =>
    RegExp(r'^MSG-[A-Z0-9]{32}$').hasMatch(_normalizeCouponCode(value));

/// Opens a Mini Series after a confirmed gift claim; the player reloads
/// parts and ownership from the backend.
Future<void> openClaimedMiniSeries(
    NavigatorState navigator, int miniSeriesId) async {
  final user = await LocalSharePreferences.localSharePreferences.getUser();
  if (!navigator.mounted) return;
  final provider = Provider.of<ShortProvider>(navigator.context, listen: false);
  await provider.fetchShortDetail(miniSeriesId, user?.id ?? 1);
  final detail = provider.shortDetail;
  if (!navigator.mounted || detail == null || detail.id <= 0) return;
  navigator.push(
    MaterialPageRoute<void>(builder: (_) => ShortsPlayerPage(short: detail)),
  );
}

String _normalizeCouponCode(String value) {
  return value.trim().replaceAll(' ', '').toUpperCase();
}

/// The gifted content found in a claim response: the full [content] when the
/// response embeds it, otherwise just its [id].
class GiftedContentRef {
  const GiftedContentRef({required this.id, this.content});

  final int id;
  final Content? content;
}

/// Finds the gifted content in the claim API's `data` without assuming one
/// exact shape. Checks, in order: an embedded `movie`/`content` object (at any
/// depth), a `contentId`/`movieId`, then an object that is itself content
/// (`id` plus `type`/`contentType`). Returns null when none is present.
GiftedContentRef? giftedContentFromClaimData(Object? data, [int depth = 0]) {
  if (data == null || depth > 4) return null;

  if (data is List) {
    for (final entry in data) {
      final found = giftedContentFromClaimData(entry, depth + 1);
      if (found != null) return found;
    }
    return null;
  }
  if (data is! Map) return null;
  final map = Map<String, dynamic>.from(data);

  for (final key in const ['movie', 'content']) {
    final nested = map[key];
    if (nested is Map) {
      final content = Content.fromJson(Map<String, dynamic>.from(nested));
      if ((content.id ?? 0) > 0) {
        return GiftedContentRef(id: content.id!, content: content);
      }
    }
  }

  for (final key in const ['contentId', 'movieId']) {
    final id = int.tryParse('${map[key] ?? ''}');
    if (id != null && id > 0) return GiftedContentRef(id: id);
  }

  final looksLikeContent = map['type'] != null || map['contentType'] != null;
  final ownId = int.tryParse('${map['id'] ?? ''}');
  if (looksLikeContent && ownId != null && ownId > 0) {
    return GiftedContentRef(id: ownId, content: Content.fromJson(map));
  }

  for (final value in map.values) {
    if (value is Map || value is List) {
      final found = giftedContentFromClaimData(value, depth + 1);
      if (found != null) return found;
    }
  }
  return null;
}

/// Opens the details screen of the content found in [claimData]: movie and
/// short film -> movie details, series and mini-series -> series details.
/// Does nothing when the response does not identify the content.
Future<void> openGiftedContentDetails(
  NavigatorState navigator,
  Object? claimData,
) async {
  final ref = giftedContentFromClaimData(claimData);
  if (ref == null || !navigator.mounted) return;

  var content = ref.content;
  if (content?.type == null || content!.type!.trim().isEmpty) {
    // Only the id is known: load the content to learn its type.
    final dashboard =
        Provider.of<DashboardProvider>(navigator.context, listen: false);
    content = await dashboard.getContentById(ref.id);
    if (content == null || !navigator.mounted) return;
  }

  final type = content.type;
  navigator.push(
    MaterialPageRoute<void>(
      builder: (_) => ContentType.isMovieLike(type)
          ? MovieDetailsPage(movieId: ref.id, contentType: type)
          : SeriesDetailsPage(seriesId: ref.id, content: content!),
    ),
  );
}
