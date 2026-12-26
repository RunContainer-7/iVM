import SwiftUI

/// Everything about one machine that can be changed without recreating it.
struct MachineSettingsView: View {
    @EnvironmentObject private var library: VMLibrary
    @Environment(\.dismiss) private var dismiss

    @ObservedObject var machine: VirtualMachine

    @State private var name: String
    @State private var memoryMB: Int
    @State private var speed: CPUSpeed
    @State private var wantsJIT: Bool
    @State private var showingDelete = false
    @State private var mediaNote: String?
    /// The boot medium being edited: the attached disc, the imported image
    /// or the bundled firmware. Save applies it and restarts a running machine.
    @State private var bootSource: BootSource
    @State private var fallbackBootSource: BootSource
    @State private var discInfo: DiscInfo?

    @State private var remoteHost: String
    @State private var remotePort: Int
    @State private var remotePassword: String
    @State private var viewOnly: Bool

    init(machine: VirtualMachine) {
        self.machine = machine
        _name = State(initialValue: machine.name)
        _memoryMB = State(initialValue: machine.spec.memoryMB)
        _speed = State(initialValue: machine.spec.speed)
        _wantsJIT = State(initialValue: machine.spec.wantsJIT)
        _bootSource = State(initialValue: machine.spec.bootSource)
        _fallbackBootSource = State(initialValue: machine.spec.bootSource == .image ? .image : .demo)
        _remoteHost = State(initialValue: machine.spec.remote?.host ?? "")
        _remotePort = State(initialValue: machine.spec.remote?.port ?? 5900)
        _remotePassword = State(initialValue: RemoteCredentialStore.password(for: machine.id) ?? "")
        _viewOnly = State(initialValue: machine.spec.remote?.viewOnly ?? false)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 18) {
                    nameSection

                    if machine.spec.mode == .teleoperate {
                        remoteSection
                    } else {
                        hardwareSection
                    }

                    engineSection

                    if machine.spec.mode != .teleoperate {
                        mediaSection
                    }

                    dangerSection
                }
                .padding(Theme.inset)
                .padding(.bottom, 16)
            }
            .background(Theme.canvas.ignoresSafeArea())
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { save() }
                        .fontWeight(.semibold)
                        .disabled(!canSave)
                }
            }
            .confirmationDialog("Delete this machine?", isPresented: $showingDelete, titleVisibility: .visible) {
                Button("Delete", role: .destructive) {
                    library.delete(machine)
                    dismiss()
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text(
                    machine.spec.mode == .teleoperate
                        ? "Its record and its saved password are removed. The other computer is not touched."
                        : "Its folder, boot image, disc and saved password are removed too."
                )
            }
            .task(id: machine.discURL.path) {
                await readDiscInfo()
            }
        }
    }

    private var nameSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionTitle(text: "Name")
            VStack(alignment: .leading, spacing: 0) {
                TextField("Machine name", text: $name)
                    .font(.system(size: 17, weight: .medium, design: .rounded))
                    .textInputAutocapitalization(.words)
                    .submitLabel(.done)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 15)

                Divider().padding(.leading, 16)

                HStack {
                    Text("Mode")
                        .font(.system(size: 13, weight: .medium, design: .rounded))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text(machine.spec.mode.title)
                        .font(.system(size: 12.5, weight: .semibold, design: .monospaced))
                        .foregroundStyle(Theme.mintDeep)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
            }
            .cardSurface()
        }
    }

    // MARK: - Local hardware

    private var hardwareSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionTitle(text: "Hardware")
            VStack(alignment: .leading, spacing: 16) {
                HStack(alignment: .firstTextBaseline) {
                    Text("\(memoryMB) MB")
                        .font(.system(size: 22, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                    Spacer()
                    Text("1 vCPU · \(machine.spec.architecture.title)")
                        .font(.system(size: 12, weight: .medium, design: .monospaced))
                        .foregroundStyle(.secondary)
                }

                Slider(
                    value: Binding(
                        get: { Double(memoryMB) },
                        set: { memoryMB = Int($0) }
                    ),
                    in: Double(memoryRange.lowerBound)...Double(memoryRange.upperBound),
                    step: Double(memoryStep)
                )
                .tint(Theme.mintDeep)

                if memoryMB != machine.spec.memoryMB {
                    Text(machine.spec.architecture == .x86_64
                         ? "RAM is allocated when QEMU starts: saving stores it for the next launch. This running machine keeps its current RAM."
                         : "RAM is allocated when the machine starts: saving restarts it.")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }

                Text(memoryCaption)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                Divider()

                if machine.spec.architecture == .x86_64 {
                    Text("QEMU engine")
                        .font(.system(size: 13, weight: .semibold, design: .rounded))
                    Text("One vCPU, TCI interpreter (no JIT), no network adapter. The guest gets QEMU's standard VGA screen.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    Text("Speed")
                        .font(.system(size: 13, weight: .semibold, design: .rounded))
                    Picker("Speed", selection: $speed) {
                        ForEach(CPUSpeed.allCases) { option in
                            Text(option.title).tag(option)
                        }
                    }
                    .pickerStyle(.segmented)
                    Text(speed.detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(16)
            .cardSurface()
        }
    }

    private var memoryRange: ClosedRange<Int> {
        MachineSpec.memoryRange(for: machine.spec.architecture)
    }

    private var memoryStep: Int {
        MachineSpec.memoryStep(for: machine.spec.architecture)
    }

    private var memoryCaption: String {
        if machine.spec.architecture == .x86_64 {
            return "512 MB–4 GB in 512 MB steps. This phone has \(MemoryBudget.deviceMemoryText); iVM checks what iOS lets it allocate before QEMU starts and stops with a message if the machine does not fit. Windows and desktop Linux installers expect at least 2 GB."
        }
        return "32–512 MB in 32 MB steps. This phone has \(MemoryBudget.deviceMemoryText); iVM checks what iOS lets it allocate when the machine starts and stops with a message if the machine does not fit."
    }

    // MARK: - Remote desktop

    private var remoteSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionTitle(text: "Remote desktop")
            VStack(alignment: .leading, spacing: 14) {
                TextField("mac-mini.local", text: $remoteHost)
                    .font(.system(size: 16, weight: .medium, design: .monospaced))
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.URL)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 12)
                    .background(Theme.field, in: RoundedRectangle(cornerRadius: 12, style: .continuous))

                HStack {
                    Text("Port")
                        .font(.system(size: 14, weight: .medium, design: .rounded))
                    Spacer()
                    TextField("5900", value: $remotePort, format: .number.grouping(.never))
                        .font(.system(size: 15, weight: .medium, design: .monospaced))
                        .keyboardType(.numberPad)
                        .multilineTextAlignment(.trailing)
                        .frame(width: 90)
                }

                if let validation = remoteValidation {
                    Text(validation)
                        .font(.caption)
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Divider()

                SecureField("VNC password", text: $remotePassword)
                    .font(.system(size: 15, weight: .medium, design: .monospaced))
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .padding(.horizontal, 14)
                    .padding(.vertical, 12)
                    .background(Theme.field, in: RoundedRectangle(cornerRadius: 12, style: .continuous))

                Text("The password is kept in the iOS Keychain. Leave it empty for a server that needs none.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                Toggle(isOn: $viewOnly) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("View only")
                            .font(.system(size: 15, weight: .semibold, design: .rounded))
                        Text("Show the screen, forward nothing")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .tint(Theme.mintDeep)

                Text("Saving reconnects this machine with the new address.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(16)
            .cardSurface()
        }
    }

    private var remoteValidation: String? {
        var configuration = RemoteConfiguration()
        configuration.host = remoteHost
        configuration.port = remotePort
        return configuration.validationMessage
    }

    // MARK: - Engine

    private var engineSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionTitle(text: "Engine")
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 8) {
                    Image(systemName: machine.session.engineKind.symbol)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Theme.mintDeep)
                    Text(machine.session.engineName)
                        .font(.system(size: 12.5, weight: .medium, design: .monospaced))
                        .lineLimit(1)
                    Spacer(minLength: 0)
                }

                if machine.spec.mode.runsLocally, machine.spec.architecture == .riscv32 {
                    Divider()

                    Toggle(isOn: $wantsJIT) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Use the ARM64 translator")
                                .font(.system(size: 15, weight: .semibold, design: .rounded))
                            Text("JIT when the kernel allows executable pages")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .tint(Theme.mintDeep)

                    Text(JITSupport.lastDiagnosis?.sentence ?? "Executable memory has not been checked yet.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)

                    Button("Check again") {
                        machine.session.recheckJIT()
                    }
                    .font(.system(size: 13, weight: .semibold, design: .rounded))
                    Text("A running machine picks the translator up between slices; turning it off needs a restart, which saving does.")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    Text(machine.session.engineNote)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    if machine.spec.architecture == .x86_64 {
                        Text("Saving restarts a running machine. QEMU can start only once per app launch, so an x86-64 machine that has already started cannot restart: close and reopen iVM instead.")
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .padding(16)
            .cardSurface()
        }
    }

    // MARK: - Media

    private var mediaSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionTitle(text: "Media")
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("Boots")
                        .font(.system(size: 14, weight: .medium, design: .rounded))
                    Spacer()
                    Text(machine.provenance)
                        .font(.system(size: 12.5, weight: .medium, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                if machine.hasDisc {
                    Divider()
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(machine.spec.architecture == .x86_64 ? "Installer ISO attached" : "Disc attached")
                                .font(.system(size: 14, weight: .medium, design: .rounded))
                            Text(discSizeText)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        // An x86-64 machine boots only its installer ISO, and
                        // Settings has no way to attach another, so it is not
                        // offered for removal here. Delete the machine instead.
                        if machine.spec.architecture != .x86_64 {
                            Button("Detach", role: .destructive) {
                                detachDisc()
                            }
                            .font(.system(size: 13, weight: .semibold, design: .rounded))
                        }
                    }
                }

                if machine.spec.architecture == .x86_64 {
                    Divider()
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Hard disk")
                                .font(.system(size: 14, weight: .medium, design: .rounded))
                            Text(diskSizeText)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                    }
                    Divider()
                    Text("The ISO is a read-only CD and the disk is writable; both stay in this machine's folder. To remove them, delete the machine.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                if machine.spec.mode == .emulate, machine.spec.architecture == .riscv32, let info = discInfo {
                    Divider()
                    Toggle(isOn: Binding(
                        get: { bootSource == .disc },
                        set: { on in bootSource = on ? .disc : fallbackBootSource }
                    )) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Boot the attached disc")
                                .font(.system(size: 14, weight: .medium, design: .rounded))
                            Text(info.bootsOnThisEngine
                                 ? "Its El Torito image loads at 0x8000_0000 and runs as RISC-V."
                                 : "\(info.guestMedia.title) — this engine cannot boot this image.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .tint(Theme.mintDeep)
                    // A disc that cannot boot here can still be switched OFF when
                    // a machine already has it as its (refused) medium.
                    .disabled(!info.bootsOnThisEngine && bootSource != .disc)
                    Text(bootDiscNote(info))
                        .font(.caption)
                        .foregroundStyle(info.bootsOnThisEngine ? Color.secondary : Color.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }

                if let mediaNote = mediaNote {
                    Text(mediaNote)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(16)
            .cardSurface()
        }
    }

    /// The disc, read when the sheet opens. A mapped ISO parse is quick, but
    /// it still runs off the main thread so a 4 GB file cannot stall the sheet.
    private func readDiscInfo() async {
        guard machine.spec.mode == .emulate else {
            discInfo = nil
            return
        }
        discInfo = await machine.readDiscInfo()
    }

    /// One sentence under the boot switch, so its two states are not a
    /// guessing game.
    private func bootDiscNote(_ info: DiscInfo) -> String {
        guard info.bootsOnThisEngine else { return info.compatibilityNote }
        if bootSource == .disc {
            return "Saving makes this disc the boot medium instead of \(bootsWithoutDisc)."
        }
        return "Off: this machine boots \(bootsWithoutDisc)."
    }

    private var bootsWithoutDisc: String {
        fallbackBootSource == .image ? "its imported boot image" : "the bundled RV32IMA firmware"
    }

    private var dangerSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionTitle(text: "Danger zone")
            Button(role: .destructive) {
                showingDelete = true
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: "trash")
                    Text("Delete machine")
                        .font(.system(size: 15, weight: .medium, design: .rounded))
                    Spacer(minLength: 0)
                }
                .padding(14)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(.red)
            .cardSurface()
        }
    }

    private var discSizeText: String {
        let values = try? machine.discURL.resourceValues(forKeys: [.fileSizeKey])
        let bytes = values?.fileSize ?? 0
        if bytes >= 1024 * 1024 {
            return String(format: "%.1f MB copied into this machine", Double(bytes) / (1024 * 1024))
        }
        return "\(bytes / 1024) KB copied into this machine"
    }

    private var diskSizeText: String {
        let bytes = machine.diskBytes
        guard bytes > 0 else { return "no disk file" }
        return "\(QEMUSpikeMedia.byteText(bytes)) writable raw disk · sparse"
    }

    /// Detaching the disc that is also the boot medium used to leave the
    /// record pointing at nothing, so the next start halted with a message
    /// about a disc that was no longer there.
    private func detachDisc() {
        machine.session.stop()
        library.removeDisc(for: machine)
        discInfo = nil
        if bootSource == .disc || machine.spec.bootSource == .disc {
            // Keep the local switch in step with the record: Save must not put
            // a detached disc back as the boot medium.
            bootSource = fallbackBootSource
            machine.spec.bootSource = fallbackBootSource
            machine.spec.usesDemoFirmware = fallbackBootSource == .demo
            mediaNote = fallbackBootSource == .image
                ? "The disc was detached. This machine now boots its imported boot image."
                : "The disc was detached. This machine now boots its bundled RV32IMA firmware."
        } else {
            mediaNote = "The disc was detached."
        }
        library.save()
    }

    private var canSave: Bool {
        if machine.spec.mode == .teleoperate {
            return remoteValidation == nil
        }
        return true
    }

    private func save() {
        guard canSave else { return }

        let previousJIT = machine.spec.wantsJIT
        let previousMemory = machine.spec.memoryMB
        let previousRemote = machine.spec.remote
        let previousPassword = RemoteCredentialStore.password(for: machine.id) ?? ""
        let previousBootSource = machine.spec.bootSource

        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        machine.name = trimmed.isEmpty ? machine.name : trimmed
        machine.spec.memoryMB = memoryMB
        machine.spec.speed = speed
        machine.session.speed = speed

        if machine.spec.mode == .teleoperate {
            var configuration = machine.spec.remote ?? RemoteConfiguration()
            configuration.host = remoteHost
            configuration.port = remotePort
            configuration.viewOnly = viewOnly
            configuration.normalize()
            machine.spec.remote = configuration
            machine.spec.wantsJIT = false

            if remotePassword.isEmpty {
                RemoteCredentialStore.removePassword(for: machine.id)
            } else {
                RemoteCredentialStore.setPassword(remotePassword, for: machine.id)
            }
        } else {
            machine.spec.wantsJIT = wantsJIT && machine.spec.architecture == .riscv32
            if machine.spec.mode == .emulate {
                machine.spec.bootSource = bootSource
                machine.spec.usesDemoFirmware = bootSource == .demo
            }
        }

        library.save()

        let changed = machine.spec.wantsJIT != previousJIT
            || machine.spec.memoryMB != previousMemory
            || machine.spec.remote != previousRemote
            || remotePassword != previousPassword
            || machine.spec.bootSource != previousBootSource

        // QEMU can start only once per app launch, so restarting a running
        // x86-64 machine from Save would stop the guest for good. The new RAM
        // value is saved and applies on the next launch instead.
        if changed, machine.session.state.isRunning || machine.session.state.isPaused,
           machine.spec.architecture != .x86_64 {
            machine.session.restart()
        }
        dismiss()
    }
}
