import 'package:flutter_test/flutter_test.dart';
import 'package:clipshrink/clipshrink.dart';
import 'package:clipshrink/clipshrink_pigeon.dart';
import 'package:clipshrink/clipshrink_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

class MockClipshrinkPlatform
    with MockPlatformInterfaceMixin
    implements ClipshrinkPlatform {
  @override
  Future<String?> getPlatformVersion() => Future.value('42');
}

void main() {
  final initialPlatform = ClipshrinkPlatform.instance;

  test('PigeonClipshrink is the default instance', () {
    expect(initialPlatform, isInstanceOf<PigeonClipshrink>());
  });

  test('getPlatformVersion', () async {
    Clipshrink clipshrinkPlugin = Clipshrink();
    MockClipshrinkPlatform fakePlatform = MockClipshrinkPlatform();
    ClipshrinkPlatform.instance = fakePlatform;

    expect(await clipshrinkPlugin.getPlatformVersion(), '42');
  });
}
