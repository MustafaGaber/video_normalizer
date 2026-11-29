/// The platform interface of the `video_normalizer` plugin.
///
/// App code should depend on `package:video_normalizer` instead, which
/// re-exports the public models from this package. This library is for
/// platform implementations and for tests that need a fake platform.
library;

export 'src/engine/decision_engine.dart';
export 'src/engine/encoder_settings_resolver.dart';
export 'src/engine/target_size_planner.dart';
export 'src/errors.dart';
export 'src/models/configuration.dart';
export 'src/models/decision.dart';
export 'src/models/enums.dart';
export 'src/models/progress.dart';
export 'src/models/request.dart';
export 'src/models/resolved_settings.dart';
export 'src/models/result.dart';
export 'src/models/video_capabilities.dart';
export 'src/models/video_info.dart';
export 'src/models/video_input.dart';
export 'src/models/video_output.dart';
export 'src/platform/pigeon_video_normalizer.dart';
export 'src/platform/video_normalizer_platform.dart';
export 'src/platform/web_types_stub.dart'
    if (dart.library.js_interop) 'src/platform/web_types_web.dart'
    show WebBlob, WebFile;
