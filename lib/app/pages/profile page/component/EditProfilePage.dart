import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:ott/app/core/constant/image_constant.dart';
import 'package:ott/app/core/utils/email_validator.dart';
import 'package:ott/app/core/utils/sharepreferences.dart';
import 'package:ott/app/pages/profile%20page/component/profile_detail_shell.dart';
import 'package:ott/app/provider/themeProvider.dart';
import 'package:ott/app/widgets/customtextfield.dart';
import 'package:ott/app/widgets/month_year_picker_dialog.dart';
import 'package:ott/app/widgets/ott_tv_focus.dart';
import 'package:ott/app/widgets/tv/tv_design.dart';
import 'package:ott/device/utils/ResponsiveWidget.dart';
import 'package:ott/l10n/app_localizations.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../../../provider/userProvider.dart';
import '../../../widgets/show_toast.dart';
import 'package:ott/app/widgets/filmytell_app_bar.dart';

class EditProfilePage extends StatefulWidget {
  const EditProfilePage({super.key});

  @override
  State<EditProfilePage> createState() => _EditProfilePageState();
}

class _EditProfilePageState extends State<EditProfilePage> {
  final _formKey = GlobalKey<FormState>();
  final _nameFocusNode = FocusNode(debugLabel: 'edit-name');
  final _emailFocusNode = FocusNode(debugLabel: 'edit-email');
  final _dobFocusNode = FocusNode(debugLabel: 'edit-dob');

  @override
  void initState() {
    super.initState();
    final userProvider = Provider.of<UserProvider>(context, listen: false);
    final first = (userProvider.userObj.firstName ?? '').trim();
    final last = (userProvider.userObj.lastName ?? '').trim();
    final currentFullName = '$first $last'.trim();
    if (currentFullName.isNotEmpty) {
      userProvider.nameController.text = currentFullName;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      getData();
    });
  }

  @override
  void dispose() {
    _nameFocusNode.dispose();
    _emailFocusNode.dispose();
    _dobFocusNode.dispose();
    super.dispose();
  }

  Future<void> getData() async {
    final localSharePreferences = LocalSharePreferences();
    final user = await localSharePreferences.getUser();
    if (!mounted) return;
    final userProvider = Provider.of<UserProvider>(context, listen: false);
    await userProvider.hydrateFromCache();
    if (!mounted) return;
    if (user != null) {
      await userProvider.getUserById(user.id!);
      if (!mounted) return;
      if (userProvider.nameController.text.trim().isEmpty) {
        final first = (userProvider.userObj.firstName ?? '').trim();
        final last = (userProvider.userObj.lastName ?? '').trim();
        final currentFullName = '$first $last'.trim();
        if (currentFullName.isNotEmpty) {
          userProvider.nameController.text = currentFullName;
        }
      }
    }
  }

  Future<void> _handleBackPress(
    BuildContext context,
    UserProvider userProvider,
    ThemeData selectedThemeData,
  ) async {
    final lang = AppLocalizations.of(context)!;
    final shouldPop = await showDialog<bool>(
      context: context,
      builder: (BuildContext dialogContext) {
        return Dialog(
          backgroundColor: selectedThemeData.cardColor,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(16),
          ),
          child: Padding(
            padding: const EdgeInsets.all(20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  lang.profileDiscardChangesTitle,
                  style: TextStyle(
                    color: selectedThemeData.canvasColor,
                    fontSize: 18,
                    fontWeight: FontWeight.bold,
                  ),
                ),
                const SizedBox(height: 12),
                Text(
                  lang.profileDiscardChangesBody,
                  style: TextStyle(
                    color: selectedThemeData.canvasColor.withOpacity(0.8),
                    fontSize: 14,
                  ),
                ),
                const SizedBox(height: 24),
                Row(
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: [
                    OttTvFocus(
                      borderRadius: 8,
                      onTap: () => Navigator.of(dialogContext).pop(false),
                      child: TextButton(
                        onPressed: () => Navigator.of(dialogContext).pop(false),
                        child: Text(
                          lang.cancel,
                          style: TextStyle(color: selectedThemeData.canvasColor),
                        ),
                      ),
                    ),
                    const SizedBox(width: 12),
                    OttTvFocus(
                      borderRadius: 8,
                      onTap: () {
                        _discardEdits(userProvider);
                        Navigator.of(dialogContext).pop(true);
                      },
                      child: ElevatedButton(
                        style: ElevatedButton.styleFrom(
                          backgroundColor: selectedThemeData.primaryColor,
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(8),
                          ),
                        ),
                        onPressed: () {
                          _discardEdits(userProvider);
                          Navigator.of(dialogContext).pop(true);
                        },
                        child: Text(
                          lang.profileDiscard,
                          style: const TextStyle(color: Colors.white),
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
    if ((shouldPop ?? false) && mounted) {
      Navigator.of(context).pop();
    }
  }

  /// Discards unsaved edits: photo and the name field go back to the saved
  /// profile values.
  void _discardEdits(UserProvider userProvider) {
    userProvider.profileController.clear();
    final first = (userProvider.userObj.firstName ?? '').trim();
    final last = (userProvider.userObj.lastName ?? '').trim();
    userProvider.nameController.text = '$first $last'.trim();
  }

  /// Picks and uploads a profile photo; a failed upload is shown once.
  Future<void> _pickAndUploadPhoto(UserProvider userProvider) async {
    final failure = await userProvider.pickImage();
    if (failure == null || !mounted) return;
    CustomToast.show(
      context,
      failure.message(AppLocalizations.of(context)!),
      isSuccess: false,
    );
  }

  @override
  Widget build(BuildContext context) {
    var themeProvider = Provider.of<ThemeProvider>(context);
    var selectedThemeData = themeProvider.getTheme;
    UserProvider userProvider = Provider.of<UserProvider>(context);
    final lang = AppLocalizations.of(context)!;
    final cachedPhoto = userProvider.userObj.profilePhoto ?? '';
    final ImageProvider avatarImage =
        userProvider.profileController.text.isNotEmpty
            ? NetworkImage(userProvider.profileController.text)
            : cachedPhoto.isNotEmpty
                ? NetworkImage(cachedPhoto)
                : AssetImage(ImageConstant.profile);

    // Android TV: compact two-column form on the 540 px canvas.
    if (ResponsiveWidget.isAndroidTv(context)) {
      return _buildTv(userProvider, selectedThemeData, avatarImage);
    }

    return Scaffold(
      backgroundColor: selectedThemeData.scaffoldBackgroundColor,
      appBar: FilmytellAppBar(
        title: lang.editProfile,
        leading: OttTvFocus(
          borderRadius: 20,
          onTap: () => _handleBackPress(context, userProvider, selectedThemeData),
          child: IconButton(
            icon: const Icon(Icons.arrow_back_ios_new_sharp, color: Colors.white),
            onPressed: () => _handleBackPress(context, userProvider, selectedThemeData),
          ),
        ),
      ),
      body: Center(
        child: Padding(
          padding: const EdgeInsets.all(16.0),
          child: Form(
            key: _formKey,
            child: SingleChildScrollView(
              child: SizedBox(
                width:
                    ResponsiveWidget.isMobile(context) ? double.infinity : 400,
                child: Column(
                  children: [
                    const SizedBox(height: 20),
                    Stack(
                      alignment: Alignment.bottomRight,
                      children: [
                        Hero(
                          tag: 'profile',
                          child: CircleAvatar(
                            radius: 50,
                            backgroundColor: selectedThemeData.cardColor,
                            backgroundImage: avatarImage,
                          ),
                        ),
                        OttTvFocus(
                          borderRadius: 25,
                          scale: 1.1,
                          semanticLabel: 'Change profile picture',
                          onTap: userProvider.isUploading
                              ? null
                              : () => _pickAndUploadPhoto(userProvider),
                          child: InkWell(
                            onTap: userProvider.isUploading
                                ? null
                                : () => _pickAndUploadPhoto(userProvider),
                            child: Container(
                              decoration: BoxDecoration(
                                shape: BoxShape.circle,
                                color: selectedThemeData.cardColor,
                                border: Border.all(
                                  color: selectedThemeData.canvasColor,
                                  width: 0.5,
                                ),
                              ),
                              padding: const EdgeInsets.all(8.0),
                              child: Icon(
                                Icons.edit,
                                color: selectedThemeData.canvasColor,
                                size: 20,
                              ),
                            ),
                          ),
                        ),
                        if (userProvider.isUploading)
                          Positioned.fill(
                            child: DecoratedBox(
                              decoration: BoxDecoration(
                                color: Colors.black.withOpacity(0.35),
                                shape: BoxShape.circle,
                              ),
                              child: const Center(
                                child: CircularProgressIndicator(),
                              ),
                            ),
                          ),
                      ],
                    ),
                    const SizedBox(height: 20),
                    ..._buildFields(userProvider),
                    const SizedBox(height: 30),
                    OttTvFocus(
                      borderRadius: 6,
                      scale: 1.02,
                      semanticLabel: "Save profile",
                      onTap: userProvider.isUploading
                          ? null
                          : () => _saveProfile(userProvider),
                      child: ElevatedButton(
                        style: ElevatedButton.styleFrom(
                          backgroundColor: selectedThemeData.primaryColor,
                          padding: const EdgeInsets.symmetric(vertical: 14),
                          shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(6)),
                        ),
                        onPressed: userProvider.isUploading
                            ? null
                            : () => _saveProfile(userProvider),
                        child: Center(
                          child: Text(
                            lang.save,
                            style: const TextStyle(
                                fontSize: 16,
                                fontWeight: FontWeight.bold,
                                color: Colors.white),
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(height: 30),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// Name, email and birth-date fields (shared by phone/web and Android TV).
  List<Widget> _buildFields(UserProvider userProvider) {
    final lang = AppLocalizations.of(context)!;
    return [
      CustomTextField(
        controller: userProvider.nameController,
        focusNode: _nameFocusNode,
        autofocus: ResponsiveWidget.isTabletOrTv(context),
        label: lang.profileName,
        hintText: (() {
          final first =
              (userProvider.userObj.firstName ?? '').trim();
          final last =
              (userProvider.userObj.lastName ?? '').trim();
          final fullName = '$first $last'.trim();
          return fullName.isNotEmpty
              ? fullName
              : lang.homeEnterYourName;
        })(),
        isValidator: false,
        textInputType: TextInputType.name,
        capitalization: TextCapitalization.words,
        textInputAction: TextInputAction.next,
        onFieldSubmitted: (_) => _emailFocusNode.requestFocus(),
      ),
      CustomTextField(
        controller: userProvider.emailController,
        focusNode: _emailFocusNode,
        label: lang.homeEmailOptional,
        isEmail: false,
        isValidator: false,
        // Once an error is shown, re-check on every edit so it clears as soon
        // as the address is valid.
        autovalidateMode: AutovalidateMode.onUserInteractionIfError,
        validator: (val) {
          final email = (val ?? '').trim();
          // Optional field; the saved address is not re-checked when only
          // other details change.
          if (email.isEmpty ||
              email == userProvider.userObj.emailId?.trim() ||
              isValidEmail(email)) {
            return null;
          }
          return lang.profileEnterValidEmail;
        },
        hintText:
            userProvider.userObj.emailId ?? lang.profileEnterValidEmail,
        textInputType: TextInputType.emailAddress,
        textInputAction: TextInputAction.next,
        onFieldSubmitted: (_) {
          _dobFocusNode.requestFocus();
          _selectDate(userProvider);
        },
      ),
      CustomTextField(
        controller: userProvider.dobController,
        focusNode: _dobFocusNode,
        label: lang.profileBirthDateMonthYear,
        isValidator: false,
        readOnly: true,
        suffixIcon: Icons.calendar_today_outlined,
        hintText: userProvider.userObj.dob != null
            ? userProvider.userObj.dob!.isNotEmpty
                ? userProvider.userObj.dob!
                : lang.profileSelectBirthMonthYear
            : lang.profileSelectBirthMonthYear,
        textInputType: TextInputType.datetime,
        onTap: () => _selectDate(userProvider),
      ),
    ];
  }

  // ===========================================================================
  // ANDROID TV
  // ===========================================================================

  Widget _buildTv(
    UserProvider userProvider,
    ThemeData theme,
    ImageProvider avatarImage,
  ) {
    void back() => _handleBackPress(context, userProvider, theme);
    void pickImage() => _pickAndUploadPhoto(userProvider);

    return Scaffold(
      backgroundColor: theme.scaffoldBackgroundColor,
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          TvDetailHeader(
            title: AppLocalizations.of(context)!.editProfile,
            onBack: back,
          ),
          Expanded(
            child: Align(
              alignment: Alignment.topLeft,
              child: ConstrainedBox(
                constraints: const BoxConstraints(
                  maxWidth: 720 + TvDesign.pageGutter * 2,
                ),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: TvDesign.pageGutter,
                  ),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      SizedBox(
                        width: 200,
                        child: TvPanel(
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              Center(
                                child: SizedBox(
                                  width: 80,
                                  height: 80,
                                  child: Stack(
                                    fit: StackFit.expand,
                                    children: [
                                      Hero(
                                        tag: 'profile',
                                        child: CircleAvatar(
                                          radius: 40,
                                          backgroundColor: theme.cardColor,
                                          backgroundImage: avatarImage,
                                        ),
                                      ),
                                      if (userProvider.isUploading)
                                        DecoratedBox(
                                          decoration: BoxDecoration(
                                            color: Colors.black
                                                .withValues(alpha: 0.35),
                                            shape: BoxShape.circle,
                                          ),
                                          child: const Center(
                                            child: SizedBox(
                                              width: 22,
                                              height: 22,
                                              child: CircularProgressIndicator(
                                                strokeWidth: 2.5,
                                              ),
                                            ),
                                          ),
                                        ),
                                    ],
                                  ),
                                ),
                              ),
                              const SizedBox(height: 14),
                              TvCompactButton(
                                label: 'Change photo',
                                icon: Icons.edit,
                                primary: false,
                                expand: true,
                                loading: userProvider.isUploading,
                                onPressed: pickImage,
                              ),
                            ],
                          ),
                        ),
                      ),
                      const SizedBox(width: 16),
                      Expanded(
                        child: Form(
                          key: _formKey,
                          child: ListView(
                            padding: const EdgeInsets.only(bottom: 20),
                            children: [
                              TvPanel(
                                padding:
                                    const EdgeInsets.fromLTRB(14, 6, 14, 14),
                                child: Column(
                                  crossAxisAlignment:
                                      CrossAxisAlignment.stretch,
                                  children: [
                                    ..._buildFields(userProvider),
                                    const SizedBox(height: 10),
                                    Align(
                                      alignment: Alignment.centerLeft,
                                      child: TvCompactButton(
                                        label: AppLocalizations.of(context)!
                                            .save,
                                        icon: Icons.check_rounded,
                                        loading: userProvider.isUploading,
                                        onPressed: () =>
                                            _saveProfile(userProvider),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _saveProfile(UserProvider userProvider) async {
    if (userProvider.profileController.text.isEmpty) {
      userProvider.profileController.text =
          userProvider.userObj.profilePhoto ?? '';
    }
    if (userProvider.emailController.text.isEmpty) {
      userProvider.emailController.text =
          userProvider.userObj.emailId ?? '';
    }
    final fullName = userProvider.nameController.text.trim();
    if (fullName.isNotEmpty) {
      final parts = fullName.split(RegExp(r'\s+'));
      userProvider.firstNameController.text = parts.first;
      userProvider.lastNameController.text =
          parts.length > 1 ? parts.sublist(1).join(' ') : '';
    } else {
      userProvider.firstNameController.text = '';
      userProvider.lastNameController.text = '';
    }
    if (userProvider.mobileController.text.isEmpty) {
      userProvider.mobileController.text =
          userProvider.userObj.mobileNumber ?? '';
    }
    if (userProvider.dobController.text.isEmpty) {
      userProvider.dobController.text =
          userProvider.userObj.dob ?? '';
    }
    if (!_formKey.currentState!.validate()) return;
    var result = await userProvider.updateUser();
    if (!mounted) return;
    if (result['success'] == true) {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool('isLoggedIn', true);
      if (!mounted) return;

      CustomToast.show(
        context,
        AppLocalizations.of(context)!.profileUpdatedSuccessfully,
        isSuccess: true,
      );
      Navigator.of(context).pop();
    } else {
      CustomToast.show(
        context,
        AppLocalizations.of(context)!
            .homeFailureMessage('${result['message']}'),
        isSuccess: false,
      );
    }
  }

  Future<void> _selectDate(UserProvider userProvider) async {
    final result = await showBirthMonthYearPicker(
      context: context,
      currentValue: userProvider.dobController.text,
    );

    if (result != null) {
      userProvider.setBirthMonthAndYear(
        result['month'] as String,
        result['year'] as int,
      );
    }
  }
}
