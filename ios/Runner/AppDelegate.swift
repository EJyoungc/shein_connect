import Flutter
import UIKit
import UserNotifications

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  private let notificationDelegate = SheInNotificationDelegate()

  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    UNUserNotificationCenter.current().delegate = notificationDelegate
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)

    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "SheInNotificationsPlugin") {
      let notifChannel = FlutterMethodChannel(
        name: "com.sheinconnect.app/notifications",
        binaryMessenger: registrar.messenger()
      )
      notifChannel.setMethodCallHandler { call, result in
        switch call.method {
        case "requestPermission":
          UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { granted, _ in
            DispatchQueue.main.async {
              result(granted)
            }
          }
        case "showNotification":
          guard let args = call.arguments as? [String: Any] else {
            result(false)
            return
          }
          let id = args["id"] as? Int ?? Int.random(in: 1...999999)
          let title = args["title"] as? String ?? "SheIn Connect"
          let body = args["body"] as? String ?? ""

          let content = UNMutableNotificationContent()
          content.title = title
          content.body = body
          content.sound = .default

          let request = UNNotificationRequest(
            identifier: "shein_connect_\(id)",
            content: content,
            trigger: nil
          )
          UNUserNotificationCenter.current().add(request) { error in
            DispatchQueue.main.async {
              result(error == nil)
            }
          }
        default:
          result(FlutterMethodNotImplemented)
        }
      }
    }
  }
}

private final class SheInNotificationDelegate: NSObject, UNUserNotificationCenterDelegate {
  func userNotificationCenter(
    _ center: UNUserNotificationCenter,
    willPresent notification: UNNotification,
    withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
  ) {
    if #available(iOS 14.0, *) {
      completionHandler([.banner, .sound, .list])
    } else {
      completionHandler([.alert, .sound])
    }
  }
}
