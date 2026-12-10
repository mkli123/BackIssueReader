# BackIssueReader: notes for contributors and coding agents

Native SwiftUI Mac client (macOS 14+) for YACReaderLibrary Server. It only reads: browsing, reading, progress sync and local page caching. No library management. See README.md for features, build steps and known issues.

## Layout

- `BackIssueReader/API/`: `YACReaderClient` (the server's HTTP v2 API), `ServerSettings` (host/port parsing), `PageRepository` and `ImageCache` (page loading and caching), `LocalComicStore` (pages on disk), `YACReaderHandoff` (Open in YACReader).
- `BackIssueReader/Models/`: Codable models for the server's JSON.
- `BackIssueReader/Views/`: SwiftUI views; `ReaderViewModel` holds reader state and progress sync.
- `BackIssueReaderTests/`: XCTest suite with mock transports. No live server needed.

## Rules

- Swift 6 strict concurrency; no third-party packages.
- Signing comes from `Config/Signing.xcconfig`, which includes the gitignored `Config/Local.xcconfig` for `DEVELOPMENT_TEAM`. Don't commit a team ID in `project.pbxproj`.
- Keep the deployment target at macOS 14. Guard newer APIs (glass effects need macOS 26) with `#available` and a fallback.
- View models take a `YACReaderServing` transport, a `PageRepository` and isolated `UserDefaults` so tests can inject them. Keep it that way.
- The server API reference is the upstream YACReader source (`YACReaderLibrary/server/`, GPL-3.0). Read it to learn the API, but don't copy code from it.
- Reading progress (`currentPage`, sent to and read from the server) counts from 1; the reader's `pageIndex` counts from 0.

## Build and test

```sh
xcodebuild -project BackIssueReader.xcodeproj -scheme BackIssueReader \
  -configuration Debug -destination 'platform=macOS' \
  -derivedDataPath /tmp/backissue-build test -only-testing:BackIssueReaderTests CODE_SIGNING_ALLOWED=NO
```

Run unit tests only (`-only-testing:BackIssueReaderTests`). Add a test with every behavior change.

## Planned work

ROADMAP.md lists open work. In the author's checkout it's generated from a private task list by `scripts/make_roadmap.py`; contributors can edit ROADMAP.md directly in a pull request.
