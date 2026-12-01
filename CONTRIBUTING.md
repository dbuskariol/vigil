# Contributing to Vigil

Vigil is a small personal utility. Contributions are welcome but the surface area is intentionally tight.

## Building locally

Requires Xcode 26 and [XcodeGen](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen`).

```sh
make build
make run
```

Local Debug builds do not require Developer ID signing. Sparkle stays inert unless `SUPublicEDKey` is populated in `App/Info.plist`.

Signed release builds are handled via GitHub Actions (`dbuskariol/macos-release-kit`) using secrets in the `release` environment.

## Pull requests

- Run `make verify` and `swift test` locally before opening the PR.
- Keep changes scoped. Identifier constants live in `Sources/VigilIdentifiers/`; do not duplicate them.
- Touching anything in the elevation paths (`Sources/vigil/Privilege.swift` install / sudoers / helper logic, or the AppleScript `do shell script with administrator privileges` flow in `Sources/VigilMenuBar/Helper.swift`) gets extra scrutiny — the trust model is documented in [`SECURITY.md`](SECURITY.md) and the foundational design rationale lives in [`docs/0.2.0-design.md`](docs/0.2.0-design.md).

## Releasing

Maintainers only. See [`RELEASING.md`](RELEASING.md).
