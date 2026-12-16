import 'package:ott/app/core/network/anti_piracy_api_client.dart';
import 'package:ott/app/core/repositories/secure_playback_repository.dart';
import 'package:ott/data/models/anti_piracy_models.dart';
import 'baseProvider.dart';
import 'package:ott/app/core/utils/app_l10n.dart';

class SessionDeviceProvider extends BaseProvider {
  SessionDeviceProvider({SecurePlaybackRepository? repository})
      : _repository = repository ?? SecurePlaybackRepository.instance;

  final SecurePlaybackRepository _repository;
  bool isLoading = false;

  /// Message of the last failed device list fetch (null = ok).
  String? errorMessage;

  /// Message of the last failed remove (shown once, as a toast).
  String? removeErrorMessage;
  List<DeviceBinding> devices = [];
  bool _hasLoaded = false;

  /// True once the device list was fetched successfully: "No active devices"
  /// is shown only then.
  bool get hasLoaded => _hasLoaded;

  Future<void> fetchDevices() async {
    isLoading = true;
    errorMessage = null;
    notifyListeners();
    try {
      // Existing devices stay until a successful response replaces them.
      devices = await _repository.getRegisteredDevices();
      _hasLoaded = true;
    } on SecurePlaybackException catch (error) {
      errorMessage = error.userMessage;
    } catch (_) {
      errorMessage = appL10n().msgUnableToLoadRegisteredDevices;
    } finally {
      isLoading = false;
      notifyListeners();
    }
  }

  Future<bool> removeDevice(String deviceId) async {
    removeErrorMessage = null;
    try {
      await _repository.removeDevice(deviceId);
      await fetchDevices();
      return true;
    } on SecurePlaybackException catch (error) {
      removeErrorMessage = error.userMessage;
    } catch (_) {
      removeErrorMessage = appL10n().msgUnableToRemoveDevice;
    }
    notifyListeners();
    return false;
  }
}
