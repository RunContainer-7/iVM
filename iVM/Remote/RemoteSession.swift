import Combine
import CoreGraphics
import Foundation

/// One remote machine, as the app sees it.
struct RemoteTarget: Equatable {
    var configuration: RemoteConfiguration
    var password: String
}

/// The live remote desktop: a connection, a framebuffer, and the input the
/// phone sends back.
///
/// The published state and frame are written on the main queue. Everything on
/// the wire stays on one serial queue (`queue`), including the protocol object,
/// so the decoder never races the view.
final class RemoteSession: ObservableObject {
    enum State: Equatable {
        case idle
        case connecting
        case authenticating
        case connected
        case failed(String)

        var isConnected: Bool { self == .connected }

        var isBusy: Bool {
            self == .connecting || self == .authenticating
        }

        var label: String {
            switch self {
            case .idle: return "Not connected"
            case .connecting: return "Connecting"
            case .authenticating: return "Signing in"
            case .connected: return "Connected"
            case .failed: return "Disconnected"
            }
        }

        var failureMessage: String? {
            if case .failed(let message) = self { return message }
            return nil
        }
    }

    @Published private(set) var state: State = .idle
    @Published private(set) var serverName = ""
    @Published private(set) var remoteSize = CGSize.zero
    @Published private(set) var frame: CGImage?
    @Published private(set) var frames = 0
    /// The last text the server put on the remote clipboard, if any.
    @Published private(set) var remoteClipboard: String?
    /// True when the machine was created read-only. The view hides its input
    /// and the session refuses to send any.
    @Published private(set) var viewOnly = false

    var sizeText: String {
        remoteSize.width > 0 && remoteSize.height > 0
            ? "\(Int(remoteSize.width)) × \(Int(remoteSize.height))"
            : "—"
    }

    private let queue = DispatchQueue(label: "ivm.rfb")
    private var transport: RFBTransport?
    private var protocolSession: RFBProtocol?
    private var ready = false
    private var connectionID = UUID()

    // MARK: - Lifecycle

    func connect(_ target: RemoteTarget) {
        disconnect()

        let configuration = target.configuration.normalized
        guard configuration.isValid else {
            state = .failed(configuration.validationMessage ?? "That remote address is not usable.")
            return
        }

        let id = UUID()
        connectionID = id
        viewOnly = configuration.viewOnly
        state = .connecting
        serverName = ""
        remoteSize = .zero
        frame = nil
        frames = 0
        remoteClipboard = nil

        queue.async { [weak self] in
            guard let self = self, self.connectionID == id else { return }

            let proto = RFBProtocol(password: target.password) { [weak self] data in
                self?.transport?.send(data)
            }
            proto.onAuthenticating = { [weak self] in
                guard let self = self, self.protocolSession === proto else { return }
                DispatchQueue.main.async {
                    guard self.connectionID == id else { return }
                    self.state = .authenticating
                }
            }
            proto.onReady = { [weak self] info in
                guard let self = self, self.protocolSession === proto else { return }
                self.ready = true
                DispatchQueue.main.async {
                    guard self.connectionID == id else { return }
                    self.state = .connected
                    self.serverName = info.name
                    self.remoteSize = CGSize(width: info.width, height: info.height)
                }
            }
            proto.onUpdate = { [weak self] changed in
                guard let self = self, self.protocolSession === proto else { return }
                // A zero-rect update completes the request without changing a
                // pixel. Rebuilding the image would waste a full copy, but the
                // next request must still go out or the screen freezes.
                let image = changed ? proto.framebuffer.image() : nil
                let info = proto.info
                DispatchQueue.main.async {
                    guard self.connectionID == id else { return }
                    if let image = image {
                        self.frame = image
                        self.frames += 1
                    }
                    if let info = info {
                        self.serverName = info.name
                        self.remoteSize = CGSize(width: info.width, height: info.height)
                    }
                }
                self.requestNextUpdate()
            }
            proto.onClipboard = { [weak self] text in
                guard let self = self, self.protocolSession === proto else { return }
                DispatchQueue.main.async {
                    guard self.connectionID == id else { return }
                    self.remoteClipboard = text
                }
            }
            proto.onFailure = { [weak self] message in
                guard let self = self, self.protocolSession === proto else { return }
                self.fail(message)
            }
            proto.onClosed = { [weak self] in
                guard let self = self, self.protocolSession === proto else { return }
                self.fail("The server closed the connection.")
            }

            self.protocolSession = proto
            let transport = RFBTransport(
                queue: self.queue,
                onData: { data in proto.receive(data) },
                onFailure: { message in proto.fail(message) },
                onClosed: { proto.serverClosed() }
            )
            self.transport = transport
            transport.connect(host: configuration.host, port: configuration.port)
        }

        // A refused port usually answers at once, but a phone on the wrong
        // network can sit in "waiting" forever. Name the usual suspects after
        // fifteen seconds instead of showing a spinner indefinitely.
        DispatchQueue.main.asyncAfter(deadline: .now() + 15) { [weak self] in
            guard let self = self, self.connectionID == id, self.state.isBusy else { return }
            self.fail("No answer from \(configuration.displayName). Check the address and port, that the server allows connections, and that Settings ▸ Privacy & Security ▸ Local Network allows iVM.")
        }
    }

    func disconnect() {
        connectionID = UUID()
        // `ready` belongs to the protocol queue; the main thread only reads
        // the published state.
        queue.async { [weak self] in
            self?.ready = false
            self?.transport?.close()
            self?.transport = nil
            self?.protocolSession = nil
        }
        state = .idle
        frame = nil
        frames = 0
        serverName = ""
        remoteSize = .zero
        remoteClipboard = nil
    }

    private func fail(_ message: String) {
        queue.async { [weak self] in
            self?.ready = false
            self?.transport?.close()
            self?.transport = nil
            self?.protocolSession = nil
        }
        DispatchQueue.main.async { [weak self] in
            self?.state = .failed(message)
            self?.remoteClipboard = nil
        }
    }

    private func requestNextUpdate() {
        queue.asyncAfter(deadline: .now() + 0.05) { [weak self] in
            guard let self = self, let proto = self.protocolSession, self.ready else { return }
            proto.requestUpdate(incremental: true)
        }
    }

    // MARK: - Input

    func sendPointer(x: Int, y: Int, buttons: Int) {
        guard !viewOnly else { return }
        queue.async { [weak self] in
            guard let self = self, let proto = self.protocolSession, self.ready else { return }
            proto.sendPointer(x: x, y: y, buttonMask: buttons)
        }
    }

    func sendKey(keysym: UInt32, modifiers: Set<RemoteModifier> = []) {
        guard !viewOnly else { return }
        let active = RemoteModifier.ordered.filter { modifiers.contains($0) }
        queue.async { [weak self] in
            guard let self = self, let proto = self.protocolSession, self.ready else { return }
            for modifier in active {
                proto.sendKey(keysym: modifier.keysym, down: true)
            }
            proto.sendKey(keysym: keysym, down: true)
            proto.sendKey(keysym: keysym, down: false)
            for modifier in active.reversed() {
                proto.sendKey(keysym: modifier.keysym, down: false)
            }
        }
    }

    /// Offers the phone's clipboard to the remote machine.
    func sendClipboard(_ text: String) {
        guard !viewOnly, !text.isEmpty else { return }
        queue.async { [weak self] in
            guard let self = self, let proto = self.protocolSession, self.ready else { return }
            proto.sendClientCutText(text)
        }
    }

    func sendText(_ text: String, modifiers: Set<RemoteModifier> = []) {
        guard !viewOnly else { return }
        for scalar in text.unicodeScalars {
            guard let keysym = RemoteKeysym.keysym(for: scalar) else { continue }
            sendKey(keysym: keysym, modifiers: modifiers)
        }
    }

    func click(at point: CGPoint, button: Int, modifiers: Set<RemoteModifier> = []) {
        guard !viewOnly else { return }
        let x = Int(point.x.rounded())
        let y = Int(point.y.rounded())
        let active = RemoteModifier.ordered.filter { modifiers.contains($0) }
        queue.async { [weak self] in
            guard let self = self, let proto = self.protocolSession, self.ready else { return }
            for modifier in active { proto.sendKey(keysym: modifier.keysym, down: true) }
            proto.sendPointer(x: x, y: y, buttonMask: button)
            proto.sendPointer(x: x, y: y, buttonMask: 0)
            for modifier in active.reversed() { proto.sendKey(keysym: modifier.keysym, down: false) }
        }
    }
}

/// "Test connection" in the wizard: the same client, one answer, disconnected
/// as soon as the answer exists.
final class RemoteProbe: ObservableObject {
    @Published private(set) var isRunning = false
    @Published private(set) var result: String?
    @Published private(set) var failure: String?

    private var session: RemoteSession?
    private var cancellable: AnyCancellable?
    private var timeout: DispatchWorkItem?
    private var token = 0

    func start(_ target: RemoteTarget) {
        cancel()
        token += 1
        let token = self.token
        isRunning = true
        result = nil
        failure = nil

        let session = RemoteSession()
        self.session = session
        cancellable = session.$state
            .receive(on: RunLoop.main)
            .sink { [weak self] state in
                guard let self = self, self.token == token else { return }
                switch state {
                case .connected:
                    let name = session.serverName.isEmpty ? "VNC server" : session.serverName
                    self.result = "Reachable · \(name) · \(session.sizeText)"
                    self.finish()
                case .failed(let message):
                    self.failure = message
                    self.finish()
                default:
                    break
                }
            }
        session.connect(target)

        let work = DispatchWorkItem { [weak self] in
            guard let self = self, self.token == token, self.isRunning else { return }
            self.failure = "No answer from \(target.configuration.displayName) within 12 seconds. Check the address, the port, and Local Network access for iVM."
            self.finish()
        }
        timeout = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 12, execute: work)
    }

    func cancel() {
        token += 1
        timeout?.cancel()
        timeout = nil
        cancellable = nil
        session?.disconnect()
        session = nil
        isRunning = false
    }

    private func finish() {
        isRunning = false
        timeout?.cancel()
        timeout = nil
        cancellable = nil
        session?.disconnect()
        session = nil
    }
}
