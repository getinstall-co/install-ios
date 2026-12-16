# InstallSDK

iOS SDK for [Install](https://getinstall.co). A link opens the app on the right screen, including after an App Store download, and records which campaign brought the install.

Requirements: iOS 15 or later, Xcode 15 or later, Swift 5.9.

## Swift Package Manager

In Xcode, choose File > Add Package Dependencies and enter:

```
https://github.com/getinstall-co/install-ios
```

Add the `InstallSDK` product to your app target.

## CocoaPods

```ruby
pod 'InstallSDK', '~> 0.1'
```

```swift
import InstallSDK

Install.start(sdkKey: "install_live_…")
```

The full guide is at [getinstall.co/docs/ios](https://getinstall.co/docs/ios). Licensed under Apache 2.0.
