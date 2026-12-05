import SwiftUI

@main
struct iVMApp: App {
    @StateObject private var library = VMLibrary()
    @StateObject private var openRequests = OpenRequests()

    var body: some Scene {
        WindowGroup {
            LibraryView()
                .environmentObject(library)
                .environmentObject(openRequests)
                .tint(Theme.mint)
                // The scene, not a scroll view inside it, owns document
                // opening: a tap in Files can arrive before the library has
                // even been laid out.
                .onOpenURL { url in
                    openRequests.receive(url)
                }
        }
    }
}
