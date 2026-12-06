import Foundation
import Network

/// A TCP connection to a VNC server, delivered as bytes.
///
/// `RemoteSession` owns the protocol; this class only moves data and turns a
/// `NWError` into a sentence. Every callback runs on the queue it was created
/// with, which is what lets the protocol stay single-threaded.
final class RFBTransport {
    private let queue: DispatchQueue
    private let onData: (Data) -> Void
    private let onFailure: (String) -> Void
    private let onClosed: () -> Void

    private var connection: NWConnection?
    private var closing = false
    private var ready = false

    init(
        queue: DispatchQueue,
        onData: @escaping (Data) -> Void,
        onFailure: @escaping (String) -> Void,
        onClosed: @escaping () -> Void
    ) {
        self.queue = queue
        self.onData = onData
        self.onFailure = onFailure
        self.onClosed = onClosed
    }

    func connect(host: String, port: Int) {
        guard let nwPort = NWEndpoint.Port(rawValue: UInt16(clamping: max(1, min(port, 65535)))) else {
            onFailure("Port \(port) is not a valid TCP port.")
            return
        }
        closing = false
        ready = false

        let parameters = NWParameters.tcp
        parameters.allowLocalEndpointReuse = true
        let connection = NWConnection(host: NWEndpoint.Host(host), port: nwPort, using: parameters)
        self.connection = connection

        connection.stateUpdateHandler = { [weak self] state in
            guard let self = self else { return }
            switch state {
            case .ready:
                self.ready = true
                self.receive(on: connection)
            case .failed(let error):
                self.onFailure(Self.describe(error))
                self.close()
            case .cancelled:
                if !self.closing {
                    self.onClosed()
                }
            case .waiting, .setup, .preparing:
                // A waiting state can resolve on its own (DNS, Local Network
                // permission). The session's own timeout is what reports it,
                // so a slow lookup is not mistaken for a refusal.
                break
            @unknown default:
                break
            }
        }
        connection.start(queue: queue)
    }

    func send(_ data: Data) {
        guard let connection = connection, ready else { return }
        connection.send(content: data, completion: .contentProcessed { _ in })
    }

    func close() {
        closing = true
        ready = false
        connection?.cancel()
        connection = nil
    }

    private func receive(on connection: NWConnection) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 1 << 16) { [weak self] data, _, isComplete, error in
            guard let self = self else { return }
            if let data = data, !data.isEmpty {
                self.onData(data)
            }
            if let error = error {
                self.onFailure(Self.describe(error))
                self.close()
                return
            }
            if isComplete {
                self.close()
                self.onClosed()
                return
            }
            self.receive(on: connection)
        }
    }

    private static func describe(_ error: NWError) -> String {
        switch error {
        case .posix(let code):
            switch code {
            case .ECONNREFUSED:
                return "The computer refused the connection. Is a VNC server listening on that port?"
            case .ETIMEDOUT:
                return "The connection timed out."
            case .EHOSTUNREACH, .ENETUNREACH:
                return "That address is not reachable from this phone."
            case .ECONNRESET:
                return "The server reset the connection."
            default:
                return "Network error: \(String(cString: strerror(code.rawValue))) (errno \(code.rawValue))."
            }
        case .dns:
            return "That host name could not be looked up. Try the IP address instead."
        case .tls(let status):
            return "A TLS error stopped the connection (status \(status)). iVM's remote desktop is plain RFB; turn off TLS on the server."
        default:
            return error.localizedDescription
        }
    }
}
