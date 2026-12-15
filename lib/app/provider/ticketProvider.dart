import 'dart:async';
import 'dart:convert';
import 'dart:developer';

import 'package:flutter/cupertino.dart';
import 'package:flutter/foundation.dart';
import 'package:image_picker/image_picker.dart';

import '../../data/models/request/raiseTicketRequest.dart';
import '../../data/models/response/getRaisedTicketListResponse.dart';
import '../../data/models/response/raiseTicketResponse.dart';

import '../../data/models/user.dart';
import '../core/constant/api_constant.dart';
import '../core/network/api_error.dart';
import '../core/network/api_helper.dart';
import '../core/utils/sharepreferences.dart';
import 'dart:io' as io;
import 'package:http/http.dart' as http;
import 'package:universal_html/html.dart' as html;
import 'baseProvider.dart';
import 'package:ott/app/core/utils/app_l10n.dart';

class TicketProvider extends BaseProvider {
  final List<TicketRaised> _ticketList = [];
  List<TicketRaised> get ticketList => _ticketList;

  TextEditingController topicController = TextEditingController();
  String? imgUrl = '';
  bool _isLoadingTickets = false;
  bool _isSubmitting = false;
  int? _deletingTicketId;

  bool get isLoadingTickets => _isLoadingTickets;

  bool _hasLoadedTickets = false;

  /// True once the ticket list was fetched successfully ("no tickets" is
  /// shown only then).
  bool get hasLoadedTickets => _hasLoadedTickets;
  ApiFailure? _ticketsFailure;

  /// Why the last ticket list fetch failed (null = ok / not fetched yet).
  ApiFailure? get ticketsFailure => _ticketsFailure;
  bool get isSubmitting => _isSubmitting;
  int? get deletingTicketId => _deletingTicketId;

  Future<Map<String, Object>> raiseTicket() async {
    final topic = topicController.text.trim();
    if (topic.isEmpty) {
      return {'success': false, 'message': appL10n().helpPleaseEnterQuery};
    }
    if (topic.length < 10) {
      return {'success': false, 'message': appL10n().msgQueryMinLength};
    }

    User? user = await LocalSharePreferences.localSharePreferences.getUser();
    if (user == null || user.id == null) {
      return {'success': false, 'message': appL10n().msgUserDetailsNotFound};
    }

    _isSubmitting = true;
    notifyListeners();

    DateTime now = DateTime.now().toUtc(); // Get current time in UTC
    String formattedDate = now.toIso8601String();
    String apiUrl = ApiConstant.raiseTicket;
    RaiseTicketRequest raiseTicketRequest = RaiseTicketRequest();
    raiseTicketRequest.userId = user.id!;
    raiseTicketRequest.mobileNumber =
        user.mobileNumber; //client or admin mobile number
    raiseTicketRequest.email = user.emailId; //client or admin email
    raiseTicketRequest.image = imgUrl;
    raiseTicketRequest.date = formattedDate;
    raiseTicketRequest.feedback = '';
    raiseTicketRequest.tickedId = 0;
    raiseTicketRequest.topic = topic;

    ApiHelper apiHelper = ApiHelper();

    try {
      var response =
          await apiHelper.postApiWithBody(apiUrl, raiseTicketRequest.toJson());
      if (response.statusCode == 200) {
        Map<String, dynamic> responseBody = json.decode(response.body);
        RaiseTicketResponse raiseTicketResponse =
            RaiseTicketResponse.fromJson(responseBody);
        if (raiseTicketResponse.data != null) {
          if (raiseTicketResponse.data?.ticketRaised != null) {
            _ticketList.insert(0, raiseTicketResponse.data!.ticketRaised!);
            clearAttachment(notify: false);
            topicController.clear();
            notifyListeners();
            return {
              'success': true,
              'message': raiseTicketResponse.message ??
                  appL10n().msgTicketRaisedSuccessfully
            };
          } else {
            return {
              'success': false,
              'message':
                  raiseTicketResponse.message ?? appL10n().msgNoDataReturned
            };
          }
        } else {
          return {
            'success': false,
            'message':
                raiseTicketResponse.message ?? appL10n().msgErrorInResponse
          };
        }
      } else {
        return {
          'failure': true,
          'message': _httpFailure(response, 'raiseTicket').message(appL10n())
        };
      }
    } catch (error) {
      return {
        'success': false,
        'message': ApiErrors.fromException(error, source: 'raiseTicket')
            .message(appL10n())
      };
    } finally {
      _isSubmitting = false;
      notifyListeners();
    }
  }

  Future<Map<String, Object>> getRaisedTicketByUserId() async {
    // Loading starts before the first await so the list never reads as
    // "no tickets" while the request is pending. Existing tickets stay until
    // a successful response replaces them.
    _isLoadingTickets = true;
    _ticketsFailure = null;
    notifyListeners();

    try {
      User? user = await LocalSharePreferences.localSharePreferences.getUser();
      if (user == null || user.id == null) {
        _ticketsFailure = ApiFailure(
          kind: ApiErrorKind.unauthorized,
          backendMessage: appL10n().msgUserDetailsNotFound,
        );
        return {'success': false, 'message': appL10n().msgUserDetailsNotFound};
      }

      String apiUrl = ApiConstant.getRaisedTicketByUserId(user.id!);
      ApiHelper apiHelper = ApiHelper();

      var response = await apiHelper.getApi(apiUrl);
      if (response.statusCode == 200) {
        Map<String, dynamic> responseBody = json.decode(response.body);
        GetRaiseTicketListResponse getRaiseTicketListResponse =
            GetRaiseTicketListResponse.fromJson(responseBody);
        if (getRaiseTicketListResponse.data != null) {
          if (getRaiseTicketListResponse.data!.ticketRaised != null) {
            _ticketList.clear();
            _ticketList.addAll(getRaiseTicketListResponse.data!.ticketRaised!);
            _sortTicketsByLatest();
            _hasLoadedTickets = true;
            return {
              'success': true,
              'message': getRaiseTicketListResponse.message ?? ''
            };
          } else {
            // Answered with data but no tickets: genuinely empty.
            _ticketList.clear();
            _hasLoadedTickets = true;
            return {
              'success': false,
              'message': getRaiseTicketListResponse.message ??
                  appL10n().msgNoDataReturned
            };
          }
        } else {
          _ticketsFailure = ApiFailure(
            kind: ApiErrorKind.businessFailure,
            statusCode: response.statusCode,
            backendMessage:
                ApiErrors.safeMessage(getRaiseTicketListResponse.message),
          );
          return {
            'success': false,
            'message': getRaiseTicketListResponse.message ??
                appL10n().msgErrorInResponse
          };
        }
      } else {
        _ticketsFailure = _httpFailure(response, 'getTickets');
        return {
          'failure': true,
          'message': _ticketsFailure!.message(appL10n())
        };
      }
    } catch (error) {
      _ticketsFailure = ApiErrors.fromException(error, source: 'getTickets');
      return {'success': false, 'message': _ticketsFailure!.message(appL10n())};
    } finally {
      _isLoadingTickets = false;
      notifyListeners();
    }
  }

  ApiFailure _httpFailure(dynamic response, String source) =>
      ApiErrors.fromResponse(response, source: source) ??
      ApiFailure(
        kind: ApiErrors.kindForStatus(response.statusCode),
        statusCode: response.statusCode,
      );

  Future<Map<String, Object>> deleteTicket(int ticketId) async {
    _deletingTicketId = ticketId;
    notifyListeners();

    final apiUrl = ApiConstant.deleteTicket(ticketId);
    final apiHelper = ApiHelper();

    try {
      final response = await apiHelper.deleteApi(apiUrl);
      if (response.statusCode == 200) {
        String message = appL10n().msgTicketDeletedSuccessfully;
        try {
          final responseBody = json.decode(response.body);
          if (responseBody is Map<String, dynamic> &&
              responseBody['message'] != null) {
            message = responseBody['message'].toString();
          }
        } catch (_) {}

        _ticketList.removeWhere((ticket) => ticket.tickedId == ticketId);
        notifyListeners();
        return {'success': true, 'message': message};
      }

      return {
        'success': false,
        'message': ApiErrors.extractMessage(response.body) ??
            appL10n().msgUnableToDeleteTicket
      };
    } catch (error) {
      final failure = ApiErrors.fromException(error, source: 'deleteTicket');
      return {
        'success': false,
        'message': failure.isConnectivity
            ? failure.message(appL10n())
            : appL10n().msgErrorDeletingTicket
      };
    } finally {
      _deletingTicketId = null;
      notifyListeners();
    }
  }

  io.File? _imageFile; // For mobile platforms
  html.File? _webFile; // For web platform
  String? _uploadedImageUrl;
  bool _isUploading = false;

  // Getters
  io.File? get imageFile => _imageFile;

  html.File? get webFile => _webFile;

  String? get uploadedImageUrl => _uploadedImageUrl;

  bool get isUploading => _isUploading;

  // Pick Image
  /// Picks and uploads an attachment. Completes with the upload failure (null
  /// when nothing was picked or the upload succeeded).
  Future<ApiFailure?> pickImage() async {
    if (kIsWeb) {
      // Web file picker
      final html.FileUploadInputElement uploadInput =
          html.FileUploadInputElement();
      uploadInput.accept = 'image/*';
      uploadInput.click();

      final completer = Completer<ApiFailure?>();
      uploadInput.onChange.listen((event) async {
        if (uploadInput.files != null && uploadInput.files!.isNotEmpty) {
          _webFile = uploadInput.files!.first;
          final failure = await uploadImage();
          if (failure != null) _webFile = null;
          notifyListeners();
          if (!completer.isCompleted) completer.complete(failure);
        } else if (!completer.isCompleted) {
          completer.complete(null);
        }
      });
      return completer.future;
    } else {
      // Mobile/desktop file picker
      final picker = ImagePicker();
      final pickedFile = await picker.pickImage(source: ImageSource.gallery);
      if (pickedFile != null) {
        _imageFile = io.File(pickedFile.path);
        final failure = await uploadImage();
        // Do not show an attachment that will not be sent.
        if (failure != null) _imageFile = null;
        notifyListeners();
        return failure;
      }
    }
    return null;
  }

  // Upload Image
  /// Returns the failure, or null when the attachment was uploaded.
  Future<ApiFailure?> uploadImage() async {
    if ((!kIsWeb && _imageFile == null) || (kIsWeb && _webFile == null)) {
      return null; // No file selected
    }
    ApiFailure? failure;

    final url = Uri.parse(ApiConstant.uploadImg);
    _isUploading = true;
    notifyListeners();

    try {
      if (kIsWeb && _webFile != null) {
        // Web upload logic
        final request = http.MultipartRequest('POST', url);
        final reader = html.FileReader();
        reader.readAsArrayBuffer(_webFile!);
        await reader.onLoad.first;

        final byteData = reader.result as List<int>;
        final multipartFile = http.MultipartFile.fromBytes(
          'file',
          byteData,
          filename: _webFile!.name,
        );

        request.files.add(multipartFile);
        final response = await request.send();

        final responseBody = await response.stream.bytesToString();
        if (response.statusCode == 200) {
          if (!_setUploadedImageUrl(responseBody)) {
            failure = ApiFailure(
              kind: ApiErrorKind.invalidResponse,
              statusCode: response.statusCode,
              backendMessage: ApiErrors.extractMessage(responseBody),
            );
          }
          notifyListeners();
        } else {
          failure = ApiFailure(
            kind: ApiErrors.kindForStatus(response.statusCode),
            statusCode: response.statusCode,
            backendMessage: ApiErrors.extractMessage(responseBody),
          );
        }
      } else if (!kIsWeb && _imageFile != null) {
        // Mobile/desktop upload logic
        final request = http.MultipartRequest('POST', url);
        request.files.add(await http.MultipartFile.fromPath(
          'file',
          _imageFile!.path,
          //  contentType: MediaType('image', 'jpeg'),
        ));
        final response = await request.send();

        final responseBody = await response.stream.bytesToString();
        if (response.statusCode == 200) {
          if (!_setUploadedImageUrl(responseBody)) {
            failure = ApiFailure(
              kind: ApiErrorKind.invalidResponse,
              statusCode: response.statusCode,
              backendMessage: ApiErrors.extractMessage(responseBody),
            );
          }
          notifyListeners();
        } else {
          failure = ApiFailure(
            kind: ApiErrors.kindForStatus(response.statusCode),
            statusCode: response.statusCode,
            backendMessage: ApiErrors.extractMessage(responseBody),
          );
        }
      }
    } catch (e) {
      log('Error uploading image: $e');
      failure = ApiErrors.fromException(e, source: 'ticketAttachment');
    } finally {
      _isUploading = false;
      notifyListeners();
    }
    return failure;
  }

  /// True when the response carried the uploaded file URL.
  bool _setUploadedImageUrl(String responseBody) {
    final decoded = jsonDecode(responseBody);
    String? fileUrl;

    if (decoded is Map<String, dynamic>) {
      final data = decoded['data'];
      if (data is Map<String, dynamic>) {
        fileUrl = data['fileUrl'] as String?;
      } else if (data is String) {
        fileUrl = data;
      }
      fileUrl ??= decoded['fileUrl'] as String?;
    } else if (decoded is String) {
      fileUrl = decoded;
    }

    if (fileUrl != null && fileUrl.isNotEmpty) {
      _uploadedImageUrl = fileUrl;
      imgUrl = fileUrl;
      return true;
    }
    log('Upload success but fileUrl missing: $responseBody');
    return false;
  }

  void clearAttachment({bool notify = true}) {
    _imageFile = null;
    _webFile = null;
    _uploadedImageUrl = null;
    imgUrl = '';
    if (notify) {
      notifyListeners();
    }
  }

  void _sortTicketsByLatest() {
    _ticketList.sort((a, b) => (b.date ?? 0).compareTo(a.date ?? 0));
  }
}
