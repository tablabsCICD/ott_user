import 'dart:convert';

import 'package:http/http.dart';
import 'package:http/http.dart' as http;

import '../../../data/models/response/api_response.dart';
import '../services/session_manager.dart';
import '../utils/sharepreferences.dart';

class ApiHelper {
  Future<dynamic> getApi(String url) async {
    _logRequest("GET", url);
    final request = await http
        .get(Uri.parse(url), headers: await _headers())
        .timeout(const Duration(seconds: 10));
    return _handleResponse(request);
  }

  /// GET for the public catalogue APIs: sent without the user's token, so a
  /// missing or expired token can never turn a public request into a 401,
  /// a login redirect or a session-expiry flow.
  Future<Response> getPublicApi(String url) async {
    _logRequest("GET", url);
    final response = await http.get(
      Uri.parse(url),
      headers: const {"Accept": "application/json"},
    ).timeout(const Duration(seconds: 10));
    _logResponse(response);
    return response;
  }

  Future<dynamic> getApi1(String url) async {
    _logRequest("GET", url);
    final request = await http.get(Uri.parse(url), headers: await _headers());
    return _handleResponse(request);
  }

  Future<dynamic> deleteApi(String url) async {
    _logRequest("DELETE", url);
    final request =
        await http.delete(Uri.parse(url), headers: await _headers());
    return _handleResponse(request);
  }

  /// DELETE with optional extra headers and timeout (no request body).
  /// When [includeContentType] is false, `Content-Type` is omitted so endpoints
  /// that expect only `Authorization` and `Accept` receive clean headers.
  Future<Response> deleteApiWithHeaders(
    String url, {
    Map<String, String> extraHeaders = const {},
    bool includeContentType = false,
    Duration timeout = const Duration(seconds: 15),
  }) async {
    _logRequest("DELETE", url);
    final baseHeaders = Map<String, String>.from(await _headers());
    if (!includeContentType) {
      baseHeaders.remove("Content-Type");
    }
    final response = await http
        .delete(
          Uri.parse(url),
          headers: {...baseHeaders, ...extraHeaders},
        )
        .timeout(timeout);
    return _handleResponse(response);
  }

  Future<dynamic> postApi(String url) async {
    _logRequest("POST", url);
    final request = await http.post(Uri.parse(url), headers: await _headers());
    return _handleResponse(request);
  }

  Future<dynamic> postApiWithBody(String url, Map<String, dynamic> data) async {
    _logRequest("POST", url);
    final response = await http.post(
      Uri.parse(url),
      headers: await _headers(),
      body: json.encode(data),
    );
    return _handleResponse(response);
  }

  /// POST with extra headers (e.g. `Idempotency-Key`) and an optional JSON
  /// body. When [data] is null no body is sent.
  Future<dynamic> postApiWithHeaders(
    String url, {
    Map<String, String> extraHeaders = const {},
    Map<String, dynamic>? data,
  }) async {
    _logRequest("POST", url);
    final response = await http.post(
      Uri.parse(url),
      headers: {...await _headers(), ...extraHeaders},
      body: data == null ? null : json.encode(data),
    );
    return _handleResponse(response);
  }

  Future<dynamic> putApi(String url) async {
    _logRequest("PUT", url);
    final request = await http.put(Uri.parse(url), headers: await _headers());
    return _handleResponse(request);
  }

  Future<dynamic> putApiWithBody(String url, Map<String, dynamic> data) async {
    _logRequest("PUT", url);
    final response = await http.put(
      Uri.parse(url),
      headers: await _headers(),
      body: json.encode(data),
    );
    return _handleResponse(response);
  }

  Future<dynamic> postApiWithoutAuthToken(String url) async {
    _logRequest("POST", url);
    final request = await http.post(Uri.parse(url));
    _logResponse(request);
    return request;
  }

  Future<dynamic> postApiWithoutBodyAndToken(
    String url,
    Map<String, dynamic> data,
  ) async {
    _logRequest("POST", url);
    final response = await http.post(
      Uri.parse(url),
      headers: {"Content-Type": "application/json"},
      body: json.encode(data),
    );
    return response;
  }

  ApiResponse returnResponse<T>(Response request) {
    if (request.statusCode == 200 ||
        request.statusCode == 400 ||
        request.statusCode == 201) {
      final response = jsonDecode(request.body);
      return ApiResponse(request.statusCode, response);
    } else {
      return ApiResponse(request.statusCode, null);
    }
  }

  /// The exact headers sent by this helper, for debug diagnostics only.
  /// Callers must mask the Authorization value before logging.
  Future<Map<String, String>> headersForDiagnostics() => _headers();

  Future<Map<String, String>> _headers() async {
    final token =
        await LocalSharePreferences.localSharePreferences.getAuthToken();
    return {
      "Content-Type": "application/json",
      if (token != null) "Authorization": "Bearer $token",
    };
  }

  Future<Response> _handleResponse(Response response) async {
    if (SessionManager.instance.isReplacementSessionResponse(response)) {
      final message = SessionManager.extractMessage(response.body) ??
          SessionManager.replacementSessionMessage;
      await SessionManager.instance.handleSessionExpired(message);
    }
    _logResponse(response);
    return response;
  }

  void _logRequest(String method, String url) {
  }

  void _logResponse(Response response) {
  }
}
