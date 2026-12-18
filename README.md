# SCAdBlock

A small ad blocker for the SoundCloud iOS app. It is an independent project. It is not part of PwEevee or any Spotify tweak.

Target: SoundCloud 9.3.0 (`com.soundcloud.TouchApp`), arm64, iOS 18.5 or newer.

## What it blocks

- Audio ads, video ads and interstitials: SoundCloud's own ad permission check returns NO, so no ad is requested.
- Banner ad slots on track, playlist, profile and search pages: the banner slot check returns NO, so the empty box is not created.
- Ad network requests: requests to SoundCloud's ad endpoints (`/ads/...`, `/audio-ads`) and to ad network hosts (for example `ads.soundcloud.com`, `adswizz.com`, `htlbid.com`, `prebid-server.com`, `aditude.io`, `doubleclick.net`, `googlesyndication.com`, `an.facebook.com`) fail at once.

Nothing from SoundCloud Go is unlocked.

## Tweak menu

Open the menu in one of two ways:

1. Press and hold the Home button in the bottom-left corner of the tab bar (about 0.45 s).
2. Open Messages with the icon on the top right. A "Ven's Tweak" button appears at the bottom of the Messages screen. Tap it.

The menu is a sheet titled "Ven's Tweak" with one toggle: "Ad blocker". It is on by default. The setting is saved in `NSUserDefaults` under `ven.tweak.adblock.enabled`. When the toggle is off, the ad checks and the URL blocking step aside and the app behaves as before.

How the two entry points work:

- Long press: a `UILongPressGestureRecognizer` is added to the key window. If the touch point is in the left third of a `UITabBar`, or (for a custom SwiftUI tab bar) in the bottom-left corner of the screen, the menu opens.
- Messages: a timer checks the visible texts of the key window for the Messages screen texts ("All messages", "Unread only", "Search message", "New message", ...). When they are found, a "Ven's Tweak" button is added to the window above the bottom safe area. It is removed when the Messages screen closes.

## Files

- `tweak/Tweak.m`: the tweak source. It hooks three things:
  - `_TtC10SoundCloud19AdsRequestPermitter` `-shouldRequestAds` returns NO.
  - `_TtC3Ads30DisplayAdBannerFeatureProvider` `-canRequestAdBanner` returns NO.
  - `NSURLSessionConfiguration` `-protocolClasses` gets an ad blocking `NSURLProtocol` added.
- `tweak/Makefile`, `tweak/scadblock.plist`: Theos tweak build files.
- `codemagic.yaml`: builds `dist/scadblock.dylib` on Codemagic (mac_mini_m2).
- `scripts/patch_ipa.py`: injects the dylib into a decrypted SoundCloud IPA:
  - adds one `LC_LOAD_DYLIB` command (`@executable_path/Frameworks/scadblock.dylib`) to the main `SoundCloud` binary (in the free space of the load command area, no other bytes change);
  - adds `Payload/SoundCloud.app/Frameworks/scadblock.dylib`;
  - checks the result.

## Usage

1. Build the dylib on Codemagic (workflow `scadblock-dylib`).
2. Download the artifact `scadblock.dylib`.
3. Run:

   ```
   python scripts/patch_ipa.py --src references/soundcloud.ipa --dylib scadblock.dylib --out soundcloud-adblock.ipa
   ```

4. Install the IPA with SideStore. Delete SoundCloud fully before you install.

## Sideload fixes

SideStore signs the app again with a different bundle ID (for example `com.soundcloud.TouchApp.7F4YZLZDLK`) and without SoundCloud's app group and keychain entitlements. SoundCloud breaks under that:
- It opens its Core Data database for writing only when its bundle ID is `com.soundcloud.TouchApp`. With any other bundle ID it opens a read-only copy, and on a fresh install the app crashes at startup inside `SCData`.

So the tweak adds the same kind of fixes as PSSoundcloud's sideload fixes:
- Bundle ID: `NSBundle` for the main bundle reports `com.soundcloud.TouchApp` to the app's code (`bundleIdentifier`, `objectForInfoDictionaryKey:`, `infoDictionary`, `bundleWithIdentifier:`). The installed app keeps its own bundle ID on the device.
- App groups: `-[NSFileManager containerURLForSecurityApplicationGroupIdentifier:]` returns `Library/SCABAppGroups/<group>` when the real group is not available. App group `NSUserDefaults` suites (`group.*`) are moved to `scab.group.*` so they never touch the missing group container.
- Receipt: `appStoreReceiptURL` reports `receipt` instead of `sandboxReceipt`, so the app does not treat itself as a TestFlight build.
- Keychain: `SecItemAdd`, `SecItemCopyMatching`, `SecItemUpdate` and `SecItemDelete` are rebound with fishhook. Items that ask for an access group the signed app does not have are moved to the keychain access group the app can use (found by a probe item at start).

## Notes

- The main binary is changed, so its old signature is no longer valid. SideStore signs the app again when it installs it, so the IPA is given as unsigned.
- The tweak was not tested on a device. If SoundCloud changes or removes the hooked classes, ads come back until the tweak is updated.
