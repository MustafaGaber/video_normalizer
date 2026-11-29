import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:video_normalizer_platform_interface/video_normalizer_platform_interface.dart';

void main() {
  /// The documented codes (prompt section 11 / docs/ERRORS.md) and the type
  /// each one maps to.
  final Map<String, TypeMatcher<VideoNormalizationException>> documented =
      <String, TypeMatcher<VideoNormalizationException>>{
        'invalid_input': isA<InvalidInput>(),
        'unsupported_container': isA<UnsupportedContainer>(),
        'unsupported_video_codec': isA<UnsupportedVideoCodec>(),
        'unsupported_audio_codec': isA<UnsupportedAudioCodec>(),
        'encoder_configuration_unsupported':
            isA<EncoderConfigurationUnsupported>(),
        'hdr_conversion_unsupported': isA<HdrConversionUnsupported>(),
        'decoder_init_failed': isA<DecoderInitFailed>(),
        'encoder_init_failed': isA<EncoderInitFailed>(),
        'transcoding_failed': isA<TranscodingFailed>(),
        'audio_processing_failed': isA<AudioProcessingFailed>(),
        'muxing_failed': isA<MuxingFailed>(),
        'insufficient_storage': isA<InsufficientStorage>(),
        'insufficient_memory': isA<InsufficientMemory>(),
        'permission_denied': isA<PermissionDenied>(),
        'uri_access_failed': isA<UriAccessFailed>(),
        'browser_capability_missing': isA<BrowserCapabilityError>(),
        'worker_init_failed': isA<WorkerInitFailed>(),
        'target_size_unreachable': isA<TargetSizeUnreachable>(),
        'output_validation_failed': isA<OutputValidationFailed>(),
        'cancelled': isA<NormalizationCancelled>(),
        'timeout': isA<NormalizationTimeout>(),
        'internal': isA<InternalError>(),
      };

  group('code mapping', () {
    documented.forEach((
      String code,
      TypeMatcher<VideoNormalizationException> type,
    ) {
      test('$code maps to its own type and keeps its fields', () {
        final VideoNormalizationException error =
            VideoNormalizationException.fromCode(
              code,
              message: 'something happened',
              platform: 'android',
              details: const <String, Object?>{'nativeCode': 4003},
              cause: 'cause',
            );
        expect(error, type);
        expect(error.code, code);
        expect(error.message, 'something happened');
        expect(error.platform, 'android');
        expect(error.details, containsPair('nativeCode', 4003));
        expect(error.cause, 'cause');
      });
    });

    test('allCodes is exactly the documented set, without duplicates', () {
      expect(
        VideoNormalizationException.allCodes.toSet(),
        documented.keys.toSet(),
      );
      expect(
        VideoNormalizationException.allCodes.length,
        VideoNormalizationException.allCodes.toSet().length,
      );
      expect(VideoNormalizationException.allCodes, hasLength(22));
    });

    test(
      'an unknown code is a bug and becomes InternalError, recording the code',
      () {
        final VideoNormalizationException error =
            VideoNormalizationException.fromCode(
              'something_new',
              message: 'boom',
              platform: 'ios',
              details: const <String, Object?>{'a': 1},
            );
        expect(error, isA<InternalError>());
        expect(error.code, 'internal');
        expect(error.message, contains('something_new'));
        expect(error.message, contains('boom'));
        expect(error.details, containsPair('unknownCode', 'something_new'));
        expect(error.details, containsPair('a', 1));
        expect(error.platform, 'ios');
      },
    );

    test('a missing message falls back to the code', () {
      expect(
        VideoNormalizationException.fromCode('cancelled').message,
        'cancelled',
      );
    });

    test('codes are lower snake case', () {
      for (final String code in VideoNormalizationException.allCodes) {
        expect(code, matches(RegExp(r'^[a-z]+(_[a-z]+)*$')));
      }
    });
  });

  group('typed details', () {
    test('TargetSizeUnreachable carries the smallest achievable size', () {
      final VideoNormalizationException error =
          VideoNormalizationException.fromCode(
            'target_size_unreachable',
            details: const <String, Object?>{
              'smallestAchievableBytes': 1234567,
            },
          );
      expect((error as TargetSizeUnreachable).smallestAchievableBytes, 1234567);
      expect(
        (VideoNormalizationException.fromCode(
          'target_size_unreachable',
        ) as TargetSizeUnreachable).smallestAchievableBytes,
        isNull,
      );
    });

    test('OutputValidationFailed exposes the mismatching fields', () {
      final VideoNormalizationException error =
          VideoNormalizationException.fromCode(
            'output_validation_failed',
            details: const <String, Object?>{
              'mismatches': <Object?, Object?>{
                'width': <String, Object?>{'expected': 1280, 'actual': 1920},
              },
            },
          );
      expect((error as OutputValidationFailed).mismatches.keys, <String>[
        'width',
      ]);
      expect(const OutputValidationFailed('x').mismatches, isEmpty);
    });

    test('BrowserCapabilityError lists what is missing', () {
      final VideoNormalizationException error =
          VideoNormalizationException.fromCode(
            'browser_capability_missing',
            details: const <String, Object?>{
              'missing': <Object?>['VideoEncoder', 'secureContext'],
            },
          );
      expect((error as BrowserCapabilityError).missing, <String>[
        'VideoEncoder',
        'secureContext',
      ]);
      expect(const BrowserCapabilityError('x').missing, isEmpty);
    });
  });

  group('recoverable', () {
    test(
      'errors caused by the input or the configuration are not recoverable',
      () {
        for (final String code in <String>[
          'invalid_input',
          'unsupported_container',
          'unsupported_video_codec',
          'unsupported_audio_codec',
          'encoder_configuration_unsupported',
          'hdr_conversion_unsupported',
          'browser_capability_missing',
          'target_size_unreachable',
          'output_validation_failed',
          'internal',
        ]) {
          expect(
            VideoNormalizationException.fromCode(code).recoverable,
            isFalse,
            reason: code,
          );
        }
      },
    );

    test('resource and transient errors are recoverable', () {
      for (final String code in <String>[
        'decoder_init_failed',
        'encoder_init_failed',
        'transcoding_failed',
        'audio_processing_failed',
        'muxing_failed',
        'insufficient_storage',
        'insufficient_memory',
        'permission_denied',
        'uri_access_failed',
        'worker_init_failed',
        'cancelled',
        'timeout',
      ]) {
        expect(
          VideoNormalizationException.fromCode(code).recoverable,
          isTrue,
          reason: code,
        );
      }
    });
  });

  group('exhaustiveness and presentation', () {
    test(
      'the hierarchy is sealed: a switch without default compiles and is total',
      () {
        String describe(VideoNormalizationException e) => switch (e) {
          InvalidInput() => 'a',
          UnsupportedContainer() => 'b',
          UnsupportedVideoCodec() => 'c',
          UnsupportedAudioCodec() => 'd',
          EncoderConfigurationUnsupported() => 'e',
          HdrConversionUnsupported() => 'f',
          DecoderInitFailed() => 'g',
          EncoderInitFailed() => 'h',
          TranscodingFailed() => 'i',
          AudioProcessingFailed() => 'j',
          MuxingFailed() => 'k',
          InsufficientStorage() => 'l',
          InsufficientMemory() => 'm',
          PermissionDenied() => 'n',
          UriAccessFailed() => 'o',
          BrowserCapabilityError() => 'p',
          WorkerInitFailed() => 'q',
          TargetSizeUnreachable() => 'r',
          OutputValidationFailed() => 's',
          NormalizationCancelled() => 't',
          NormalizationTimeout() => 'u',
          InternalError() => 'v',
        };
        final Set<String> seen = <String>{
          for (final String code in VideoNormalizationException.allCodes)
            describe(VideoNormalizationException.fromCode(code)),
        };
        expect(seen, hasLength(22));
      },
    );

    test('toString names the type, code, platform and message', () {
      const InsufficientStorage error = InsufficientStorage(
        'Need 12 MB, have 3 MB',
        platform: 'android',
        details: <String, Object?>{'requiredBytes': 12000000},
      );
      expect(
        error.toString(),
        allOf(
          contains('InsufficientStorage'),
          contains('insufficient_storage'),
          contains('android'),
          contains('Need 12 MB'),
          contains('requiredBytes'),
        ),
      );
    });

    test('every exception is an Exception', () {
      expect(const InvalidInput('x'), isA<Exception>());
    });
  });

  group('platform exception mapping', () {
    test('code, message and map details survive the channel', () {
      final VideoNormalizationException error = exceptionFromPlatform(
        PlatformException(
          code: 'encoder_init_failed',
          message: 'MediaCodec.configure failed',
          details: <Object?, Object?>{
            'nativeCode': 4001,
            'codec': 'c2.android.avc.encoder',
          },
        ),
        'android',
      );
      expect(error, isA<EncoderInitFailed>());
      expect(error.platform, 'android');
      expect(error.message, 'MediaCodec.configure failed');
      expect(error.details, <String, Object?>{
        'nativeCode': 4001,
        'codec': 'c2.android.avc.encoder',
      });
      expect(error.cause, isA<PlatformException>());
    });

    test('non-map details are wrapped, null details stay null', () {
      expect(
        exceptionFromPlatform(
          PlatformException(code: 'internal', details: 'stack'),
          'ios',
        ).details,
        <String, Object?>{'details': 'stack'},
      );
      expect(
        exceptionFromPlatform(
          PlatformException(code: 'internal'),
          'ios',
        ).details,
        isNull,
      );
    });

    test("Pigeon's own channel-error is not a documented code and becomes InternalError", () {
      final VideoNormalizationException error = exceptionFromPlatform(
        PlatformException(
          code: 'channel-error',
          message: 'Unable to establish connection',
        ),
        'android',
      );
      expect(error, isA<InternalError>());
      expect(error.details, containsPair('unknownCode', 'channel-error'));
    });
  });
}
