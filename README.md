# SCAdBlock

A small ad blocker for the SoundCloud iOS app. It is an independent project. It is not part of PwEevee or any Spotify tweak.

Target: SoundCloud 9.3.0 (`com.soundcloud.TouchApp`), arm64, iOS 18.5 or newer.

## What it blocks

- Audio ads, video ads and interstitials: SoundCloud's own ad permission check returns NO, so no ad is requested.
- Banner ad slots on track, playlist, profile and search pages: the banner slot check returns NO, so the empty box is not created.
- Ad network requests: requests to SoundCloud's ad endpoints (`/ads/...`, `/audio-ads`) and to ad network hosts (for example `ads.soundcloud.com`, `adswizz.com`, `htlbid.com`, `prebid-server.com`, `aditude.io`, `doubleclick.net`, `googlesyndication.com`, `an.facebook.com`) fail at once.

The ad blocker does not give you a Go+ subscription. The separate "Full catalogue" toggle clears the client-side preview, Go+ tier and region-block flags on play queue tracks (see below). If SoundCloud's server does not send the full stream URL for a track, the track still cannot play in full.

## Tweak menu

Open the menu in one of two ways:

1. Press and hold the Home button in the bottom-left corner of the tab bar (about 0.45 s).
2. Open Messages with the icon on the top right. A "Ven's Tweak" button appears at the bottom of the Messages screen. Tap it.

The menu is a sheet titled "Ven's Tweak" with two toggles:

- "Ad blocker" (on by default): turns the ad checks and the URL blocking on or off. Saved under `ven.tweak.adblock.enabled`.
- "Full catalogue" (on by default): makes SoundCloud treat the account as a SoundCloud Go+ subscriber on the device. Saved under `ven.tweak.fullcatalogue.enabled`. Restart SoundCloud after changing it. It does three things:
  - Rewrites the answer of `https://api-mobile.soundcloud.com/configuration/ios`: the `plan` becomes the Go+ plan (`high_tier`, `go-plus`, `SoundCloud Go+`), the `features` list has `offline_sync`, `no_audio_ads`, `hq_audio` and `system_playlist_in_library` enabled, and `upsells` is empty. This is the same change that the SoundCloud Go+ Loon plugin makes at the network level.
  - Removes the upgrade tab and the "listen without ads" badge from the `appleUpsellsLegacy` GraphQL answer.
  - Hooks the app's own checks: `UpsellManager` returns NO for `shouldUpsell`, `shouldUpsellForTrack:`, `shouldUpsellForPlaylist:`, `shouldShowTabBarUpsell` and `shouldUpsellGoLite` (and YES for `canNotUpsell`); `GoLitePlanManager -isGoLiteAvailable` returns NO; `UserFeaturesService` returns YES for `isNoAudioAdsEnabled`, `isHQAudioFeatureEnabled` and `isOfflineSyncFeatureEnabled`; and the play queue tracks report `snipped`, `blocked`, `monetizable`, `subMidTier`, `subHighTier`, `isMonetizable`, `isMonetizableAdGeo` and `AdPlayQueueManager -isItemMonetizable:` as NO.
  - Clears the same flags at the track data source in `SCData`: the Core Data model (`CDTrack`, `_CDTrack`, `CDPlayable`, `CDTranscoding`) and the legacy API model (`MobileApiTrack`, `MobileApiTranscoding`) report `blocked`, `snipped`, `monetizable`, `subMidTier`, `subHighTier` and `geoblocked` as NO and `isPlayable` as YES. Their setters drop writes of YES.
  - Cleans the same booleans (`blocked`, `snipped`, `monetizable`, `subMidTier`, `subHighTier`) in every SoundCloud API and GraphQL answer (`api.soundcloud.com`, `api-v2.soundcloud.com`, `api-mobile.soundcloud.com`, `graph.soundcloud.com`), so the track list, track page and availability logic never see a track as Go+ only, preview only or region blocked. This is what fixes the "Not available" label on Go+ tracks.
  When the toggle is off, all of this returns to the app's real values. This is a client-side change; it does not give your account a real subscription. The server can still refuse a stream.
- "Liquid Glass UI" (on by default): gives the app a liquid glass look. It adds a `UIVisualEffectView` with `UIGlassEffect` (iOS 26+; a dark chrome blur on older iOS) behind the content of `UITabBar` and `UINavigationBar` (with transparent bar backgrounds), behind the full-screen player (the player's large `PlayerGradientView` background is hidden so the glass shows through), and styles the tweak menu, the lyrics sheet and the floating buttons with a glass `UIVisualEffectView`. Saved under `ven.tweak.liquidglass.enabled`.
- "Lyrics" (on by default): on the full-screen player, a glass "Lyrics" button appears under the track title and artist at the top left. Tap it to open a lyrics sheet for the current song. The sheet looks up the song on LRCLIB (`https://lrclib.net/api/search`, keyless and open) by title and artist, with a text fallback, and shows synced lyrics with the current line highlighted and auto-scrolled when LRCLIB has them, otherwise plain lyrics. The sheet is a teal card with a "Lyrics" header on a dark surround: lines above the current line are dim teal, the current line is white and lines below it are light blue, with a soft fade at the bottom and a music note line for instrumental gaps. While the three glass buttons show on the player, SoundCloud's comment box (the "Comment..." bar with the emoji reactions) is put away so it does not cover them; it comes back when the Lyrics toggle is off. Tap a synced line to seek the song to that line. The tweak finds the player's `PlayerItemService` on the player view controller and calls `-seekToProgress:`, using `fullDuration` first (with `TrackPlayerViewController` and the captured Playback `Player` as fallbacks). Full catalogue also hooks `playableDuration` to return `fullDuration` on every class that has both, so a seek past the short preview length on a Go+ track stays in the full song instead of moving to the next track. The current line is moved at once and held for a moment until the seek shows up in the playhead. If the song changes, the sheet loads the new song. Saved under `ven.tweak.lyrics.enabled`.

Sync details:

- Line times come from the LRC timestamps. `[offset:]` tags are applied, and LRC tags such as `[ar:]`, `[ti:]` are ignored, so they no longer become lyric lines.
- LRCLIB records are scored by title, artist and track duration. A record with a different title is rejected, so a cover or a different song is not shown.
- The player's `PlayerItemService` `isPlaying` and `currentProgress` keep the highlight on the real playhead (paused songs hold still).
- The highlight changes only text attributes, so the text and the scroll position stay stable. Instrumental gaps of 5 seconds or more show a `...` line whose three dots pulse smoothly, one step per frame.

How the two entry points work:

- Long press: a `UILongPressGestureRecognizer` is added to the key window. If the touch point is in the left third of a `UITabBar`, or (for a custom SwiftUI tab bar) in the bottom-left corner of the screen, the menu opens.
- Messages: a timer checks the visible texts of the key window for the Messages screen texts ("All messages", "Unread only", "Search message", "New message", ...). When they are found, a "Ven's Tweak" button is added to the window above the bottom safe area. It is removed when the Messages screen closes.

## Files

- `tweak/Tweak.m`: the tweak source. It has the ad blocking hooks (`AdsRequestPermitter -shouldRequestAds` returns NO, `DisplayAdBannerFeatureProvider -canRequestAdBanner` returns NO), an `NSURLProtocol` added to every `NSURLSession` that blocks ad URLs and rewrites the configuration and upsell GraphQL answers, the full catalogue hooks (see the menu section), the menu and its two entry points, and the sideload fixes.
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


## Local lyrics (.lrc) and lyrics provider

The lyrics lookup is pluggable:

1. Local file first: if `Documents/SCABLyrics/` in the app's data container has an `.lrc` file whose name matches the song (for example `demo song one_demo artist.lrc`), the tweak uses it. Both synced (`[mm:ss.xx] line`) and plain text work.
2. Online fallback: LRCLIB search (`https://lrclib.net/api/search`) by title and artist.

To use another API or a licensed provider, replace the lookup inside `-[SCABLyricsViewController loadLyrics]` in `tweak/Tweak.m`. Pass the result to `showRecord:` with `syncedLyrics` (LRC text) or `plainLyrics`.

Sample files for testing are in `lyrics/` (`demo_song_one_demo_artist.lrc`, `demo_song_two_demo_artist.lrc`). Copy them into the app's `Documents/SCABLyrics/` folder (Files app or a file tool) to try them.
