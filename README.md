# Safe Clean

A native Mac app (SwiftUI, macOS 13 Ventura or newer, Apple Silicon and Intel) that shows what
is filling up **System Data** and clears only what is safe to clear. It has a light header with a
greeting, lime highlights, dark rounded cards and a striped storage meter.

## Build it on your Mac

```bash
xcode-select --install        # one time only, if you don't have Apple's developer tools
brew install create-dmg       # optional, gives the DMG its styled drag-to-Applications window
bash make-dmg.sh               # builds build/Safe Clean.app and build/SafeClean-1.0.dmg
```

To build just the app without a DMG, run `bash build.sh` and then `open "build/Safe Clean.app"`.

## Publish a new version (GitHub builds the DMG)

This repository includes a GitHub Actions workflow (`.github/workflows/release.yml`). Each time a
version tag is pushed, it builds the app on GitHub's Macs and attaches the DMG to a **Release**.

**From the website (no Terminal needed):**
1. Open the repository's **Releases** page and click **Draft a new release**.
2. Under **Choose a tag**, type a new version such as `v1.0.0`, then click **Create new tag**.
3. Click **Publish release**.
4. Open the **Actions** tab and wait about 5 minutes. The DMG is then attached to that release.

**From Terminal:** `git tag v1.0.0 && git push origin v1.0.0`

You can also start a test build at any time from **Actions › Build & Release › Run workflow**.
The DMG is attached to that run as a downloadable artifact.

### Opening the app on other Macs (signing)

Without an Apple Developer account, the DMG works, but macOS warns that it can't verify the
developer the first time it opens. People can get past this once:
**System Settings › Privacy & Security › scroll down › "Open Anyway"**.

To remove the warning, join the Apple Developer Program ($99/year), then add these
**repository secrets** (Settings › Secrets and variables › Actions). The workflow signs and
notarizes the DMG automatically when they exist:

| Secret | What it is |
|---|---|
| `MACOS_CERT_P12` | Your "Developer ID Application" certificate exported from Keychain Access as .p12, then base64-encoded: `base64 -i cert.p12 \| pbcopy` |
| `MACOS_CERT_PASSWORD` | The password you set when exporting the .p12 |
| `SIGN_IDENTITY` | e.g. `Developer ID Application: Your Name (TEAMID)` |
| `NOTARY_APPLE_ID` | Your Apple ID email |
| `NOTARY_TEAM_ID` | Your 10-character Team ID |
| `NOTARY_PASSWORD` | An app-specific password from appleid.apple.com |

## What it cleans

| Category | Default | Why it's safe |
|---|---|---|
| App caches (`~/Library/Caches`) | ✅ ticked (Apple's own caches unticked) | Apps rebuild caches automatically |
| Logs & crash reports | ✅ | Only used for troubleshooting |
| Xcode DerivedData, Simulator caches, npm/Gradle caches | ✅ | Rebuilt or re-downloaded when needed |
| Xcode iOS DeviceSupport, old iOS updates, old .dmg/.pkg in Downloads | ☐ review | Can be re-downloaded, but you decide |
| Time Machine local snapshots | ☐ review | Often the biggest part of System Data. Backups on your backup drive are not affected. macOS asks for your password |
| Unavailable iOS simulators | ☐ review | These can't run anyway |

**Shown but never removed:** iPhone/iPad backups, Docker's disk image and large app data in
Application Support. Each has a 🔍 button that shows it in Finder so you can decide yourself.

## Safety rules built into the code

- It looks only inside a fixed list of folders and never outside your home folder.
- A hard block-list covers Keychains, Preferences, Application Support, Containers, iCloud Drive,
  Mail, Messages, Photos, Safari, Documents, Desktop, Pictures, Movies and Music. Every item is
  checked against it again just before it's moved.
- Items are **moved to the Trash**, not deleted. Space is freed when you empty the Trash, and until
  then you can put anything back.
- It doesn't follow symbolic links, so it can't be led outside the allowed folders.
- It removes nothing until you click **Clean** and confirm.

## Good to know

- Quit big apps (browsers, Xcode, Spotify) before cleaning their caches for the best result.
- **Full Disk Access** (button in the app) is optional. Without it, the app skips folders macOS
  protects, such as iPhone backups.
- Part of "System Data" is managed by macOS itself: swap files, purgeable space and the sleep image.
  No app should remove these, and macOS shrinks them on its own. The Storage chart in System
  Settings can take a few minutes to update after cleaning.
