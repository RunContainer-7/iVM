import SwiftUI

/// The machine's screen: a terminal, a row of keys a phone keyboard cannot
/// send, and controls for the session.
struct ConsoleScreen: View {
    @EnvironmentObject private var library: VMLibrary
    @ObservedObject var machine: VirtualMachine

    @ObservedObject private var session: MachineSession
    @ObservedObject private var console: ConsoleBuffer

    @State private var keyboardTrigger = 0
    @State private var showingEngineInfo = false
    @State private var showingSettings = false
    @State private var showingTips = false
    /// The console no longer powers a machine on just because it was opened.
    /// Start is an action on the overview; only a console reached through it
    /// boots on appear.
    private let startsAutomatically: Bool

    init(machine: VirtualMachine, startsAutomatically: Bool = true) {
        self.machine = machine
        self.startsAutomatically = startsAutomatically
        self._session = ObservedObject(wrappedValue: machine.session)
        self._console = ObservedObject(wrappedValue: machine.session.console)
    }

    var body: some View {
        if machine.spec.mode == .teleoperate {
            RemoteDesktopScreen(machine: machine)
        } else if machine.spec.architecture == .x86_64 {
            QEMUConsoleScreen(machine: machine, startsAutomatically: startsAutomatically)
        } else {
            localConsole
        }
    }

    /// The local machine's terminal. Kept separate so Teleoperate does not
    /// have to pretend to have a UART.
    private var localConsole: some View {
        ZStack {
            Theme.consoleBackground.ignoresSafeArea()

            VStack(spacing: 0) {
                engineStrip
                terminal

                if case .halted(let reason) = session.state {
                    HStack(spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.system(size: 11))
                            .foregroundStyle(Color.orange)
                        Text(reason)
                            .font(.system(size: 11.5, weight: .regular, design: .monospaced))
                            .foregroundStyle(Theme.consoleText.opacity(0.85))
                            .lineLimit(2)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 9)
                    .background(Color.orange.opacity(0.12))
                }

                ConsoleKeyBar { key in
                    session.sendKey(key)
                }
                .background(Theme.consoleChrome)
            }

            KeyCapture(
                activation: keyboardTrigger,
                onText: { session.send($0) },
                onDelete: { session.send([0x7F]) },
                onReturn: { session.sendKey(.returnKey) }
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
                        session.restart()
                    } label: {
                        Label("Restart", systemImage: "arrow.clockwise")
                    }

                    Button {
                        keyboardTrigger += 1
                    } label: {
                        Label("Keyboard", systemImage: "keyboard")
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
                    Image(systemName: powerIcon)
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
            }
        }
        .sheet(isPresented: $showingTips) {
            ControlTipsView(
                mode: machine.spec.mode,
                isFirstStart: false,
                architecture: machine.spec.architecture
            )
        }
        .alert("Engine", isPresented: $showingEngineInfo) {
            Button("Check again") {
                session.recheckJIT()
            }
            Button("OK", role: .cancel) {}
        } message: {
            Text(session.engineNote)
        }
        .sheet(isPresented: $showingSettings) {
            MachineSettingsView(machine: machine)
                .environmentObject(library)
        }
    }

    /// The one line that stops "why is it slow?" from being a mystery: what is
    /// executing the guest, and whether JIT was available.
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

    private var powerIcon: String {
        if session.state.isRunning { return "stop.fill" }
        return "play.fill"
    }

    // MARK: - Terminal

    private var terminal: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    Text(displayText)
                        .font(.system(size: 13, weight: .regular, design: .monospaced))
                        .foregroundStyle(Theme.consoleText)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)

                    Color.clear
                        .frame(height: 1)
                        .id("terminal-end")
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 16)
            }
            .onChange(of: console.text) { _ in
                withAnimation(.linear(duration: 0.08)) {
                    proxy.scrollTo("terminal-end", anchor: .bottom)
                }
            }
            .onAppear {
                proxy.scrollTo("terminal-end", anchor: .bottom)
            }
            .overlay {
                if console.text.isEmpty {
                    idleOverlay
                }
            }
        }
    }

    private var displayText: String {
        guard !console.text.isEmpty else { return "" }
        return console.text + "▍"
    }

    private var idleOverlay: some View {
        VStack(spacing: 14) {
            Image(systemName: "terminal")
                .font(.system(size: 30, weight: .light))
                .foregroundStyle(Theme.consoleDim)

            switch session.state {
            case .halted(let reason):
                Text(reason)
                    .font(.system(size: 12.5, weight: .regular, design: .monospaced))
                    .foregroundStyle(Theme.consoleDim)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                Button("Start again") { session.start() }
                    .font(.system(size: 14, weight: .semibold, design: .rounded))
                    .padding(.horizontal, 18)
                    .padding(.vertical, 10)
                    .background(Theme.mint, in: Capsule())
                    .foregroundStyle(Color.black.opacity(0.85))
            case .paused:
                Text("paused")
                    .font(.system(size: 12.5, design: .monospaced))
                    .foregroundStyle(Theme.consoleDim)
                Button("Resume") { session.resume() }
                    .font(.system(size: 14, weight: .semibold, design: .rounded))
                    .padding(.horizontal, 18)
                    .padding(.vertical, 10)
                    .background(Theme.mint, in: Capsule())
                    .foregroundStyle(Color.black.opacity(0.85))
            default:
                Text("booting…")
                    .font(.system(size: 12.5, design: .monospaced))
                    .foregroundStyle(Theme.consoleDim)
            }
        }
        .padding(26)
    }
}

/// The keys the iOS keyboard has no way to produce.
struct ConsoleKeyBar: View {
    let action: (ConsoleKey) -> Void

    private let keys: [ConsoleKey] = [.escape, .tab, .returnKey, .controlC, .controlD, .up, .down, .left, .right]

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(keys) { key in
                    Button {
                        action(key)
                    } label: {
                        Text(key.label)
                            .font(.system(size: 12.5, weight: .medium, design: .monospaced))
                            .foregroundStyle(Theme.consoleText.opacity(0.9))
                            .padding(.horizontal, 13)
                            .padding(.vertical, 9)
                            .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
        }
    }
}
