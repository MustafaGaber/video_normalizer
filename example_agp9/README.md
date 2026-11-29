# example_agp9 — AGP 9.x with built-in Kotlin

The AGP 9 consumer configuration is the canonical example app:

    packages/video_normalizer/example

It uses the current stable AGP 9.x, AGP's built-in Kotlin
(`android.builtInKotlin=true`), the new DSL, and no
`org.jetbrains.kotlin.android` plugin anywhere. It lives next to the
app-facing package because pub.dev shows a package's `example/` directory.

```
cd packages/video_normalizer/example
flutter build apk --release
flutter build appbundle --release
```

See `docs/ANDROID_BUILD.md` for every consumer configuration and its result.
