import Combine
import SwiftUI
import UIKit

/// The x86 engine spike: starts UTM's QEMU in-process with the chosen installer
/// ISO and virtual disk, then draws the local VNC server it exposes through
/// iVM's own RFB client.
struct QEMUSpikeView: View {
    @ObservedObject private var engine = QEMUEngine.shared
    @ObservedObject private var media = QEMUSpikeMedia.shared
    @StateObject private var remote = RemoteSession()
    @State private var log = ""
    @State private var keyboardTrigger = 0
    @State private var keyboardUp = false
    @State private var modifiers: Set<RemoteModifier> = []
    @State private var silentTicks = 0
    @State private var silentReconnects = 0
    /// Bumped whenever a new connection chain starts or the screen leaves, so
    /// an old delayed retry cannot open a session nobody can see.
    @State private var connectionGeneration = 0

    var body: some View {
        ZStack {
            Theme.consoleBackground.ignoresSafeArea()
            VStack(spacing: 0) {
                statusStrip
                if engine.hasStarted {
                    screen
                    if remote.state.isConnected {
                        keyBar
                    }
                } else {
                    QEMUSpikeMediaPanel(media: media)
                }
                controls
                logPanel
            }

            if engine.state.isRunning {
                KeyCapture(
                    activation: keyboardTrigger,
                    onText: { remote.sendText($0, modifiers: modifiers) },
                    onDelete: { remote.sendKey(keysym: RemoteKeysym.backspace, modifiers: modifiers) },
                    onReturn: { remote.sendKey(keysym: RemoteKeysym.return, modifiers: modifiers) }
                )
                .frame(width: 1, height: 1)
                .opacity(0.02)
                .allowsHitTesting(false)
            }
        }
        .navigationTitle("x86 engine (TCI)")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Button(action: toggleKeyboard) {
                    Image(systemName: keyboardUp ? "keyboard.chevron.compact.down" : "keyboard")
                        .foregroundStyle(.white)
                }
                .disabled(!engine.state.isRunning)
                .accessibilityLabel(keyboardUp ? "Hide keyboard" : "Show keyboard")
            }
        }
        .onAppear {
            media.refresh()
            // Returning to the screen reconnects to the VNC server that is
            // already running. QEMU starts only from the Start button, so the
            // media can be chosen before it reads its command line.
            if engine.hasStarted {
                connectWithRetry()
            }
        }
        .onReceive(Timer.publish(every: 1, on: .main, in: .common).autoconnect()) { _ in
            log = engine.logTail()
            watchForSilentFrame()
        }
        .onDisappear {
            connectionGeneration += 1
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

    // MARK: - Keys

    /// SeaBIOS's boot menu is keyboard-driven, so pointer input alone cannot
    /// answer "Press ESC". The key bar sends the special keys the RFB client
    /// already supports, with the latched modifiers applied to each press.
    private var keyBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 7) {
                ForEach(RemoteModifier.ordered) { modifier in
                    Button {
                        if modifiers.contains(modifier) {
                            modifiers.remove(modifier)
                        } else {
                            modifiers.insert(modifier)
                        }
                    } label: {
                        Text(modifier.label)
                            .font(.system(size: 12, weight: .semibold, design: .rounded))
                            .foregroundStyle(modifiers.contains(modifier) ? Color.black.opacity(0.85) : Theme.consoleText.opacity(0.9))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 7)
                            .background(
                                modifiers.contains(modifier) ? Theme.mint : Color.white.opacity(0.06),
                                in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                            )
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(modifier.name)
                }

                Rectangle()
                    .fill(Color.white.opacity(0.10))
                    .frame(width: 1, height: 20)
                    .padding(.horizontal, 2)

                key("esc", RemoteKeysym.escape)
                key("tab", RemoteKeysym.tab)
                key("⌫", RemoteKeysym.backspace)
                key("del", RemoteKeysym.delete)
                key("⏎", RemoteKeysym.return)
                key("←", RemoteKeysym.left)
                key("↑", RemoteKeysym.up)
                key("↓", RemoteKeysym.down)
                key("→", RemoteKeysym.right)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
        }
        .background(Theme.consoleChrome.opacity(0.75))
    }

    private func key(_ label: String, _ keysym: UInt32) -> some View {
        Button {
            remote.sendKey(keysym: keysym, modifiers: modifiers)
        } label: {
            Text(label)
                .font(.system(size: 12, weight: .medium, design: .monospaced))
                .foregroundStyle(Theme.consoleText.opacity(0.9))
                .padding(.horizontal, 11)
                .padding(.vertical, 7)
                .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    private func toggleKeyboard() {
        if keyboardUp {
            UIApplication.shared.sendAction(
                #selector(UIResponder.resignFirstResponder),
                to: nil,
                from: nil,
                for: nil
            )
            keyboardUp = false
        } else {
            keyboardTrigger += 1
            keyboardUp = true
        }
    }

    // MARK: - Controls

    private var controls: some View {
        VStack(spacing: 10) {
            HStack(spacing: 10) {
                Button {
                    startEngine()
                } label: {
                    Label(engine.hasStarted ? "Engine started" : "Start engine", systemImage: "play.fill")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(SpikeButtonStyle(filled: true))
                .disabled(engine.hasStarted || media.isBusy)

                Button {
                    connect()
                } label: {
                    Label("Connect", systemImage: "rectangle.connected.to.line.below")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(SpikeButtonStyle(filled: false))
                .disabled(!engine.state.isRunning)
            }
            Text("\(media.summary) · TCI interpreter, no JIT. QEMU keeps running until iVM is closed.")
                .font(.system(size: 10, weight: .regular, design: .rounded))
                .foregroundStyle(Theme.consoleDim)
                .multilineTextAlignment(.center)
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

    private func startEngine() {
        guard !engine.hasStarted, !media.isBusy else { return }
        media.errorMessage = nil
        // UEFI needs its writable settings file before qemu_init opens it.
        if media.firmware == .uefi, !media.prepareVarsStore() { return }
        connectionGeneration += 1
        engine.start(
            iso: media.attachedISOURL,
            disk: media.attachedDiskURL,
            firmware: media.firmware,
            uefiVars: media.firmware == .uefi ? media.varsURL : nil
        )
        // qemu_init loads the engine and initializes the VNC server before
        // the main loop. Retry until the socket answers instead of showing
        // one connection refusal.
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
            connectWithRetry()
        }
    }

    private func connectWithRetry(attempt: Int = 0) {
        guard attempt < 30, remote.frame == nil else { return }
        if engine.state == .starting {
            retryLater(attempt: attempt, generation: connectionGeneration)
            return
        }
        guard engine.state.isRunning else { return }
        guard !remote.state.isBusy else {
            retryLater(attempt: attempt, generation: connectionGeneration)
            return
        }
        connectionGeneration += 1
        let generation = connectionGeneration
        remote.connect(engine.target)
        retryLater(attempt: attempt, generation: generation)
    }

    private func retryLater(attempt: Int, generation: Int) {
        guard attempt < 30 else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
            // A newer chain, or leaving the screen, invalidates this one.
            guard generation == connectionGeneration, remote.frame == nil else { return }
            if engine.state == .starting {
                // QEMU is still initializing. Count this poll too, so a stuck
                // qemu_init cannot keep the screen waiting forever.
                retryLater(attempt: attempt + 1, generation: generation)
                return
            }
            guard engine.state.isRunning else { return }
            if remote.state.isBusy {
                retryLater(attempt: attempt + 1, generation: generation)
            } else if case .failed = remote.state {
                connectWithRetry(attempt: attempt + 1)
            } else if remote.state == .idle {
                connectWithRetry(attempt: attempt + 1)
            }
        }
    }

    /// A connected VNC session can still send no pixels (a lost first update).
    /// Reconnect a few times before leaving the manual Connect button.
    private func watchForSilentFrame() {
        guard engine.state.isRunning, remote.state.isConnected else {
            silentTicks = 0
            return
        }
        guard remote.frame == nil else {
            silentTicks = 0
            silentReconnects = 0
            return
        }
        silentTicks += 1
        guard silentTicks >= 10, silentReconnects < 3 else { return }
        silentTicks = 0
        silentReconnects += 1
        remote.disconnect()
        connect()
    }

    private func connect() {
        guard engine.state.isRunning else { return }
        connectionGeneration += 1
        let generation = connectionGeneration
        remote.connect(engine.target)
        retryLater(attempt: 0, generation: generation)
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
