class ApiConstant {
  /// Production backend.
  static const String productionBaseUrl = "https://filmytell.com/ott/";

  /// Test server. The Mini-Series v2 episodes API and the playback
  /// preparation API are deployed here only (not on production).
  static const String testServerBaseUrl =
      "http://ec2-13-201-27-141.ap-south-1.compute.amazonaws.com:8080/ott/";

  /// Backend chosen at build time:
  ///   --dart-define=FILMYTELL_API_ENV=production | test
  /// Without the define, release builds always use production, so a store
  /// build can never point at the test server by accident. Debug and profile
  /// builds keep the test server, as this working copy did before (its
  /// intended environment is still to be confirmed).
  static const String apiEnvironment =
      String.fromEnvironment('FILMYTELL_API_ENV');
  static const bool _isReleaseBuild = bool.fromEnvironment('dart.vm.product');
  static const bool usesTestServer = apiEnvironment == 'test' ||
      (apiEnvironment != 'production' && !_isReleaseBuild);

  static const String baseUrl = testServerBaseUrl;

  static String legacyLogin = "${baseUrl}user/email/login2";
  static String sessionLogout = "${baseUrl}auth/session/logout";
  static String activeDevices = "${baseUrl}auth/session/devices";
  static String forceLogoutDevice(sessionRecordId) =>
      "${baseUrl}auth/session/devices/$sessionRecordId/logout";
  static String validatePlaybackSecurity =
      "${baseUrl}api/playback/security/validate";
  static String playbackPiracyEvent = "${baseUrl}api/playback/security/event";
  static String antiPiracyDevices = "${baseUrl}anti-piracy/devices";
  static String antiPiracyDevice(String deviceId) =>
      "${antiPiracyDevices}/${Uri.encodeComponent(deviceId)}";
  static const String signedPlaybackUrl =
      "${baseUrl}anti-piracy/playback/signed-url";
  static String playbackAnalytics = "${baseUrl}anti-piracy/playback/analytics";

  /// Completion-based attempt counting (opt-in; see PlaybackCompletionFeature).
  /// Starts a new watch, or refreshes CDN credentials when [sessionId] is set.
  static String completionSignedPlaybackUrl({String? sessionId}) =>
      sessionId == null || sessionId.isEmpty
          ? "${baseUrl}anti-piracy/playback/completion/signed-url"
          : "${baseUrl}anti-piracy/playback/completion/signed-url"
              "?sessionId=${Uri.encodeQueryComponent(sessionId)}";
  static String completionPlaybackProgress(String sessionId) =>
      "${baseUrl}anti-piracy/playback/completion/"
      "${Uri.encodeComponent(sessionId)}/progress";
  static String currentWatermark = "${baseUrl}watermark/current";
  static String registration = '${baseUrl}user/RegisterUser';

  //otp login
  static String sendOTP(mobileNum) =>
      "${baseUrl}userNew/SendOTPOnMobileWithRegistration?mobileNumber=$mobileNum";
  static String verifyOTP({
    required mobileNum,
    required otp,
    required deviceId,
    required deviceName,
    required deviceType,
    required appVersion,
    deviceMetadata,
    deviceToken,
    String? referralCode,
  }) {
    final query = <String, String>{
      'username': mobileNum.toString(),
      'mobileNumber': mobileNum.toString(),
      'otp': otp.toString(),
      'deviceId': deviceId.toString(),
      'deviceName': deviceName.toString(),
      'deviceType': deviceType.toString(),
      'appVersion': appVersion.toString(),
      if (deviceMetadata != null && deviceMetadata.toString().trim().isNotEmpty)
        'deviceMetadata': deviceMetadata.toString(),
      if (deviceToken != null && deviceToken.toString().trim().isNotEmpty)
        'deviceToken': deviceToken.toString(),
      if (referralCode != null && referralCode.trim().isNotEmpty)
        'referralCode': referralCode.trim(),
    };

    return Uri.parse("${baseUrl}userNew/VerifyOtpJWT")
        .replace(queryParameters: query)
        .toString();
  }

  static String getDashboardData =
      "${baseUrl}api/forUser/filter/content-list/type3?";
  static String getNewDashboardData = "${baseUrl}api/user/dashboard/filter/";

// increase views api
  static String addViewForMovie(movieId, userId) =>
      "${baseUrl}api/forUser/movie/$movieId/view?userId=$userId";
  static String addViewForEpisode(episodeId, userId) =>
      "${baseUrl}api/forUser/episode/$episodeId/view?userId=$userId";

  //update user
  static String editUserById(id) => "${baseUrl}userNew/updateUserBy/$id";
  static String getUserById(id) => "${baseUrl}user/getUser/$id";
  static String deleteUserById(id) => "${baseUrl}user/deleteUserBy/$id";

  // content
  static String getVideoById(id, userId) =>
      "${baseUrl}api/ContentList/getContentByIdAndUserId?id=$id&userId=$userId";
  static String getCastByContentId(contentId) =>
      "${baseUrl}api/Cast/getByContentId?contentId=$contentId";
  static String getCastByContentIdAndSeasonId(contentId, seasonId) =>
      "${baseUrl}api/Cast/getByContentIdAndSeasonId?contentId=$contentId&seasonId=$seasonId";
  static String getUpcomingVideo =
      "${baseUrl}api/foruser/upcomingmovie?isFeatured=true";
  static String searchContent(id, char) =>
      "${baseUrl}api/forUser/user/Content/getByAnyKey?userId=$id&keyword=$char";
  static String filterAndSortContent(id, lang, genre, rating) =>
      "${baseUrl}api/forUser/foruser/search/lag/gen/rating?userId=$id&language=$lang&genre=$genre&minRating=$rating";
  static String getTopTrendingContentLast7Days(userId) =>
      "${baseUrl}api/forUser/user/Content/TopTen?userId=$userId";
  static String publicTopTenContent =
      "${baseUrl}api/forUser/public/Content/TopTen";
  static String publicLatestContent({
    int page = 0,
    int size = 10,
    String? type,
  }) {
    final query = <String, String>{
      'page': page.toString(),
      'size': size.toString(),
      // The documented value is MINI_SERIES; the app labels it "MINI SERIES".
      if ((type ?? '').trim().isNotEmpty)
        'type': type!.trim().toUpperCase().replaceAll(RegExp(r'[\s-]+'), '_'),
    };
    return Uri.parse("${baseUrl}api/forUser/public/Content/Latest")
        .replace(queryParameters: query)
        .toString();
  }

  /// Public (anonymous) detail of one title; returns the object directly.
  /// [type]: MOVIE, SERIES, SHORT_FILM or MINI_SERIES.
  static String publicContentDetail({required String type, required int id}) {
    return Uri.parse("${baseUrl}api/forUser/public/Content/Detail").replace(
        queryParameters: {'type': type, 'id': id.toString()}).toString();
  }

  static String uploadImg = "${baseUrl}api/other/upload-file";

  // get all languges
  static String fetchLang = "${baseUrl}api/Languages/getAll";
  static String fetchGroupedLang = "${baseUrl}api/all/withGrouping";
  static String getLatestVersion = "${baseUrl}api/GetLatestVaersion";
  static String legalDocumentUrls = "${baseUrl}api/legal/document-urls";

  /// Wallet recharge order. [amount] is in rupees; the backend returns the
  /// order amount in paise. [operatingSystem] is `Android` or `WEB`.
  static String createWalletOrder(
    double amount,
    int userId, {
    String? operatingSystem,
    String? idempotencyKey,
  }) {
    final normalizedAmount =
        amount == amount.truncateToDouble() ? amount.toInt() : amount;
    final query = <String, String>{
      'amount': normalizedAmount.toString(),
      'purpose': 'WALLET_RECHARGE',
      'customerId': userId.toString(),
      if (operatingSystem != null) 'operatingSystem': operatingSystem,
      // One reference per recharge attempt, so a retried request after an
      // ambiguous failure can be deduplicated by the backend.
      if (idempotencyKey != null && idempotencyKey.isNotEmpty)
        'idempotencyKey': idempotencyKey,
    };
    return "${baseUrl}api/razorpay/create-order?${Uri(queryParameters: query).query}";
  }

  static String verifyWalletPayment = "${baseUrl}api/razorpay/verify-payment";

  /// GET: read the order's payment and wallet-credit state.
  /// POST (same URL): ask the backend to reconcile the order with Razorpay
  /// and credit it if captured. Recovery only, always the original order.
  static String walletRechargeStatus(String orderId) =>
      "${baseUrl}api/razorpay/recharge-status?${Uri(queryParameters: {
            'orderId': orderId
          }).query}";

  static String withdrawMoneyFromWallet(userId, amount, contentId) =>
      "${baseUrl}deduct?userId=$userId&amount=$amount&contentId=$contentId";
  static String getWalletBalanceByUserId(userId) =>
      "${baseUrl}wallet/balance/$userId";
  static String walletHistory(userId) =>
      "${baseUrl}api/walletHistory/user/%7BuserId%7D?userId=$userId";

  static String saveRatingAndReview = "${baseUrl}api/saveRatingAndRewiew";
  static String deleteRatingAndReview(id) =>
      "${baseUrl}api/deleteRatingAndRewiewBy/$id";
  static String getRatingAndReviewByContentId(contentId) =>
      "${baseUrl}api/content/$contentId";
  static String userPushNotifications(userId, pageNo, pageSize) =>
      "${baseUrl}api/notifications/user/$userId/push?pageNo=$pageNo&pageSize=$pageSize";

  static String sendEmail = "${baseUrl}api/email/send";

  static String raiseTicket = "${baseUrl}api/TicketRaised/add";
  static String deleteTicket(id) =>
      "${baseUrl}api/TicketRaised/deleteTicketRaisedBy/$id";
  static String getRaisedTicketByUserId(userId) =>
      "${baseUrl}api/TicketRaised/user/$userId";

  static String saveUserContent = "${baseUrl}api/save";
  static String getUserContent(
    id, {
    bool isGifted = false,
    bool isExpired = false,
  }) =>
      "${baseUrl}api/filter/remainingDays/$id?isGifted=$isGifted&isExpired=$isExpired";
  static String purchaseHistory(
    userId,
    fromDate,
    toDate,
    selectedType, {
    int? page,
    int? size,
  }) {
    final type = selectedType?.toString().trim() ?? '';
    final typeQuery =
        type.isEmpty || type.toLowerCase() == 'all' ? '' : '&type=$type';
    final pageQuery = page != null && page >= 0 ? '&page=$page' : '';
    final sizeQuery = size != null && size > 0 ? '&size=$size' : '';
    return "${baseUrl}api/purchase-history?userId=$userId&fromDate=$fromDate&toDate=$toDate$typeQuery$pageQuery$sizeQuery";
  }

  static String deletePurchaseHistory(int userId, int purchaseId) =>
      "${baseUrl}api/purchase-history/$userId/$purchaseId";

  static String saveViewHistory = "${baseUrl}api/saveOrUpdate";

//gifting
  static String saveUserGift = "${baseUrl}api/saveMovieGiftMaster";

  static String getByGiftOwner(giftOwnerId) =>
      "${baseUrl}api/getByGiftOwner?giftOwnerId=$giftOwnerId";

  static String getByGiftMasterId(giftMasterId) =>
      "${baseUrl}api/getByGiftMasterId?giftMasterId=$giftMasterId";

  static String useGiftByCoupon(userId, couponCode) =>
      "${baseUrl}api/useGiftByCoupon?couponCode=${Uri.encodeComponent(couponCode.toString())}&userId=$userId";

  //shorts
  static String shortsMaster = "${baseUrl}api/shortsMaster";
  static String getLatestShortsByLang(lang, page, {int size = 10}) =>
      "${baseUrl}api/shortsMaster/latest?lang=${Uri.encodeComponent(lang.toString())}&page=$page&size=$size";
  static String getTrendingShortsByLang(lang, page, {int size = 10}) =>
      "${baseUrl}api/shortsMaster/trending?lang=${Uri.encodeComponent(lang.toString())}&page=$page&size=$size";
  static String getShortsByTypeLang(type, lang, page) =>
      type.toString().toLowerCase() == 'trending'
          ? getTrendingShortsByLang(lang, page)
          : getLatestShortsByLang(lang, page);
  static String shortsDetails(id, userId) =>
      "${baseUrl}api/shortsMaster/$id?userId=$userId";
  static String likeshort(partId, userId) =>
      "${baseUrl}api/shortsMaster/part/$partId/like?userId=$userId";
  static String unlikeshort(partId, userId) =>
      "${baseUrl}api/shortsMaster/part/$partId/unlike?userId=$userId";
  static String viewsShort(partId) =>
      "${baseUrl}api/shortsMaster/part/$partId/view";
  static String validateCoupon = "${baseUrl}api/coupons/validate";

  static String createContentOrder({
    required int customerId,
    required int contentId,
    String? couponCode,
    String? idempotencyKey,
  }) {
    final query = <String, String>{
      'customerId': customerId.toString(),
      'contentId': contentId.toString(),
      if (couponCode != null && couponCode.trim().isNotEmpty)
        'couponCode': couponCode.trim().toUpperCase(),
      if (idempotencyKey != null && idempotencyKey.trim().isNotEmpty)
        'idempotencyKey': idempotencyKey.trim(),
    };
    final queryString = Uri(queryParameters: query).query;
    return "${baseUrl}api/razorpay/create-order?$queryString";
  }

  static String purchaseShort(
    dynamic partId,
    dynamic userId, {
    String? couponCode,
    String? idempotencyKey,
  }) {
    final query = <String, String>{
      'partId': partId.toString(),
      'userId': userId.toString(),
      if (couponCode != null && couponCode.trim().isNotEmpty)
        'couponCode': couponCode.trim().toUpperCase(),
      if (idempotencyKey != null && idempotencyKey.trim().isNotEmpty)
        'idempotencyKey': idempotencyKey.trim(),
    };
    return "${baseUrl}api/shortsMaster/purchaseShort?${Uri(queryParameters: query).query}";
  }

  // Mini series gifting / full purchase — real backend endpoints, taken from
  // the server's /v2/api-docs. The user is identified by the JWT; no userId
  // parameter.
  // Request/response field names are not published in the spec yet.
  // Only used when FeatureFlags.miniSeriesCommerce is on.
  static String miniSeriesFullPurchaseDetails(dynamic id) =>
      "${baseUrl}api/mini-series/$id/full-purchase-details";

  /// GET; data: giftUnitPrice, minQuantity, maxQuantity.
  static String miniSeriesGiftDetails(dynamic id) =>
      "${baseUrl}api/mini-series/$id/gift-details";
  static String miniSeriesPurchaseStatus(dynamic id) =>
      "${baseUrl}api/mini-series/$id/purchase-status";

  /// POST; optional `Idempotency-Key` header; body fields unconfirmed.
  static String miniSeriesPurchaseFull(dynamic id) =>
      "${baseUrl}api/mini-series/$id/purchase-full";

  /// POST; body fields unconfirmed.
  static String miniSeriesGiftPurchase =
      "${baseUrl}api/mini-series/gift/purchase";

  /// POST; body fields unconfirmed.
  static String miniSeriesGiftClaim = "${baseUrl}api/mini-series/gift/claim";
  static String miniSeriesGiftHistory =
      "${baseUrl}api/mini-series/gift/history";
  static String miniSeriesGiftReceived =
      "${baseUrl}api/mini-series/gift/received";

  //series
  static String seriesDetails(seriesId, userId) =>
      "${baseUrl}api/userSeries/$seriesId/user-details?userId=$userId";

  static String purchaseEpisode(
    dynamic episodeId,
    dynamic userId, {
    String? couponCode,
    String? idempotencyKey,
  }) {
    final query = <String, String>{
      'episodeId': episodeId.toString(),
      'userId': userId.toString(),
      if (couponCode != null && couponCode.trim().isNotEmpty)
        'couponCode': couponCode.trim().toUpperCase(),
      if (idempotencyKey != null && idempotencyKey.trim().isNotEmpty)
        'idempotencyKey': idempotencyKey.trim(),
    };
    return "${baseUrl}series/purchase/episode?${Uri(queryParameters: query).query}";
  }

  static String purchaseSeason(
    dynamic seasonId,
    dynamic userId, {
    String? couponCode,
    String? idempotencyKey,
  }) {
    final query = <String, String>{
      'seasonId': seasonId.toString(),
      'userId': userId.toString(),
      if (couponCode != null && couponCode.trim().isNotEmpty)
        'couponCode': couponCode.trim().toUpperCase(),
      if (idempotencyKey != null && idempotencyKey.trim().isNotEmpty)
        'idempotencyKey': idempotencyKey.trim(),
    };
    return "${baseUrl}series/purchase/season?${Uri(queryParameters: query).query}";
  }

  static String continueWatchedMoviesByUser(userId, type) =>
      "${baseUrl}continue-watching/user/$userId?contentType=$type";

  // bookmarks movie
  static String addBookmark(userId, contentId) =>
      "${baseUrl}bookmarks/add?userId=$userId&contentId=$contentId";
  static String removeBookmark(userId, contentId) =>
      "${baseUrl}bookmarks/remove?userId=$userId&contentId=$contentId";
  static String isBookmarked(userId, contentId) =>
      "${baseUrl}bookmarks/status?userId=$userId&contentId=$contentId";
  static String getUserBookmarks(userId) => "${baseUrl}bookmarks/user/$userId";

  // bookmarks movie
  static String addBookmarkShort(userId, shortId) =>
      "${baseUrl}short-bookmarks/add?userId=$userId&shortId=$shortId";
  static String removeBookmarkShort(userId, shortId) =>
      "${baseUrl}short-bookmarks/remove?userId=$userId&shortId=$shortId";
  static String isBookmarkedShort(userId, shortId) =>
      "${baseUrl}short-bookmarks/status?userId=$userId&shortId=$shortId";
  static String getUserBookmarkShort(userId) =>
      "${baseUrl}short-bookmarks/user/$userId";
}
