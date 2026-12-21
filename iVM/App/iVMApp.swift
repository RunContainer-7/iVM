import Foundation
import SwiftUI

@main
struct iVMApp: App {
    @StateObject private var library = VMLibrary()
    @StateObject private var openRequests: OpenRequests

    init() {
        // Install the signal guard before any machine can run, so a fatal
        // signal leaves a line in Documents/ivm-engine.log, and a fault inside
        // generated ARM64 returns to the interpreter instead of closing iVM.
        JITFaultGuard.install()
        NSSetUncaughtExceptionHandler { exception in
            let reason = exception.reason ?? "no reason"
            // Only the C log: taking EngineLog's Swift lock inside an
            // exception handler could deadlock if the failing thread held it.
            JITFaultGuard.log("[crash] uncaught exception \(exception.name.rawValue): \(reason)")
        }
        let short = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?"
        let ios = ProcessInfo.processInfo.operatingSystemVersion
        EngineLog.write("app launch: iVM \(short) (\(build)) · iOS \(ios.majorVersion).\(ios.minorVersion).\(ios.patchVersion)")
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
