import FacebookCore
import Flutter
import UIKit

@UIApplicationMain @objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  private let antiPiracyChannel = "com.filmytell.ott/anti_piracy"
  /// Forwards scene URL / Universal Link callbacks to the Meta SDK. Flutter
  /// holds scene delegates weakly, so the app keeps it alive here.
  private let metaSceneForwarder = MetaSceneForwarder()

  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    MetaSdk.start(application, launchOptions: launchOptions)
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    // Registered before the plugins: Flutter stops at the first scene delegate
    // that reports a URL as handled, and uni_links (Filmytell deep links)
    // reports every link as handled. The Meta forwarder only observes
    // Filmytell links, so uni_links still receives every one of them.
    engineBridge.pluginRegistry.registrar(forPlugin: "FilmytellMetaSceneForwarder")?
      .addSceneDelegate(metaSceneForwarder)
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    registerAntiPiracyChannel(messenger: engineBridge.applicationRegistrar.messenger())
  }

  private func registerAntiPiracyChannel(messenger: FlutterBinaryMessenger) {
    let channel = FlutterMethodChannel(name: antiPiracyChannel, binaryMessenger: messenger)
    channel.setMethodCallHandler { [weak self] (call: FlutterMethodCall, result: @escaping FlutterResult) in
      guard let self = self else {
        result(FlutterError(code: "UNAVAILABLE", message: "Delegate deallocated", details: nil))
        return
      }

      switch call.method {
      case "setScreenCaptureProtection":
        result(nil)
      case "deviceIntegrity":
        result([
          "rooted": false,
          "jailbroken": self.isJailbrokenDevice(),
          "emulator": self.isSimulator(),
          "screenCaptured": UIScreen.main.isCaptured
        ])
      case "deviceIdentity":
        result([
          "deviceName": UIDevice.current.model,
          "osVersion": "iOS \(UIDevice.current.systemVersion)"
        ])
      default:
        result(FlutterMethodNotImplemented)
      }
    }
  }

  private func isJailbrokenDevice() -> Bool {
    #if targetEnvironment(simulator)
    return false
    #else
    let paths = [
      "/Applications/Cydia.app",
      "/Library/MobileSubstrate/MobileSubstrate.dylib",
      "/bin/bash",
      "/usr/sbin/sshd",
      "/etc/apt",
      "/private/var/lib/apt/"
    ]

    for path in paths {
      if FileManager.default.fileExists(atPath: path) {
        return true
      }
    }

    let testPath = "/private/jailbreak_test_file.txt"
    do {
      try "test".write(toFile: testPath, atomically: true, encoding: .utf8)
      try? FileManager.default.removeItem(atPath: testPath)
      return true
    } catch {
      return false
    }
    #endif
  }

  private func isSimulator() -> Bool {
    #if targetEnvironment(simulator)
    return true
    #else
    return false
    #endif
  }
}

/// Meta (Facebook) SDK: app install ads, automatic app events
/// (fb_mobile_activate_app) and Aggregated Event Measurement.
///
/// Started only when Info.plist carries a real FacebookClientToken: without
/// one the SDK throws (NSInternalInconsistencyException) on its first Graph
/// request, which would crash the app. Until a token is added the SDK stays
/// completely inactive.
enum MetaSdk {
  private(set) static var isStarted = false

  static var isConfigured: Bool {
    let info = Bundle.main.infoDictionary ?? [:]
    let appId = (info["FacebookAppID"] as? String ?? "").trimmingCharacters(in: .whitespaces)
    let token = (info["FacebookClientToken"] as? String ?? "").trimmingCharacters(in: .whitespaces)
    return !appId.isEmpty && !token.isEmpty && !token.hasPrefix("[") && !token.hasPrefix("$(")
  }

  /// Once, at launch. The SDK then logs fb_mobile_activate_app itself on
  /// every activation (FacebookAutoLogAppEventsEnabled), so the app never
  /// calls activateApp: that would log each activation twice.
  static func start(
    _ application: UIApplication,
    launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) {
    guard !isStarted else { return }
    guard isConfigured else {
      NSLog("[MetaSdk] Not started: FacebookClientToken missing in Info.plist")
      return
    }
    isStarted = true
    // Debug builds (-Onone) only: show app events and Meta's responses in the
    // console to verify fb_mobile_activate_app. Release / Profile never log.
    if _isDebugAssertConfiguration() {
      Settings.shared.enableLoggingBehavior(.appEvents)
      Settings.shared.enableLoggingBehavior(.networkRequests)
      Settings.shared.enableLoggingBehavior(.developerErrors)
    }
    ApplicationDelegate.shared.application(application, didFinishLaunchingWithOptions: launchOptions)
    NSLog("[MetaSdk] Started for app id %@", Settings.shared.appID ?? "-")
  }

  /// Gives an incoming URL to the SDK (campaign / AEM attribution). Returns
  /// true only when the SDK says the URL was meant for it.
  @discardableResult
  static func open(_ url: URL, sourceApplication: String?, annotation: Any?) -> Bool {
    guard isStarted else { return false }
    return ApplicationDelegate.shared.application(
      UIApplication.shared, open: url, sourceApplication: sourceApplication, annotation: annotation)
  }
}

/// Scene callbacks (cold start, warm start, Universal Links) for the Meta SDK.
/// Universal Links and launch options are only observed (returns false), so
/// Flutter's deep linking keeps receiving them. A custom-scheme URL is kept
/// from Flutter only when the Meta SDK claims it (its own responses), which
/// prevents processing the same URL twice.
final class MetaSceneForwarder: NSObject, FlutterSceneLifeCycleDelegate {
  func scene(
    _ scene: UIScene,
    willConnectTo session: UISceneSession,
    options connectionOptions: UIScene.ConnectionOptions?
  ) -> Bool {
    guard let options = connectionOptions else { return false }
    for context in options.urlContexts {
      MetaSdk.open(
        context.url, sourceApplication: context.options.sourceApplication,
        annotation: context.options.annotation)
    }
    for activity in options.userActivities {
      forward(activity)
    }
    return false
  }

  func scene(_ scene: UIScene, openURLContexts URLContexts: Set<UIOpenURLContext>) -> Bool {
    var claimed = false
    for context in URLContexts
    where MetaSdk.open(
      context.url, sourceApplication: context.options.sourceApplication,
      annotation: context.options.annotation)
    {
      claimed = true
    }
    return claimed
  }

  func scene(_ scene: UIScene, continue userActivity: NSUserActivity) -> Bool {
    forward(userActivity)
    return false
  }

  private func forward(_ activity: NSUserActivity) {
    guard activity.activityType == NSUserActivityTypeBrowsingWeb, let url = activity.webpageURL
    else { return }
    MetaSdk.open(url, sourceApplication: nil, annotation: nil)
  }
}
