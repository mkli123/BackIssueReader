# Roadmap

What's planned for BackIssueReader, roughly in order. Generated from the author's task list,
so it changes as plans do; nothing here is a promise. Ideas and requests are welcome as issues.

## In progress

- Restored reader windows reopen at the page saved when the window was first opened, not the latest progress (window context carries a stale YACComic.currentPage)
- A failed Refresh draws "Unable to Load" on top of the old tiles: loadLibraries sets errorMessage without clearing items (loadItems clears them)
- Screenshot for the README (browser and a reader window, with comics that are fine to show publicly)
- Manual check: first-launch Local Network prompt, hostname (not just IP) and HTTPS
- Manual check: keyboard-only with macOS Keyboard navigation turned on, and VoiceOver by ear
- Manual check: smoke-test macOS 26 and macOS 14

## Planned

- Find why some progress syncs were lost: 4 of ~20 page turns right after switching servers never reached the server (later turns caught up); not reproducible on demand, one coincided with a 404 from the server
- In Fit Width, Space turns the page from mid-page; scroll a screenful first and turn only at the bottom
- After clicking a toolbar control, arrow keys stay on it and don't turn pages until the page is clicked
- Progress bar spans the tile, not the image, on wide covers
- Add search (/v2/library/{id}/search) and reading lists (/reading_lists)
- Info.plist versions from MARKETING_VERSION / CURRENT_PROJECT_VERSION
- Previous/next comic from RemoteComicInfo (already parsed, unused)
- Prebuilt, notarized download on GitHub Releases

## Ideas

- Saved pages are keyed by server URL, so the same server by another address (IP vs hostname, a proxy) doesn't see comics saved earlier
- Browser window doesn't restore the Continue Reading selection after relaunch (opens the library root)
- Limit cover requests to ~4 at a time and put folder listings ahead of them, only if folders get slow
- Open in YACReader from an SMB-mounted copy of the library (original file, no download)
- Open in YACReader: read YACReader's bookmark afterwards and sync it? (undocumented format, fragile)
- Queue progress made offline and send it when the server is back (now dropped after close)
- Cap disk usage for saved pages (currently uncapped)
- Cache covers on disk (they're refetched every launch)
- Narrow ATS from NSAllowsArbitraryLoads to NSAllowsLocalNetworking if every server is on a LAN IP, .local or a bare hostname
- Let the user remove entries from Recent Servers
