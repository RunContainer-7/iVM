import SwiftUI

/// What a tap on a machine opens: the machine, its medium and its saved
/// states, with Start as an explicit action.
///
/// Nothing boots here. The old library opened the console straight away and
/// the console started the guest on appear, which meant a tap could allocate
/// RAM, map a multi-gigabyte ISO and hand x86 bytes to the RISC-V translator
/// before the screen had even appeared. This page makes power-on a decision
/// with its own button, and gives the medium a place to say what it is.
struct MachineOverviewView: View {
    @EnvironmentObject private var library: VMLibrary
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dismiss) private var dismiss

    @ObservedObject var machine: VirtualMachine
    @ObservedObject private var session: MachineSession

    @State private var showConsole = false
    @State private var showTips = false
    @State private var tipsFirstStart = false
    @State private var tipsAccepted = false
    @State private var showingSettings = false
    @State private var showingNamePrompt = false
    @State private var dialog: OverviewDialog?
    @State private var snapshotName = ""
    @State private var savingSnapshot = false
    @State private var snapshotError: String?
    @State private var discInfo: DiscInfo?

    /// One confirmation slot for both destructive actions: two dialogs
    /// attached to one view is one dialog too many for SwiftUI.
    private enum OverviewDialog: Identifiable {
        case delete
        case restore(SnapshotSummary)

        var id: String {
            switch self {
            case .delete: return "delete"
            case .restore(let snapshot): return "restore-\(snapshot.id.uuidString)"
            }
        }
    }

    init(machine: VirtualMachine) {
        self.machine = machine
        _session = ObservedObject(wrappedValue: machine.session)
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 20) {
                header
                primaryAction
                bootVerdict
                systemSection
                bootSection
                if machine.spec.mode.runsLocally {
                    if machine.spec.architecture.supportsSnapshots {
                        snapshotsSection
                    } else {
                        snapshotsUnavailableSection
                    }
                }
                controlsSection
                footer
            }
            .padding(.horizontal, Theme.inset)
            .padding(.top, 6)
            .padding(.bottom, 30)
        }
        .background(Theme.canvas.ignoresSafeArea())
        .navigationTitle(machine.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Menu {
                    Button {
                        showingSettings = true
                    } label: {
                        Label("Settings", systemImage: "slider.horizontal.3")
                    }
                    Button {
                        showTips = true
                    } label: {
                        Label("Controls", systemImage: "questionmark.circle")
                    }
                    Divider()
                    Button(role: .destructive) {
                        dialog = .delete
                    } label: {
                        Label("Delete machine", systemImage: "trash")
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .accessibilityLabel("Machine actions")
            }
        }
        .navigationDestination(isPresented: $showConsole) {
            ConsoleScreen(machine: machine, startsAutomatically: true)
        }
        .sheet(isPresented: $showingSettings, onDismiss: {
            // Settings can detach the disc. The medium rows and the Start gate
            // read this copy, so leaving the sheet must re-read it.
            Task { await readDiscInfo() }
        }) {
            MachineSettingsView(machine: machine)
                .environmentObject(library)
        }
        .sheet(isPresented: $showTips, onDismiss: {
            let accepted = tipsAccepted && tipsFirstStart
            tipsFirstStart = false
            tipsAccepted = false
            guard accepted else { return }
            machine.spec.hasSeenControlTips = true
            library.save()
            // The sheet is still dismissing during this callback; pushing in
            // the same turn can be dropped by the navigation stack, which is
            // the same problem the create sheet works around.
            DispatchQueue.main.async {
                beginStart()
            }
        }) {
            ControlTipsView(
                mode: machine.spec.mode,
                isFirstStart: tipsFirstStart,
                architecture: machine.spec.architecture,
                onPrimary: { tipsAccepted = true }
            )
        }
        .confirmationDialog(
            dialogTitle,
            isPresented: Binding(
                get: { dialog != nil },
                set: { if !$0 { dialog = nil } }
            ),
            titleVisibility: .visible,
            presenting: dialog
        ) { item in
            switch item {
            case .delete:
                Button("Delete", role: .destructive) {
                    dialog = nil
                    library.delete(machine)
                    dismiss()
                }
                Button("Cancel", role: .cancel) { dialog = nil }
            case .restore(let snapshot):
                Button("Restore and open console") {
                    dialog = nil
                    machine.restoreSnapshot(snapshot)
                    showConsole = true
                }
                Button("Cancel", role: .cancel) { dialog = nil }
            }
        } message: { item in
            switch item {
            case .delete:
                Text("Its folder and everything in it, including media, disks and saved states, is removed too.")
            case .restore(let snapshot):
                Text("The machine is stopped and replaced with “\(snapshot.name)” from \(snapshot.createdAt.formatted(date: .abbreviated, time: .shortened)). It comes back paused at the exact instruction where it was saved.")
            }
        }
        .alert("Name this saved state", isPresented: $showingNamePrompt) {
            TextField("Saved state", text: $snapshotName)
            Button("Save") {
                Task { await saveSnapshot() }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("The machine pauses briefly while its CPU, timer and RAM are written into this machine's folder.")
        }
        .task(id: machine.discURL.path) {
            await readDiscInfo()
        }
        .onAppear {
            machine.reloadSnapshots()
            Task { await readDiscInfo() }
        }
        // `disc.img` can be replaced through Files while the app is in the
        // background. Re-read the medium so a refusal does not stick to a
        // disc that is no longer there.
        .onChange(of: scenePhase) { phase in
            guard phase == .active else { return }
            Task { await readDiscInfo() }
        }
    }

    // MARK: - Header

    private var header: some View {
        HStack(alignment: .center, spacing: 16) {
            ZStack {
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: Theme.wash(for: machine.id).map { $0.opacity(0.24) },
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                Image(systemName: headerSymbol)
                    .font(.system(size: 30, weight: .light))
                    .foregroundStyle(Theme.tint(for: machine.id))
            }
            .frame(width: 74, height: 74)

            VStack(alignment: .leading, spacing: 7) {
                Text(machine.name)
                    .font(.system(size: 24, weight: .bold, design: .rounded))
                    .lineLimit(2)

                HStack(spacing: 6) {
                    StatusDot(state: session.state)
                    Text(session.state.label)
                        .font(.system(size: 12, weight: .semibold, design: .rounded))
                        .foregroundStyle(.secondary)
                    Text("·")
                        .foregroundStyle(.tertiary)
                    Text(machine.spec.mode.title)
                        .font(.system(size: 12, weight: .medium, design: .rounded))
                        .foregroundStyle(.secondary)
                }
            }

            Spacer(minLength: 0)
        }
        .padding(16)
        .background(
            ZStack {
                Theme.card
                LinearGradient(
                    colors: Theme.wash(for: machine.id).map { $0.opacity(0.08) },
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
    }

    private var headerSymbol: String {
        if machine.spec.mode == .teleoperate { return "display" }
        if machine.spec.architecture == .x86_64 { return "pc" }
        return machine.spec.wantsJIT ? "bolt.fill" : "shippingbox"
    }

    // MARK: - Start

    private var primaryAction: some View {
        Button(action: start) {
            HStack(spacing: 11) {
                Image(systemName: primaryIcon)
                    .font(.system(size: 16, weight: .bold))
                Text(primaryTitle)
                    .font(.system(size: 16.5, weight: .semibold, design: .rounded))
                Spacer(minLength: 6)
                Text(primaryHint)
                    .font(.system(size: 11, weight: .medium, design: .rounded))
                    .opacity(0.65)
                    .lineLimit(1)
                Image(systemName: "chevron.right")
                    .font(.system(size: 12, weight: .bold))
                    .opacity(0.5)
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 17)
            .background(Theme.mint, in: RoundedRectangle(cornerRadius: 17, style: .continuous))
            .foregroundStyle(Color.black.opacity(0.86))
            .contentShape(RoundedRectangle(cornerRadius: 17, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(startDisabled)
        .opacity(startDisabled ? 0.55 : 1)
        .accessibilityLabel(primaryTitle)
        .accessibilityHint(primaryHint)
    }

    /// A disc the engine has already judged unbootable must not offer a Start
    /// that can only halt. The verdict above says why, so this removes the
    /// dead end instead of sending the user into it.
    private var startDisabled: Bool {
        guard machine.spec.architecture == .riscv32,
              machine.spec.mode == .emulate,
              machine.spec.bootSource == .disc,
              !session.state.isRunning, !session.state.isPaused,
              let info = discInfo else { return false }
        return !info.bootsOnThisEngine
    }

    private var primaryIcon: String {
        if startDisabled { return "nosign" }
        if session.state.isRunning || session.state.isPaused {
            return machine.spec.architecture == .x86_64 ? "display" : "terminal.fill"
        }
        return machine.spec.mode == .teleoperate ? "wifi" : "play.fill"
    }

    private var primaryTitle: String {
        if startDisabled { return "Cannot start" }
        if session.state.isRunning {
            return machine.spec.mode == .teleoperate ? "Open remote screen" : "Open console"
        }
        if session.state.isPaused { return "Resume" }
        if case .halted = session.state { return "Start again" }
        return machine.spec.mode == .teleoperate ? "Connect" : "Start"
    }

    private var primaryHint: String {
        if startDisabled { return "medium cannot boot here" }
        if session.state.isRunning || session.state.isPaused {
            return machine.spec.mode == .teleoperate ? "connected" : "running"
        }
        if machine.spec.mode == .teleoperate { return "VNC · RFB" }
        if machine.spec.architecture == .x86_64 { return "QEMU · x86-64" }
        if machine.spec.architecture.isBuiltIn {
            return "RV32IMA"
        }
        return "needs another engine"
    }

    /// Start is deliberate: first start shows the controls once, then powers
    /// on. A running machine just re-opens its console.
    private func start() {
        guard !startDisabled else { return }
        guard machine.spec.mode.isSupported else {
            beginStart()
            return
        }
        if session.state.isRunning {
            showConsole = true
            return
        }
        if session.state.isPaused {
            session.resume()
            showConsole = true
            return
        }
        if machine.spec.hasSeenControlTips {
            beginStart()
        } else {
            tipsFirstStart = true
            tipsAccepted = false
            showTips = true
        }
    }

    private var dialogTitle: String {
        switch dialog {
        case .delete: return "Delete this machine?"
        case .restore: return "Restore this saved state?"
        case .none: return ""
        }
    }

    private func beginStart() {
        // Starting here, not in the console's onAppear, means the console
        // never silently powers on a machine the user only wanted to inspect.
        machine.session.start()
        showConsole = true
    }

    /// Makes the attached disc the boot medium of an existing machine, so a
    /// machine created with the bundled firmware as its medium can boot its
    /// ISO without being rebuilt. Start then runs the disc's El Torito image.
    private func bootAttachedDisc() {
        machine.spec.bootSource = .disc
        machine.spec.usesDemoFirmware = false
        library.save()
        // Restart waits for the old worker to exit instead of racing it, so a
        // running firmware machine can switch to the disc in one tap.
        if machine.session.state.isRunning || machine.session.state.isPaused {
            machine.session.restart()
        }
    }

    // MARK: - Boot verdict

    @ViewBuilder
    private var bootVerdict: some View {
        if machine.spec.architecture == .x86_64 {
            if let info = discInfo {
                let warn = !info.bootable || info.bootArchitecture == .aarch64
                let tint: Color = warn ? .orange : Theme.mintDeep
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 8) {
                        Image(systemName: warn ? "exclamationmark.triangle.fill" : "checkmark.seal.fill")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(tint)
                        Text(x86VerdictTitle(info))
                            .font(.system(size: 13, weight: .semibold, design: .rounded))
                            .foregroundStyle(tint)
                        Spacer(minLength: 0)
                    }
                    Text(x86VerdictDetail(info))
                        .font(.caption)
                        .foregroundStyle(warn ? tint : Color.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(tint.opacity(0.09), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            }
        } else if let info = discInfo, machine.spec.bootSource == .disc {
            let refused = !info.bootsOnThisEngine
            let warn = refused || info.bootArchitecture == .flat
            let tint = verdictTint(info)
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    Image(systemName: warn ? "exclamationmark.triangle.fill" : "checkmark.seal.fill")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(tint)
                    Text(verdictTitle(info))
                        .font(.system(size: 13, weight: .semibold, design: .rounded))
                        .foregroundStyle(tint)
                    Spacer(minLength: 0)
                }
                Text(info.compatibilityNote)
                    .font(.caption)
                    .foregroundStyle(refused ? tint : Color.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if refused, machine.spec.mode != .teleoperate {
                    Text("Teleoperate is the way to drive that operating system today: it shows and controls a real PC over VNC.")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(tint.opacity(0.09), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
    }

    /// The x86-64 verdict is about the ISO, not the RV32 loader: QEMU's UEFI
    /// or BIOS firmware decides whether the media boots, so the page only
    /// repeats what the files say and points out the two known blockers.
    private func x86VerdictTitle(_ info: DiscInfo) -> String {
        if !info.bootable { return "This ISO may not boot" }
        if info.bootArchitecture == .aarch64 { return "This ISO is ARM64, not x86-64" }
        return "QEMU boots this installer ISO"
    }

    private func x86VerdictDetail(_ info: DiscInfo) -> String {
        if !info.bootable {
            return "No El Torito boot catalog was found. Some UEFI media boot from EFI files anyway, but most installers need one."
        }
        if info.bootArchitecture == .aarch64 {
            return "Its boot image is ARM64 code. This machine is x86-64, so it will not boot here — choose an x86-64 (amd64) ISO."
        }
        let firmware = machine.spec.firmware.name
        let disk = machine.diskBytes > 0 ? QEMUSpikeMedia.byteText(machine.diskBytes) : "no disk"
        return "\(info.guestMedia.title) · \(info.format.rawValue.uppercased()) · \(byteText(info.sectorCount * info.sectorSize)). QEMU boots it with \(firmware) and writes to the \(disk) disk. The guest has no network adapter and TCI is slow."
    }

    /// One verdict for the page and the session: the medium is only offered as
    /// startable when the same predicate the engine uses allows it.
    private func verdictTitle(_ info: DiscInfo) -> String {
        if !info.canBootEngine { return "This medium cannot be loaded" }
        if !info.bootsOnThisEngine { return "This medium cannot boot on this CPU" }
        if info.bootArchitecture == .flat { return "This image has no architecture header" }
        return "This medium matches this engine"
    }

    // MARK: - System

    private var systemSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionTitle(text: "System")
            VStack(spacing: 0) {
                OverviewRow(label: "Mode", value: machine.spec.mode.title)
                Divider().padding(.leading, 14)
                OverviewRow(
                    label: "CPU",
                    value: cpuRowValue
                )
                if machine.spec.mode.runsLocally {
                    Divider().padding(.leading, 14)
                    OverviewRow(label: "Memory", value: "\(machine.spec.memoryMB) MB")
                    if machine.spec.architecture == .x86_64 {
                        Divider().padding(.leading, 14)
                        OverviewRow(label: "Firmware", value: machine.spec.firmware.name)
                    } else {
                        Divider().padding(.leading, 14)
                        OverviewRow(label: "Speed", value: machine.spec.speed.title)
                    }
                }
                Divider().padding(.leading, 14)
                OverviewRow(label: "Engine", value: session.engineName, tint: Theme.mintDeep)
            }
            .cardSurface()
        }
    }

    private var cpuRowValue: String {
        if machine.spec.mode == .teleoperate { return "the other computer's" }
        if machine.spec.architecture == .x86_64 { return "x86-64 · 1 vCPU" }
        return "RV32IMA · 1 vCPU"
    }

    // MARK: - Boot medium

    private var bootSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionTitle(text: machine.spec.mode == .teleoperate ? "Remote" : "Boot medium")
            VStack(alignment: .leading, spacing: 0) {
                if machine.spec.mode == .teleoperate {
                    if let remote = machine.spec.remote {
                        OverviewRow(label: "Host", value: remote.displayName)
                        Divider().padding(.leading, 14)
                        OverviewRow(label: "Access", value: remote.viewOnly ? "view only" : "keyboard and pointer")
                        Divider().padding(.leading, 14)
                        OverviewRow(label: "Protocol", value: "RFB (VNC)")
                    } else {
                        OverviewRow(label: "Host", value: "not set", tint: .orange)
                    }
                } else {
                    HStack(alignment: .top, spacing: 12) {
                        Image(systemName: bootSymbol)
                            .font(.system(size: 18, weight: .medium))
                            .foregroundStyle(Theme.mintDeep)
                            .frame(width: 26)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(bootTitle)
                                .font(.system(size: 15, weight: .semibold, design: .rounded))
                                .lineLimit(2)
                            Text(bootSubtitle)
                                .font(.system(size: 11, weight: .medium, design: .monospaced))
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: 0)
                        if let info = discInfo {
                            Text(info.guestMedia.title)
                                .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                                .foregroundStyle(verdictTint(info))
                                .padding(.horizontal, 7)
                                .padding(.vertical, 3)
                                .background(verdictTint(info).opacity(0.12), in: Capsule())
                                .fixedSize()
                        }
                    }
                    .padding(14)

                    if let info = discInfo, info.bootable {
                        Divider().padding(.leading, 14)
                        VStack(alignment: .leading, spacing: 5) {
                            if let entry = info.preferredBootEntry {
                                OverviewRow(
                                    label: "Boot entry",
                                    value: "\(entry.platform) · \(entry.mediaName)"
                                )
                            }
                            if let architecture = info.bootArchitecture {
                                Divider().padding(.leading, 0)
                                OverviewRow(label: "Image", value: architecture.title)
                            }
                        }
                        .padding(.horizontal, 0)
                    }

                    // A machine made before 0.6.3 could keep a bootable disc
                    // attached read-only while the bundled firmware booted.
                    // Say so, and let the disc become the boot medium in one
                    // tap instead of making the user rebuild the machine.
                    if machine.spec.mode == .emulate, machine.spec.architecture == .riscv32,
                       machine.spec.bootSource != .disc, let info = discInfo {
                        Divider().padding(.leading, 14)
                        if info.bootsOnThisEngine {
                            VStack(alignment: .leading, spacing: 8) {
                                Text("A bootable disc is attached")
                                    .font(.system(size: 13.5, weight: .semibold, design: .rounded))
                                Text("“\(info.volumeLabel)” can boot on this engine, but this machine boots the medium above.")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                                Button {
                                    bootAttachedDisc()
                                } label: {
                                    Label("Boot the disc instead", systemImage: "opticaldisc")
                                        .font(.system(size: 13, weight: .semibold, design: .rounded))
                                        .padding(.horizontal, 12)
                                        .padding(.vertical, 8)
                                        .background(Theme.mint.opacity(0.18), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                                }
                                .buttonStyle(.plain)
                            }
                            .padding(14)
                        } else {
                            // The disc is attached but this engine cannot run
                            // its image: say that here too, so a firmware boot
                            // next to an x86 or UEFI ISO is explained instead
                            // of a mystery.
                            VStack(alignment: .leading, spacing: 5) {
                                Text("A disc is attached, but it cannot boot on this CPU")
                                    .font(.system(size: 13.5, weight: .semibold, design: .rounded))
                                Text(info.compatibilityNote)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            .padding(14)
                        }
                    }
                }
            }
            .cardSurface()

            if machine.spec.mode.runsLocally {
                Text(machine.spec.architecture == .x86_64
                     ? "Machine files (disc.img, disk.img, efivars.fd) live in this machine's folder. Delete the machine to remove them."
                     : "Change the medium in Settings. Detaching the disc a machine boots from returns it to the bundled firmware.")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .padding(.horizontal, 4)
            }
        }
    }

    private var bootSymbol: String {
        if machine.spec.architecture == .x86_64 { return "opticaldisc" }
        switch machine.spec.bootSource {
        case .disc: return "opticaldisc"
        case .image: return "doc.fill"
        case .demo: return "shippingbox"
        }
    }

    private var bootTitle: String {
        if machine.spec.architecture == .x86_64 {
            return discInfo?.volumeLabel ?? (machine.hasDisc ? "Installer ISO" : "No installer ISO")
        }
        switch machine.spec.bootSource {
        case .disc:
            return discInfo?.volumeLabel ?? (machine.hasDisc ? "Disc attached" : "No disc attached")
        case .image:
            return machine.hasBootImage ? "Custom boot image" : "No boot image"
        case .demo:
            return "Bundled RV32IMA firmware"
        }
    }

    private var bootSubtitle: String {
        if machine.spec.architecture == .x86_64 {
            let disk = machine.diskBytes > 0 ? QEMUSpikeMedia.byteText(machine.diskBytes) : "no disk"
            guard machine.hasDisc else { return "x86-64 · needs an installer ISO · disk \(disk)" }
            guard let info = discInfo else { return "reading the ISO… · disk \(disk)" }
            return "\(info.format.rawValue.uppercased()) · \(byteText(info.sectorCount * info.sectorSize)) · read-only ISO · disk \(disk)"
        }
        switch machine.spec.bootSource {
        case .disc:
            guard machine.hasDisc else { return "nothing to power on from" }
            guard let info = discInfo else { return "reading the disc…" }
            return "\(info.format.rawValue.uppercased()) · \(byteText(info.sectorCount * info.sectorSize)) · read-only"
        case .image:
            let bytes = (try? machine.bootImageURL.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            return bytes > 0 ? "boot.bin · \(byteText(bytes)) · loaded at 0x8000_0000" : "import one in Settings"
        case .demo:
            return "prints a banner, then echoes your typing"
        }
    }

    private func verdictTint(_ info: DiscInfo) -> Color {
        if machine.spec.architecture == .x86_64 {
            if !info.bootable || info.bootArchitecture == .aarch64 { return .orange }
            return Theme.mintDeep
        }
        if !info.canBootEngine { return .red }
        if !info.bootsOnThisEngine || info.bootArchitecture == .flat { return .orange }
        return Theme.mintDeep
    }

    // MARK: - Snapshots absent

    /// QEMU's state is not captured by iVM's snapshot store, and pretending
    /// otherwise would offer a Save state button that can only fail.
    private var snapshotsUnavailableSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionTitle(text: "Snapshots")
            VStack(alignment: .leading, spacing: 5) {
                Text("Not available for x86-64")
                    .font(.system(size: 14, weight: .semibold, design: .rounded))
                Text("QEMU's state is not saved. Saved states are available for RISC-V machines only; an x86-64 machine boots from its ISO and disk each time, and what the guest wrote to the disk stays.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(15)
            .frame(maxWidth: .infinity, alignment: .leading)
            .cardSurface()
        }
    }

    // MARK: - Snapshots

    private var snapshotsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                SectionTitle(text: "Snapshots")
                Spacer()
                Button {
                    snapshotName = "Snapshot \(machine.snapshots.count + 1)"
                    showingNamePrompt = true
                } label: {
                    if savingSnapshot {
                        ProgressView()
                            .controlSize(.small)
                    } else {
                        Label("Save state", systemImage: "square.and.arrow.down")
                            .font(.system(size: 12, weight: .semibold, design: .rounded))
                    }
                }
                .disabled(!canSaveSnapshot)
                .accessibilityLabel("Save state")
            }

            VStack(spacing: 0) {
                if machine.snapshots.isEmpty {
                    VStack(alignment: .leading, spacing: 5) {
                        Text("No saved states")
                            .font(.system(size: 14, weight: .semibold, design: .rounded))
                        Text("Start the machine, then Save state. The CPU, timer and RAM are written to this machine's folder; restoring comes back paused at the same instruction.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(15)
                    .frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    ForEach(machine.snapshots) { snapshot in
                        if snapshot.id != machine.snapshots.first?.id {
                            Divider().padding(.leading, 15)
                        }
                        snapshotRow(snapshot)
                    }
                }
            }
            .cardSurface()

            if let snapshotError = snapshotError {
                Text(snapshotError)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 4)
            }

            if !canSaveSnapshot, !machine.snapshots.isEmpty {
                Text("Save state becomes available while the machine is running or paused.")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .padding(.horizontal, 4)
            }
        }
    }

    private func snapshotRow(_ snapshot: SnapshotSummary) -> some View {
        HStack(spacing: 12) {
            Button {
                dialog = .restore(snapshot)
            } label: {
                HStack(spacing: 12) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(Theme.mintDeep.opacity(0.10))
                        Image(systemName: "clock.arrow.circlepath")
                            .font(.system(size: 15, weight: .medium))
                            .foregroundStyle(Theme.mintDeep)
                    }
                    .frame(width: 36, height: 36)

                    VStack(alignment: .leading, spacing: 3) {
                        Text(snapshot.name)
                            .font(.system(size: 14.5, weight: .semibold, design: .rounded))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        Text("\(snapshot.createdAt.formatted(date: .abbreviated, time: .shortened)) · \(snapshot.sizeText) · \(snapshot.memoryMB) MB")
                            .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint("Restore this saved state")

            Button(role: .destructive) {
                machine.deleteSnapshot(snapshot)
            } label: {
                Image(systemName: "trash")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.red.opacity(0.8))
                    .frame(width: 32, height: 32)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Delete \(snapshot.name)")
        }
        .padding(.horizontal, 15)
        .padding(.vertical, 10)
    }

    private var canSaveSnapshot: Bool {
        machine.spec.mode.runsLocally
            && (session.state.isRunning || session.state.isPaused)
            && !savingSnapshot
    }

    private func saveSnapshot() async {
        savingSnapshot = true
        defer { savingSnapshot = false }
        do {
            _ = try await machine.saveState(named: snapshotName)
        } catch {
            snapshotError = error.localizedDescription
        }
    }

    // MARK: - Controls

    private var controlsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionTitle(text: "Controls")
            Button {
                showTips = true
            } label: {
                HStack(spacing: 12) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(Theme.field)
                        Image(systemName: "keyboard")
                            .font(.system(size: 15, weight: .medium))
                            .foregroundStyle(.secondary)
                    }
                    .frame(width: 36, height: 36)

                    VStack(alignment: .leading, spacing: 3) {
                        Text(machine.spec.mode == .teleoperate ? "Touch and keyboard" : "Console and keys")
                            .font(.system(size: 14.5, weight: .semibold, design: .rounded))
                        Text(machine.spec.architecture == .x86_64
                             ? "How Start, the QEMU screen, the key bar and saved states behave"
                             : "How Start, the keyboard, the key bar and snapshots behave")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.tertiary)
                }
                .padding(13)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .cardSurface()
        }
    }

    // MARK: - Footer

    private var footer: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text("Created \(machine.createdAt.formatted(date: .abbreviated, time: .shortened))")
            Text(machine.spec.mode == .teleoperate
                 ? "Nothing runs on this phone. iVM draws the other computer's screen and forwards input."
                 : "Machine files live in iVM/\(machine.id.uuidString) inside the app's Documents folder, visible in Files.")
        }
        .font(.system(size: 10, weight: .medium, design: .monospaced))
        .foregroundStyle(.tertiary)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 4)
    }

    // MARK: - Data

    private func readDiscInfo() async {
        guard machine.spec.mode == .emulate else {
            discInfo = nil
            return
        }
        discInfo = await machine.readDiscInfo()
    }

    private func byteText(_ bytes: Int) -> String {
        if bytes >= 1024 * 1024 {
            return String(format: "%.1f MB", Double(bytes) / (1024 * 1024))
        }
        if bytes >= 1024 {
            return "\(bytes / 1024) KB"
        }
        return "\(bytes) B"
    }
}

/// A label/value line inside the overview's cards.
private struct OverviewRow: View {
    let label: String
    let value: String
    var tint: Color? = nil

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(label)
                .font(.system(size: 13, weight: .medium, design: .rounded))
                .foregroundStyle(.secondary)
                .frame(width: 76, alignment: .leading)
            Text(value)
                .font(.system(size: 12.5, weight: .medium, design: .monospaced))
                .foregroundStyle(tint ?? .primary)
                .multilineTextAlignment(.leading)
                .lineLimit(2)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
    }
}
