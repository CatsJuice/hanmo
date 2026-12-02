import SwiftUI

@main
struct HanmoApp: App {
    @StateObject private var store = ArtworkStore()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(store)
                .preferredColorScheme(.light)
        }
    }
}

struct RootView: View {
    @EnvironmentObject private var store: ArtworkStore
    @State private var open: Artwork?

    var body: some View {
        ZStack {
            GalleryView { work in
                withAnimation(.easeInOut(duration: 0.3)) { open = work }
            }
            if let work = open {
                DeskView(artwork: work) {
                    withAnimation(.easeInOut(duration: 0.3)) { open = nil }
                }
                .id(work.id)
                .transition(.opacity)
                .zIndex(1)
            }
        }
        .onAppear {
            // Launch argument for UI checks: open (or create) a sheet straight away.
            if ProcessInfo.processInfo.arguments.contains("-openDesk") {
                open = store.works.first ?? store.create(title: "试笔", paperID: "sheng", size: PaperSize.presets[1], guide: GuideConfig())
            }
        }
    }
}
