# example_agp8 — AGP 8.x + Kotlin Gradle Plugin (Blocked on Flutter 3.50)

This app is the "AGP 8.x consumer" the project brief asks for: AGP 8.13.2,
Gradle 8.13, and `org.jetbrains.kotlin.android` 2.3.21 applied by the app. Its
Dart code is the canonical example
(`packages/video_normalizer/example`); only `android/` differs.

**Status: Blocked.** It cannot be built with Flutter 3.50.1, the current stable
release, and the cause is in Flutter's own Gradle plugin, not in
`video_normalizer`:

* Without a bypass, Flutter rejects the configuration:
  `Error: Your project's Gradle version (8.13.0) is lower than Flutter's
  minimum supported version of 9.3.1.` Flutter 3.50.1 also requires AGP 9.1.1
  or newer and Kotlin 2.4.10 or newer.
* With the documented bypass (`--android-skip-build-dependency-validation`),
  applying `dev.flutter.flutter-gradle-plugin` fails before any plugin project
  is configured:

  ```
  java.lang.NoSuchMethodError: 'com.android.build.api.dsl.ApplicationDefaultConfig
      com.android.build.api.dsl.ApplicationExtension.getDefaultConfig()'
      at com.flutter.gradle.FlutterPlugin$Companion.configureAbiWithoutSplits(FlutterPlugin.kt:435)
  ```

Logs: `docs/logs/M0/build_agp8.13.2_*.log`. Details and consequences:
`docs/ANDROID_BUILD.md` and decision D-006 in `docs/DECISIONS.md`.

The directory is kept as a reproducer. To re-check with another toolchain:

```
cd example_agp8
flutter build apk --release --android-skip-build-dependency-validation
```

The configuration that carries the "Kotlin Gradle Plugin applied by the
consumer" generation on current Flutter is `example_agp9_kgp/`, which builds.
