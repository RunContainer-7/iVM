import SwiftUI

@main
struct iVMApp: App {
    @StateObject private var library = VMLibrary()
    @StateObject private var openRequests: OpenRequests

    init() {
        let requests = OpenRequests()
        #if DEBUG
        // A UI test cannot tap a file in Files, but it can hand the app the
        // same URL the scene would receive. This is compiled out of Release.
        let arguments = ProcessInfo.processInfo.arguments
        if let flag = arguments.firstIndex(of: "-IVMOpenURL"),
           flag + 1 < arguments.count,
           let url = URL(string: arguments[flag + 1]) {
            requests.receive(url)
        }
        #endif
        _openRequests = StateObject(wrappedValue: requests)
    }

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
