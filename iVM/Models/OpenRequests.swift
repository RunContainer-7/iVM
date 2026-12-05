import Combine
import Foundation

/// A file the system asked iVM to open, held until the library is on screen.
///
/// The URL arrives at the scene root, which may be before or after a sheet is
/// already up. Storing it here instead of presenting from inside the scene
/// modifier means a tap in Files is never lost to view timing.
final class OpenRequests: ObservableObject {
    @Published private(set) var pending: URL?

    func receive(_ url: URL) {
        pending = url
    }

    func clear() {
        pending = nil
    }
}
