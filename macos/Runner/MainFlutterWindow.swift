import Cocoa
import FlutterMacOS
import UniformTypeIdentifiers

class MainFlutterWindow: NSWindow {
  override func awakeFromNib() {
    let flutterViewController = FlutterViewController()
    let windowFrame = self.frame
    self.contentViewController = flutterViewController
    self.setFrame(windowFrame, display: true)

    RegisterGeneratedPlugins(registry: flutterViewController)
    (NSApp.delegate as? AppDelegate)?.registerPlaybackQuitChannel(
      flutterViewController.engine.binaryMessenger)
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

    let localVideos = FlutterMethodChannel(
      name: "maokai/local_video_files",
      binaryMessenger: flutterViewController.engine.binaryMessenger)
    localVideos.setMethodCallHandler { [weak self] call, result in
      let folder = call.method == "pickFolder"
      guard folder || call.method == "pick" else {
        result(FlutterMethodNotImplemented)
        return
      }
      guard let window = self else {
        result(FlutterError(code: "picker", message: "无法打开系统选择器。", details: nil))
        return
      }
      let panel = NSOpenPanel()
      panel.message = folder ? "选择要在局域网共享的文件夹" : "选择要在局域网共享的视频"
      panel.prompt = "共享"
      panel.canChooseDirectories = folder
      panel.canChooseFiles = !folder
      panel.allowsMultipleSelection = !folder
      if !folder, let arguments = call.arguments as? [String: Any],
         let extensions = arguments["extensions"] as? [String] {
        panel.allowedContentTypes = extensions.compactMap { UTType(filenameExtension: $0) }
      }
      panel.beginSheetModal(for: window) { response in
        guard response == .OK else {
          result(nil)
          return
        }
        let selections = panel.urls.map { ["name": $0.lastPathComponent, "path": $0.path] }
        if folder {
          result(selections.first)
        } else {
          result(selections)
        }
      }
    }

    super.awakeFromNib()
  }
}
