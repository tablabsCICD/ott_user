import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:ott/app/core/constant/app_constant.dart';
import 'package:ott/app/core/constant/image_constant.dart';
import 'package:ott/app/core/services/session_manager.dart';
import 'package:ott/app/core/utils/image_url_utils.dart';
import 'package:ott/app/pages/profile%20page/component/EditProfilePage.dart';
import 'package:ott/app/pages/profile%20page/component/profile_detail_shell.dart';
import 'package:ott/app/provider/userProvider.dart';
import 'package:ott/app/widgets/customtextfield.dart';
import 'package:ott/app/widgets/ott_tv_focus.dart';
import 'package:ott/app/widgets/show_toast.dart';
import 'package:ott/app/widgets/tv/tv_design.dart';
import 'package:ott/device/utils/ResponsiveWidget.dart';
import 'package:ott/l10n/app_localizations.dart';
import 'package:ott/app/widgets/filmytell_app_bar.dart';
import 'package:ott/presentation/web_landing/utils/post_logout_navigation.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';

class AccountDetailsPage extends StatefulWidget {
  const AccountDetailsPage({super.key});

  @override
  State<AccountDetailsPage> createState() => _AccountDetailsPageState();
}

class _AccountDetailsPageState extends State<AccountDetailsPage> {
  bool _isDeletingAccount = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      final provider = context.read<UserProvider>();
      await provider.hydrateFromCache();
      final id = provider.userObj.id ?? 0;
      if (id > 0) {
        await provider.getUserById(id);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    if (ResponsiveWidget.isAndroidTv(context)) return _buildTv(theme);
    return Scaffold(
      backgroundColor: theme.scaffoldBackgroundColor,
      appBar: FilmytellAppBar(
        title: AppLocalizations.of(context)!.accountDetails,
      ),
      body: SafeArea(
        top: false,
        bottom: true,
        child: Consumer<UserProvider>(
          builder: (context, userProvider, _) {
            final user = userProvider.userObj;
            final location = user.location;

            String v(String? value) =>
                (value == null || value.trim().isEmpty) ? AppLocalizations.of(context)!.profileNotAdded : value;

            return Stack(
              children: [
                SingleChildScrollView(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      _profileHeader(user, theme),
                      const SizedBox(height: 16),
                      _card(
                        theme: theme,
                        children: [
                          _inputTile(
                              theme, AppLocalizations.of(context)!.mobileNumber, v(user.mobileNumber),
                              trailing: "EDIT"),
                          const SizedBox(height: 12),
                          _inputTile(theme, AppLocalizations.of(context)!.profileEmailAddress, v(user.emailId),
                              trailing: "ADD"),
                        ],
                      ),
                      const SizedBox(height: 18),
                      _sectionTitle(theme, AppLocalizations.of(context)!.profilePersonalDetails),
                      const SizedBox(height: 10),
                      _card(
                        theme: theme,
                        children: [
                          _inputTile(
                            theme,
                            AppLocalizations.of(context)!.profileName,
                            v([user.firstName, user.lastName]
                                .where((s) => s != null && s.trim().isNotEmpty)
                                .join(' ')),
                          ),
                          const SizedBox(height: 12),
                          _inputTile(theme, AppLocalizations.of(context)!.profileBirthday, v(user.dob)),
                          /* const SizedBox(height: 12),
                          _chipSelector(theme, "Identity", ["Female", "Male"],
                              selected: _genderLabel(user.gender)), */
                        ],
                      ),
                      const SizedBox(height: 18),
                      _sectionTitle(theme, AppLocalizations.of(context)!.profileAddress),
                      const SizedBox(height: 10),
                      _card(
                        theme: theme,
                        children: [
                          /*   _chipSelector(
                              theme, "Save as", ["Home", "Work", "Other"],
                              selected: "Home"),
                          const SizedBox(height: 12), */
                          _inputTile(theme, AppLocalizations.of(context)!.profileAddressLine,
                              v(location?.officeBuilding)),
                          const SizedBox(height: 12),
                          _inputTile(
                            theme,
                            AppLocalizations.of(context)!.profileCity,
                            v(location?.city ?? location?.taluka),
                          ),
                          const SizedBox(height: 12),
                          _inputTile(theme, AppLocalizations.of(context)!.district, v(location?.district)),
                          const SizedBox(height: 12),
                          _inputTile(theme, AppLocalizations.of(context)!.state, v(location?.state)),
                          const SizedBox(height: 12),
                          _inputTile(theme, AppLocalizations.of(context)!.country, v(location?.country)),
                          const SizedBox(height: 12),
                          _inputTile(theme, AppLocalizations.of(context)!.profilePincode, v(location?.pincode)),
                          const SizedBox(height: 12),
                          _editButtons(theme),
                        ],
                      ),
                      const SizedBox(height: 18),
                      _sectionTitle(theme, AppLocalizations.of(context)!.accountDeletion),
                      const SizedBox(height: 10),
                      _deleteAccountCard(theme, userProvider),
                    ],
                  ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }

  // ===========================================================================
  // ANDROID TV
  // ===========================================================================

  Widget _buildTv(ThemeData theme) {
    return Scaffold(
      backgroundColor: theme.scaffoldBackgroundColor,
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          TvDetailHeader(title: AppLocalizations.of(context)!.accountDetails),
          Expanded(
            child: Consumer<UserProvider>(
              builder: (context, userProvider, _) {
                final user = userProvider.userObj;
                final location = user.location;

                String v(String? value) => (value == null ||
                        value.trim().isEmpty)
                    ? AppLocalizations.of(context)!.profileNotAdded
                    : value;

                return Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: TvDesign.pageGutter,
                  ),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      SizedBox(
                        width: 240,
                        child: _tvSummaryPanel(theme, user),
                      ),
                      const SizedBox(width: 16),
                      Expanded(
                        child: Align(
                          alignment: Alignment.topLeft,
                          child: ConstrainedBox(
                            constraints: const BoxConstraints(maxWidth: 520),
                            child: ListView(
                              padding: const EdgeInsets.only(bottom: 20),
                              children: [
                                _tvSection(theme, "Contact & Personal", [
                                  _tvField(theme, AppLocalizations.of(context)!.mobileNumber,
                                      v(user.mobileNumber)),
                                  _tvField(theme, AppLocalizations.of(context)!.profileEmailAddress,
                                      v(user.emailId)),
                                  _tvField(
                                    theme,
                                    AppLocalizations.of(context)!.profileName,
                                    v([user.firstName, user.lastName]
                                        .where((s) =>
                                            s != null && s.trim().isNotEmpty)
                                        .join(' ')),
                                  ),
                                  _tvField(theme, AppLocalizations.of(context)!.profileBirthday, v(user.dob)),
                                ]),
                                const SizedBox(height: 12),
                                _tvSection(theme, AppLocalizations.of(context)!.profileAddress, [
                                  _tvField(theme, AppLocalizations.of(context)!.profileAddressLine,
                                      v(location?.officeBuilding)),
                                  _tvField(theme, AppLocalizations.of(context)!.profileCity,
                                      v(location?.city ?? location?.taluka)),
                                  _tvField(theme, AppLocalizations.of(context)!.district,
                                      v(location?.district)),
                                  _tvField(
                                      theme, AppLocalizations.of(context)!.state, v(location?.state)),
                                  _tvField(
                                      theme, AppLocalizations.of(context)!.country, v(location?.country)),
                                  _tvField(
                                      theme, AppLocalizations.of(context)!.profilePincode, v(location?.pincode)),
                                ]),
                                const SizedBox(height: 12),
                                _tvDeleteAccountPanel(theme, userProvider),
                              ],
                            ),
                          ),
                        ),
                      ),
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

  Widget _tvSummaryPanel(ThemeData theme, dynamic user) {
    final profilePhotoUrl = normalizeNetworkImageUrl(user.profilePhoto);
    final name = [user.firstName, user.lastName]
        .where((s) => s != null && s.toString().trim().isNotEmpty)
        .join(' ');
    const avatarSize = 64.0;

    Widget fallback() => Image.asset(
          ImageConstant.profile,
          width: avatarSize,
          height: avatarSize,
          fit: BoxFit.cover,
        );

    return TvPanel(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Center(
            child: Hero(
              tag: "profile",
              child: Stack(
                clipBehavior: Clip.none,
                children: [
                  Container(
                    width: avatarSize,
                    height: avatarSize,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: theme.scaffoldBackgroundColor,
                      border: Border.all(color: theme.primaryColor, width: 2),
                    ),
                    child: ClipOval(
                      child: profilePhotoUrl.isEmpty
                          ? fallback()
                          : Image.network(
                              profilePhotoUrl,
                              width: avatarSize,
                              height: avatarSize,
                              fit: BoxFit.cover,
                              errorBuilder: (_, __, ___) => fallback(),
                            ),
                    ),
                  ),
                  if (user.verified ?? false)
                    Positioned(
                      bottom: 0,
                      right: 0,
                      child: Container(
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: theme.cardColor,
                        ),
                        child: const Icon(
                          Icons.verified,
                          color: Colors.blue,
                          size: 14,
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 10),
          Text(
            name.isNotEmpty ? name : AppLocalizations.of(context)!.profileUserFallback,
            textAlign: TextAlign.center,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: theme.canvasColor,
              fontSize: 15,
              fontWeight: FontWeight.w800,
            ),
          ),
          if ((user.mobileNumber ?? '').toString().trim().isNotEmpty) ...[
            const SizedBox(height: 3),
            Text(
              user.mobileNumber.toString(),
              textAlign: TextAlign.center,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TvDesign.caption(theme),
            ),
          ],
          const SizedBox(height: 14),
          TvCompactButton(
            label: AppLocalizations.of(context)!.editProfile,
            icon: Icons.person_outline,
            expand: true,
            autofocus: true,
            onPressed: _openEditProfile,
          ),
          const SizedBox(height: 8),
          TvCompactButton(
            label: AppLocalizations.of(context)!.editAddress,
            icon: Icons.location_on_outlined,
            expand: true,
            primary: false,
            onPressed: _showEditAddressDialog,
          ),
        ],
      ),
    );
  }

  /// Read-only fields laid out two per row.
  Widget _tvSection(ThemeData theme, String title, List<Widget> fields) {
    final rows = <Widget>[];
    for (var i = 0; i < fields.length; i += 2) {
      if (rows.isNotEmpty) rows.add(const SizedBox(height: 10));
      rows.add(
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(child: fields[i]),
            const SizedBox(width: 12),
            Expanded(
              child: i + 1 < fields.length
                  ? fields[i + 1]
                  : const SizedBox.shrink(),
            ),
          ],
        ),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        TvSectionHeader(title, padding: const EdgeInsets.fromLTRB(4, 0, 4, 6)),
        TvPanel(
          padding: const EdgeInsets.all(12),
          child: Column(children: rows),
        ),
      ],
    );
  }

  Widget _tvField(ThemeData theme, String label, String value) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          label,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TvDesign.caption(theme),
        ),
        const SizedBox(height: 3),
        Text(
          value,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            color: theme.canvasColor,
            fontSize: 12.5,
            fontWeight: FontWeight.w600,
          ),
        ),
      ],
    );
  }

  Widget _tvDeleteAccountPanel(ThemeData theme, UserProvider userProvider) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        TvSectionHeader(
          AppLocalizations.of(context)!.accountDeletion,
          padding: const EdgeInsets.fromLTRB(4, 0, 4, 6),
        ),
        TvPanel(
          padding: const EdgeInsets.all(12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Icon(
                    Icons.warning_amber_rounded,
                    color: Colors.redAccent,
                    size: 18,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      AppLocalizations.of(context)!.profileDeleteAccountInfo,
                      style: TextStyle(
                        color: theme.canvasColor.withValues(alpha: 0.74),
                        height: 1.4,
                        fontSize: 11.5,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  TvCompactButton(
                    label: AppLocalizations.of(context)!.profileDeletionInfo,
                    icon: Icons.open_in_new,
                    primary: false,
                    onPressed: _isDeletingAccount ? null : _openDeletionPage,
                  ),
                  const SizedBox(width: 10),
                  TvCompactButton(
                    label: _isDeletingAccount ? AppLocalizations.of(context)!.profileDeleting : AppLocalizations.of(context)!.profileDelete,
                    icon: Icons.delete_forever,
                    danger: true,
                    loading: _isDeletingAccount,
                    onPressed: () => _confirmAndDeleteAccount(userProvider),
                  ),
                ],
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _profileHeader(dynamic user, ThemeData theme) {
    final profilePhotoUrl = normalizeNetworkImageUrl(user.profilePhoto);

    return Center(
      child: Hero(
        tag: "profile",
        child: Stack(
          alignment: Alignment.center,
          children: [
            CircleAvatar(
              radius: 50,
              backgroundColor: theme.cardColor,
              child: ClipOval(
                child: profilePhotoUrl.isEmpty
                    ? Image.asset(
                        ImageConstant.profile,
                        width: 100,
                        height: 100,
                        fit: BoxFit.cover,
                      )
                    : Image.network(
                        profilePhotoUrl,
                        width: 100,
                        height: 100,
                        fit: BoxFit.cover,
                        errorBuilder: (_, __, ___) => Image.asset(
                          ImageConstant.profile,
                          width: 100,
                          height: 100,
                          fit: BoxFit.cover,
                        ),
                      ),
              ),
            ),
            (user.verified ?? false)
                ? Positioned(
                    bottom: 8,
                    right: 8,
                    child: Container(
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: theme.scaffoldBackgroundColor,
                      ),
                      child: Icon(
                        Icons.verified,
                        color: Colors.blue,
                        size: 18,
                      ),
                    ),
                  )
                : SizedBox(),
          ],
        ),
      ),
    );
  }

  Widget _card({required ThemeData theme, required List<Widget> children}) {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: theme.cardColor,
        borderRadius: BorderRadius.circular(16),
      ),
      child: Column(children: children),
    );
  }

  Widget _editButtons(ThemeData theme) {
    return Row(
      children: [
        Expanded(
          child: _actionButton(
            theme,
            icon: Icons.person_outline,
            label: AppLocalizations.of(context)!.editProfile,
            onPressed: _openEditProfile,
          ),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: _actionButton(
            theme,
            icon: Icons.location_on_outlined,
            label: AppLocalizations.of(context)!.editAddress,
            onPressed: _showEditAddressDialog,
          ),
        ),
      ],
    );
  }

  Widget _deleteAccountCard(ThemeData theme, UserProvider userProvider) {
    return _card(
      theme: theme,
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(
              Icons.warning_amber_rounded,
              color: Colors.redAccent,
              size: 22,
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                AppLocalizations.of(context)!.profileDeleteAccountInfo,
                style: TextStyle(
                  color: theme.canvasColor.withOpacity(0.74),
                  height: 1.45,
                  fontSize: 13,
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 14),
        Row(
          children: [
            Expanded(
              child: OttTvFocus(
                borderRadius: 10,
                scale: 1.02,
                semanticLabel: AppLocalizations.of(context)!.profileDeletionInfo,
                onTap: _isDeletingAccount ? null : _openDeletionPage,
                child: OutlinedButton.icon(
                  onPressed: _isDeletingAccount ? null : _openDeletionPage,
                  icon: const Icon(Icons.open_in_new, size: 18),
                  label: Text(AppLocalizations.of(context)!.profileDeletionInfo),
                  style: OutlinedButton.styleFrom(
                    foregroundColor: theme.primaryColor,
                    side:
                        BorderSide(color: theme.primaryColor.withOpacity(0.45)),
                    padding: const EdgeInsets.symmetric(vertical: 14),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(10),
                    ),
                  ),
                ),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: OttTvFocus(
                borderRadius: 10,
                scale: 1.02,
                semanticLabel: "Delete Account",
                onTap: _isDeletingAccount
                    ? null
                    : () => _confirmAndDeleteAccount(userProvider),
                child: ElevatedButton.icon(
                  onPressed: _isDeletingAccount
                      ? null
                      : () => _confirmAndDeleteAccount(userProvider),
                  icon: _isDeletingAccount
                      ? const SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: Colors.white,
                          ),
                        )
                      : const Icon(Icons.delete_forever, size: 18),
                  label: Text(_isDeletingAccount ? AppLocalizations.of(context)!.profileDeleting : AppLocalizations.of(context)!.profileDelete),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: Colors.redAccent,
                    foregroundColor: Colors.white,
                    padding: const EdgeInsets.symmetric(vertical: 14),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(10),
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ],
    );
  }

  Future<void> _openDeletionPage() async {
    final opened = await launchUrl(
      Uri.parse(AppConstant.accountDeletionUrl),
      mode: LaunchMode.externalApplication,
      webOnlyWindowName: '_blank',
    );

    if (!opened && mounted) {
      CustomToast.show(
        context,
        AppLocalizations.of(context)!.profileUnableOpenAccountDeletion,
        isSuccess: false,
      );
    }
  }

  Future<void> _confirmAndDeleteAccount(UserProvider userProvider) async {
    final id = userProvider.userObj.id ?? 0;
    if (id <= 0) {
      CustomToast.show(
        context,
        AppLocalizations.of(context)!.profileAccountNotFound,
        isSuccess: false,
      );
      return;
    }

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) {
        final theme = Theme.of(dialogContext);
        return AlertDialog(
          backgroundColor: theme.scaffoldBackgroundColor,
          title: Text(AppLocalizations.of(context)!.profileDeleteAccountTitle),
          content: Text(
            AppLocalizations.of(context)!.profileDeleteAccountConfirm,
            style: TextStyle(color: theme.canvasColor.withOpacity(0.78)),
          ),
          actions: [
            OttTvFocus(
              // Android TV: start on the safe choice.
              autofocus: ResponsiveWidget.isAndroidTv(dialogContext),
              borderRadius: 8,
              scale: 1.05,
              semanticLabel: "Cancel deletion",
              onTap: () => Navigator.of(dialogContext).pop(false),
              child: TextButton(
                onPressed: () => Navigator.of(dialogContext).pop(false),
                child: Text(
                  AppLocalizations.of(context)!.cancel,
                  style: TextStyle(color: theme.canvasColor),
                ),
              ),
            ),
            OttTvFocus(
              borderRadius: 8,
              scale: 1.05,
              semanticLabel: "Confirm Delete",
              onTap: () => Navigator.of(dialogContext).pop(true),
              child: ElevatedButton(
                onPressed: () => Navigator.of(dialogContext).pop(true),
                style: ElevatedButton.styleFrom(
                  backgroundColor: Colors.redAccent,
                  foregroundColor: Colors.white,
                ),
                child: Text(AppLocalizations.of(context)!.profileDelete),
              ),
            ),
          ],
        );
      },
    );

    if (confirmed != true || !mounted) return;

    setState(() => _isDeletingAccount = true);
    try {
      await userProvider.deleteUser(id);
      if (!mounted) return;
      CustomToast.show(
        context,
        AppLocalizations.of(context)!.profileAccountDeleted,
        isSuccess: true,
      );
      await SessionManager.instance.performLogout(context);
    } catch (_) {
      if (!mounted) return;
      CustomToast.show(
        context,
        AppLocalizations.of(context)!.profileUnableDeleteAccount,
        isSuccess: false,
      );
    } finally {
      if (mounted) {
        setState(() => _isDeletingAccount = false);
      }
    }
  }

  Widget _actionButton(
    ThemeData theme, {
    required IconData icon,
    required String label,
    required VoidCallback onPressed,
  }) {
    return OttTvFocus(
      borderRadius: 10,
      scale: 1.02,
      semanticLabel: label,
      onTap: onPressed,
      child: ElevatedButton.icon(
        style: ElevatedButton.styleFrom(
          backgroundColor: theme.primaryColor,
          foregroundColor: Colors.white,
          padding: const EdgeInsets.symmetric(vertical: 14, horizontal: 12),
          shape:
              RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
        ),
        onPressed: onPressed,
        icon: Icon(icon, size: 18),
        label: Text(
          label,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(fontWeight: FontWeight.w600),
        ),
      ),
    );
  }

  Future<void> _openEditProfile() async {
    await Navigator.push(
      context,
      MaterialPageRoute(builder: (_) => const EditProfilePage()),
    );

    if (!mounted) return;
    final provider = context.read<UserProvider>();
    final id = provider.userObj.id ?? 0;
    if (id > 0) {
      await provider.getUserById(id);
    }
  }

  Future<void> _showEditAddressDialog() async {
    final formKey = GlobalKey<FormState>();
    final userProvider = context.read<UserProvider>();
    final location = userProvider.userObj.location;

    await userProvider.loadCountryOptions();
    if ((location?.country ?? "").trim().isNotEmpty) {
      await userProvider.loadStateOptionsByCountry(location!.country!);
    }

    userProvider.officeBuildingController.text =
        location?.officeBuilding ?? location?.area ?? "";
    userProvider.countryController.text = location?.country ?? "";
    userProvider.stateController.text = location?.state ?? "";
    userProvider.districtController.text = location?.district ?? "";
    userProvider.cityController.text = location?.city ?? location?.taluka ?? "";
    userProvider.pinCodeDateController.text = location?.pincode ?? "";

    if (!mounted) return;
    await showDialog(
      context: context,
      builder: (dialogContext) {
        return Consumer<UserProvider>(
          builder: (context, provider, _) {
            final selectedThemeData = Theme.of(context);

            final isAndroidTv = ResponsiveWidget.isAndroidTv(context);

            return AlertDialog(
              backgroundColor: selectedThemeData.scaffoldBackgroundColor,
              title: Text(AppLocalizations.of(context)!.editAddress),
              // Android TV: compact title and a fixed form width that fits
              // the 540 px canvas.
              titleTextStyle: isAndroidTv
                  ? TvDesign.sectionTitle(selectedThemeData)
                      .copyWith(fontSize: 16)
                  : null,
              insetPadding: isAndroidTv
                  ? const EdgeInsets.symmetric(horizontal: 40, vertical: 20)
                  : null,
              contentPadding: isAndroidTv
                  ? const EdgeInsets.fromLTRB(20, 12, 20, 4)
                  : null,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(12),
              ),
              content: SingleChildScrollView(
                child: Form(
                  key: formKey,
                  child: SizedBox(
                    width: isAndroidTv ? 440 : null,
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        CustomTextField(
                          textInputType: TextInputType.text,
                          controller: provider.officeBuildingController,
                          label: AppLocalizations.of(context)!.profileAddress,
                          hintText: AppLocalizations.of(context)!.profileSearchAddress,
                          prefixIcon: Icon(
                            Icons.location_on_outlined,
                            color: selectedThemeData.canvasColor,
                          ),
                          autofocus: ResponsiveWidget.isTabletOrTv(context),
                          isValidator: false,
                          onValueChange: provider.searchAddressSuggestions,
                        ),
                        const SizedBox(height: 8),
                        OttTvFocus(
                          borderRadius: 8,
                          onTap: provider.isFetchingCurrentLocation
                              ? null
                              : provider.useCurrentLocationFromGoogle,
                          child: OutlinedButton.icon(
                            onPressed: provider.isFetchingCurrentLocation
                                ? null
                                : provider.useCurrentLocationFromGoogle,
                            style: OutlinedButton.styleFrom(
                              foregroundColor: selectedThemeData.primaryColor,
                              side: BorderSide(
                                color: selectedThemeData.primaryColor,
                              ),
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(8),
                              ),
                            ),
                            icon: provider.isFetchingCurrentLocation
                                ? SizedBox(
                                    width: 18,
                                    height: 18,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2,
                                      color: selectedThemeData.primaryColor,
                                    ),
                                  )
                                : const Icon(Icons.my_location),
                            label: Text(
                              provider.isFetchingCurrentLocation
                                  ? AppLocalizations.of(context)!.profileFetchingLocation
                                  : AppLocalizations.of(context)!.profileUseCurrentLocation,
                            ),
                          ),
                        ),
                        if (provider.addressSuggestions.isNotEmpty)
                          Container(
                            margin: const EdgeInsets.only(top: 6, bottom: 8),
                            decoration: BoxDecoration(
                              color: selectedThemeData.cardColor,
                              borderRadius: BorderRadius.circular(8),
                              border: Border.all(
                                color: selectedThemeData.primaryColor
                                    .withOpacity(0.25),
                              ),
                            ),
                            child: ListView.separated(
                              shrinkWrap: true,
                              physics: const NeverScrollableScrollPhysics(),
                              itemCount: provider.addressSuggestions.length,
                              separatorBuilder: (_, __) => Divider(
                                height: 1,
                                color: selectedThemeData.canvasColor
                                    .withOpacity(0.08),
                              ),
                              itemBuilder: (context, index) {
                                final suggestion =
                                    provider.addressSuggestions[index];
                                return OttTvFocus(
                                  borderRadius: 6,
                                  onTap: () {
                                    provider.selectAddressSuggestion(suggestion);
                                  },
                                  child: ListTile(
                                    dense: true,
                                    leading: Icon(
                                      Icons.place_outlined,
                                      color: selectedThemeData.primaryColor,
                                    ),
                                    title: Text(
                                      suggestion['description'] ?? '',
                                      style: TextStyle(
                                        color: selectedThemeData.canvasColor,
                                        fontSize: 13,
                                      ),
                                    ),
                                    onTap: () {
                                      provider
                                          .selectAddressSuggestion(suggestion);
                                    },
                                  ),
                                );
                              },
                            ),
                          ),
                        _buildEditableLocationDropdown(
                          context: context,
                          selectedThemeData: selectedThemeData,
                          controller: provider.countryController,
                          label: AppLocalizations.of(context)!.country,
                          hintText: AppLocalizations.of(context)!.profileEnterCountry,
                          options: provider.countryOptions,
                          onChanged: (value) {
                            if (value.trim().isEmpty) {
                              provider.loadStateOptionsByCountry('');
                            }
                          },
                          onFieldSubmitted: provider.loadStateOptionsByCountry,
                          onOptionSelected: provider.loadStateOptionsByCountry,
                        ),
                        _buildEditableLocationDropdown(
                          context: context,
                          selectedThemeData: selectedThemeData,
                          controller: provider.stateController,
                          label: AppLocalizations.of(context)!.state,
                          hintText: AppLocalizations.of(context)!.profileEnterState,
                          options: provider.stateOptions,
                          onChanged: (value) {
                            if (value.trim().isEmpty) {
                              provider.loadDistrictOptionsByState('');
                            }
                          },
                          onFieldSubmitted: provider.loadDistrictOptionsByState,
                          onOptionSelected: provider.loadDistrictOptionsByState,
                        ),
                        _buildEditableLocationDropdown(
                          context: context,
                          selectedThemeData: selectedThemeData,
                          controller: provider.districtController,
                          label: AppLocalizations.of(context)!.district,
                          hintText: AppLocalizations.of(context)!.profileEnterDistrict,
                          options: provider.districtOptions,
                          onChanged: (value) {
                            if (value.trim().isEmpty) {
                              provider.loadTalukaOptionsByDistrict('');
                            }
                          },
                          onFieldSubmitted: provider.loadTalukaOptionsByDistrict,
                          onOptionSelected: provider.loadTalukaOptionsByDistrict,
                        ),
                        _buildEditableLocationDropdown(
                          context: context,
                          selectedThemeData: selectedThemeData,
                          controller: provider.cityController,
                          label: AppLocalizations.of(context)!.profileCity,
                          hintText: AppLocalizations.of(context)!.profileEnterCity,
                          options: provider.talukaOptions,
                        ),
                        _buildEditableLocationDropdown(
                          context: context,
                          selectedThemeData: selectedThemeData,
                          controller: provider.pinCodeDateController,
                          label: AppLocalizations.of(context)!.profilePincode,
                          hintText: AppLocalizations.of(context)!.profileEnterPincode,
                          options: provider.pincodeOptions,
                          keyboardType: TextInputType.number,
                          isRequired: false,
                        ),
                      ],
                    ),
                  ),
                ),
              ),
              actions: [
                OttTvFocus(
                  borderRadius: 6,
                  onTap: () => Navigator.of(dialogContext).pop(),
                  child: TextButton(
                    onPressed: () => Navigator.of(dialogContext).pop(),
                    child: Text(
                      AppLocalizations.of(context)!.cancel,
                      style: TextStyle(color: selectedThemeData.canvasColor),
                    ),
                  ),
                ),
                OttTvFocus(
                  borderRadius: 6,
                  onTap: () =>
                      _saveAddress(formKey, provider, dialogContext),
                  child: ElevatedButton(
                    style: ElevatedButton.styleFrom(
                      backgroundColor: selectedThemeData.primaryColor,
                      foregroundColor: Colors.white,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(6),
                      ),
                    ),
                    onPressed: () =>
                        _saveAddress(formKey, provider, dialogContext),
                    child: Text(AppLocalizations.of(context)!.save),
                  ),
                ),
              ],
            );
          },
        );
      },
    );
  }

  /// Save action of the Edit Address dialog (shared by the remote/OK handler
  /// and the button's own press handler).
  Future<void> _saveAddress(
    GlobalKey<FormState> formKey,
    UserProvider provider,
    BuildContext dialogContext,
  ) async {
    if (!formKey.currentState!.validate()) return;
    final result = await provider.updateUserLocation();
    if (!mounted) return;

    if (result['success'] == true) {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool('isLoggedIn', true);
      if (!mounted) return;
      CustomToast.show(
        context,
        AppLocalizations.of(context)!.profileAddressUpdated,
        isSuccess: true,
      );
      Navigator.of(dialogContext).pop();
    } else {
      CustomToast.show(
        context,
        AppLocalizations.of(context)!
            .homeFailureMessage('${result['message']}'),
        isSuccess: false,
      );
    }
  }

  Widget _buildEditableLocationDropdown({
    required BuildContext context,
    required ThemeData selectedThemeData,
    required TextEditingController controller,
    required String label,
    required String hintText,
    required List<String> options,
    TextInputType keyboardType = TextInputType.text,
    bool isRequired = true,
    ValueChanged<String>? onChanged,
    ValueChanged<String>? onFieldSubmitted,
    ValueChanged<String>? onOptionSelected,
  }) {
    final cleanOptions =
        options.where((option) => option.trim().isNotEmpty).toSet().toList();

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: CustomTextField(
        controller: controller,
        label: label,
        hintText: hintText,
        textInputType: keyboardType,
        isValidator: isRequired,
        onValueChange: onChanged,
        onFieldSubmitted: onFieldSubmitted,
        suffixWidget: PopupMenuButton<String>(
          icon: Icon(
            Icons.arrow_drop_down,
            color: selectedThemeData.primaryColor,
          ),
          color: selectedThemeData.cardColor,
          enabled: cleanOptions.isNotEmpty,
          onSelected: (value) {
            controller.text = value;
            if (onOptionSelected != null) {
              onOptionSelected(value);
            }
          },
          itemBuilder: (context) {
            if (cleanOptions.isEmpty) {
              return [
                PopupMenuItem<String>(
                  enabled: false,
                  child: Text(
                    AppLocalizations.of(context)!.profileNoOptionsAvailable,
                    style: TextStyle(
                      color: selectedThemeData.canvasColor.withOpacity(0.7),
                    ),
                  ),
                ),
              ];
            }

            return cleanOptions
                .map(
                  (option) => PopupMenuItem<String>(
                    value: option,
                    child: Text(
                      option,
                      style: TextStyle(
                        color: selectedThemeData.canvasColor,
                      ),
                    ),
                  ),
                )
                .toList();
          },
        ),
      ),
    );
  }

  static Widget _sectionTitle(ThemeData theme, String title) {
    return Text(
      title,
      style: TextStyle(
        fontWeight: FontWeight.w600,
        fontSize: 15,
        color: theme.canvasColor,
      ),
    );
  }

  Widget _inputTile(ThemeData theme, String label, String value,
      {String? trailing}) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          label,
          style: TextStyle(
              fontSize: 12, color: theme.canvasColor.withOpacity(0.7)),
        ),
        const SizedBox(height: 6),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 14),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: theme.dividerColor.withOpacity(0.5)),
          ),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  value,
                  style: TextStyle(fontSize: 14, color: theme.canvasColor),
                ),
              ),
              /* if (trailing != null)
                Text(
                  trailing,
                  style: TextStyle(
                      color: theme.primaryColor, fontWeight: FontWeight.w600),
                ) */
            ],
          ),
        )
      ],
    );
  }

  Widget _chipSelector(ThemeData theme, String title, List<String> options,
      {required String selected}) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(title,
            style: TextStyle(
                fontSize: 12, color: theme.canvasColor.withOpacity(0.7))),
        const SizedBox(height: 8),
        Row(
          children: options.map((e) {
            final isSelected = e == selected;
            return Padding(
              padding: const EdgeInsets.only(right: 10),
              child: Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(
                      color: isSelected
                          ? theme.primaryColor
                          : theme.dividerColor.withOpacity(0.5)),
                  color: isSelected
                      ? theme.primaryColor.withOpacity(0.08)
                      : theme.cardColor,
                ),
                child: Text(
                  e,
                  style: TextStyle(
                    color: isSelected ? theme.primaryColor : theme.canvasColor,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ),
            );
          }).toList(),
        )
      ],
    );
  }

  Widget _bottomButton(ThemeData theme) {
    return Positioned(
      bottom: 0,
      left: 0,
      right: 0,
      child: Container(
        padding: const EdgeInsets.all(14),
        color: theme.scaffoldBackgroundColor,
        child: ElevatedButton(
          style: ElevatedButton.styleFrom(
            backgroundColor: theme.primaryColor,
            padding: const EdgeInsets.symmetric(vertical: 16),
            shape:
                RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
          ),
          onPressed: () {},
          child: Text(
            AppLocalizations.of(context)!.profileSaveChanges,
            style: const TextStyle(fontSize: 16),
          ),
        ),
      ),
    );
  }

  String _genderLabel(String? gender) {
    final g = (gender ?? '').trim().toLowerCase();
    if (g == 'female' || g == 'woman') return 'Woman';
    if (g == 'male' || g == 'man') return 'Man';
    return '';
  }
}
