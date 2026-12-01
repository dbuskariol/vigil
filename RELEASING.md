# Releasing Vigil

Vigil uses the shared [`dbuskariol/macos-release-kit`](https://github.com/dbuskariol/macos-release-kit) GitHub Actions pipeline (`.github/workflows/release.yml`) to build, sign, notarize, package, and publish releases automatically on tag push.

## One-time repository setup

Configure the following secrets in the GitHub Actions **`release`** deployment environment:

| Secret | Purpose |
| :--- | :--- |
| `DEVELOPER_ID_P12_BASE64` | Base64-encoded Developer ID Application `.p12` |
| `DEVELOPER_ID_P12_PASSWORD` | Password for the `.p12` |
| `APPLE_DEVELOPMENT_TEAM` | 10-character Apple Team ID |
| `APP_STORE_CONNECT_KEY_P8_BASE64` | Base64-encoded App Store Connect API `.p8` key |
| `APP_STORE_CONNECT_KEY_ID` | App Store Connect API Key ID |
| `APP_STORE_CONNECT_ISSUER_ID` | App Store Connect API Issuer ID |
| `SPARKLE_PRIVATE_KEY_BASE64` | Base64-encoded Sparkle 2 EdDSA private key |

Ensure `SUPublicEDKey` in `App/Info.plist` matches the public half of `SPARKLE_PRIVATE_KEY_BASE64` (`SUFeedURL` is already set to `https://github.com/dbuskariol/vigil/releases/latest/download/appcast.xml`).

## Cutting a release

1. Bump `MARKETING_VERSION` (human version, e.g. `0.3.0`) and strictly increment `CURRENT_PROJECT_VERSION` (Sparkle's numeric ordering key) in `project.yml`.
2. Optionally update `Documentation/RELEASE_NOTES.md` (if absent, GitHub Actions auto-generates release notes from merged PRs/commits).
3. Run local verification:
   ```sh
   make verify
   swift test
   ```
4. Commit the version bump, tag it, and push:
   ```sh
   git tag v0.3.0
   git push origin main v0.3.0
   ```
   The tag name (`vX.Y.Z`) must match `MARKETING_VERSION` (`X.Y.Z`) — the pipeline fails closed if they differ.

5. GitHub Actions (`Release` workflow) automatically:
   - Generates `Vigil.xcodeproj` via XcodeGen
   - Imports the Developer ID certificate into an ephemeral keychain
   - Archives a signed universal (`arm64` + `x86_64`) Release `Vigil.app` (with the embedded `vigil` CLI signed with `App/Helper.entitlements`)
   - Notarizes and staples `Vigil.app` via `notarytool`
   - Packages the Sparkle `.zip` and EdDSA-signed `appcast.xml`
   - Builds, signs, notarizes, staples, and mount-verifies the `.dmg`
   - Writes `SHA256SUMS` and `release.json`, uploads dSYMs/notarization logs as workflow artifacts, publishes the GitHub Release, and destroys all temporary credentials.
