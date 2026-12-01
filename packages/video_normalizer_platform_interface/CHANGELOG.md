## 0.1.0

First development version.

* The public models: requests, configurations and presets, results,
  statistics, `VideoInfo`, capabilities, inputs and outputs.
* The sealed exception hierarchy with 22 stable error codes, and the warning
  codes.
* `DecisionEngine` (skip, remux or transcode, with reasons),
  `EncoderSettingsResolver` (size, frame rate, bitrate, profile, level, audio)
  and `TargetSizePlanner`: pure Dart, shared by every platform.
* `VideoNormalizerPlatform`, the contract of a platform implementation, and
  `PigeonVideoNormalizer`, its implementation over the generated Pigeon
  channel used by Android and iOS.
