import Combine
import Foundation

/// Text coming back from a guest, normalised for display.
///
/// The guest writes raw bytes on the UART; this turns them into a string the
/// terminal can render without caring about carriage returns.
final class ConsoleBuffer: ObservableObject {
    @Published private(set) var text: String = ""

    /// Roughly a thousand lines of scrollback — enough to read, small enough
    /// that SwiftUI keeps up.
    private let maximumCharacters = 48_000

    func append(_ bytes: [UInt8]) {
        guard !bytes.isEmpty else { return }
        var sanitized = [UInt8]()
        sanitized.reserveCapacity(bytes.count)
        for byte in bytes where byte != 0x0D {
            sanitized.append(byte)
        }
        let chunk = String(decoding: sanitized, as: UTF8.self)
        guard !chunk.isEmpty else { return }

        DispatchQueue.main.async {
            self.text.append(chunk)
            if self.text.count > self.maximumCharacters {
                let overflow = self.text.count - self.maximumCharacters
                self.text.removeFirst(overflow)
            }
        }
    }

    func clear() {
        text = ""
    }
}
