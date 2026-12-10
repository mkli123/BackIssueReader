# Roadmap

What's planned for BackIssueReader, roughly in order. Generated from the author's task list,
so it changes as plans do; nothing here is a promise. Ideas and requests are welcome as issues.

## In progress

- Clearer error when the server never finishes opening a comic (412 "opening file" until timeout)
- Manual check: progress sync against a real server (page turns, closing the reader, final two-page spread marks read, other devices pick it up)

## Planned

- Manual check: a comic read in the built-in reader joins Continue Reading; a finished one leaves it
- Progress bar spans the tile, not the image, on wide covers
- Add search (/v2/library/{id}/search) and reading lists (/reading_lists)
- Info.plist versions from MARKETING_VERSION / CURRENT_PROJECT_VERSION
- Previous/next comic from RemoteComicInfo (already parsed, unused)
- Screenshot for the README (browser and a reader window, with comics that are fine to show publicly)
- Prebuilt, notarized download on GitHub Releases
- Manual check: launch and window restoration from the shared scheme in Xcode 27 on macOS 27
- Manual check: real YACReader server; grant, deny and re-enable local-network permission; HTTP IP/hostname and HTTPS
- Manual check: rapid folder/page changes, retries after server interruption, two reader windows, server switching, deleting pages during downloads
- Manual check: narrow/large windows, fullscreen, two-page manga, Fit Width scrolling, keyboard-only, VoiceOver, Reduce Motion, Reduce Transparency
- Manual check: large comic memory in Instruments; reopen a saved comic with the server stopped
- Manual check: smoke-test macOS 26 and macOS 14

## Ideas

- Limit cover requests to ~4 at a time and put folder listings ahead of them, only if folders get slow
- Open in YACReader from an SMB-mounted copy of the library (original file, no download)
- Open in YACReader: read YACReader's bookmark afterwards and sync it? (undocumented format, fragile)
- Queue progress made offline and send it when the server is back (now dropped after close)
- Cap disk usage for saved pages (currently uncapped)
- Cache covers on disk (they're refetched every launch)
- Narrow ATS from NSAllowsArbitraryLoads to NSAllowsLocalNetworking if every server is on a LAN IP, .local or a bare hostname
- Let the user remove entries from Recent Servers
