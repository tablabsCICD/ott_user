// The server's user object carries the device ID of whichever device logged
// in last. A profile refresh must not replace this installation's device ID
// (bound to its login session and used for device registration and signed
// playback).
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:ott/app/provider/userProvider.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  test('getUserById keeps this device ID, updates the rest', () async {
    SharedPreferences.setMockInitialValues(<String, Object>{
      'loggedUser': jsonEncode(
          {'id': 42, 'firstName': 'Old', 'deviceId': 'tv-installation-id'}),
      'isUserLoggedIn': true,
      'authToken': 'token',
    });
    final client = MockClient((request) async => http.Response(
          jsonEncode({
            'success': true,
            'data': {
              'user': {
                'id': 42,
                'firstName': 'New',
                'deviceId': 'phone-installation-id',
              }
            },
          }),
          200,
        ));
    await http.runWithClient(() => UserProvider().getUserById(42), () => client);

    final prefs = await SharedPreferences.getInstance();
    final saved = jsonDecode(prefs.getString('loggedUser')!) as Map;
    expect(saved['deviceId'], 'tv-installation-id');
    expect(saved['firstName'], 'New');
  });
}
