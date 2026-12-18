# SCAdBlock

A small ad blocker for the SoundCloud iOS app. It is an independent project. It is not part of PwEevee or any Spotify tweak.

Target: SoundCloud 9.3.0 (`com.soundcloud.TouchApp`), arm64, iOS 18.5 or newer.

## What it blocks

- Audio ads, video ads and interstitials: SoundCloud's own ad permission check returns NO, so no ad is requested.
- Banner ad slots on track, playlist, profile and search pages: the banner slot check returns NO, so the empty box is not created.
- Ad network requests: requests to SoundCloud's ad endpoints (`/ads/...`, `/audio-ads`) and to ad network hosts (for example `ads.soundcloud.com`, `adswizz.com`, `htlbid.com`, `prebid-server.com`, `aditude.io`, `doubleclick.net`, `googlesyndication.com`, `an.facebook.com`) fail at once.

Nothing from SoundCloud Go is unlocked.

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

## Notes

- The main binary is changed, so its old signature is no longer valid. SideStore signs the app again when it installs it, so the IPA is given as unsigned.
- The tweak was not tested on a device. If SoundCloud changes or removes the hooked classes, ads come back until the tweak is updated.
