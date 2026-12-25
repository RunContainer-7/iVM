import Foundation

/// Where a picked file comes from, for the importers that move instead of
/// copying: the machine library's disc and the x86 test screen's ISO.
enum DiscImport {
    /// Whether a URL is a throwaway copy the system made for this app: the
    /// picker's copy in tmp, or a file opened from Files in Inbox.
    static func isDisposableSource(_ url: URL) -> Bool {
        let path = directoryPath(url)
        let temporary = directoryPath(URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true))
        let inbox = directoryPath(
            FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("Inbox", isDirectory: true)
        )
        return path.hasPrefix(temporary) || path.hasPrefix(inbox)
    }

    /// A path with symlinks resolved and a trailing slash, so `/tmp/a.iso`
    /// matches the `/tmp/` prefix but `/tmpfoo/a.iso` does not.
    static func directoryPath(_ url: URL) -> String {
        var path = url.resolvingSymlinksInPath().path
        if !path.hasSuffix("/") { path += "/" }
        return path
    }
}
