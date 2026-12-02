#
# To learn more about a Podspec see http://guides.cocoapods.org/syntax/podspec.html.
# Run `pod lib lint video_normalizer_ios.podspec` to validate before publishing.
#
Pod::Spec.new do |s|
  s.name             = 'video_normalizer_ios'
  s.version          = '0.1.2'
  s.summary          = 'iOS implementation of the video_normalizer Flutter plugin.'
  s.description      = <<-DESC
Normalizes videos into a standard H.264 + AAC-LC MP4 with AVAssetReader and
AVAssetWriter. Local processing only.
                       DESC
  s.homepage         = 'https://pub.dev/packages/video_normalizer_ios'
  s.license          = { :type => 'BSD-3-Clause', :file => '../LICENSE' }
  s.author           = { 'The video_normalizer authors' => 'noreply@example.com' }
  s.source           = { :path => '.' }
  s.source_files     = 'video_normalizer_ios/Sources/video_normalizer_ios/**/*.swift'
  s.resource_bundles = { 'video_normalizer_ios_privacy' => ['video_normalizer_ios/Sources/video_normalizer_ios/PrivacyInfo.xcprivacy'] }
  s.dependency 'Flutter'
  s.platform         = :ios, '15.0'
  s.frameworks       = 'AVFoundation', 'CoreMedia', 'CoreVideo', 'VideoToolbox'

  # Flutter.framework does not contain a i386 slice.
  s.pod_target_xcconfig = { 'DEFINES_MODULE' => 'YES', 'EXCLUDED_ARCHS[sdk=iphonesimulator*]' => 'i386' }
  s.swift_version    = '5.9'
end
