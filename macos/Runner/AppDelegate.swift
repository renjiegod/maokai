import Cocoa
import FlutterMacOS

@main
class AppDelegate: FlutterAppDelegate {
  private var playbackQuitChannel: FlutterMethodChannel?
  private var playbackQuitReady = false
  private var preparingToQuit = false

  func registerPlaybackQuitChannel(_ messenger: FlutterBinaryMessenger) {
    let channel = FlutterMethodChannel(name: "maokai/playback_quit", binaryMessenger: messenger)
    playbackQuitChannel = channel
    channel.setMethodCallHandler { [weak self] call, result in
      guard call.method == "ready" else {
        result(FlutterMethodNotImplemented)
        return
      }
      self?.playbackQuitReady = true
      result(nil)
    }
  }

  override func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
    guard playbackQuitReady, let channel = playbackQuitChannel else {
      return super.applicationShouldTerminate(sender)
    }
    // Keep the Flutter engine alive until it has detached the libmpv
    // callbacks. Coalesce repeated Quit or window-close requests.
    if !preparingToQuit {
      preparingToQuit = true
      channel.invokeMethod("prepareToQuit", arguments: nil) { [weak self] result in
        let ready = (result as? Bool) == true
        if !ready { self?.preparingToQuit = false }
        sender.reply(toApplicationShouldTerminate: ready)
      }
    }
    return .terminateLater
  }

  override func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
    return true
  }

  override func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool {
    return true
  }
}
