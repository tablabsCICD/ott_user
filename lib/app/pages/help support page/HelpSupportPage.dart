import 'package:flutter/material.dart';
import 'package:ott/app/pages/profile%20page/component/profile_detail_shell.dart';
import 'package:ott/app/provider/onboarding_tour_provider.dart';
import 'package:ott/app/provider/ticketProvider.dart';
import 'package:ott/app/widgets/api_error_view.dart';
import 'package:ott/app/widgets/customtextfield.dart';
import 'package:ott/app/widgets/ott_tv_focus.dart';
import 'package:ott/app/widgets/show_toast.dart';
import 'package:ott/app/widgets/tv/tv_design.dart';
import 'package:ott/device/utils/ResponsiveWidget.dart';
import 'package:ott/l10n/app_localizations.dart';
import 'package:provider/provider.dart';
import 'package:intl/intl.dart';
import 'package:ott/app/widgets/filmytell_app_bar.dart';

class HelpSupportPage extends StatefulWidget {
  const HelpSupportPage({super.key});

  @override
  _HelpSupportPageState createState() => _HelpSupportPageState();
}

class _HelpSupportPageState extends State<HelpSupportPage> {
  final _supportFormKey = GlobalKey<FormState>();
  final FocusNode _queryFocusNode = FocusNode(debugLabel: 'support-query');
  final FocusNode _attachFocusNode = FocusNode(debugLabel: 'support-attach');
  final FocusNode _submitFocusNode = FocusNode(debugLabel: 'support-submit');

  @override
  void dispose() {
    _queryFocusNode.dispose();
    _attachFocusNode.dispose();
    _submitFocusNode.dispose();
    super.dispose();
  }

  @override
  void initState() {
    super.initState();
    // After the first frame: the provider notifies listeners synchronously
    // when the request starts.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _fetchData();
    });
  }

  Future<void> _fetchData() async {
    await Provider.of<TicketProvider>(context, listen: false)
        .getRaisedTicketByUserId();
  }

  Future<void> _pickAttachment(TicketProvider provider) async {
    final failure = await provider.pickImage();
    if (failure == null || !mounted) return;
    CustomToast.show(
      context,
      failure.message(AppLocalizations.of(context)!),
      isSuccess: false,
    );
  }

  @override
  Widget build(BuildContext context) {
    var theme = Theme.of(context);
    final lang = AppLocalizations.of(context)!;

    // Android TV: support form on the left, sent requests on the right.
    if (ResponsiveWidget.isAndroidTv(context)) return _buildTv(theme, lang);

    return Scaffold(
      backgroundColor: theme.scaffoldBackgroundColor,
      appBar: FilmytellAppBar.main(title: lang.helpAndSupport),
      body: Consumer<TicketProvider>(
        builder: (context, provider, child) {
          final maxWidth = ResponsiveWidget.isMobile(context) ? 620.0 : 760.0;

          return Center(
            child: ConstrainedBox(
              constraints: BoxConstraints(maxWidth: maxWidth),
              child: CustomScrollView(
                slivers: [
                  /*  SliverToBoxAdapter(
                    child: Padding(
                      padding:
                          const EdgeInsets.symmetric(horizontal: 16, vertical: 16),
                      child: _buildHeaderCard(theme, lang),
                    ),
                  ), */
                  SliverToBoxAdapter(
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(16, 16, 16, 0),
                      child: _buildAppTourCard(theme),
                    ),
                  ),
                  SliverToBoxAdapter(
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(16, 16, 16, 0),
                      child: _buildFormCard(theme, lang, provider),
                    ),
                  ),
                  SliverToBoxAdapter(
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(16, 20, 16, 8),
                      child: _buildTicketsHeader(theme, lang),
                    ),
                  ),
                  // Failed refresh with tickets shown: non-blocking notice.
                  if (provider.ticketsFailure != null &&
                      provider.ticketList.isNotEmpty &&
                      !provider.isLoadingTickets)
                    SliverToBoxAdapter(
                      child: ApiErrorView(
                        failure: provider.ticketsFailure!,
                        compact: true,
                        onRetry: _fetchData,
                      ),
                    ),
                  SliverList(
                    delegate: SliverChildBuilderDelegate(
                      (context, index) {
                        final query = provider.ticketList[index];
                        final ticketDate = provider.ticketList[index].date;
                        final formattedDate = ticketDate == null
                            ? lang.helpDateUnavailable
                            : DateFormat('dd MMM yyyy, hh:mm a').format(
                                DateTime.fromMillisecondsSinceEpoch(ticketDate),
                              );

                        return Padding(
                          padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                          child: _buildTicketCard(
                            theme,
                            lang,
                            provider,
                            query.tickedId,
                            query.image,
                            query.topic ?? '',
                            query.feedback ?? '',
                            formattedDate,
                          ),
                        );
                      },
                      childCount: provider.ticketList.length,
                    ),
                  ),
                  if (provider.ticketList.isEmpty &&
                      (provider.isLoadingTickets ||
                          (!provider.hasLoadedTickets &&
                              provider.ticketsFailure == null)))
                    SliverToBoxAdapter(
                      child: Padding(
                        padding: const EdgeInsets.symmetric(vertical: 28),
                        child: Center(
                          child: CircularProgressIndicator(
                            color: theme.primaryColor,
                          ),
                        ),
                      ),
                    )
                  else if (provider.ticketList.isEmpty &&
                      provider.ticketsFailure != null)
                    SliverToBoxAdapter(
                      child: Padding(
                        padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
                        child: ApiErrorView(
                          failure: provider.ticketsFailure!,
                          compact: true,
                          onRetry: _fetchData,
                        ),
                      ),
                    )
                  else if (provider.ticketList.isEmpty)
                    SliverToBoxAdapter(
                      child: Padding(
                        padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
                        child: _buildEmptyTickets(theme),
                      ),
                    ),
                  const SliverToBoxAdapter(
                    child: SizedBox(height: 24),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }


  void _replayAppTour() {
    context.read<OnboardingTourProvider>().replayTour(context: context);
  }

  Future<void> _submitTicket(ThemeData theme, TicketProvider provider) async {
    if (!(_supportFormKey.currentState?.validate() ?? false)) {
      return;
    }

    final confirmed = await _showSubmitConfirmationDialog(theme);
    if (!mounted || confirmed != true) return;

    final result = await provider.raiseTicket();
    if (!mounted) return;

    CustomToast.show(
      context,
      result['message']?.toString() ??
          AppLocalizations.of(context)!.authSomethingWentWrong,
      isSuccess: result['success'] == true,
    );

    if (result['success'] == true) {
      await provider.getRaisedTicketByUserId();
    }
  }

  Future<void> _deleteTicket(
    ThemeData theme,
    TicketProvider provider,
    int ticketId,
  ) async {
    final shouldDelete = await _showDeleteTicketDialog(theme);
    if (shouldDelete != true || !context.mounted) return;

    final result = await provider.deleteTicket(ticketId);
    if (!context.mounted) return;

    CustomToast.show(
      context,
      result['message']?.toString() ??
          AppLocalizations.of(context)!.authSomethingWentWrong,
      isSuccess: result['success'] == true,
    );
  }

  Widget _buildAppTourCard(ThemeData theme) {
    return Card(
      elevation: 4,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      child: OttTvFocus(
        borderRadius: 16,
        scale: 1.02,
        semanticLabel: AppLocalizations.of(context)!.profileAppTour,
        onTap: _replayAppTour,
        child: ListTile(
          contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
          leading: CircleAvatar(
            backgroundColor: theme.primaryColor.withOpacity(0.14),
            child: Icon(Icons.tour_rounded, color: theme.primaryColor),
          ),
          title: Text(
            AppLocalizations.of(context)!.profileAppTour,
            style: TextStyle(
              color: theme.canvasColor,
              fontWeight: FontWeight.w800,
            ),
          ),
          subtitle: Text(
            AppLocalizations.of(context)!.helpAppTourSubtitle,
            style: TextStyle(color: theme.canvasColor.withOpacity(0.68)),
          ),
          trailing: Icon(Icons.arrow_forward_ios_rounded,
              size: 16, color: theme.canvasColor.withOpacity(0.7)),
          onTap: _replayAppTour,
        ),
      ),
    );
  }

  Widget _buildFormCard(
      ThemeData theme, AppLocalizations lang, TicketProvider provider) {
    return Card(
      elevation: 4,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Form(
          key: _supportFormKey,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                lang.helpRaiseTicket,
                style: TextStyle(
                  color: theme.canvasColor,
                  fontSize: 16,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 10),
              CustomTextField(
                controller: provider.topicController,
                focusNode: _queryFocusNode,
                hintText: lang.enterYourQuery,
                textInputType: TextInputType.multiline,
                maxLine: 5,
                textInputAction: TextInputAction.next,
                onFieldSubmitted: (_) => _submitFocusNode.requestFocus(),
                validator: (value) {
                  final query = value?.trim() ?? '';
                  if (query.isEmpty) {
                    return lang.helpPleaseEnterQuery;
                  }
                  if (query.length < 10) {
                    return lang.helpQueryMinLength;
                  }
                  return null;
                },
              ),
              const SizedBox(height: 12),
              provider.uploadedImageUrl != null
                  ? Row(
                      children: [
                        Container(
                          width: 88,
                          height: 88,
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(12),
                            image: DecorationImage(
                              image:
                                  NetworkImage(provider.uploadedImageUrl ?? ""),
                              fit: BoxFit.cover,
                            ),
                          ),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                lang.helpAttachmentAdded,
                                style: TextStyle(
                                  color: theme.canvasColor,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                              const SizedBox(height: 6),
                              OttTvFocus(
                                borderRadius: 8,
                                onTap: () => provider.clearAttachment(),
                                child: TextButton.icon(
                                  onPressed: () => provider.clearAttachment(),
                                  icon: Icon(Icons.delete,
                                      color: theme.primaryColor),
                                  label: Text(
                                    lang.helpRemove,
                                    style: TextStyle(color: theme.primaryColor),
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    )
                  : OttTvFocus(
                      focusNode: _attachFocusNode,
                      borderRadius: 12,
                      scale: 1.02,
                      semanticLabel: lang.attachImage,
                      onTap: provider.isUploading
                          ? null
                          : () => _pickAttachment(provider),
                      child: OutlinedButton.icon(
                        onPressed: provider.isUploading
                            ? null
                            : () => _pickAttachment(provider),
                        style: OutlinedButton.styleFrom(
                          foregroundColor: theme.primaryColor,
                          side: BorderSide(color: theme.primaryColor),
                          padding: const EdgeInsets.symmetric(
                              horizontal: 14, vertical: 12),
                          shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(12)),
                        ),
                        icon: provider.isUploading
                            ? SizedBox(
                                width: 18,
                                height: 18,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                  color: theme.primaryColor,
                                ),
                              )
                            : const Icon(Icons.attach_file),
                        label: Text(
                          provider.isUploading
                              ? lang.helpUploading
                              : lang.attachImage,
                        ),
                      ),
                    ),
              const SizedBox(height: 14),
              SizedBox(
                width: double.infinity,
                child: OttTvFocus(
                  focusNode: _submitFocusNode,
                  borderRadius: 12,
                  scale: 1.02,
                  semanticLabel: lang.submit,
                  onTap: provider.isSubmitting || provider.isUploading
                      ? null
                      : () => _submitTicket(theme, provider),
                  child: ElevatedButton(
                    onPressed: provider.isSubmitting || provider.isUploading
                        ? null
                        : () => _submitTicket(theme, provider),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: theme.primaryColor,
                      foregroundColor: Colors.white,
                      padding: const EdgeInsets.symmetric(
                          horizontal: 30, vertical: 14),
                      textStyle: const TextStyle(
                          fontSize: 16, fontWeight: FontWeight.bold),
                      shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12)),
                    ),
                    child: provider.isSubmitting
                        ? const SizedBox(
                            width: 20,
                            height: 20,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: Colors.white,
                            ),
                          )
                        : Text(lang.submit),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<bool?> _showSubmitConfirmationDialog(ThemeData theme) {
    return showDialog<bool>(
      context: context,
      builder: (dialogContext) {
        return AlertDialog(
          backgroundColor: theme.cardColor,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(14),
          ),
          title: Text(
            AppLocalizations.of(dialogContext)!.helpSubmitRequestTitle,
            style: TextStyle(
              color: theme.canvasColor,
              fontWeight: FontWeight.bold,
            ),
          ),
          content: Text(
            AppLocalizations.of(dialogContext)!.helpSubmitRequestConfirm,
            style: TextStyle(color: theme.canvasColor.withOpacity(0.75)),
          ),
          actions: [
            OttTvFocus(
              borderRadius: 8,
              onTap: () => Navigator.of(dialogContext).pop(false),
              child: TextButton(
                onPressed: () => Navigator.of(dialogContext).pop(false),
                child: Text(
                  AppLocalizations.of(dialogContext)!.cancel,
                  style: TextStyle(color: theme.canvasColor),
                ),
              ),
            ),
            OttTvFocus(
              autofocus: true,
              borderRadius: 8,
              onTap: () => Navigator.of(dialogContext).pop(true),
              child: ElevatedButton(
                style: ElevatedButton.styleFrom(
                  backgroundColor: theme.primaryColor,
                  foregroundColor: Colors.white,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(8),
                  ),
                ),
                onPressed: () => Navigator.of(dialogContext).pop(true),
                child: Text(AppLocalizations.of(dialogContext)!.submit),
              ),
            ),
          ],
        );
      },
    );
  }

  Widget _buildTicketsHeader(ThemeData theme, AppLocalizations lang) {
    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: [
        Text(
          lang.helpYourRequests,
          style: TextStyle(
            color: theme.canvasColor,
            fontSize: 16,
            fontWeight: FontWeight.w700,
          ),
        ),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
          decoration: BoxDecoration(
            color: theme.cardColor,
            borderRadius: BorderRadius.circular(20),
            border: Border.all(color: theme.primaryColor.withOpacity(0.2)),
          ),
          child: Row(
            children: [
              Icon(Icons.check_circle_outline_outlined,
                  size: 16, color: theme.primaryColor),
              const SizedBox(width: 6),
              Text(
                lang.sent,
                style: TextStyle(
                  color: theme.primaryColor,
                  fontWeight: FontWeight.w600,
                  fontSize: 12,
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildEmptyTickets(ThemeData theme) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 24),
      decoration: BoxDecoration(
        color: theme.cardColor,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: theme.primaryColor.withOpacity(0.12)),
      ),
      child: Column(
        children: [
          Icon(
            Icons.mark_email_unread_outlined,
            color: theme.primaryColor,
            size: 34,
          ),
          const SizedBox(height: 10),
          Text(
            AppLocalizations.of(context)!.helpNoSentTickets,
            style: TextStyle(
              color: theme.canvasColor,
              fontSize: 15,
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 6),
          Text(
            AppLocalizations.of(context)!.helpNoSentTicketsHint,
            textAlign: TextAlign.center,
            style: TextStyle(
              color: theme.canvasColor.withOpacity(0.65),
              fontSize: 13,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildTicketCard(
    ThemeData theme,
    AppLocalizations lang,
    TicketProvider provider,
    int? ticketId,
    String? imageUrl,
    String topic,
    String feedback,
    String dateText,
  ) {
    final attachmentUrl = imageUrl?.trim() ?? '';

    return Card(
      color: theme.cardColor,
      elevation: 3,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            attachmentUrl.isNotEmpty
                ? ClipRRect(
                    borderRadius: BorderRadius.circular(12),
                    child: Image.network(
                      attachmentUrl,
                      width: 64,
                      height: 64,
                      fit: BoxFit.cover,
                      errorBuilder: (context, error, stackTrace) => Container(
                        width: 64,
                        height: 64,
                        decoration: BoxDecoration(
                          color: theme.primaryColor.withOpacity(0.08),
                          borderRadius: BorderRadius.circular(12),
                        ),
                        child:
                            Icon(Icons.broken_image, color: theme.primaryColor),
                      ),
                    ),
                  )
                : Container(
                    width: 64,
                    height: 64,
                    decoration: BoxDecoration(
                      color: theme.primaryColor.withOpacity(0.08),
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Icon(Icons.help_outline, color: theme.primaryColor),
                  ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    topic,
                    style: TextStyle(
                      color: theme.canvasColor,
                      fontWeight: FontWeight.w700,
                      fontSize: 15,
                    ),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    feedback,
                    style: TextStyle(
                      color: theme.canvasColor.withOpacity(0.7),
                      fontSize: 13,
                      height: 1.3,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      Icon(Icons.access_time,
                          size: 14, color: Colors.grey[600]),
                      const SizedBox(width: 6),
                      Text(
                        dateText,
                        style: TextStyle(color: Colors.grey[600], fontSize: 12),
                      ),
                    ],
                  ),
                ],
              ),
            ),
            IconButton(
              icon: provider.deletingTicketId == ticketId
                  ? SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: theme.primaryColor,
                      ),
                    )
                  : Icon(
                      Icons.delete,
                      color: theme.primaryColor,
                      size: 18,
                    ),
              onPressed: ticketId == null || provider.deletingTicketId != null
                  ? null
                  : () => _deleteTicket(theme, provider, ticketId),
            ),
          ],
        ),
      ),
    );
  }

  Future<bool?> _showDeleteTicketDialog(ThemeData theme) {
    return showDialog<bool>(
      context: context,
      builder: (dialogContext) {
        return AlertDialog(
          backgroundColor: theme.cardColor,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(14),
          ),
          title: Text(
            AppLocalizations.of(dialogContext)!.helpDeleteTicketTitle,
            style: TextStyle(
              color: theme.canvasColor,
              fontWeight: FontWeight.bold,
            ),
          ),
          content: Text(
            AppLocalizations.of(dialogContext)!.helpDeleteTicketConfirm,
            style: TextStyle(
              color: theme.canvasColor.withOpacity(0.75),
            ),
          ),
          actions: [
            TextButton(
              // Android TV: start on the safe choice.
              autofocus: ResponsiveWidget.isAndroidTv(dialogContext),
              onPressed: () => Navigator.pop(dialogContext, false),
              child: Text(
                AppLocalizations.of(dialogContext)!.cancel,
                style: TextStyle(color: theme.canvasColor),
              ),
            ),
            ElevatedButton(
              style: ElevatedButton.styleFrom(
                backgroundColor: theme.primaryColor,
                foregroundColor: Colors.white,
              ),
              onPressed: () => Navigator.pop(dialogContext, true),
              child: Text(AppLocalizations.of(dialogContext)!.profileDelete),
            ),
          ],
        );
      },
    );
  }

  // ===========================================================================
  // ANDROID TV
  // ===========================================================================

  Widget _buildTv(ThemeData theme, AppLocalizations lang) {
    return Scaffold(
      backgroundColor: theme.scaffoldBackgroundColor,
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          TvDetailHeader(title: lang.helpAndSupport),
          Expanded(
            child: Consumer<TicketProvider>(
              builder: (context, provider, child) {
                return Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: TvDesign.pageGutter,
                  ),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      SizedBox(
                        width: 340,
                        child: ListView(
                          padding: const EdgeInsets.only(bottom: 20),
                          children: [
                            _buildTvAppTourRow(theme),
                            const SizedBox(height: 12),
                            _buildTvFormPanel(theme, lang, provider),
                          ],
                        ),
                      ),
                      const SizedBox(width: 16),
                      Expanded(child: _buildTvTickets(theme, lang, provider)),
                    ],
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildTvAppTourRow(ThemeData theme) {
    return OttTvFocus(
      // First control on the page; the query field is not autofocused on TV
      // because focusing it opens the on-screen keyboard immediately.
      autofocus: true,
      onTap: _replayAppTour,
      borderRadius: TvDesign.panelRadius,
      scale: 1.02,
      semanticLabel: AppLocalizations.of(context)!.profileAppTour,
      child: TvPanel(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        child: Row(
          children: [
            Container(
              width: 32,
              height: 32,
              decoration: BoxDecoration(
                color: theme.primaryColor.withValues(alpha: 0.14),
                shape: BoxShape.circle,
              ),
              child: Icon(
                Icons.tour_rounded,
                color: theme.primaryColor,
                size: 18,
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    AppLocalizations.of(context)!.profileAppTour,
                    style: TextStyle(
                      color: theme.canvasColor,
                      fontSize: 13,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    AppLocalizations.of(context)!.helpAppTourSubtitle,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TvDesign.caption(theme),
                  ),
                ],
              ),
            ),
            Icon(
              Icons.chevron_right_rounded,
              size: 16,
              color: theme.canvasColor.withValues(alpha: 0.5),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildTvFormPanel(
    ThemeData theme,
    AppLocalizations lang,
    TicketProvider provider,
  ) {
    final busy = provider.isSubmitting || provider.isUploading;

    return TvPanel(
      child: Form(
        key: _supportFormKey,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(lang.helpRaiseTicket, style: TvDesign.sectionTitle(theme)),
            CustomTextField(
              controller: provider.topicController,
              focusNode: _queryFocusNode,
              hintText: lang.enterYourQuery,
              textInputType: TextInputType.multiline,
              maxLine: 4,
              textInputAction: TextInputAction.next,
              onFieldSubmitted: (_) => _submitFocusNode.requestFocus(),
              validator: (value) {
                final query = value?.trim() ?? '';
                if (query.isEmpty) {
                  return lang.helpPleaseEnterQuery;
                }
                if (query.length < 10) {
                  return lang.helpQueryMinLength;
                }
                return null;
              },
            ),
            const SizedBox(height: 4),
            if (provider.uploadedImageUrl != null)
              Row(
                children: [
                  ClipRRect(
                    borderRadius: BorderRadius.circular(8),
                    child: Image.network(
                      provider.uploadedImageUrl ?? "",
                      width: 48,
                      height: 48,
                      fit: BoxFit.cover,
                      errorBuilder: (_, __, ___) => Container(
                        width: 48,
                        height: 48,
                        color: theme.primaryColor.withValues(alpha: 0.08),
                        child: Icon(
                          Icons.broken_image,
                          size: 18,
                          color: theme.primaryColor,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      lang.helpAttachmentAdded,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: theme.canvasColor,
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  TvCompactButton(
                    label: lang.helpRemove,
                    icon: Icons.delete,
                    primary: false,
                    onPressed: () => provider.clearAttachment(),
                  ),
                ],
              )
            else
              Align(
                alignment: Alignment.centerLeft,
                child: TvCompactButton(
                  focusNode: _attachFocusNode,
                  label: provider.isUploading
                      ? lang.helpUploading
                      : lang.attachImage,
                  icon: Icons.attach_file,
                  primary: false,
                  loading: provider.isUploading,
                  onPressed: () => _pickAttachment(provider),
                ),
              ),
            const SizedBox(height: 12),
            TvCompactButton(
              focusNode: _submitFocusNode,
              label: lang.submit,
              expand: true,
              loading: provider.isSubmitting,
              onPressed: busy && !provider.isSubmitting
                  ? null
                  : () => _submitTicket(theme, provider),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildTvTickets(
    ThemeData theme,
    AppLocalizations lang,
    TicketProvider provider,
  ) {
    final header = TvSectionHeader(
      lang.helpYourRequests,
      padding: const EdgeInsets.fromLTRB(4, 0, 4, 8),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            Icons.check_circle_outline_outlined,
            size: 14,
            color: theme.primaryColor,
          ),
          const SizedBox(width: 4),
          Text(
            lang.sent,
            style: TextStyle(
              color: theme.primaryColor,
              fontWeight: FontWeight.w600,
              fontSize: 11,
            ),
          ),
        ],
      ),
    );

    Widget body;
    if (provider.ticketList.isEmpty &&
        (provider.isLoadingTickets ||
            (!provider.hasLoadedTickets && provider.ticketsFailure == null))) {
      body = Padding(
        padding: const EdgeInsets.symmetric(vertical: 28),
        child: Center(
          child: SizedBox(
            width: 24,
            height: 24,
            child: CircularProgressIndicator(
              strokeWidth: 2.5,
              color: theme.primaryColor,
            ),
          ),
        ),
      );
    } else if (provider.ticketList.isEmpty && provider.ticketsFailure != null) {
      body = TvPanel(
        padding: EdgeInsets.zero,
        child: ApiErrorView(
          failure: provider.ticketsFailure!,
          compact: true,
          onRetry: _fetchData,
        ),
      );
    } else if (provider.ticketList.isEmpty) {
      body = TvPanel(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 20),
        child: Column(
          children: [
            Icon(
              Icons.mark_email_unread_outlined,
              color: theme.primaryColor,
              size: 26,
            ),
            const SizedBox(height: 8),
            Text(
              lang.helpNoSentTickets,
              style: TextStyle(
                color: theme.canvasColor,
                fontSize: 13,
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(height: 4),
            Text(
              lang.helpNoSentTicketsHint,
              textAlign: TextAlign.center,
              style: TvDesign.caption(theme),
            ),
          ],
        ),
      );
    } else {
      body = Column(
        children: [
          for (final query in provider.ticketList)
            Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: _buildTvTicketCard(
                theme,
                provider,
                query.tickedId,
                query.image,
                query.topic ?? '',
                query.feedback ?? '',
                query.date == null
                    ? lang.helpDateUnavailable
                    : DateFormat('dd MMM yyyy, hh:mm a').format(
                        DateTime.fromMillisecondsSinceEpoch(query.date!),
                      ),
              ),
            ),
        ],
      );
    }

    // Failed refresh with tickets shown: non-blocking notice.
    final refreshFailure = provider.ticketsFailure != null &&
            provider.ticketList.isNotEmpty &&
            !provider.isLoadingTickets
        ? provider.ticketsFailure
        : null;

    return ListView(
      padding: const EdgeInsets.only(bottom: 20),
      children: [
        header,
        if (refreshFailure != null)
          ApiErrorView(
            failure: refreshFailure,
            compact: true,
            onRetry: _fetchData,
          ),
        body,
      ],
    );
  }

  Widget _buildTvTicketCard(
    ThemeData theme,
    TicketProvider provider,
    int? ticketId,
    String? imageUrl,
    String topic,
    String feedback,
    String dateText,
  ) {
    final attachmentUrl = imageUrl?.trim() ?? '';
    final deleting = provider.deletingTicketId == ticketId;

    Widget placeholder(IconData icon) => Container(
          width: 44,
          height: 44,
          decoration: BoxDecoration(
            color: theme.primaryColor.withValues(alpha: 0.08),
            borderRadius: BorderRadius.circular(8),
          ),
          child: Icon(icon, size: 18, color: theme.primaryColor),
        );

    return TvPanel(
      padding: const EdgeInsets.all(10),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          attachmentUrl.isNotEmpty
              ? ClipRRect(
                  borderRadius: BorderRadius.circular(8),
                  child: Image.network(
                    attachmentUrl,
                    width: 44,
                    height: 44,
                    fit: BoxFit.cover,
                    errorBuilder: (_, __, ___) =>
                        placeholder(Icons.broken_image),
                  ),
                )
              : placeholder(Icons.help_outline),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  topic,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: theme.canvasColor,
                    fontWeight: FontWeight.w700,
                    fontSize: 12.5,
                  ),
                ),
                if (feedback.isNotEmpty) ...[
                  const SizedBox(height: 3),
                  Text(
                    feedback,
                    maxLines: 3,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: theme.canvasColor.withValues(alpha: 0.7),
                      fontSize: 11.5,
                      height: 1.3,
                    ),
                  ),
                ],
                const SizedBox(height: 5),
                Row(
                  children: [
                    Icon(Icons.access_time, size: 12, color: Colors.grey[600]),
                    const SizedBox(width: 4),
                    Expanded(
                      child: Text(
                        dateText,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: Colors.grey[600],
                          fontSize: 10.5,
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          // The ticket's only action; also the focus stop that scrolls the
          // list on the remote.
          OttTvFocus(
            borderRadius: 8,
            scale: 1.08,
            semanticLabel: 'Delete ticket',
            onTap: ticketId == null
                ? null
                : provider.deletingTicketId != null
                    ? () {}
                    : () => _deleteTicket(theme, provider, ticketId),
            child: Container(
              width: 30,
              height: 30,
              decoration: BoxDecoration(
                color: theme.scaffoldBackgroundColor,
                borderRadius: BorderRadius.circular(8),
              ),
              child: Center(
                child: deleting
                    ? SizedBox(
                        width: 14,
                        height: 14,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: theme.primaryColor,
                        ),
                      )
                    : Icon(Icons.delete, size: 16, color: theme.primaryColor),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
