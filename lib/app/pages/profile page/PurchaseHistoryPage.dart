import 'package:ott/app/pages/profile%20page/purchase_invoice_dialog.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import 'package:ott/app/core/network/api_error.dart';
import 'package:ott/app/core/utils/content_type.dart';
import 'package:ott/app/provider/purchase_history_provider.dart';
import 'package:ott/app/provider/themeProvider.dart';
import 'package:ott/app/widgets/api_error_view.dart';
import 'package:ott/app/widgets/content_type_chip.dart';
import 'package:ott/app/widgets/filmytell_poster_image.dart';
import 'package:ott/app/widgets/ott_tv_focus.dart';
import 'package:ott/app/widgets/responsive_poster_image.dart';
import 'package:ott/app/widgets/show_toast.dart';
import 'package:ott/app/widgets/tv/tv_design.dart';
import 'package:ott/data/models/response/purchase_history_response.dart';
import 'package:ott/device/utils/ResponsiveWidget.dart';
import 'package:ott/l10n/app_localizations.dart';
import 'package:provider/provider.dart';
import 'package:share_plus/share_plus.dart';
import 'package:ott/app/widgets/filmytell_app_bar.dart';

/// Filter values sent to the purchase history API (unchanged).
const List<String> _purchaseTypeFilters = <String>[
  'All',
  'Movies',
  'Series',
  'Shorts',
  'Short Films',
];

/// Message shown instead of invoice actions on a gifted purchase. Names the
/// sender only when a real, non-blank name is available; otherwise uses the
/// generic sentence (never "null" or an empty name).
String giftedInvoiceMessage(AppLocalizations l10n, String? senderName) {
  final name = senderName?.trim() ?? '';
  if (name.isEmpty || name.toLowerCase() == 'null') {
    return l10n.purchaseGiftInvoiceUnavailable;
  }
  return l10n.purchaseGiftedToYouBy(name);
}

class PurchaseHistoryPage extends StatefulWidget {
  const PurchaseHistoryPage({super.key});

  @override
  State<PurchaseHistoryPage> createState() => _PurchaseHistoryPageState();
}

class _PurchaseHistoryPageState extends State<PurchaseHistoryPage> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      context.read<PurchaseHistoryProvider>().fetchPurchaseHistory();
    });
  }

  String _filterLabel(AppLocalizations l10n, String value) {
    switch (value) {
      case 'All':
        return l10n.all;
      case 'Movies':
        return l10n.movie;
      case 'Series':
        return l10n.series;
      case 'Shorts':
        return l10n.minSeries;
      case 'Short Films':
        return l10n.shortFilms;
      default:
        return value;
    }
  }

  @override
  Widget build(BuildContext context) {
    if (ResponsiveWidget.isAndroidTv(context)) return _buildTv(context);

    final theme = context.watch<ThemeProvider>().getTheme;
    final l10n = AppLocalizations.of(context)!;

    return Scaffold(
      backgroundColor: theme.scaffoldBackgroundColor,
      appBar: FilmytellAppBar.main(title: l10n.purchaseHistory),
      body: SafeArea(
        top: false,
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 760),
            child: Consumer<PurchaseHistoryProvider>(
              builder: (context, provider, _) {
                return Column(
                  children: [
                    _buildFilters(context, theme, l10n, provider),
                    Expanded(child: _buildBody(context, theme, l10n, provider)),
                  ],
                );
              },
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildFilters(
    BuildContext context,
    ThemeData theme,
    AppLocalizations l10n,
    PurchaseHistoryProvider provider,
  ) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            height: 38,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              itemCount: _purchaseTypeFilters.length,
              separatorBuilder: (_, __) => const SizedBox(width: 8),
              itemBuilder: (context, index) {
                final value = _purchaseTypeFilters[index];
                final selected = provider.selectedType == value;
                // TV remote: chips are focusable; Select/Enter picks one.
                return OttTvFocus(
                  borderRadius: 12,
                  scale: 1.02,
                  semanticLabel: _filterLabel(l10n, value),
                  // Always focusable so focus is not lost while loading.
                  onTap: () {
                    if (provider.isLoading) return;
                    provider.setSelectedType(value);
                  },
                  child: ContentTypeChip(
                    label: _filterLabel(l10n, value),
                    selected: selected,
                    onTap: provider.isLoading
                        ? null
                        : () => provider.setSelectedType(value),
                  ),
                );
              },
            ),
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: _DateField(
                  label: l10n.from,
                  date: provider.selectedFromDate,
                  onTap: () => _pickDate(context, provider, true),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: _DateField(
                  label: l10n.to,
                  date: provider.selectedToDate,
                  onTap: () => _pickDate(context, provider, false),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildBody(
    BuildContext context,
    ThemeData theme,
    AppLocalizations l10n,
    PurchaseHistoryProvider provider,
  ) {
    if (provider.isLoading || !provider.hasLoaded) {
      return const Center(child: CircularProgressIndicator());
    }

    if (provider.error != null && provider.items.isEmpty) {
      return _EmptyState(
        icon: Icons.error_outline_rounded,
        title: l10n.failedLoadPurchaseHistory,
        subtitle: provider.error,
        actionLabel: l10n.retry,
        onAction: provider.fetchPurchaseHistory,
      );
    }

    if (provider.items.isEmpty) {
      return _EmptyState(
        icon: Icons.receipt_long_outlined,
        title: l10n.noPurchaseHistory,
        subtitle: l10n.noPurchaseHistoryHint,
      );
    }

    final list = RefreshIndicator(
      onRefresh: provider.fetchPurchaseHistory,
      child: ListView.separated(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
        itemCount: provider.items.length,
        separatorBuilder: (_, __) => const SizedBox(height: 14),
        itemBuilder: (context, index) =>
            _PurchaseHistoryCard(item: provider.items[index]),
      ),
    );
    final refreshError = provider.error;
    if (refreshError == null) return list;
    // Failed refresh: the loaded history stays; non-blocking notice.
    return Column(
      children: [
        ApiErrorView(
          failure: ApiFailure(
            kind: ApiErrorKind.unexpected,
            backendMessage: refreshError,
          ),
          compact: true,
          onRetry: provider.fetchPurchaseHistory,
        ),
        Expanded(child: list),
      ],
    );
  }

  Future<void> _pickDate(
    BuildContext context,
    PurchaseHistoryProvider provider,
    bool isFromDate,
  ) async {
    final l10n = AppLocalizations.of(context)!;
    final initialDate =
        isFromDate ? provider.selectedFromDate : provider.selectedToDate;
    final firstDate = DateTime(2020);
    final lastDate = DateTime.now();

    final DateTime? picked;
    if (ResponsiveWidget.isTv(context)) {
      // TV remote: Material date picker is not D-pad friendly.
      picked = await _showTvDatePicker(
        context: context,
        initialDate: initialDate,
        firstDate: firstDate,
        lastDate: lastDate,
        title: isFromDate ? l10n.from : l10n.to,
      );
    } else {
      picked = await showDatePicker(
        context: context,
        initialDate: initialDate,
        firstDate: firstDate,
        lastDate: lastDate,
      );
    }

    if (picked != null) {
      final pickedDate = DateUtils.dateOnly(picked);
      final fromDate = DateUtils.dateOnly(provider.selectedFromDate);
      final toDate = DateUtils.dateOnly(provider.selectedToDate);
      final isInvalidRange = isFromDate
          ? !pickedDate.isBefore(toDate) && !pickedDate.isAtSameMomentAs(toDate)
          : !fromDate.isBefore(pickedDate) &&
              !fromDate.isAtSameMomentAs(pickedDate);

      if (isInvalidRange) {
        if (!context.mounted) return;
        CustomToast.show(
          context,
          l10n.startDateBeforeEndDate,
          isSuccess: false,
        );
        return;
      }

      await provider.setDate(picked, isFromDate);
    }
  }

  // ---------------- Android TV ----------------

  /// Android TV: page title, filter chips (same values as the dropdown) and
  /// the From / To date buttons on one row, then a 2-column grid of compact
  /// ticket cards. Filters call the same provider methods and [_pickDate].
  Widget _buildTv(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = AppLocalizations.of(context)!;

    return Scaffold(
      backgroundColor: theme.scaffoldBackgroundColor,
      body: SafeArea(
        child: Consumer<PurchaseHistoryProvider>(
          builder: (context, provider, _) {
            final muted = theme.canvasColor.withValues(alpha: 0.62);
            Widget message(String text) => Center(
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Text(
                      text,
                      textAlign: TextAlign.center,
                      style: TextStyle(color: muted, fontSize: 13),
                    ),
                  ),
                );

            final Widget body;
            if (provider.isLoading || !provider.hasLoaded) {
              body = const Center(child: CircularProgressIndicator());
            } else if (provider.error != null && provider.items.isEmpty) {
              body = _EmptyState(
                icon: Icons.error_outline_rounded,
                title: l10n.failedLoadPurchaseHistory,
                subtitle: provider.error,
                actionLabel: l10n.retry,
                onAction: provider.fetchPurchaseHistory,
              );
            } else if (provider.items.isEmpty) {
              body = message(l10n.noPurchaseHistory);
            } else {
              final grid = GridView.builder(
                padding: const EdgeInsets.fromLTRB(
                  TvDesign.pageGutter,
                  4,
                  TvDesign.pageGutter,
                  TvDesign.pageGutter,
                ),
                gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                  crossAxisCount: 2,
                  mainAxisSpacing: 10,
                  crossAxisSpacing: 12,
                  mainAxisExtent: 96,
                ),
                itemCount: provider.items.length,
                itemBuilder: (context, index) =>
                    _PurchaseHistoryCard(item: provider.items[index]),
              );
              final refreshError = provider.error;
              // Failed refresh: the loaded history stays; non-blocking notice.
              body = refreshError == null
                  ? grid
                  : Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        ApiErrorView(
                          failure: ApiFailure(
                            kind: ApiErrorKind.unexpected,
                            backendMessage: refreshError,
                          ),
                          compact: true,
                          onRetry: provider.fetchPurchaseHistory,
                        ),
                        Expanded(child: grid),
                      ],
                    );
            }

            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(
                    TvDesign.pageGutter,
                    16,
                    TvDesign.pageGutter,
                    12,
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(l10n.purchaseHistory, style: TvDesign.pageTitle(theme)),
                      const SizedBox(height: 12),
                      SingleChildScrollView(
                        scrollDirection: Axis.horizontal,
                        clipBehavior: Clip.none,
                        child: Row(
                          children: [
                            for (final type in _purchaseTypeFilters) ...[
                              _tvFilterChip(
                                theme,
                                label: _filterLabel(l10n, type),
                                selected: provider.selectedType == type,
                                autofocus: provider.selectedType == type,
                                onTap: () {
                                  if (provider.isLoading) return;
                                  provider.setSelectedType(type);
                                },
                              ),
                              const SizedBox(width: 6),
                            ],
                            const SizedBox(width: 10),
                            _tvDateButton(
                              theme,
                              context: context,
                              label: l10n.from,
                              date: provider.selectedFromDate,
                              onTap: () => _pickDate(context, provider, true),
                            ),
                            const SizedBox(width: 6),
                            _tvDateButton(
                              theme,
                              context: context,
                              label: l10n.to,
                              date: provider.selectedToDate,
                              onTap: () => _pickDate(context, provider, false),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
                Expanded(child: body),
              ],
            );
          },
        ),
      ),
    );
  }

  Widget _tvFilterChip(
    ThemeData theme, {
    required String label,
    required bool selected,
    required bool autofocus,
    required VoidCallback onTap,
  }) {
    return OttTvFocus(
      autofocus: autofocus,
      borderRadius: 16,
      scale: 1.04,
      onTap: onTap,
      child: Container(
        height: 30,
        padding: const EdgeInsets.symmetric(horizontal: 12),
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: selected ? theme.primaryColor : theme.cardColor,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(
            color: selected
                ? theme.primaryColor
                : theme.canvasColor.withValues(alpha: 0.12),
          ),
        ),
        child: Text(
          label,
          style: TextStyle(
            color: selected ? Colors.white : theme.canvasColor,
            fontSize: 12,
            fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
          ),
        ),
      ),
    );
  }

  Widget _tvDateButton(
    ThemeData theme, {
    required BuildContext context,
    required String label,
    required DateTime date,
    required VoidCallback onTap,
  }) {
    return OttTvFocus(
      borderRadius: 8,
      scale: 1.04,
      onTap: onTap,
      child: Container(
        height: 30,
        padding: const EdgeInsets.symmetric(horizontal: 10),
        decoration: BoxDecoration(
          color: theme.cardColor,
          borderRadius: BorderRadius.circular(8),
          border: Border.all(
            color: theme.primaryColor.withValues(alpha: 0.7),
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.date_range, size: 14, color: theme.canvasColor),
            const SizedBox(width: 6),
            Text(
              '$label  ',
              style: TvDesign.caption(theme),
            ),
            Text(
              _safeFormat('dd MMM yyyy',
                  Localizations.localeOf(context).toLanguageTag(), date),
              style: TextStyle(
                color: theme.canvasColor,
                fontSize: 12,
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Future<DateTime?> _showTvDatePicker({
    required BuildContext context,
    required DateTime initialDate,
    required DateTime firstDate,
    required DateTime lastDate,
    required String title,
  }) {
    DateTime tempDate = initialDate;
    if (tempDate.isBefore(firstDate)) tempDate = firstDate;
    if (tempDate.isAfter(lastDate)) tempDate = lastDate;

    return showDialog<DateTime>(
      context: context,
      builder: (dialogContext) {
        final theme = Theme.of(dialogContext);
        final l10n = AppLocalizations.of(dialogContext)!;
        return StatefulBuilder(
          builder: (context, setDialogState) {
            void updateDate(int year, int month, int day) {
              final maxDays = DateUtils.getDaysInMonth(year, month);
              final validDay = day.clamp(1, maxDays);
              var newDate = DateTime(year, month, validDay);
              if (newDate.isBefore(firstDate)) newDate = firstDate;
              if (newDate.isAfter(lastDate)) newDate = lastDate;
              setDialogState(() {
                tempDate = newDate;
              });
            }

            return Dialog(
              backgroundColor: theme.scaffoldBackgroundColor,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(16),
              ),
              child: Container(
                width: 480,
                padding: const EdgeInsets.all(20),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text(
                      title,
                      style: TextStyle(
                        color: theme.canvasColor,
                        fontSize: 18,
                        fontWeight: FontWeight.bold,
                      ),
                      textAlign: TextAlign.center,
                    ),
                    const SizedBox(height: 12),
                    Container(
                      padding: const EdgeInsets.symmetric(
                          vertical: 12, horizontal: 16),
                      decoration: BoxDecoration(
                        color: theme.primaryColor.withOpacity(0.12),
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: Text(
                        DateFormat('EEEE, dd MMMM yyyy').format(tempDate),
                        style: TextStyle(
                          color: theme.primaryColor,
                          fontSize: 18,
                          fontWeight: FontWeight.w700,
                        ),
                        textAlign: TextAlign.center,
                      ),
                    ),
                    const SizedBox(height: 16),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                      children: [
                        _buildDateSpinner(
                          label: 'Day',
                          value: tempDate.day.toString().padLeft(2, '0'),
                          onDecrement: () => updateDate(
                              tempDate.year, tempDate.month, tempDate.day - 1),
                          onIncrement: () => updateDate(
                              tempDate.year, tempDate.month, tempDate.day + 1),
                          theme: theme,
                        ),
                        _buildDateSpinner(
                          label: l10n.homeMonth,
                          value: DateFormat('MMM').format(tempDate),
                          onDecrement: () => updateDate(
                              tempDate.year, tempDate.month - 1, tempDate.day),
                          onIncrement: () => updateDate(
                              tempDate.year, tempDate.month + 1, tempDate.day),
                          theme: theme,
                        ),
                        _buildDateSpinner(
                          label: l10n.homeYear,
                          value: tempDate.year.toString(),
                          onDecrement: () => updateDate(
                              tempDate.year - 1, tempDate.month, tempDate.day),
                          onIncrement: () => updateDate(
                              tempDate.year + 1, tempDate.month, tempDate.day),
                          theme: theme,
                        ),
                      ],
                    ),
                    const SizedBox(height: 20),
                    Row(
                      children: [
                        Expanded(
                          child: OttTvFocus(
                            borderRadius: 10,
                            onTap: () => Navigator.of(dialogContext).pop(null),
                            child: OutlinedButton(
                              onPressed: () =>
                                  Navigator.of(dialogContext).pop(null),
                              style: OutlinedButton.styleFrom(
                                padding:
                                    const EdgeInsets.symmetric(vertical: 12),
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(10),
                                ),
                              ),
                              child: Text(
                                l10n.cancel,
                                style: TextStyle(color: theme.canvasColor),
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(width: 14),
                        Expanded(
                          child: OttTvFocus(
                            autofocus: true,
                            borderRadius: 10,
                            onTap: () =>
                                Navigator.of(dialogContext).pop(tempDate),
                            child: ElevatedButton(
                              onPressed: () =>
                                  Navigator.of(dialogContext).pop(tempDate),
                              style: ElevatedButton.styleFrom(
                                backgroundColor: theme.primaryColor,
                                foregroundColor: Colors.white,
                                padding:
                                    const EdgeInsets.symmetric(vertical: 12),
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(10),
                                ),
                              ),
                              child: const Text(
                                'OK',
                                style: TextStyle(fontWeight: FontWeight.bold),
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            );
          },
        );
      },
    );
  }

  Widget _buildDateSpinner({
    required String label,
    required String value,
    required VoidCallback onDecrement,
    required VoidCallback onIncrement,
    required ThemeData theme,
  }) {
    return Column(
      children: [
        Text(
          label,
          style: TextStyle(
            color: theme.canvasColor.withOpacity(0.7),
            fontSize: 12,
            fontWeight: FontWeight.w600,
          ),
        ),
        const SizedBox(height: 6),
        OttTvFocus(
          borderRadius: 8,
          onTap: onIncrement,
          child: Container(
            padding: const EdgeInsets.all(6),
            decoration: BoxDecoration(
              color: theme.cardColor,
              borderRadius: BorderRadius.circular(8),
            ),
            child: Icon(Icons.keyboard_arrow_up,
                color: theme.canvasColor, size: 24),
          ),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 8),
          child: Container(
            constraints: const BoxConstraints(minWidth: 64),
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
            decoration: BoxDecoration(
              color: theme.cardColor,
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: theme.primaryColor.withOpacity(0.4)),
            ),
            child: Text(
              value,
              style: TextStyle(
                color: theme.canvasColor,
                fontSize: 16,
                fontWeight: FontWeight.bold,
              ),
              textAlign: TextAlign.center,
            ),
          ),
        ),
        OttTvFocus(
          borderRadius: 8,
          onTap: onDecrement,
          child: Container(
            padding: const EdgeInsets.all(6),
            decoration: BoxDecoration(
              color: theme.cardColor,
              borderRadius: BorderRadius.circular(8),
            ),
            child: Icon(Icons.keyboard_arrow_down,
                color: theme.canvasColor, size: 24),
          ),
        ),
      ],
    );
  }
}

class _DateField extends StatelessWidget {
  const _DateField({
    required this.label,
    required this.date,
    required this.onTap,
  });

  final String label;
  final DateTime date;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final textColor = theme.textTheme.bodyMedium?.color;
    final locale = Localizations.localeOf(context).toLanguageTag();

    return OttTvFocus(
      borderRadius: 12,
      scale: 1.02,
      semanticLabel: label,
      onTap: onTap,
      child: Material(
      color: theme.cardColor,
      borderRadius: BorderRadius.circular(12),
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: theme.dividerColor),
          ),
          child: Row(
            children: [
              Icon(Icons.calendar_today_rounded,
                  size: 16, color: theme.primaryColor),
              const SizedBox(width: 8),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      label,
                      style: TextStyle(
                        fontSize: 11,
                        color: textColor?.withValues(alpha: 0.6),
                      ),
                    ),
                    Text(
                      _safeFormat('dd MMM yyyy', locale, date),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                        color: textColor,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
      ),
    );
  }
}

class _EmptyState extends StatelessWidget {
  const _EmptyState({
    required this.icon,
    required this.title,
    this.subtitle,
    this.actionLabel,
    this.onAction,
  });

  final IconData icon;
  final String title;
  final String? subtitle;
  final String? actionLabel;
  final VoidCallback? onAction;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final textColor = theme.textTheme.bodyMedium?.color;

    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              padding: const EdgeInsets.all(20),
              decoration: BoxDecoration(
                color: theme.primaryColor.withValues(alpha: 0.1),
                shape: BoxShape.circle,
              ),
              child: Icon(icon, size: 44, color: theme.primaryColor),
            ),
            const SizedBox(height: 18),
            Text(
              title,
              textAlign: TextAlign.center,
              style: theme.textTheme.titleMedium?.copyWith(
                fontWeight: FontWeight.w700,
              ),
            ),
            if ((subtitle ?? '').isNotEmpty) ...[
              const SizedBox(height: 8),
              Text(
                subtitle!,
                textAlign: TextAlign.center,
                style: TextStyle(color: textColor?.withValues(alpha: 0.65)),
              ),
            ],
            if (actionLabel != null && onAction != null) ...[
              const SizedBox(height: 18),
              OutlinedButton(onPressed: onAction, child: Text(actionLabel!)),
            ],
          ],
        ),
      ),
    );
  }
}

class _StatusStyle {
  const _StatusStyle(this.label, this.color, this.icon);

  final String label;
  final Color color;
  final IconData icon;

  static _StatusStyle of(AppLocalizations l10n, PurchaseStatus status) {
    switch (status) {
      case PurchaseStatus.success:
        return _StatusStyle(l10n.statusSuccessful, const Color(0xFF2E7D32),
            Icons.check_circle_rounded);
      case PurchaseStatus.failed:
        return _StatusStyle(
            l10n.statusFailed, const Color(0xFFC62828), Icons.error_rounded);
      case PurchaseStatus.cancelled:
        return _StatusStyle(l10n.statusCancelled, const Color(0xFF6D6D6D),
            Icons.cancel_rounded);
      case PurchaseStatus.pending:
        return _StatusStyle(l10n.statusPending, const Color(0xFFEF6C00),
            Icons.schedule_rounded);
    }
  }
}

class _PurchaseHistoryCard extends StatelessWidget {
  const _PurchaseHistoryCard({required this.item});

  final PurchaseHistoryItem item;

  @override
  Widget build(BuildContext context) {
    final theme = context.watch<ThemeProvider>().getTheme;
    final l10n = AppLocalizations.of(context)!;
    final locale = Localizations.localeOf(context).toLanguageTag();
    final content = item.content;
    final title = content?.title ?? item.itemTitle ?? l10n.purchasedContent;
    final type = item.contentType ?? content?.type;
    final purchaseDate = item.purchaseDate;
    final invoiceUrl = item.invoiceUrl?.trim() ?? '';
    final invoiceRef = item.invoiceNumber ?? item.invoiceId;
    final status = _StatusStyle.of(l10n, item.status);
    final amount = (item.amount ?? content?.price ?? 0).toDouble();
    final mutedText = theme.textTheme.bodyMedium?.color?.withValues(alpha: 0.6);
    final isCompact = MediaQuery.sizeOf(context).width < 360;

    if (ResponsiveWidget.isAndroidTv(context)) {
      return _buildTv(context, invoiceUrl, invoiceUrl.isNotEmpty);
    }

    return Container(
      decoration: BoxDecoration(
        color: theme.cardColor,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: theme.dividerColor.withValues(alpha: 0.5)),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.06),
            blurRadius: 12,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Header: poster, title, type, date, status.
          Padding(
            padding: const EdgeInsets.all(14),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                ClipRRect(
                  borderRadius: BorderRadius.circular(10),
                  child: SizedBox(
                    width: isCompact ? 56 : 68,
                    height: isCompact ? 80 : 96,
                    child: ResponsivePosterImage(
                      imageUrls: content?.posterUrlList,
                      fit: BoxFit.cover,
                      enableAmbientBackdrop: false,
                      backgroundColor: theme.dividerColor,
                      fallbackBuilder: () => Container(
                        color: theme.dividerColor,
                        child: Icon(Icons.movie_outlined, color: mutedText),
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
                        title,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      if (type != null && type.trim().isNotEmpty) ...[
                        const SizedBox(height: 4),
                        Text(
                          ContentType.localizedLabel(l10n, type),
                          style: TextStyle(fontSize: 12, color: mutedText),
                        ),
                      ],
                      const SizedBox(height: 6),
                      Text(
                        purchaseDate != null
                            ? _safeFormat(
                                'dd MMM yyyy, hh:mm a', locale, purchaseDate)
                            : '—',
                        style: TextStyle(fontSize: 12, color: mutedText),
                      ),
                      const SizedBox(height: 8),
                      _StatusPill(style: status),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                Column(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    Text(
                      '₹${amount.toStringAsFixed(2)}',
                      style: TextStyle(
                        fontSize: 17,
                        fontWeight: FontWeight.w800,
                        color: item.status == PurchaseStatus.success
                            ? theme.textTheme.bodyMedium?.color
                            : mutedText,
                        decoration: item.status == PurchaseStatus.cancelled ||
                                item.status == PurchaseStatus.failed
                            ? TextDecoration.lineThrough
                            : null,
                      ),
                    ),
                    Text(
                      l10n.amountPaid,
                      style: TextStyle(fontSize: 11, color: mutedText),
                    ),
                  ],
                ),
              ],
            ),
          ),
          _DashedDivider(color: theme.dividerColor),
          // Details: transaction reference, invoice, payment method, duration.
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 12, 14, 4),
            child: Column(
              children: [
                if (item.transactionId != null)
                  _DetailRow(
                    label: l10n.transactionId,
                    value: item.transactionId!,
                    copyable: true,
                  ),
                if (invoiceRef != null)
                  _DetailRow(label: l10n.invoiceNumber, value: invoiceRef),
                if ((item.paymentMethod ?? '').trim().isNotEmpty)
                  _DetailRow(
                    label: l10n.paymentMethod,
                    value: item.paymentMethod!,
                  ),
                if ((item.rentalDuration ?? '').trim().isNotEmpty)
                  _DetailRow(
                    label: l10n.rentDuration,
                    value: item.rentalDuration!,
                  ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 4, 14, 12),
            // Gifted content never offers invoice actions; the message names
            // the sender when the API provides one (it currently does not).
            child: item.isGift
                ? Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Padding(
                        padding: const EdgeInsets.only(top: 1),
                        child: Icon(Icons.card_giftcard_rounded,
                            size: 14, color: mutedText),
                      ),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          giftedInvoiceMessage(l10n, null),
                          style: TextStyle(fontSize: 12, color: mutedText),
                        ),
                      ),
                    ],
                  )
                : invoiceUrl.isNotEmpty
                    ? Wrap(
                        alignment: WrapAlignment.end,
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          OttTvFocus(
                            borderRadius: 8,
                            onTap: () =>
                                showPurchaseInvoiceDialog(context, item),
                            child: OutlinedButton.icon(
                            // Opens over this screen; no route or tab change.
                            onPressed: () =>
                                showPurchaseInvoiceDialog(context, item),
                            icon: const Icon(Icons.picture_as_pdf_outlined,
                                size: 18),
                            label: Text(l10n.viewInvoice),
                          ),
                          ),
                          OttTvFocus(
                            borderRadius: 8,
                            onTap: () => _shareInvoice(context, invoiceUrl),
                            child: FilledButton.tonalIcon(
                            style: FilledButton.styleFrom(
                              backgroundColor: theme.primaryColor,
                              foregroundColor: Colors.white,
                            ),
                            onPressed: () => _shareInvoice(context, invoiceUrl),
                            icon: const Icon(
                              Icons.share_outlined,
                              size: 18,
                              color: Colors.white,
                            ),
                            label: Text(
                              l10n.shareInvoice,
                              style: const TextStyle(color: Colors.white),
                            ),
                          ),
                          ),
                        ],
                      )
                    : Align(
                        alignment: Alignment.centerRight,
                        child: Text(
                          l10n.invoiceNotAvailable,
                          style: TextStyle(fontSize: 12, color: mutedText),
                        ),
                      ),
          ),
        ],
      ),
    );
  }

  /// Android TV ticket card: 16:9 thumbnail, title, type / date, rent
  /// duration, invoice number and amount. The card is one focus stop; OK
  /// opens the invoice, Down selects View / Share (via [OttTvActionsCard]).
  /// Uses the same invoice dialog / [_shareInvoice] handlers as mobile.
  /// Gifted purchases offer no invoice actions (same as mobile).
  Widget _buildTv(
    BuildContext context,
    String invoiceUrl,
    bool hasInvoiceUrl,
  ) {
    final theme = Theme.of(context);
    final l10n = AppLocalizations.of(context)!;
    final locale = Localizations.localeOf(context).toLanguageTag();
    final status = _StatusStyle.of(l10n, item.status);
    final title = item.content?.title ?? item.itemTitle ?? l10n.purchasedContent;
    final type = item.contentType ?? item.content?.type;
    final showInvoiceActions = hasInvoiceUrl && !item.isGift;
    final content = item.content;
    final purchaseDate = item.purchaseDate;
    final posterUrl = content?.posterUrlList?.isNotEmpty == true
        ? content!.posterUrlList!.first
        : null;
    final rentalDuration = (item.rentalDuration ?? '').trim();
    final muted = theme.canvasColor.withValues(alpha: 0.62);
    final actions = <VoidCallback>[
      if (showInvoiceActions) () => showPurchaseInvoiceDialog(context, item),
      if (showInvoiceActions) () => _shareInvoice(context, invoiceUrl),
    ];

    Widget actionPill(
      String label,
      IconData icon, {
      required bool selected,
    }) {
      return OttTvActionHighlight(
        selected: selected,
        borderRadius: 6,
        child: Container(
          height: 24,
          padding: const EdgeInsets.symmetric(horizontal: 8),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(6),
            border: Border.all(
              color: theme.canvasColor.withValues(alpha: 0.18),
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 12, color: theme.canvasColor),
              const SizedBox(width: 4),
              Text(
                label,
                style: TextStyle(
                  color: theme.canvasColor,
                  fontSize: 10.5,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ),
        ),
      );
    }

    return OttTvActionsCard(
      onTap: showInvoiceActions
          ? () => showPurchaseInvoiceDialog(context, item)
          : null,
      actions: actions,
      borderRadius: TvDesign.cardRadius,
      scale: 1.0,
      semanticLabel: title,
      builder: (context, selectedAction) => Container(
        clipBehavior: Clip.antiAlias,
        decoration: BoxDecoration(
          color: theme.cardColor,
          borderRadius: BorderRadius.circular(TvDesign.cardRadius),
          border: Border.all(color: theme.canvasColor.withValues(alpha: 0.06)),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            AspectRatio(
              aspectRatio: TvDesign.imageAspectRatio,
              child: FilmytellPosterImage(
                posterUrl: posterUrl,
                fit: BoxFit.cover,
                fallbackIcon: Icons.confirmation_number_outlined,
                fallbackIconSize: 26,
                backgroundColor: theme.scaffoldBackgroundColor,
              ),
            ),
            Expanded(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(12, 6, 12, 6),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Expanded(
                          child: Text(
                            title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: theme.canvasColor,
                              fontSize: 12.5,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Text(
                          '₹${(item.amount ?? content?.price ?? 0).toDouble().toStringAsFixed(2)}',
                          style: TextStyle(
                            color: item.status == PurchaseStatus.success
                                ? theme.canvasColor
                                : muted,
                            fontSize: 12.5,
                            fontWeight: FontWeight.w800,
                            decoration:
                                item.status == PurchaseStatus.cancelled ||
                                        item.status == PurchaseStatus.failed
                                    ? TextDecoration.lineThrough
                                    : null,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 3),
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            [
                              if (type != null && type.trim().isNotEmpty)
                                ContentType.localizedLabel(l10n, type),
                              purchaseDate != null
                                  ? _safeFormat('dd MMM yyyy, hh:mm a', locale,
                                      purchaseDate)
                                  : '—',
                            ].join('  ·  '),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TvDesign.caption(theme),
                          ),
                        ),
                        const SizedBox(width: 6),
                        Icon(status.icon, size: 11, color: status.color),
                        const SizedBox(width: 3),
                        Text(
                          status.label,
                          style: TextStyle(
                            color: status.color,
                            fontSize: 10.5,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 2),
                    Text(
                      [
                        if (rentalDuration.isNotEmpty)
                          '${l10n.rentDuration}: $rentalDuration',
                        '${l10n.invoiceNumber} ${item.invoiceNumber ?? item.invoiceId ?? '—'}',
                      ].join('  ·  '),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TvDesign.caption(theme),
                    ),
                    const SizedBox(height: 6),
                    if (showInvoiceActions)
                      Row(
                        children: [
                          actionPill(
                            l10n.viewInvoice,
                            Icons.picture_as_pdf_outlined,
                            selected: selectedAction == 0,
                          ),
                          const SizedBox(width: 6),
                          actionPill(
                            l10n.shareInvoice,
                            Icons.share_outlined,
                            selected: selectedAction == 1,
                          ),
                        ],
                      )
                    else
                      Text(
                        item.isGift
                            ? giftedInvoiceMessage(l10n, null)
                            : l10n.invoiceNotAvailable,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(color: muted, fontSize: 10.5),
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

  Future<void> _shareInvoice(BuildContext context, String invoiceUrl) async {
    final l10n = AppLocalizations.of(context)!;
    final title =
        item.content?.title ?? item.itemTitle ?? l10n.purchasedContent;
    try {
      await SharePlus.instance.share(
        ShareParams(
          title: l10n.purchaseInvoice,
          subject: l10n.purchaseInvoice,
          text: '${l10n.invoiceShareText(title)}\n$invoiceUrl',
        ),
      );
    } catch (error) {
      if (!context.mounted) return;
      CustomToast.show(context, l10n.unableShareInvoice, isSuccess: false);
    }
  }
}

class _StatusPill extends StatelessWidget {
  const _StatusPill({required this.style});

  final _StatusStyle style;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: style.color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: style.color.withValues(alpha: 0.4)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(style.icon, size: 13, color: style.color),
          const SizedBox(width: 4),
          Text(
            style.label,
            style: TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w700,
              color: style.color,
            ),
          ),
        ],
      ),
    );
  }
}

class _DetailRow extends StatelessWidget {
  const _DetailRow({
    required this.label,
    required this.value,
    this.copyable = false,
  });

  final String label;
  final String value;
  final bool copyable;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final mutedText = theme.textTheme.bodyMedium?.color?.withValues(alpha: 0.6);

    final valueText = Text(
      value,
      textAlign: TextAlign.end,
      maxLines: 2,
      overflow: TextOverflow.ellipsis,
      style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
    );

    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(label, style: TextStyle(fontSize: 13, color: mutedText)),
          const SizedBox(width: 12),
          Expanded(
            child: copyable
                ? InkWell(
                    borderRadius: BorderRadius.circular(6),
                    onTap: () async {
                      await Clipboard.setData(ClipboardData(text: value));
                      if (!context.mounted) return;
                      CustomToast.show(
                        context,
                        AppLocalizations.of(context)!.copied,
                      );
                    },
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.end,
                      children: [
                        Flexible(child: valueText),
                        const SizedBox(width: 4),
                        Icon(Icons.copy_rounded, size: 14, color: mutedText),
                      ],
                    ),
                  )
                : valueText,
          ),
        ],
      ),
    );
  }
}

class _DashedDivider extends StatelessWidget {
  const _DashedDivider({required this.color});

  final Color color;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 14),
      child: LayoutBuilder(
        builder: (context, constraints) {
          const dashWidth = 6.0;
          const gap = 4.0;
          final count =
              (constraints.maxWidth / (dashWidth + gap)).floor().clamp(1, 400);
          return Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: List.generate(
              count,
              (_) => SizedBox(
                width: dashWidth,
                height: 1,
                child: DecoratedBox(decoration: BoxDecoration(color: color)),
              ),
            ),
          );
        },
      ),
    );
  }
}

/// Formats [date] in the app's locale, falling back to English if intl has
/// no date symbols for that locale.
String _safeFormat(String pattern, String locale, DateTime date) {
  try {
    return DateFormat(pattern, locale).format(date);
  } catch (_) {
    return DateFormat(pattern).format(date);
  }
}
