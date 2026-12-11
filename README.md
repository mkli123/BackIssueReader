# BackIssueReader

A native Mac app for reading the comics on your [YACReaderLibrary Server](https://www.yacreader.com/). Browse your libraries, read in separate resizable windows, pick up where you left off on any device, and keep pages for offline reading.

> **Unofficial client for YACReaderLibrary Server.** BackIssueReader is an independent project. It is not affiliated with, endorsed by, or supported by the YACReader project. Please report its bugs here, not to YACReader.

BackIssueReader only reads. It doesn't import, tag, edit or organize comics: that stays in YACReaderLibrary.

![The library browser with four comics, and a reader window showing a two-page spread](docs/screenshot.png)

<sub>Shown: *Little Nemo in Slumberland* (Winsor McCay, 1905), *Buster Brown, His Dog Tige and Their Troubles* (R. F. Outcault, 1904) and two *Foxy Grandpa* books (Carl E. Schultze, 1905 and 1908), all in the public domain.</sub>

## Features

- Browse every library and folder on the server, with covers.
- Read each comic in its own window: Fit Page or Fit Width, single or two-page spreads (shift them by a page when a comic pairs up wrong), manga (right-to-left) mode, keyboard and VoiceOver navigation.
- Reading progress syncs back to the server, so YACReader on your iPhone, iPad or another computer continues from the same page.
- Read checkmarks and "Page N of M" progress on comic tiles, plus a **Continue Reading** list across all libraries.
- Pages are cached on disk; **Save Comic Locally** downloads a whole comic for reading without the server.
- **Open in YACReader** (right-click a comic) hands a .cbz copy to YACReader.app on the same Mac.

## Requirements

- macOS 14 Sonoma or later, Apple silicon or Intel. Only macOS 27 has been tested; if something breaks on an earlier version, please open an issue.
- A running YACReaderLibrary Server that exposes its v2 API, usually on port 8080: either the server built into YACReaderLibrary (turn on **Enable the server** in its **Server connectivity** dialog) or the headless YACReaderLibraryServer (for example in Docker). The Mac must be able to reach it over the network.
- To build: Xcode 26 or later (the glass controls need the macOS 26 SDK). Tested with Xcode 27.2 on macOS 27.

There is no prebuilt download yet; build it from source as below.

## Build and run

1. Clone the repo and open `BackIssueReader.xcodeproj`.
2. Set your signing team. The cleanest way is to create `Config/Local.xcconfig` (gitignored) with the line `DEVELOPMENT_TEAM = YOURTEAMID`, which keeps the project file unchanged. Or pick a team under the `BackIssueReader` target → **Signing & Capabilities**. A free Apple ID "Personal Team" is enough to run it on your own Mac.
3. Select the shared `BackIssueReader` scheme and run on **My Mac**.

Prefer an Apple-issued signing identity to ad hoc signing: macOS ties Local Network permission to the signature, and ad hoc builds can ask for it again after every build ([Apple TN3179](https://developer.apple.com/documentation/technotes/tn3179-understanding-local-network-privacy)).

Build and run the tests from the command line (unsigned):

```sh
xcodebuild -project BackIssueReader.xcodeproj -scheme BackIssueReader \
  -configuration Debug -destination 'platform=macOS' \
  -derivedDataPath /tmp/backissue-build test CODE_SIGNING_ALLOWED=NO
```

Install a signed Release build in /Applications (needs `Config/Local.xcconfig` from step 2; quit the app before replacing it):

```sh
xcodebuild -project BackIssueReader.xcodeproj -scheme BackIssueReader \
  -configuration Release -destination 'generic/platform=macOS' \
  -derivedDataPath /tmp/backissue-release -allowProvisioningUpdates build
ditto /tmp/backissue-release/Build/Products/Release/BackIssueReader.app /Applications/BackIssueReader.app
```

Rebuilds signed with the same team keep their Local Network permission; an ad hoc or differently signed build asks again.

The tests use mock servers, temporary directories and their own preference suites; no live server is needed.

## Connecting

Enter the server's hostname or IP address and its port (for example `192.168.1.20` and `8080`). `http://` and `https://` prefixes work; put IPv6 addresses in brackets. Allow local network access when macOS asks.

If it can't connect, check **System Settings → Privacy & Security → Local Network**, the server's firewall, and that the server is running and enabled.

## Using it

- **⌘R** refreshes the current folder. Click a comic to open it in its own window; that window stays tied to its server even if the browser switches servers.
- Turn pages with the arrow keys, Space or the on-screen controls. Manga mode reverses left and right.
- In Two Pages, spreads pair 1–2, 3–4… If a comic's spreads come out split (an inserted ad or a missing page), turn on **Shift Spreads by One Page** in the reading options: the cover then shows alone and pages pair 2–3, 4–5…. It's remembered per comic.
- Progress is sent once page turns settle and when the reader closes. If the server is unreachable it's retried on the next page turn or on close, then dropped.
- **Fit Page** shows the whole page (click its left or right half to turn). **Fit Width** scrolls vertically; click the page to show the controls.
- Tab reveals and focuses the reading options. Controls stay visible while hovered, focused or with VoiceOver on. Reduce Transparency and Reduce Motion are respected.
- **Open in YACReader** downloads every page into `~/Downloads/BackIssueReader/<library>-<comic>/<title>.cbz` and opens it in YACReader.app. YACReader keeps its own bookmark for that file, so progress made there doesn't sync to the server. Library Actions can show or delete these copies.

## Known issues

- **A busy server can't open comics.** While YACReaderLibrary is scanning, updating or converting a library, it can answer page requests with 412 "opening file" for a long time. The reader keeps asking for about 18 seconds, then says the server is busy and shows a Retry button. Wait for the server to finish, then retry.
- Covers are fetched again on every launch (no disk cache yet).
- Saved pages have no disk-usage cap; clear them from the reader options or Library Actions.
- Progress made while the server is offline is dropped after the reader closes.
- The app allows plain HTTP to any host (an App Transport Security exception), because most YACReaderLibrary servers run on a home network without HTTPS.
- Untested on macOS 14 to 26. The app targets macOS 14 and has fallbacks for older systems, but it has only been run on macOS 27.

See [ROADMAP.md](ROADMAP.md) for what's planned.

## How it works

- `YACReaderClient` talks to the server's HTTP v2 API (libraries, folder listings, covers, pages, `/reading`, `/update`). No server changes are needed, and no YACReader code is included.
- `PageRepository` shares page requests between windows, cancels them, validates image data and serializes deletion against pending writes.
- `ImageCache` is an `NSCache` with a 256 MiB decoded-image target. Pages are stored under `Application Support/BackIssueReader/Comics` in the app's sandbox container.
- `ReaderViewModel` keeps reader state, navigation and progress sync separate from the SwiftUI views. No third-party packages.

## Contributing

Issues and pull requests are welcome. Please run the unit tests before sending a change. [AGENTS.md](AGENTS.md) has notes for working on the code, including with AI coding agents.

## License

[GPL-3.0](LICENSE). "YACReader" and "YACReaderLibrary" are the names of the YACReader project and are used here only to say which server this app works with.
