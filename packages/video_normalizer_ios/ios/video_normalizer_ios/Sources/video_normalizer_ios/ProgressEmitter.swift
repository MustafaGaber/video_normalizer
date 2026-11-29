import Foundation

/// Delivers progress events to every attached Flutter engine.
///
/// Jobs live in a process-wide registry, while event sinks belong to engines
/// that come and go. Each engine registers its sink when Dart starts
/// listening and removes it when Dart stops; a job neither knows nor cares
/// how many engines are listening.
///
/// Platform channels may only be used on the main thread, so every event is
/// delivered there. The sink table is only touched on the main thread too.
enum ProgressEmitter {
  /// The stage tokens understood by the Dart side.
  enum Stage {
    static let preparing = "preparing"
    static let transcoding = "transcoding"
    static let remuxing = "remuxing"
    static let finalizing = "finalizing"
    static let validating = "validating"
  }

  private static var sinks = [ObjectIdentifier: PigeonEventSink<PlatformProgressEvent>]()

  /// Call on the main thread.
  static func addSink(_ sink: PigeonEventSink<PlatformProgressEvent>) {
    sinks[ObjectIdentifier(sink)] = sink
  }

  /// Call on the main thread.
  static func removeSink(_ sink: PigeonEventSink<PlatformProgressEvent>) {
    sinks.removeValue(forKey: ObjectIdentifier(sink))
  }

  /// Emits [stage] for [requestId] from any thread.
  ///
  /// - Parameter fraction: 0.0 to 1.0, or nil when the engine cannot report
  ///   it. It is never estimated.
  static func emit(requestId: String, stage: String, fraction: Double? = nil) {
    let event = PlatformProgressEvent(requestId: requestId, stage: stage, fraction: fraction)
    DispatchQueue.main.async {
      for sink in sinks.values {
        sink.success(event)
      }
    }
  }
}

/// The stream handler of one Flutter engine.
final class ProgressStreamHandler: ProgressEventsStreamHandler {
  private var sink: PigeonEventSink<PlatformProgressEvent>?

  override func onListen(
    withArguments arguments: Any?, sink: PigeonEventSink<PlatformProgressEvent>
  ) {
    detach()
    self.sink = sink
    ProgressEmitter.addSink(sink)
  }

  override func onCancel(withArguments arguments: Any?) {
    detach()
  }

  /// Stops delivering events to this engine. Jobs are not affected.
  func detach() {
    if let current = sink {
      ProgressEmitter.removeSink(current)
      sink = nil
    }
  }
}
