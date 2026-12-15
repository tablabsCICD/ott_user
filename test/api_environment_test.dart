import 'package:flutter_test/flutter_test.dart';
import 'package:ott/app/core/constant/api_constant.dart';

void main() {
  test('iOS defaults to the production backend', () {
    expect(ApiConstant.apiEnvironment, isEmpty);
    expect(ApiConstant.usesTestServer, isFalse);
    expect(ApiConstant.baseUrl, 'https://filmytell.com/ott/');
  });

  test('endpoints are built from the selected base URL', () {
    expect(ApiConstant.uploadImg, startsWith(ApiConstant.baseUrl));
    expect(ApiConstant.fetchLang, startsWith(ApiConstant.baseUrl));
  });
}
