import Flutter
import UIKit

/// Entry point registered by Flutter's generated plugin registrant.
///
/// It only wires one Flutter engine to the shared implementation: the host
/// API and the progress stream. Jobs live in `JobRegistry`, which is
/// process-wide, so an engine that goes away takes its listener with it and
/// nothing else.
public class VideoNormalizerPlugin: NSObject, FlutterPlugin {
  private let progress: ProgressStreamHandler

  private init(progress: ProgressStreamHandler) {
    self.progress = progress
    super.init()
  }

  public static func register(with registrar: FlutterPluginRegistrar) {
    let messenger = registrar.messenger()
    VideoNormalizerHostApiSetup.setUp(binaryMessenger: messenger, api: HostApiImpl())
    let progress = ProgressStreamHandler()
    ProgressEventsStreamHandler.register(with: messenger, streamHandler: progress)
    // Publishing the instance is what makes the engine call
    // detachFromEngine(for:) later.
    registrar.publish(VideoNormalizerPlugin(progress: progress))
  }

  public func detachFromEngine(for registrar: FlutterPluginRegistrar) {
    progress.detach()
  }
}
