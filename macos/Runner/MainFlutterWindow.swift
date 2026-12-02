import Cocoa
import FlutterMacOS

class MainFlutterWindow: NSWindow {
  override func awakeFromNib() {
    let flutterViewController = FlutterViewController()
    let windowFrame = self.frame
    self.contentViewController = flutterViewController
    self.setFrame(windowFrame, display: true)

    RegisterGeneratedPlugins(registry: flutterViewController)
    let credentials = FlutterMethodChannel(
      name: "maokai/credentials", binaryMessenger: flutterViewController.engine.binaryMessenger)
    credentials.setMethodCallHandler { call, result in
      guard let arguments = call.arguments as? [String: String], let key = arguments["key"] else {
        result(FlutterError(code: "credentials_arguments", message: "缺少凭据键。", details: nil))
        return
      }
      do {
        let store = try MacCredentialStore()
        switch call.method {
        case "read":
          result(try store.read(key))
        case "write":
          guard let value = arguments["value"] else {
            result(FlutterError(code: "credentials_arguments", message: "缺少凭据值。", details: nil))
            return
          }
          try store.write(key, value: value)
          result(nil)
        case "delete":
          try store.delete(key)
          result(nil)
        default:
          result(FlutterMethodNotImplemented)
        }
      } catch {
        result(FlutterError(code: "credentials_io", message: "无法访问本机凭据。", details: nil))
      }
    }
    let updateChannel = FlutterMethodChannel(
      name: "maokai/update", binaryMessenger: flutterViewController.engine.binaryMessenger)
    updateChannel.setMethodCallHandler { call, result in
      switch call.method {
      case "build":
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
        result(["version": version ?? "", "asset": "Maokai-macOS-arm64.pkg"])
      case "install":
        guard let arguments = call.arguments as? [String: Any],
              let path = arguments["path"] as? String,
              URL(fileURLWithPath: path).pathExtension == "pkg",
              NSWorkspace.shared.open(URL(fileURLWithPath: path)) else {
          result(FlutterError(code: "update_installer", message: "无法打开 macOS 安装程序。", details: nil))
          return
        }
        result(nil)
      default:
        result(FlutterMethodNotImplemented)
      }
    }

    super.awakeFromNib()
  }
}
