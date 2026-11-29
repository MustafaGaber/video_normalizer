import Foundation

/// The generated host API, implemented by handing each call to the class
/// that owns the work. Nothing is decided here.
///
/// Every completion is called on the main thread, and every failure is
/// converted to a `VideoNormalizerPigeonError` carrying one of the stable
/// codes: no other error type may cross into Dart.
final class HostApiImpl: VideoNormalizerHostApi {
  func inspect(
    input: PlatformInput, completion: @escaping (Result<PlatformVideoInfo, Error>) -> Void
  ) {
    Task {
      let result: Result<PlatformVideoInfo, Error>
      do {
        let source = try InputSource.from(input)
        let access = source.access()
        defer { access.stop() }
        result = .success(try await MediaAnalyzer().analyze(source).info)
      } catch {
        result = .failure(ErrorMapper.map(error, stage: .analysis).toPigeonError())
      }
      DispatchQueue.main.async { completion(result) }
    }
  }

  func getCapabilities(completion: @escaping (Result<PlatformCapabilities, Error>) -> Void) {
    DispatchQueue.global(qos: .userInitiated).async {
      let capabilities = CapabilityProbe.capabilities()
      DispatchQueue.main.async { completion(.success(capabilities)) }
    }
  }

  func runJob(
    spec: PlatformJobSpec, completion: @escaping (Result<PlatformJobResult, Error>) -> Void
  ) {
    JobRegistry.shared.submit(spec) { result in
      switch result {
      case .success(let value):
        completion(.success(value))
      case .failure(let error):
        completion(.failure(error.toPigeonError()))
      }
    }
  }

  func cancelJob(requestId: String, completion: @escaping (Result<Bool, Error>) -> Void) {
    JobRegistry.shared.cancel(requestId) { cancelled in
      completion(.success(cancelled))
    }
  }

  func setMaxConcurrentJobs(maxConcurrentJobs: Int64) throws {
    JobRegistry.shared.setMaxConcurrentJobs(Int(maxConcurrentJobs))
  }

  func cleanupTemporaryFiles(completion: @escaping (Result<Int64, Error>) -> Void) {
    DispatchQueue.global(qos: .utility).async {
      let removed = TempFileManager.cleanup(keep: JobRegistry.shared.protectedPaths())
      DispatchQueue.main.async { completion(.success(Int64(removed))) }
    }
  }

  func releaseOutput(path: String, completion: @escaping (Result<Void, Error>) -> Void) {
    DispatchQueue.global(qos: .utility).async {
      JobRegistry.shared.releaseOutput(path)
      // Only files in the plugin's own directory are ever deleted. A
      // caller-supplied destination belongs to the caller, and a source file
      // is never touched.
      let url = URL(fileURLWithPath: path)
      if TempFileManager.isManaged(url) {
        try? FileManager.default.removeItem(at: url)
      }
      DispatchQueue.main.async { completion(.success(())) }
    }
  }
}
