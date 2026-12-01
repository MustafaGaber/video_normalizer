// Tests of the web package that need a real browser: the live capability
// check, the Blob output, inputs and worker start-up failures.
//
// They would be `flutter test --platform chrome` tests of
// packages/video_normalizer_web. They live here, and run under
// `flutter drive`, because that is the browser runner that worked on the
// development machine; see docs/WEB_BROWSERS.md.
//
//   flutter drive -d chrome --headless --driver=test_driver/integration_test.dart //       --target=integration_test/web_unit_test.dart

import 'dart:js_interop';

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:video_normalizer/video_normalizer.dart';
import 'package:video_normalizer_web/video_normalizer_web.dart';
import 'package:web/web.dart' as web;

/// A browser that has everything except what the flags switch off.
class FakeBrowser implements BrowserEnvironment {
  FakeBrowser({this.webCodecs = true, this.worker = true});

  final bool webCodecs;
  final bool worker;

  @override
  bool get isSecureContext => true;
  @override
  bool get hasWorker => worker;
  @override
  bool get hasVideoDecoder => webCodecs;
  @override
  bool get hasVideoEncoder => webCodecs;
  @override
  bool get hasAudioEncoder => webCodecs;
  @override
  bool get hasOffscreenCanvas => true;
  @override
  bool get isChromium => webCodecs;
  @override
  String? get browserDescription => webCodecs ? 'Chromium 158' : 'Firefox 115';

  @override
  Future<bool> supportsVideoEncoder(Map<String, Object?> config) async =>
      webCodecs;

  @override
  Future<bool> supportsAudioEncoder(Map<String, Object?> config) async =>
      webCodecs;
}

web.Blob blobOf(String text) =>
    web.Blob(<JSAny>[text.toJS].toJS, web.BlobPropertyBag(type: 'video/mp4'));

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  group('the real browser', () {
    test('answers every capability question without throwing', () async {
      final VideoCapabilities capabilities = await VideoNormalizerWeb()
          .capabilities();
      // What the browser supports is recorded, not asserted: Chrome on
      // another machine may lack an H.264 or an AAC encoder.
      // ignore: avoid_print
      print(
        'browser capabilities: $capabilities; '
        'encoders: ${capabilities.encoders.map((VideoEncoderCapability e) => '${e.name} ${e.maxLevelByProfile}').join(', ')}',
      );
      expect(capabilities.platform, 'web');
      expect(capabilities.backend, VideoNormalizerWeb.backend);
      // The test page is served from localhost, which is a secure context.
      expect(capabilities.isSecureContext, isTrue);
      expect(capabilities.supportsWorkers, isTrue);
      expect(capabilities.isChromium, isTrue);
      expect(capabilities.osVersion, startsWith('Chromium '));
      expect(
        capabilities.isSupported,
        capabilities.missingCapabilities.isEmpty,
      );
    });
  });

  group('a browser without WebCodecs', () {
    test(
      'is reported as unsupported, with the missing classes named',
      () async {
        final VideoNormalizerWeb platform = VideoNormalizerWeb(
          environment: FakeBrowser(webCodecs: false),
        );
        final VideoCapabilities capabilities = await platform.capabilities();
        expect(capabilities.platform, 'web');
        expect(capabilities.isSupported, isFalse);
        expect(
          capabilities.missingCapabilities,
          containsAll(<String>['VideoDecoder', 'VideoEncoder', 'AudioEncoder']),
        );
        expect(VideoNormalizerWeb.activeWorkerCount, 0);
      },
    );

    test('a browser without Worker never tries to create one', () async {
      final VideoNormalizerWeb platform = VideoNormalizerWeb(
        environment: FakeBrowser(worker: false),
        workerScriptUrl: 'does-not-exist.js',
      );
      await expectLater(
        platform.inspect(VideoInput.blob(blobOf('x'))),
        throwsA(
          isA<BrowserCapabilityError>().having(
            (BrowserCapabilityError e) => e.missing,
            'missing',
            <String>['Worker'],
          ),
        ),
      );
      expect(VideoNormalizerWeb.activeWorkerCount, 0);
    });
  });

  group('inputs', () {
    test('paths and URIs are refused: a web video is a Blob', () async {
      final VideoNormalizerWeb platform = VideoNormalizerWeb();
      for (final VideoInput input in <VideoInput>[
        const VideoInput.file('/tmp/a.mp4'),
        const VideoInput.contentUri('content://a'),
        const VideoInput.fileUrl('file:///a.mp4'),
      ]) {
        await expectLater(
          platform.inspect(input),
          throwsA(
            isA<InvalidInput>().having(
              (InvalidInput e) => e.details?['reason'],
              'reason',
              'unsupported_input_kind',
            ),
          ),
        );
      }
    });

    test(
      'a worker script that cannot be loaded is worker_init_failed',
      () async {
        final VideoNormalizerWeb platform = VideoNormalizerWeb(
          workerScriptUrl: 'does-not-exist.js',
        );
        await expectLater(
          platform.inspect(VideoInput.blob(blobOf('x'))),
          throwsA(isA<WorkerInitFailed>()),
        );
        expect(VideoNormalizerWeb.activeWorkerCount, 0);
      },
    );
  });

  group('WebVideoOutput', () {
    test(
      'object URLs are created lazily, revoked, and gone on release',
      () async {
        final web.Blob blob = blobOf('twelve bytes');
        final WebVideoOutput output = WebVideoOutput(blob, isSourceFile: false);
        expect(output.path, isNull);
        expect(output.size, 12);
        expect(output.mimeType, 'video/mp4');
        expect(output.isSourceFile, isFalse);
        expect(output.blob, same(blob));

        final String url = output.objectUrl();
        expect(url, startsWith('blob:'));
        expect(output.objectUrl(), url, reason: 'the URL is created once');
        final web.Response response = await web.window.fetch(url.toJS).toDart;
        expect((await response.text().toDart).toDart, 'twelve bytes');

        output.revokeObjectUrl();
        output.revokeObjectUrl(); // Revoking twice is harmless.
        expect(
          output.objectUrl(),
          isNot(url),
          reason: 'a fresh URL afterwards',
        );

        await output.release();
        await output.release(); // Safe to call more than once.
        expect(output.blob, isNull);
        expect(output.size, 12);
        expect(output.objectUrl, throwsStateError);
        await expectLater(output.download('a.mp4'), throwsStateError);
      },
    );

    test('a source output keeps the caller\'s blob on release', () async {
      final web.Blob blob = blobOf('source');
      final VideoOutput output = await VideoNormalizerWeb().outputForSource(
        VideoInput.blob(blob),
        const VideoInfo(),
      );
      expect(output.isSourceFile, isTrue);
      final String url = output.objectUrl();
      await output.release();
      expect(output.blob, same(blob));
      expect(output.objectUrl(), isNot(url));
      output.revokeObjectUrl();
    });

    test('download() clicks a temporary anchor and removes it', () async {
      final WebVideoOutput output = WebVideoOutput(
        blobOf('data'),
        isSourceFile: false,
      );
      String? downloadName;
      String? href;
      void onClick(web.Event event) {
        final web.EventTarget? target = event.target;
        if (target != null && target.isA<web.HTMLAnchorElement>()) {
          final web.HTMLAnchorElement anchor = target as web.HTMLAnchorElement;
          downloadName = anchor.download;
          href = anchor.href;
          event.preventDefault(); // Nothing is saved during the test.
        }
      }

      final JSFunction listener = onClick.toJS;
      web.document.addEventListener('click', listener, true.toJS);
      try {
        await output.download('lesson.mp4');
      } finally {
        web.document.removeEventListener('click', listener, true.toJS);
      }
      expect(downloadName, 'lesson.mp4');
      expect(href, startsWith('blob:'));
      expect(web.document.querySelectorAll('a[download]').length, 0);
    });
  });

  test('the remaining platform methods', () async {
    final VideoNormalizerWeb platform = VideoNormalizerWeb();
    expect(platform.platformName, 'web');
    expect(await platform.cleanupTemporaryFiles(), 0);
    expect(await platform.cancelJob('nobody'), isFalse);
    await platform.setMaxConcurrentJobs(2);
    await expectLater(platform.setMaxConcurrentJobs(3), throwsRangeError);
    expect(platform.lastJobReport, isNull);
  });
}
