import SwiftUI

@main
struct iVMApp: App {
    @StateObject private var library = VMLibrary()

    var body: some Scene {
        WindowGroup {
            LibraryView()
                .environmentObject(library)
                .tint(Theme.mint)
        }
    }
}
