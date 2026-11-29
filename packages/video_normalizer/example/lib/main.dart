import 'package:material_ui/material_ui.dart';

void main() {
  runApp(const VideoNormalizerExampleApp());
}

/// Root widget of the example app.
class VideoNormalizerExampleApp extends StatelessWidget {
  /// Creates the example app.
  const VideoNormalizerExampleApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'video_normalizer example',
      home: Scaffold(
        appBar: AppBar(title: const Text('video_normalizer')),
        body: const Center(child: Text('Skeleton (M0)')),
      ),
    );
  }
}
