/// The built-in output presets.
///
/// See `docs/PRESETS.md` for the exact values behind each one.
enum VideoPreset {
  /// H.264 Main Level 3.1, at most 1280×720 at 30 fps. The default: it plays
  /// on Android 8+ phones without a hardware HEVC decoder and on iOS 15+.
  compatibility,

  /// Same limits as [compatibility] with a higher bitrate.
  balanced,

  /// H.264 High Level 4.0, at most 1920×1080 at 30 fps.
  highQuality,

  /// Values supplied by the caller through a
  /// `VideoNormalizationConfiguration`.
  custom,
}

/// Whether a source that already meets the output specification is skipped.
enum SkipPolicy {
  /// Always decode and re-encode, even when the source is compliant.
  alwaysTranscode,

  /// Skip compliant sources, remux sources that only need their container
  /// rewritten, and transcode everything else. The default.
  skipWhenCompliant,

  /// Analyze and decide, but produce no output.
  analyzeOnly,
}

/// What happens to identifying metadata in the source.
enum MetadataPolicy {
  /// Keep whatever metadata the platform's engine carries over.
  preserve,

  /// Remove GPS/location entries and recording-device identifiers (make,
  /// model, software), keeping rotation, colour and timing. The default.
  stripLocation,
}

/// What to do with HDR input when it cannot be tone-mapped to SDR.
enum HdrFallback {
  /// Fail with `HdrConversionUnsupported`. The default.
  fail,

  /// Encode the HDR samples without tone mapping. Colours will look
  /// washed out; the result carries a warning. Never chosen implicitly.
  passThrough,
}

/// What was done, or would be done, with a source.
enum VideoNormalizationAction {
  /// The source already meets the specification; it was left untouched.
  skipped,

  /// The compressed streams were copied into a new MP4 container.
  remuxed,

  /// The video was decoded and re-encoded.
  transcoded,
}

/// The stages a request moves through.
enum VideoProcessingStage {
  /// The request was accepted and is being set up or is waiting in the queue.
  initializing,

  /// The source is being inspected.
  analyzing,

  /// Settings are being resolved and checked against the live encoder.
  preparing,

  /// The video is being decoded and re-encoded.
  transcoding,

  /// The streams are being copied into a new container.
  remuxing,

  /// The container is being finished.
  finalizing,

  /// The output is being reopened and compared with the resolved settings.
  validating,

  /// The request finished successfully.
  completed,

  /// The request was cancelled.
  cancelled,

  /// The request failed.
  failed;

  /// Whether no further events follow this stage.
  bool get isTerminal =>
      this == completed || this == cancelled || this == failed;

  /// Parses the lower-case token used on the platform channel.
  static VideoProcessingStage? tryParse(String token) {
    for (final VideoProcessingStage stage in values) {
      if (stage.name == token) {
        return stage;
      }
    }
    return null;
  }
}

/// H.264 profiles this package can ask an encoder for.
enum H264Profile {
  /// Baseline profile (no B-frames, no CABAC).
  baseline('baseline', 66),

  /// Main profile.
  main('main', 77),

  /// High profile (8×8 transform; 8-bit 4:2:0).
  high('high', 100);

  const H264Profile(this.token, this.profileIdc);

  /// The lower-case token used on the platform channel.
  final String token;

  /// The `profile_idc` value written to the sequence parameter set.
  final int profileIdc;

  /// Parses a profile token as reported in `VideoInfo.videoProfile`.
  ///
  /// `constrained_baseline` is a subset of [baseline]. Profiles this package
  /// cannot produce (`extended`, `high10`, `high422`, `high444`) return null.
  static H264Profile? tryParse(String? token) {
    switch (token) {
      case 'baseline' || 'constrained_baseline':
        return baseline;
      case 'main':
        return main;
      case 'high' || 'constrained_high' || 'progressive_high':
        return high;
    }
    return null;
  }
}

/// H.264 levels, with the limits from Table A-1 of the specification.
enum H264Level {
  /// Level 1.
  level1(10, 1485, 99, 64),

  /// Level 1.1.
  level11(11, 3000, 396, 192),

  /// Level 1.2.
  level12(12, 6000, 396, 384),

  /// Level 1.3.
  level13(13, 11880, 396, 768),

  /// Level 2.
  level2(20, 11880, 396, 2000),

  /// Level 2.1.
  level21(21, 19800, 792, 4000),

  /// Level 2.2.
  level22(22, 20250, 1620, 4000),

  /// Level 3.
  level3(30, 40500, 1620, 10000),

  /// Level 3.1 (1280×720 at 30 fps).
  level31(31, 108000, 3600, 14000),

  /// Level 3.2.
  level32(32, 216000, 5120, 20000),

  /// Level 4 (1920×1080 at 30 fps).
  level4(40, 245760, 8192, 20000),

  /// Level 4.1.
  level41(41, 245760, 8192, 50000),

  /// Level 4.2.
  level42(42, 522240, 8704, 50000),

  /// Level 5.
  level5(50, 589824, 22080, 135000),

  /// Level 5.1.
  level51(51, 983040, 36864, 240000),

  /// Level 5.2.
  level52(52, 2073600, 36864, 240000);

  const H264Level(
    this.tenths,
    this.maxMacroblocksPerSecond,
    this.maxFrameSizeInMacroblocks,
    this.maxBitrateKbps,
  );

  /// The level multiplied by ten: 31 for Level 3.1. Equals `level_idc`.
  final int tenths;

  /// `MaxMBPS`: the macroblock processing rate limit.
  final int maxMacroblocksPerSecond;

  /// `MaxFS`: the frame size limit in macroblocks.
  final int maxFrameSizeInMacroblocks;

  /// `MaxBR` for the Baseline and Main profiles, in kbit/s. The High profile
  /// allows 1.25 times this value.
  final int maxBitrateKbps;

  /// The human-readable level, for example `3.1`.
  String get label =>
      tenths % 10 == 0 ? '${tenths ~/ 10}' : '${tenths ~/ 10}.${tenths % 10}';

  /// The level whose [tenths] equals [value], or null.
  static H264Level? fromTenths(int? value) {
    for (final H264Level level in values) {
      if (level.tenths == value) {
        return level;
      }
    }
    return null;
  }

  /// Whether a [width]×[height] video at [frameRate] fits this level.
  bool supports({
    required int width,
    required int height,
    required double frameRate,
  }) {
    final int macroblocks = ((width + 15) ~/ 16) * ((height + 15) ~/ 16);
    if (macroblocks > maxFrameSizeInMacroblocks) {
      return false;
    }
    // A small tolerance keeps 30000/1001 and 30.0 on the same side of the
    // limit as the specification intends.
    return macroblocks * frameRate <= maxMacroblocksPerSecond * 1.001;
  }

  /// The maximum video bitrate in bit/s for [profile] at this level.
  int maxBitrateFor(H264Profile profile) {
    final int kbps = profile == H264Profile.high
        ? (maxBitrateKbps * 5) ~/ 4
        : maxBitrateKbps;
    return kbps * 1000;
  }
}

/// Container formats distinguished by analysis.
enum VideoContainer {
  /// ISO base media file format with an MP4-family brand.
  mp4('mp4'),

  /// QuickTime (`qt  ` brand).
  mov('mov'),

  /// WebM.
  webm('webm'),

  /// Matroska other than WebM.
  matroska('matroska'),

  /// 3GPP.
  threeGp('3gp'),

  /// Anything else the platform could open.
  other('other');

  const VideoContainer(this.token);

  /// The lower-case token used on the platform channel.
  final String token;

  /// Parses a channel token; unknown tokens become [other], null stays null.
  static VideoContainer? parse(String? token) {
    if (token == null) {
      return null;
    }
    for (final VideoContainer value in values) {
      if (value.token == token) {
        return value;
      }
    }
    return other;
  }
}

/// Video codecs distinguished by analysis.
enum VideoCodec {
  /// H.264 / AVC.
  h264('h264'),

  /// H.265 / HEVC.
  hevc('hevc'),

  /// VP8.
  vp8('vp8'),

  /// VP9.
  vp9('vp9'),

  /// AV1.
  av1('av1'),

  /// MPEG-4 Part 2.
  mpeg4('mpeg4'),

  /// H.263.
  h263('h263'),

  /// Dolby Vision (a wrapper around HEVC or AVC with dynamic metadata).
  dolbyVision('dolby_vision'),

  /// Anything else.
  other('other');

  const VideoCodec(this.token);

  /// The lower-case token used on the platform channel.
  final String token;

  /// Parses a channel token; unknown tokens become [other], null stays null.
  static VideoCodec? parse(String? token) {
    if (token == null) {
      return null;
    }
    for (final VideoCodec value in values) {
      if (value.token == token) {
        return value;
      }
    }
    return other;
  }
}

/// Audio codecs distinguished by analysis.
enum AudioCodec {
  /// AAC of any profile; see `VideoInfo.audioProfile`.
  aac('aac'),

  /// MPEG-1/2 Layer III.
  mp3('mp3'),

  /// Opus.
  opus('opus'),

  /// Vorbis.
  vorbis('vorbis'),

  /// Uncompressed PCM.
  pcm('pcm'),

  /// AMR narrowband.
  amrNb('amr_nb'),

  /// AMR wideband.
  amrWb('amr_wb'),

  /// Dolby Digital.
  ac3('ac3'),

  /// Dolby Digital Plus.
  eac3('eac3'),

  /// FLAC.
  flac('flac'),

  /// Apple Lossless.
  alac('alac'),

  /// Anything else.
  other('other');

  const AudioCodec(this.token);

  /// The lower-case token used on the platform channel.
  final String token;

  /// Parses a channel token; unknown tokens become [other], null stays null.
  static AudioCodec? parse(String? token) {
    if (token == null) {
      return null;
    }
    for (final AudioCodec value in values) {
      if (value.token == token) {
        return value;
      }
    }
    return other;
  }
}

/// The dynamic-range format of a video stream.
enum HdrFormat {
  /// Standard dynamic range.
  sdr('sdr'),

  /// Hybrid log-gamma (ARIB STD-B67).
  hlg('hlg'),

  /// PQ (SMPTE ST 2084) with static metadata.
  hdr10('hdr10'),

  /// PQ with dynamic metadata (SMPTE ST 2094-40).
  hdr10Plus('hdr10_plus'),

  /// Dolby Vision.
  dolbyVision('dolby_vision');

  const HdrFormat(this.token);

  /// The lower-case token used on the platform channel.
  final String token;

  /// Whether this is any HDR format.
  bool get isHdr => this != sdr;

  /// Parses a channel token; null and unknown tokens return null, because an
  /// unrecognised dynamic range must not be mistaken for SDR.
  static HdrFormat? parse(String? token) {
    for (final HdrFormat value in values) {
      if (value.token == token) {
        return value;
      }
    }
    return null;
  }
}
