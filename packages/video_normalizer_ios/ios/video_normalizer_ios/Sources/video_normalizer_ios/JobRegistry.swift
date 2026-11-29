import Foundation

/// The process-wide home of every job.
///
/// Job state lives here, not in a plugin instance, so that several Flutter
/// engines in one process (add-to-app, background isolates) share one queue
/// and one concurrency limit. That is what the limit is for: encoder sessions
/// and memory are scarce per process, not per engine. An engine going away
/// detaches its event sink and nothing else; its jobs carry on.
///
/// Scheduling is first-in first-out. One job runs at a time by default; the
/// maximum is two.
///
/// Threading: the registry is guarded by a lock and may be used from any
/// thread. Each job runs on its own serial queue.
final class JobRegistry {
  static let shared = JobRegistry()

  static let minConcurrentJobs = 1
  static let maxConcurrentJobs = 2

  private let lock = NSLock()
  private var waiting = [NormalizationJob]()
  private var active = [String: NormalizationJob]()
  private var liveOutputs = Set<String>()
  private var runningCount = 0
  private var maxConcurrent = JobRegistry.minConcurrentJobs

  private init() {}

  /// Queues a job for [spec]. [reply] is called exactly once, on the main
  /// thread, when the job has finished, failed or been cancelled.
  func submit(
    _ spec: PlatformJobSpec,
    reply: @escaping (Result<PlatformJobResult, NormalizerError>) -> Void
  ) {
    let job = NormalizationJob(
      spec: spec,
      onFinished: { [weak self] job, wasStarted in self?.jobFinished(job, wasStarted) },
      deliver: { [weak self] result in
        if case .success(let value) = result {
          self?.registerOutput(value.outputPath)
        }
        DispatchQueue.main.async { reply(result) }
      })

    lock.lock()
    if active[spec.requestId] != nil {
      lock.unlock()
      let duplicate = NormalizerError.invalidInput(
        "A request with id \"\(spec.requestId)\" is already active in this process.",
        reason: "duplicate_request_id", details: ["requestId": spec.requestId])
      DispatchQueue.main.async { reply(.failure(duplicate)) }
      return
    }
    active[spec.requestId] = job
    waiting.append(job)
    lock.unlock()
    pump()
  }

  /// Cancels the job of [requestId]. [done] is called on the main thread:
  /// with false straight away when no such job is active, otherwise with
  /// true once the job has fully stopped and cleaned up.
  func cancel(_ requestId: String, done: @escaping (Bool) -> Void) {
    lock.lock()
    guard let job = active[requestId] else {
      lock.unlock()
      DispatchQueue.main.async { done(false) }
      return
    }
    var wasQueued = false
    if let index = waiting.firstIndex(where: { $0 === job }) {
      waiting.remove(at: index)
      wasQueued = true
    }
    lock.unlock()
    // Runs after any pending start() of the same job, on the same serial
    // queue, so the two can never run out of order.
    job.queue.async {
      job.cancel(wasQueued: wasQueued) {
        DispatchQueue.main.async { done(true) }
      }
    }
  }

  /// Sets how many jobs may run at once and starts waiting jobs if possible.
  func setMaxConcurrentJobs(_ count: Int) {
    lock.lock()
    maxConcurrent = min(JobRegistry.maxConcurrentJobs, max(JobRegistry.minConcurrentJobs, count))
    lock.unlock()
    pump()
  }

  /// Files that clean-up must not touch: what active jobs are writing, and
  /// outputs handed to Dart in this process that were not released yet.
  func protectedPaths() -> Set<String> {
    lock.lock()
    defer { lock.unlock() }
    var paths = liveOutputs
    for job in active.values {
      paths.formUnion(job.protectedPaths)
    }
    return paths
  }

  /// Forgets an output that Dart released.
  func releaseOutput(_ path: String) {
    lock.lock()
    liveOutputs.remove(path)
    lock.unlock()
  }

  private func registerOutput(_ path: String) {
    lock.lock()
    liveOutputs.insert(path)
    lock.unlock()
  }

  private func jobFinished(_ job: NormalizationJob, _ wasStarted: Bool) {
    lock.lock()
    active.removeValue(forKey: job.requestId)
    waiting.removeAll { $0 === job }
    if wasStarted {
      runningCount = max(0, runningCount - 1)
    }
    lock.unlock()
    pump()
  }

  /// Starts queued jobs, oldest first, while a slot is free.
  private func pump() {
    lock.lock()
    var toStart = [NormalizationJob]()
    while runningCount < maxConcurrent && !waiting.isEmpty {
      toStart.append(waiting.removeFirst())
      runningCount += 1
    }
    lock.unlock()
    for job in toStart {
      job.queue.async { job.start() }
    }
  }
}
