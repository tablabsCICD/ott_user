import 'package:flutter_test/flutter_test.dart';
import 'package:ott/app/core/constant/api_constant.dart';

// Android TV (final_tv): production by default in every build mode. The test
// server is used only with --dart-define=FILMYTELL_API_ENV=test, and never in
// a release build (verified on the compiled release APK).
void main() {
  test('production backend is HTTPS filmytell.com', () {
    expect(ApiConstant.productionBaseUrl, 'https://filmytell.com/ott/');
  });

  test('TV uses production unless FILMYTELL_API_ENV=test', () {
    final test = ApiConstant.apiEnvironment == 'test';
    expect(ApiConstant.usesTestServer, test);
    expect(
      ApiConstant.baseUrl,
      test ? ApiConstant.testServerBaseUrl : ApiConstant.productionBaseUrl,
    );
  });

  test('endpoints are built from the selected base URL', () {
    expect(ApiConstant.uploadImg, startsWith(ApiConstant.baseUrl));
    expect(ApiConstant.fetchLang, startsWith(ApiConstant.baseUrl));
  });
}
