import SwiftUI

struct ReaderWindowContext: Codable, Hashable {
    let settings: ServerSettings
    let comic: YACComic
}

@main
struct BackIssueReaderApp: App {
    @StateObject private var settings = ServerSettingsStore()

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(settings)
        }
        .defaultSize(width: 1100, height: 780)
        .commands { SidebarCommands() }

        WindowGroup("Reader", id: "reader", for: ReaderWindowContext.self) { $context in
            ReaderWindowView(context: context)
        }
        .defaultSize(width: 1100, height: 780)
    }
}

struct ReaderWindowView: View {
    let context: ReaderWindowContext?

    var body: some View {
        if let context, let client = try? YACReaderClient(settings: context.settings) {
            ReaderView(client: client, comic: context.comic)
                .id(context)
                .frame(minWidth: 640, minHeight: 440)
        } else {
            ContentUnavailableView(
                "Reader Unavailable",
                systemImage: "exclamationmark.triangle",
                description: Text("Reconnect to your YACReader server and open the comic again.")
            )
            .frame(minWidth: 520, minHeight: 320)
        }
    }
}
