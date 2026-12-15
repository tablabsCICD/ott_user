import 'package:flutter_test/flutter_test.dart';
import 'package:ott/app/core/constant/api_constant.dart';

// Release builds (dart.vm.product) default to production; that is verified on
// the compiled release artifacts, not here (tests run as debug builds).
void main() {
  test('production backend is HTTPS filmytell.com', () {
    expect(ApiConstant.productionBaseUrl, 'https://filmytell.com/ott/');
  });

  test('debug builds: test server unless FILMYTELL_API_ENV=production', () {
    final production = ApiConstant.apiEnvironment == 'production';
    expect(ApiConstant.usesTestServer, !production);
    expect(
      ApiConstant.baseUrl,
      production ? ApiConstant.productionBaseUrl : ApiConstant.testServerBaseUrl,
    );
  });

  test('endpoints are built from the selected base URL', () {
    expect(ApiConstant.uploadImg, startsWith(ApiConstant.baseUrl));
    expect(ApiConstant.fetchLang, startsWith(ApiConstant.baseUrl));
  });
}
