import 'package:flutter/material.dart';
import 'package:ott/app/core/network/api_error.dart';
import 'package:ott/l10n/app_localizations.dart';

/// Screen- or section-level API failure: icon, title, customer-safe message
/// and an optional Try Again action. Uses the theme (brand red primary) so it
/// reads correctly in light and dark mode.
class ApiErrorView extends StatelessWidget {
  const ApiErrorView({
    super.key,
    required this.failure,
    this.onRetry,
    this.compact = false,
  });

  final ApiFailure failure;

  /// Retries only the failed request. Hidden when null.
  final VoidCallback? onRetry;

  /// Smaller layout for a section inside a page or a list footer.
  final bool compact;

  IconData get _icon {
    switch (failure.kind) {
      case ApiErrorKind.noInternet:
        return Icons.wifi_off_rounded;
      case ApiErrorKind.timeout:
      case ApiErrorKind.gatewayTimeout:
        return Icons.hourglass_empty_rounded;
      case ApiErrorKind.serverUnreachable:
      case ApiErrorKind.serverError:
      case ApiErrorKind.badGateway:
      case ApiErrorKind.serviceUnavailable:
        return Icons.cloud_off_rounded;
      case ApiErrorKind.unauthorized:
      case ApiErrorKind.forbidden:
        return Icons.lock_outline_rounded;
      default:
        return Icons.error_outline_rounded;
    }
  }

  @override
  Widget build(BuildContext context) {
    final lang = AppLocalizations.of(context)!;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final message = failure.message(lang);

    if (compact) {
      return Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        child: Row(
          children: [
            Icon(_icon, color: scheme.onSurfaceVariant, size: 20),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                message,
                style: theme.textTheme.bodySmall
                    ?.copyWith(color: scheme.onSurfaceVariant),
              ),
            ),
            if (onRetry != null)
              TextButton(
                key: const ValueKey('api-error-retry'),
                onPressed: onRetry,
                child: Text(lang.apiErrTryAgain),
              ),
          ],
        ),
      );
    }

    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 32),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 420),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(_icon, size: 56, color: scheme.onSurfaceVariant),
              const SizedBox(height: 16),
              Text(
                lang.apiErrTitle,
                textAlign: TextAlign.center,
                style: theme.textTheme.titleMedium
                    ?.copyWith(fontWeight: FontWeight.w600),
              ),
              const SizedBox(height: 8),
              Text(
                message,
                textAlign: TextAlign.center,
                style: theme.textTheme.bodyMedium
                    ?.copyWith(color: scheme.onSurfaceVariant),
              ),
              if (onRetry != null) ...[
                const SizedBox(height: 20),
                FilledButton.icon(
                  key: const ValueKey('api-error-retry'),
                  style: FilledButton.styleFrom(
                    backgroundColor: scheme.primary,
                    foregroundColor: Colors.white,
                  ),
                  onPressed: onRetry,
                  icon: const Icon(Icons.refresh_rounded),
                  label: Text(lang.apiErrTryAgain),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
