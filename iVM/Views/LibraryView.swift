import SwiftUI

struct LibraryView: View {
    @EnvironmentObject private var library: VMLibrary
    @EnvironmentObject private var openRequests: OpenRequests

    /// One sheet at a time: creating, about, settings or a file opened from
    /// Files. Two `.sheet` modifiers on one view fight over presentation.
    private enum Sheet: Identifiable {
        case create(URL?)
        case about
        case settings(VirtualMachine)

        var id: String {
            switch self {
            case .create(let url): return "create-\(url?.path ?? "new")"
            case .about: return "about"
            case .settings(let machine): return "settings-\(machine.id.uuidString)"
            }
        }
    }

    @State private var sheet: Sheet?
    /// The newest file that arrived while another sheet was up. Presenting it
    /// waits for the real dismissal instead of guessing a delay.
    @State private var queuedFile: URL?

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(spacing: 14) {
                    if library.machines.isEmpty {
                        EmptyLibraryView { sheet = .create(nil) }
                            .padding(.top, 28)
                    } else {
                        ForEach(library.machines) { machine in
                            NavigationLink {
                                MachineOverviewView(machine: machine)
                            } label: {
                                MachineCard(machine: machine)
                            }
                            .buttonStyle(.plain)
                            .contextMenu {
                                // Restarting a remote desktop from here would
                                // open a VNC connection with no console to show
                                // it or close it. Reconnect from its screen.
                                if machine.spec.mode != .teleoperate {
                                    Button {
                                        machine.session.restart()
                                    } label: {
                                        Label("Restart", systemImage: "arrow.clockwise")
                                    }
                                }
                                Button {
                                    sheet = .settings(machine)
                                } label: {
                                    Label("Settings", systemImage: "slider.horizontal.3")
                                }
                                Button(role: .destructive) {
                                    library.delete(machine)
                                } label: {
                                    Label("Delete", systemImage: "trash")
                                }
                            }
                        }
                    }

                    if let error = library.error {
                        Text(error)
                            .font(.footnote)
                            .foregroundStyle(.red)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 4)
                    }
                }
                .padding(.horizontal, Theme.inset)
                .padding(.bottom, 28)
            }
            .background(Theme.canvas.ignoresSafeArea())
            .navigationTitle("iVM")
            .navigationBarTitleDisplayMode(.large)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button {
                        sheet = .about
                    } label: {
                        Image(systemName: "info.circle")
                    }
                    .accessibilityLabel("About iVM")
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button {
                        sheet = .create(nil)
                    } label: {
                        Image(systemName: "plus")
                    }
                    .accessibilityLabel("New machine")
                }
            }
            .sheet(item: $sheet, onDismiss: {
                guard let queued = queuedFile else { return }
                queuedFile = nil
                // Presenting in the same runloop as the dismissal can be
                // dropped; one turn later the presenter is free again.
                DispatchQueue.main.async {
                    sheet = .create(queued)
                }
            }) { destination in
                switch destination {
                case .create(let file):
                    CreateMachineView(initialFile: file)
                        .environmentObject(library)
                case .about:
                    AboutView()
                        .environmentObject(library)
                case .settings(let machine):
                    MachineSettingsView(machine: machine)
                        .environmentObject(library)
                }
            }
            .task(id: openRequests.pending) {
                guard let url = openRequests.pending else { return }
                present(file: url)
                openRequests.clear()
            }
        }
    }

    /// Show the create sheet for a file, replacing whatever is already up.
    /// SwiftUI will not present a second sheet on top of one that is still
    /// dismissing, so an ISO tapped with Settings open waits one beat.
    private func present(file url: URL) {
        if sheet == nil {
            queuedFile = nil
            sheet = .create(url)
        } else {
            // Dismiss what is up, then let onDismiss present the newest file.
            queuedFile = url
            sheet = nil
        }
    }
}

struct MachineCard: View {
    @ObservedObject var machine: VirtualMachine

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 7) {
                    Text(machine.name)
                        .font(.system(size: 19, weight: .semibold, design: .rounded))
                        .foregroundStyle(.primary)
                        .lineLimit(1)

                    HStack(spacing: 7) {
                        if machine.spec.mode == .teleoperate {
                            // The remote session is the truth while connecting:
                            // MachineSession mirrors it as "running".
                            Circle()
                                .fill(remoteStatusColor)
                                .frame(width: 7, height: 7)
                            Text(machine.session.remote.state.label)
                                .font(.system(size: 12, weight: .medium, design: .rounded))
                                .foregroundStyle(.secondary)
                        } else {
                            StatusDot(state: machine.session.state)
                            Text(machine.session.state.label)
                                .font(.system(size: 12, weight: .medium, design: .rounded))
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                Spacer(minLength: 4)

                ZStack {
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(
                            LinearGradient(
                                colors: Theme.wash(for: machine.id).map { $0.opacity(0.22) },
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                    Image(systemName: cardSymbol)
                        .font(.system(size: 20, weight: .light))
                        .foregroundStyle(Theme.tint(for: machine.id))
                }
                .frame(width: 46, height: 46)
            }

            Divider().opacity(0.5)

            HStack(spacing: 8) {
                if machine.spec.mode == .teleoperate {
                    SpecChip(systemImage: "display", text: "Remote")
                    SpecChip(systemImage: "network", text: machine.spec.remote?.host ?? "no address")
                } else if machine.spec.architecture == .x86_64 {
                    SpecChip(systemImage: "pc", text: "x86-64")
                    SpecChip(systemImage: "memorychip", text: "\(machine.spec.memoryMB) MB")
                    SpecChip(systemImage: "opticaldisc", text: machine.spec.firmware.name)
                } else {
                    SpecChip(systemImage: "cpu", text: "RV32IMA")
                    SpecChip(systemImage: "memorychip", text: "\(machine.spec.memoryMB) MB")
                    SpecChip(systemImage: "speedometer", text: machine.spec.speed.title)
                }
                Spacer(minLength: 0)
            }

            Text(machine.provenance)
                .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                .foregroundStyle(.tertiary)
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(16)
        .background(
            ZStack {
                Theme.card
                LinearGradient(
                    colors: Theme.wash(for: machine.id).map { $0.opacity(0.09) },
                    startPoint: .topTrailing,
                    endPoint: .bottomLeading
                )
            }
            .clipShape(RoundedRectangle(cornerRadius: Theme.radius, style: .continuous))
        )
        .overlay(
            RoundedRectangle(cornerRadius: Theme.radius, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.055), lineWidth: 1)
        )
        .contentShape(RoundedRectangle(cornerRadius: Theme.radius, style: .continuous))
    }

    private var remoteStatusColor: Color {
        switch machine.session.remote.state {
        case .connected: return Theme.mint
        case .connecting, .authenticating: return .orange
        case .failed: return .red.opacity(0.85)
        case .idle: return Color.secondary.opacity(0.5)
        }
    }

    /// The badge says what the machine *is*, not only how fast it runs.
    private var cardSymbol: String {
        if machine.spec.mode == .teleoperate { return "display" }
        if machine.spec.architecture == .x86_64 { return "pc" }
        return machine.session.engineKind == .jit ? "bolt.fill" : "shippingbox"
    }
}
