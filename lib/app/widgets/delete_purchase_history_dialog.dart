import 'package:flutter/material.dart';
import 'package:ott/app/core/services/purchase_history_service.dart';

/// Displays a confirmation dialog before deleting a single purchase history
/// record. Returns the [DeletePurchaseHistoryResult] when the API request
/// completes with success, 401, or 404; returns `null` if the user cancels.
Future<DeletePurchaseHistoryResult?> showDeletePurchaseHistoryDialog(
  BuildContext context, {
  required String contentTitle,
  required Future<DeletePurchaseHistoryResult> Function() onConfirmDelete,
}) {
  return showDialog<DeletePurchaseHistoryResult>(
    context: context,
    barrierDismissible: false,
    builder: (dialogContext) => DeletePurchaseHistoryDialog(
      contentTitle: contentTitle,
      onConfirmDelete: onConfirmDelete,
    ),
  );
}

class DeletePurchaseHistoryDialog extends StatefulWidget {
  const DeletePurchaseHistoryDialog({
    super.key,
    required this.contentTitle,
    required this.onConfirmDelete,
  });

  final String contentTitle;
  final Future<DeletePurchaseHistoryResult> Function() onConfirmDelete;

  @override
  State<DeletePurchaseHistoryDialog> createState() =>
      _DeletePurchaseHistoryDialogState();
}

class _DeletePurchaseHistoryDialogState
    extends State<DeletePurchaseHistoryDialog> {
  bool _isDeleting = false;
  String? _errorMessage;
  bool _canRetry = true;

  Future<void> _handleDelete() async {
    if (_isDeleting) return;
    setState(() {
      _isDeleting = true;
      _errorMessage = null;
    });

    final result = await widget.onConfirmDelete();
    if (!mounted) return;

    if (result.success || result.isUnauthorized || result.isNotFound) {
      Navigator.of(context).pop(result);
      return;
    }

    setState(() {
      _isDeleting = false;
      _errorMessage = result.message;
      _canRetry = result.canRetry;
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final onSurface =
        theme.colorScheme.onSurface;
    final mutedText = onSurface.withValues(alpha: 0.72);
    final titleBoxColor = isDark
        ? Colors.white.withValues(alpha: 0.06)
        : Colors.black.withValues(alpha: 0.04);
    final borderColor = theme.dividerColor.withValues(alpha: isDark ? 0.4 : 0.6);

    return PopScope(
      canPop: !_isDeleting,
      child: Dialog(
        backgroundColor: theme.cardColor,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
        insetPadding: const EdgeInsets.symmetric(horizontal: 20, vertical: 24),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 420),
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Center(
                  child: Container(
                    width: 60,
                    height: 60,
                    decoration: BoxDecoration(
                      color: theme.primaryColor.withValues(alpha: 0.12),
                      shape: BoxShape.circle,
                    ),
                    child: Icon(
                      Icons.delete_outline_rounded,
                      color: theme.primaryColor,
                      size: 32,
                    ),
                  ),
                ),
                const SizedBox(height: 16),
                Text(
                  'Delete Purchase History?',
                  textAlign: TextAlign.center,
                  style: theme.textTheme.titleLarge?.copyWith(
                    fontSize: 20,
                    fontWeight: FontWeight.w700,
                    color: onSurface,
                  ),
                ),
                if (widget.contentTitle.trim().isNotEmpty) ...[
                  const SizedBox(height: 14),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 10,
                    ),
                    decoration: BoxDecoration(
                      color: titleBoxColor,
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(color: borderColor),
                    ),
                    child: Text(
                      widget.contentTitle.trim(),
                      textAlign: TextAlign.center,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w600,
                        color: onSurface,
                      ),
                    ),
                  ),
                ],
                const SizedBox(height: 14),
                Text(
                  'Are you sure you want to remove this purchase from your history?',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 14,
                    height: 1.4,
                    color: onSurface,
                  ),
                ),
                const SizedBox(height: 10),
                Text(
                  'This will only remove the purchase from your history. Your content access will remain unchanged, and no refund will be issued.',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 13,
                    height: 1.4,
                    color: mutedText,
                  ),
                ),
                if (_errorMessage != null) ...[
                  const SizedBox(height: 14),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 10,
                    ),
                    decoration: BoxDecoration(
                      color: theme.primaryColor.withValues(alpha: 0.1),
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(
                        color: theme.primaryColor.withValues(alpha: 0.35),
                      ),
                    ),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Icon(
                          Icons.error_outline_rounded,
                          size: 18,
                          color: theme.primaryColor,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            _errorMessage!,
                            style: TextStyle(
                              fontSize: 13,
                              color: onSurface,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
                const SizedBox(height: 22),
                Row(
                  children: [
                    Expanded(
                      child: OutlinedButton(
                        onPressed: _isDeleting
                            ? null
                            : () => Navigator.of(context).pop(null),
                        style: OutlinedButton.styleFrom(
                          foregroundColor: onSurface,
                          side: BorderSide(
                            color: onSurface.withValues(alpha: 0.3),
                          ),
                          padding: const EdgeInsets.symmetric(vertical: 13),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(10),
                          ),
                        ),
                        child: const Text(
                          'Cancel',
                          style: TextStyle(fontWeight: FontWeight.w600),
                        ),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: FilledButton(
                        onPressed:
                            (_isDeleting || !_canRetry) ? null : _handleDelete,
                        style: FilledButton.styleFrom(
                          backgroundColor: theme.primaryColor,
                          foregroundColor: Colors.white,
                          disabledBackgroundColor:
                              theme.primaryColor.withValues(alpha: 0.55),
                          disabledForegroundColor:
                              Colors.white.withValues(alpha: 0.85),
                          padding: const EdgeInsets.symmetric(vertical: 13),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(10),
                          ),
                        ),
                        child: _isDeleting
                            ? const SizedBox(
                                width: 18,
                                height: 18,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2.2,
                                  valueColor: AlwaysStoppedAnimation<Color>(
                                    Colors.white,
                                  ),
                                ),
                              )
                            : const Text(
                                'Delete',
                                style: TextStyle(fontWeight: FontWeight.w700),
                              ),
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
  }
}
