import Combine
import SwiftUI
import UIKit

/// The x86 engine spike: starts UTM's QEMU in-process, then draws the local
/// VNC server it exposes through iVM's own RFB client.
struct QEMUSpikeView: View {
    @ObservedObject private var engine = QEMUEngine.shared
    @StateObject private var remote = RemoteSession()
    @State private var log = ""

    var body: some View {
        ZStack {
            Theme.consoleBackground.ignoresSafeArea()
            VStack(spacing: 0) {
                statusStrip
                screen
                controls
                logPanel
            }
        }
        .navigationTitle("x86 engine (TCI)")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            engine.start()
            // qemu_init loads the engine and initializes the VNC server before
            // the main loop; TCI takes a few seconds on a phone. Retry until
            // the socket answers instead of showing one connection refusal.
            DispatchQueue.main.asyncAfter(deadline: .now() + 4) {
                connectWithRetry()
            }
        }
        .onReceive(Timer.publish(every: 1, on: .main, in: .common).autoconnect()) { _ in
            log = engine.logTail()
        }
        .onDisappear {
            remote.disconnect()
        }
    }

    // MARK: - Status

    private var statusStrip: some View {
        HStack(spacing: 8) {
            Circle()
                .fill(engine.state.isRunning ? Theme.mint : Color.orange)
                .frame(width: 7, height: 7)
            Text(engine.state.label)
                .font(.system(size: 12, weight: .medium, design: .rounded))
                .foregroundStyle(Theme.consoleText)
                .lineLimit(1)
            Spacer(minLength: 8)
            if remote.state.isConnected {
                Text("VNC \(remote.sizeText)")
                    .font(.system(size: 10, weight: .medium, design: .monospaced))
                    .foregroundStyle(Theme.consoleDim)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .background(Color.black.opacity(0.35))
    }

    // MARK: - Screen

    @ViewBuilder
    private var screen: some View {
        if let frame = remote.frame {
            RemoteCanvas(
                image: frame,
                scaleToFit: true,
                allowsInput: true,
                onPointer: { point, buttons in
                    remote.sendPointer(x: Int(point.x), y: Int(point.y), buttons: buttons)
                },
                onClick: { point, button in
                    remote.click(at: point, button: button)
                },
                onScroll: { point, button in
                    remote.click(at: point, button: button)
                }
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            VStack(spacing: 12) {
                Image(systemName: "display.trianglebadge.exclamationmark")
                    .font(.system(size: 34, weight: .light))
                    .foregroundStyle(Theme.consoleDim)
                Text(remote.state.failureMessage ?? "Waiting for QEMU's VNC frame")
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundStyle(Theme.consoleDim)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 24)
                if engine.state.isRunning {
                    Button("Connect the screen") { connect() }
                        .font(.system(size: 13, weight: .semibold, design: .rounded))
                        .foregroundStyle(Theme.mint)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    // MARK: - Controls

    private var controls: some View {
        VStack(spacing: 10) {
            HStack(spacing: 10) {
                Button {
                    engine.start()
                } label: {
                    Label(engine.hasStarted ? "Engine started" : "Start engine", systemImage: "play.fill")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(SpikeButtonStyle(filled: true))
                .disabled(engine.hasStarted)

                Button {
                    connect()
                } label: {
                    Label("Connect", systemImage: "rectangle.connected.to.line.below")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(SpikeButtonStyle(filled: false))
                .disabled(!engine.state.isRunning)
            }
            Text("TCI interpreter · no JIT. QEMU keeps running until iVM is closed.")
                .font(.system(size: 10, weight: .regular, design: .rounded))
                .foregroundStyle(Theme.consoleDim)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    // MARK: - Log

    private var logPanel: some View {
        VStack(spacing: 0) {
            HStack {
                Text("QEMU LOG")
                    .font(.system(size: 9, weight: .bold, design: .monospaced))
                    .tracking(1.2)
                    .foregroundStyle(Theme.consoleDim)
                Spacer()
                if !log.isEmpty {
                    Button {
                        UIPasteboard.general.string = log
                    } label: {
                        Text("Copy")
                            .font(.system(size: 10, weight: .semibold, design: .monospaced))
                            .foregroundStyle(Theme.mint)
                    }
                }
            }
            .padding(.horizontal, 14)
            .padding(.top, 8)

            ScrollView {
                Text(log.isEmpty ? "No log yet." : log)
                    .font(.system(size: 9, weight: .regular, design: .monospaced))
                    .foregroundStyle(Theme.consoleDim)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
                    .padding(14)
            }
        }
        .frame(height: 150)
        .background(Color.black.opacity(0.28))
    }

    // MARK: - Actions

    private func connectWithRetry(attempt: Int = 0) {
        guard engine.state.isRunning, remote.frame == nil else { return }
        guard !remote.state.isBusy else {
            // A handshake that is already running gets its own next check.
            retryLater(attempt: attempt)
            return
        }
        remote.connect(engine.target)
        retryLater(attempt: attempt)
    }

    private func retryLater(attempt: Int) {
        guard attempt < 30 else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
            guard engine.state.isRunning, remote.frame == nil else { return }
            if case .failed = remote.state {
                connectWithRetry(attempt: attempt + 1)
            } else if remote.state.isBusy {
                retryLater(attempt: attempt + 1)
            }
        }
    }

    private func connect() {
        guard engine.state.isRunning else { return }
        remote.connect(engine.target)
    }
}

private struct SpikeButtonStyle: ButtonStyle {
    var filled: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: .semibold, design: .rounded))
            .foregroundStyle(filled ? Theme.consoleBackground : Theme.consoleText)
            .padding(.vertical, 11)
            .background(
                filled ? Theme.mint : Color.white.opacity(0.08),
                in: RoundedRectangle(cornerRadius: 12, style: .continuous)
            )
            .opacity(configuration.isPressed ? 0.7 : 1)
    }
}
