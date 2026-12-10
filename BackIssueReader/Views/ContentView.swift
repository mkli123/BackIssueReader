import SwiftUI

struct ContentView: View {
    @EnvironmentObject private var settingsStore: ServerSettingsStore

    var body: some View {
        Group {
            if let settings = settingsStore.settings, let client = try? YACReaderClient(settings: settings) {
                BrowserShellView(settings: settings, client: client)
                    .id(settings)
            } else {
                ConnectionView()
            }
        }
        .frame(minWidth: 760, minHeight: 520)
    }
}
