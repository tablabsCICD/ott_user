import '../content.dart';

class PurchaseHistoryResponse {
  PurchaseHistoryResponse({
    this.message,
    this.statusCode,
    this.success,
    this.data = const <PurchaseHistoryItem>[],
    this.totalCount,
    this.currentPage,
    this.pageSize,
    this.totalPages,
    this.isPaginated = false,
  });

  final String? message;
  final int? statusCode;
  final bool? success;
  final List<PurchaseHistoryItem> data;
  final int? totalCount;
  final int? currentPage;
  final int? pageSize;
  final int? totalPages;
  final bool isPaginated;

  factory PurchaseHistoryResponse.fromJson(Map<String, dynamic> json) {
    final rawData = json['data'];
    final dataMap = rawData is Map<String, dynamic>
        ? rawData
        : rawData is Map
            ? Map<String, dynamic>.from(rawData)
            : null;
    final rawList = rawData is List
        ? rawData
        : dataMap != null && dataMap['items'] is List
            ? dataMap['items'] as List
            : dataMap != null && dataMap['content'] is List
                ? dataMap['content'] as List
                : <dynamic>[];

    final items = rawList
        .whereType<Map>()
        .map((item) => PurchaseHistoryItem.fromJson(
              Map<String, dynamic>.from(item),
            ))
        .toList();

    final parsedTotal = dataMap == null
        ? null
        : _asInt(dataMap['totalElements'] ??
            dataMap['totalCount'] ??
            dataMap['totalItems'] ??
            dataMap['total'] ??
            dataMap['count']);
    final parsedPage = dataMap == null
        ? null
        : _asInt(dataMap['page'] ??
            dataMap['pageNo'] ??
            dataMap['currentPage'] ??
            dataMap['number']);
    final parsedSize = dataMap == null
        ? null
        : _asInt(dataMap['size'] ?? dataMap['pageSize'] ?? dataMap['limit']);
    final parsedTotalPages =
        dataMap == null ? null : _asInt(dataMap['totalPages']);
    final paginated = dataMap != null &&
        (parsedTotal != null || parsedPage != null || parsedTotalPages != null);

    return PurchaseHistoryResponse(
      message: json['message']?.toString(),
      statusCode: _asInt(json['statusCode']),
      success: json['success'] == true,
      data: items,
      totalCount: parsedTotal ?? items.length,
      currentPage: parsedPage ?? 0,
      pageSize: parsedSize,
      totalPages: parsedTotalPages ?? (items.isEmpty ? 0 : 1),
      isPaginated: paginated,
    );
  }
}

class DeletePurchaseHistoryResponse {
  const DeletePurchaseHistoryResponse({
    this.success = false,
    this.message,
    this.statusCode,
    this.data,
  });

  final bool success;
  final String? message;
  final int? statusCode;
  final DeletePurchaseHistoryData? data;

  factory DeletePurchaseHistoryResponse.fromJson(Map<String, dynamic> json) {
    final rawData = json['data'];
    DeletePurchaseHistoryData? parsedData;
    if (rawData is Map<String, dynamic>) {
      parsedData = DeletePurchaseHistoryData.fromJson(rawData);
    } else if (rawData is Map) {
      parsedData = DeletePurchaseHistoryData.fromJson(
        Map<String, dynamic>.from(rawData),
      );
    }

    return DeletePurchaseHistoryResponse(
      success: json['success'] == true,
      message: json['message']?.toString(),
      statusCode: _asInt(json['statusCode']),
      data: parsedData,
    );
  }
}

class DeletePurchaseHistoryData {
  const DeletePurchaseHistoryData({
    this.userId,
    this.purchaseId,
    this.deleted = false,
  });

  final int? userId;
  final int? purchaseId;
  final bool deleted;

  factory DeletePurchaseHistoryData.fromJson(Map<String, dynamic> json) {
    return DeletePurchaseHistoryData(
      userId: _asInt(json['userId']),
      purchaseId: _asInt(json['purchaseId']),
      deleted: json['deleted'] == true,
    );
  }
}

class PurchaseHistoryItem {
  PurchaseHistoryItem({
    this.id,
    this.userId,
    this.amount,
    this.purchaseDate,
    this.content,
    this.invoiceNumber,
    this.invoiceId,
    this.invoiceUrl,
    this.paymentMethod,
    this.rentalDuration,
    this.contentType,
    this.itemTitle,
    this.couponCode,
    this.discountAmount,
    this.originalAmount,
    this.orderId,
    this.transactionId,
    this.rawStatus,
    this.purchaseType,
    this.expiryDate,
    this.giftedByName,
  });

  final int? id;
  final int? userId;
  final double? amount;
  final DateTime? purchaseDate;
  final Content? content;
  final String? invoiceNumber;
  final String? invoiceId;
  final String? invoiceUrl;
  final String? paymentMethod;
  final String? rentalDuration;
  final String? contentType;
  final String? itemTitle;
  final String? couponCode;
  final double? discountAmount;
  final double? originalAmount;
  final String? orderId;

  /// Gateway/backend transaction reference, read from whichever existing
  /// response key carries it.
  final String? transactionId;

  /// Status exactly as returned by the API (e.g. SUCCESS, CANCELLED).
  final String? rawStatus;

  /// Optional purchase type returned by the API (may be null).
  final String? purchaseType;

  /// Optional content expiry date returned by the API (may be null).
  final DateTime? expiryDate;

  /// Optional gift sender name if provided by the API (may be null).
  final String? giftedByName;

  PurchaseStatus get status => PurchaseStatus.fromRaw(rawStatus);

  /// Received as a gift. The purchase-history API marks gifts only through
  /// `paymentMethod: "GIFT"` (verified for Movies and Mini Series); it has no
  /// separate gift flag and no sender-name field.
  bool get isGift => (paymentMethod ?? '').trim().toUpperCase() == 'GIFT';

  factory PurchaseHistoryItem.fromJson(Map<String, dynamic> json) {
    final contentJson = json['content'] ?? json['movie'] ?? json['item'];
    final invoiceJson = json['invoice'];

    return PurchaseHistoryItem(
      id: _asInt(json['id']),
      userId: _asInt(json['userId']),
      amount: _asDouble(json['amount'] ?? json['price']),
      purchaseDate: _asDateTime(
        json['purchaseDate'] ?? json['date'] ?? json['createdDate'],
      ),
      content: contentJson is Map<String, dynamic>
          ? Content.fromJson(contentJson)
          : contentJson is Map
              ? Content.fromJson(Map<String, dynamic>.from(contentJson))
              : null,
      invoiceNumber: invoiceJson is Map<String, dynamic>
          ? invoiceJson['invoiceNumber']?.toString()
          : invoiceJson is Map
              ? invoiceJson['invoiceNumber']?.toString()
              : json['invoiceNumber']?.toString(),
      invoiceId: invoiceJson is Map<String, dynamic>
          ? invoiceJson['invoiceId']?.toString()
          : invoiceJson is Map
              ? invoiceJson['invoiceId']?.toString()
              : json['invoiceId']?.toString(),
      invoiceUrl: invoiceJson is Map<String, dynamic>
          ? invoiceJson['invoiceUrl']?.toString()
          : invoiceJson is Map
              ? invoiceJson['invoiceUrl']?.toString()
              : json['invoiceUrl']?.toString(),
      paymentMethod: _firstText(json, const [
        'paymentMethod',
        'paymentMode',
        'paymentGateway',
        'method',
      ]),
      rentalDuration: json['rentalDuration']?.toString(),
      contentType: json['contentType']?.toString() ??
          (contentJson is Map ? contentJson['type']?.toString() : null),
      itemTitle: json['itemTitle']?.toString(),
      couponCode: json['couponCode']?.toString() ?? json['coupon']?.toString(),
      discountAmount: _asDouble(json['discountAmount'] ?? json['discount']),
      originalAmount:
          _asDouble(json['originalAmount'] ?? json['originalPrice']),
      orderId:
          json['orderId']?.toString() ?? json['razorPayOrderId']?.toString(),
      transactionId: _firstText(json, const [
        'transactionId',
        'paymentId',
        'razorpayPaymentId',
        'razorPayPaymentId',
        'paymentIntentId',
        'orderId',
        'razorPayOrderId',
        'txnId',
      ]),
      rawStatus: _firstText(json, const [
        'status',
        'paymentStatus',
        'transactionStatus',
        'purchaseStatus',
      ]),
      purchaseType: _firstText(json, const ['purchaseType']),
      expiryDate: _asDateTime(json['expiryDate']),
      giftedByName: _firstText(json, const ['giftedByName']),
    );
  }
}

/// Normalized transaction status for display.
enum PurchaseStatus {
  success,
  failed,
  cancelled,
  pending;

  /// Maps the API's status text to a display status. Purchase history entries
  /// without a status field are completed purchases, so they show as success.
  static PurchaseStatus fromRaw(String? raw) {
    final value = (raw ?? '').trim().toLowerCase();
    if (value.isEmpty) return PurchaseStatus.success;
    if (value.contains('cancel') || value.contains('dismiss')) {
      return PurchaseStatus.cancelled;
    }
    if (value.contains('fail') ||
        value.contains('error') ||
        value.contains('declin') ||
        value.contains('reject')) {
      return PurchaseStatus.failed;
    }
    if (value.contains('pend') ||
        value.contains('process') ||
        value.contains('initiat') ||
        value == 'created' ||
        value == 'authorized') {
      return PurchaseStatus.pending;
    }
    return PurchaseStatus.success;
  }
}

String? _firstText(Map<String, dynamic> json, List<String> keys) {
  for (final key in keys) {
    final value = json[key]?.toString().trim();
    if (value != null && value.isNotEmpty && value.toLowerCase() != 'null') {
      return value;
    }
  }
  return null;
}

int? _asInt(dynamic value) {
  if (value == null) return null;
  if (value is int) return value;
  return int.tryParse(value.toString());
}

double? _asDouble(dynamic value) {
  if (value == null) return null;
  if (value is double) return value;
  if (value is int) return value.toDouble();
  return double.tryParse(value.toString());
}

DateTime? _asDateTime(dynamic value) {
  if (value == null) return null;
  if (value is int) {
    return DateTime.fromMillisecondsSinceEpoch(value);
  }
  if (value is String && value.isNotEmpty) {
    final numeric = int.tryParse(value);
    if (numeric != null) {
      return DateTime.fromMillisecondsSinceEpoch(numeric);
    }
    return DateTime.tryParse(value);
  }
  return null;
}
