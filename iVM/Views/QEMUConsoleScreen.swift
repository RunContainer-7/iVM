import Combine
import SwiftUI
import UIKit

/// An x86-64 machine's console: QEMU's VGA output drawn through iVM's own RFB
/// client, a key bar for the keys a phone lacks, and the session controls.
///
/// There is no text terminal here. QEMU's x86 machine has no serial console on
/// this screen; the guest shows its own installer or desktop as pixels, so the
/// console is the screen itself. The session owns the RFB link (`remote`) and
/// retries the loopback connection while QEMU starts.
struct QEMUConsoleScreen: View {
    @EnvironmentObject private var library: VMLibrary
    @ObservedObject var machine: VirtualMachine
    @ObservedObject private var session: MachineSession
    @ObservedObject private var remote: RemoteSession

    @State private var keyboardTrigger = 0
    @State private var showingTips = false
    @State private var showingSettings = false
    @State private var showingEngineInfo = false
    @State private var showingLog = false
    @State private var modifiers: Set<RemoteModifier> = []
    @State private var silentTicks = 0
    @State private var silentReconnects = 0
    /// The console no longer powers a machine on just because it was opened:
    /// only a console reached through the overview starts a stopped machine.
    private let startsAutomatically: Bool

    init(machine: VirtualMachine, startsAutomatically: Bool = true) {
        self.machine = machine
        self.startsAutomatically = startsAutomatically
        self._session = ObservedObject(wrappedValue: machine.session)
        self._remote = ObservedObject(wrappedValue: machine.session.remote)
    }

    var body: some View {
        ZStack {
            Theme.consoleBackground.ignoresSafeArea()

            VStack(spacing: 0) {
                engineStrip
                screen
                if case .halted(let reason) = session.state {
                    HStack(spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.system(size: 11))
                            .foregroundStyle(Color.orange)
                        Text(reason)
                            .font(.system(size: 11.5, weight: .regular, design: .monospaced))
                            .foregroundStyle(Theme.consoleText.opacity(0.85))
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 9)
                    .background(Color.orange.opacity(0.12))
                }
                if remote.state.isConnected {
                    keyBar
                }
            }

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
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .principal) {
                VStack(spacing: 2) {
                    Text(machine.name)
                        .font(.system(size: 15, weight: .semibold, design: .rounded))
                        .foregroundStyle(.white)
                    HStack(spacing: 5) {
                        StatusDot(state: session.state)
                        Text(session.state.label)
                            .font(.system(size: 10.5, weight: .medium, design: .rounded))
                            .foregroundStyle(Theme.consoleDim)
                    }
                }
            }
            ToolbarItem(placement: .navigationBarTrailing) {
                Menu {
                    Button {
                        if session.state.isRunning {
                            session.pause()
                        } else {
                            session.resume()
                        }
                    } label: {
                        Label(
                            session.state.isPaused ? "Resume" : "Pause",
                            systemImage: session.state.isPaused ? "play" : "pause"
                        )
                    }
                    .disabled(!session.state.isRunning && !session.state.isPaused)

                    Button {
                        keyboardTrigger += 1
                    } label: {
                        Label("Keyboard", systemImage: "keyboard")
                    }

                    Button {
                        showingLog = true
                    } label: {
                        Label("QEMU log", systemImage: "doc.text.magnifyingglass")
                    }

                    Button {
                        showingTips = true
                    } label: {
                        Label("Controls", systemImage: "questionmark.circle")
                    }

                    if session.state.isRunning || session.state.isPaused {
                        Button(role: .destructive) {
                            session.stop()
                        } label: {
                            Label("Stop", systemImage: "stop.circle")
                        }
                    }

                    Button {
                        showingSettings = true
                    } label: {
                        Label("Settings", systemImage: "slider.horizontal.3")
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                        .foregroundStyle(.white)
                }
            }
            ToolbarItem(placement: .navigationBarTrailing) {
                Button {
                    if session.state.isRunning {
                        session.stop()
                    } else if session.state.isPaused {
                        session.resume()
                    } else {
                        session.start()
                    }
                } label: {
                    Image(systemName: session.state.isRunning ? "stop.fill" : "play.fill")
                        .foregroundStyle(session.state.isRunning ? Theme.mint : .white)
                }
                .accessibilityLabel(session.state.isRunning ? "Stop machine" : (session.state.isPaused ? "Resume machine" : "Start machine"))
            }
        }
        .toolbarBackground(Theme.consoleChrome, for: .navigationBar)
        .toolbarBackground(.visible, for: .navigationBar)
        .onAppear {
            keyboardTrigger += 1
            guard startsAutomatically else { return }
            if case .stopped = session.state {
                session.start()
            } else if session.state.isRunning || session.state.isPaused {
                session.connectScreen()
            }
        }
        .onReceive(Timer.publish(every: 1, on: .main, in: .common).autoconnect()) { _ in
            watchForSilentFrame()
        }
        .onDisappear {
            // The machine keeps running; only the picture stops. Coming back
            // reconnects through the session's loopback retry.
            session.disconnectScreen()
        }
        .sheet(isPresented: $showingTips) {
            ControlTipsView(
                mode: machine.spec.mode,
                isFirstStart: false,
                architecture: machine.spec.architecture
            )
        }
        .sheet(isPresented: $showingSettings) {
            MachineSettingsView(machine: machine)
                .environmentObject(library)
        }
        .sheet(isPresented: $showingLog) {
            QEMULogView(tail: { session.qemuLogTail() })
        }
        .alert("Engine", isPresented: $showingEngineInfo) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(session.engineNote)
        }
    }

    // MARK: - Engine strip

    /// The same line the RV32 console shows: what is really running the guest.
    private var engineStrip: some View {
        Button {
            showingEngineInfo = true
        } label: {
            HStack(spacing: 7) {
                Image(systemName: session.engineKind.symbol)
                    .font(.system(size: 9.5, weight: .semibold))
                Text(session.engineName)
                    .font(.system(size: 10, weight: .medium, design: .monospaced))
                Spacer(minLength: 0)
                if remote.state.isConnected {
                    Text("VNC \(remote.sizeText)")
                        .font(.system(size: 9.5, weight: .medium, design: .monospaced))
                }
                Image(systemName: "info.circle")
                    .font(.system(size: 10))
            }
            .foregroundStyle(Theme.consoleDim)
            .padding(.horizontal, 14)
            .padding(.vertical, 7)
            .background(Theme.consoleChrome.opacity(0.55))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Engine: \(session.engineName)")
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
                Text(screenMessage)
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundStyle(Theme.consoleDim)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 24)
                if session.state.isRunning || session.state.isPaused {
                    Button(remote.state.isBusy ? "Connecting…" : "Connect the screen") {
                        session.reconnectScreen()
                    }
                    .font(.system(size: 13, weight: .semibold, design: .rounded))
                    .foregroundStyle(Theme.mint)
                    .disabled(remote.state.isBusy)
                }
                // QEMU can start only once per app launch. After that halt the
                // reason already says to reopen iVM, so a Start again button
                // would only repeat the same message.
                if case .halted(let reason) = session.state,
                   !reason.contains("only once per app launch") {
                    Button("Start again") {
                        session.start()
                    }
                    .font(.system(size: 14, weight: .semibold, design: .rounded))
                    .padding(.horizontal, 18)
                    .padding(.vertical, 10)
                    .background(Theme.mint, in: Capsule())
                    .foregroundStyle(Color.black.opacity(0.85))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var screenMessage: String {
        switch session.state {
        case .halted(let reason):
            return reason
        case .paused:
            return "paused. Tap Resume to continue."
        case .stopped:
            return "The machine is stopped."
        default:
            break
        }
        if let failure = remote.state.failureMessage {
            return failure
        }
        if remote.state.isConnected {
            return "Waiting for QEMU's first frame"
        }
        return "QEMU is starting. The screen connects as soon as its VNC server answers."
    }

    // MARK: - Keys

    /// Installers and UEFI menus are keyboard-driven, so the key bar sends the
    /// special keys the RFB client supports, with latched modifiers applied to
    /// each press.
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

    /// A connected VNC session can still send no pixels (a lost first update).
    /// Reconnect a few times before leaving the manual button to the user.
    private func watchForSilentFrame() {
        guard session.state.isRunning || session.state.isPaused, remote.state.isConnected else {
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
        session.reconnectScreen()
    }
}

/// The machine's `qemu.log`, copyable and refreshed once a second while open:
/// the first place to look when an x86-64 machine halts with a QEMU reason.
private struct QEMULogView: View {
    let tail: () -> String
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""

    var body: some View {
        NavigationStack {
            ScrollView {
                Text(text.isEmpty ? "No QEMU log yet." : text)
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(Theme.consoleText.opacity(0.9))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
                    .padding(14)
            }
            .background(Theme.consoleBackground.ignoresSafeArea())
            .navigationTitle("QEMU log")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Copy") {
                        UIPasteboard.general.string = text
                    }
                    .disabled(text.isEmpty)
                }
            }
            .onAppear { text = tail() }
            .onReceive(Timer.publish(every: 1, on: .main, in: .common).autoconnect()) { _ in
                text = tail()
            }
        }
        .preferredColorScheme(.dark)
    }
}
