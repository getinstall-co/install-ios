Pod::Spec.new do |spec|
  spec.name = "InstallSDK"
  spec.version = "0.1.0"
  spec.summary = "iOS SDK for deferred deep links and event capture."
  spec.homepage = "https://getinstall.co"
  spec.license = { type: "Apache-2.0" }
  spec.author = { "Install" => "hello@getinstall.co" }
  spec.source = { git: "https://github.com/getinstall-co/install-ios.git", tag: spec.version.to_s }
  spec.swift_version = "5.9"
  spec.ios.deployment_target = "13.0"
  spec.source_files = "Sources/**/*.swift"
  spec.resource_bundles = { "InstallSDK" => ["PrivacyInfo.xcprivacy"] }
  spec.frameworks = "AdSupport", "StoreKit", "AppTrackingTransparency"
end
