# example_agp9_kgp — the unmodified Flutter template (AGP 9 + KGP)

`android/` is exactly what `flutter create` generates with Flutter 3.50.1 and
has not been edited: AGP 9.3.1, Gradle 9.5.0, `org.jetbrains.kotlin.android`
2.4.20 on the classpath, `android.builtInKotlin=false` and
`android.newDsl=false`.

This is the configuration most Flutter 3.50 apps have today. In it the Flutter
Gradle plugin applies the Kotlin Gradle Plugin to plugin projects itself, and
`video_normalizer_android`'s build script must detect that and not apply it a
second time.

The Dart code is the canonical example (`packages/video_normalizer/example`).

```
cd example_agp9_kgp
flutter build apk --release
flutter build appbundle --release
```
