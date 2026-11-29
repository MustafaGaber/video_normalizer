import Flutter
import UIKit

public class ClipshrinkPlugin: NSObject, FlutterPlugin, ClipshrinkPluginApi {
  public static func register(with registrar: FlutterPluginRegistrar) {
    let instance = ClipshrinkPlugin()
    ClipshrinkPluginApiSetup.setUp(binaryMessenger: registrar.messenger(), api: instance)
  }

  public func getPlatformVersion() throws -> String {
    return "iOS " + UIDevice.current.systemVersion
  }
}
