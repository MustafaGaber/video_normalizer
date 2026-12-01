## 0.1.0

First development version.

* `VideoNormalizer.instance`: `normalize()`, `normalizeAll()`, `inspect()`,
  `capabilities()`, `progress()`, `cancel()`, `setMaxConcurrentJobs()`,
  `cleanupTemporaryFiles()`.
* Output: MP4 with the index first, H.264 Main Level 3.1 at up to 1280x720 and
  30 fps, 8-bit SDR BT.709, AAC-LC, upright; validated before it is returned.
  Presets `compatibility` (default), `balanced`, `highQuality`, and custom
  configurations.
* Smart Skip: compliant sources are left alone, sources that only need their
  container rewritten are remuxed, everything else is transcoded.
* Location and device metadata are removed by default.
* Target file size with a quality floor; batches; per-request progress with
  real fractions; cancellation; typed errors and warnings.
* Platforms: Android (integration tested on emulators), iOS (implemented,
  never compiled or run), web (verified in Chrome 158 on Windows). See the
  README for exactly what was tested.
