import SwiftUI
import UniformTypeIdentifiers

/// Build a machine. One screen, three questions: what it is, how much hardware
/// it gets, and what it boots. An ISO opened from Files lands here with the
/// disc already attached and inspected.
struct CreateMachineView: View {
    @EnvironmentObject private var library: VMLibrary
    @Environment(\.dismiss) private var dismiss

    private enum ImportKind: String, Identifiable {
        case boot
        case disc

        var id: String { rawValue }
    }

    private let initialFile: URL?

    @State private var name = ""
    @State private var memoryMB = 64
    @State private var speed: CPUSpeed = .balanced
    @State private var mode: MachineMode = .emulate
    @State private var bootSource: BootSource = .demo
    @State private var importedURL: URL?
    @State private var discURL: URL?
    @State private var discInfo: DiscInfo?
    @State private var discBootable = false
    @State private var pendingImport: ImportKind?
    @State private var errorMessage: String?
    @State private var isReadingDisc = false
    @State private var isSaving = false
    @State private var didReadInitialFile = false

    init(initialFile: URL? = nil) {
        self.initialFile = initialFile
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 18) {
                    summaryCard
                    modeSection
                    nameSection

                    if mode == .simulate {
                        simulateSection
                    } else {
                        hardwareSection
                    }

                    bootSection

                    if let errorMessage = errorMessage {
                        Text(errorMessage)
                            .font(.footnote)
                            .foregroundStyle(.red)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 4)
                    }
                }
                .padding(Theme.inset)
                .padding(.bottom, 12)
            }
            .background(Theme.canvas.ignoresSafeArea())
            .navigationTitle("New Machine")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Create") { create() }
                        .fontWeight(.semibold)
                        .disabled(!canCreate || isSaving || isReadingDisc)
                }
            }
            .overlay {
                if isSaving {
                    ZStack {
                        Color.black.opacity(0.18).ignoresSafeArea()
                        VStack(spacing: 12) {
                            ProgressView()
                            Text("Copying the medium…")
                                .font(.footnote.weight(.medium))
                        }
                        .padding(20)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    }
                }
            }
            .fileImporter(
                isPresented: Binding(
                    get: { pendingImport != nil },
                    set: { if !$0 { pendingImport = nil } }
                ),
                allowedContentTypes: [.data],
                allowsMultipleSelection: false
            ) { result in
                let kind = pendingImport
                pendingImport = nil
                switch result {
                case .success(let urls):
                    guard let url = urls.first else { return }
                    switch kind {
                    case .boot:
                        importedURL = url
                        bootSource = .image
                        if name.trimmingCharacters(in: .whitespaces).isEmpty {
                            name = url.deletingPathExtension().lastPathComponent
                        }
                    case .disc:
                        attachDisc(url)
                    case .none:
                        attachDisc(url)
                    }
                case .failure(let error):
                    errorMessage = error.localizedDescription
                }
            }
            .task {
                readInitialFileIfNeeded()
            }
        }
    }

    // MARK: - Summary

    private var summaryCard: some View {
        HStack(alignment: .top, spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(Theme.mint.opacity(0.18))
                Image(systemName: mode == .simulate ? "terminal" : "cpu")
                    .font(.system(size: 19, weight: .medium))
                    .foregroundStyle(Theme.mintDeep)
            }
            .frame(width: 44, height: 44)

            VStack(alignment: .leading, spacing: 6) {
                Text(mode.title)
                    .font(.system(size: 16, weight: .semibold, design: .rounded))
                Text(summaryLine)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(16)
        .cardSurface()
    }

    private var summaryLine: String {
        switch (mode, bootSource) {
        case (.simulate, _):
            return importedURL.map { "Runs \($0.lastPathComponent) with syscalls handled by the app." }
                ?? "Needs a RISC-V program; nothing boots."
        case (.emulate, .demo):
            if let info = discInfo, info.architectureHint == .pc, discBootable {
                return "Boots the demo firmware. \(info.volumeLabel) looks like PC media; its El Torito entry can still be tried from the disc row."
            }
            return "Boots iVM's RV32IMA demo firmware."
        case (.emulate, .image):
            return importedURL.map { "Boots \($0.lastPathComponent) at 0x8000_0000." } ?? "No boot image yet."
        case (.emulate, .disc):
            return "Boots the disc's El Torito image: \(discURL?.lastPathComponent ?? "no disc")."
        case (.virtualise, _), (.teleoperate, _):
            return mode.unavailableReason ?? "Not available."
        }
    }

    // MARK: - Mode

    /// Supported modes first. The two that cannot run are still shown, because
    /// hiding them would hide the answer to "why not?", but they do not get to
    /// push Emulate down the sheet.
    private static let modeOrder: [MachineMode] = [.emulate, .simulate, .virtualise, .teleoperate]

    private var modeSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionTitle(text: "Mode")

            VStack(spacing: 0) {
                ForEach(Array(Self.modeOrder.indices), id: \.self) { index in
                    if index > 0 { Divider().padding(.leading, 56) }
                    modeRow(Self.modeOrder[index])
                }
            }
            .cardSurface()
        }
    }

    private func shortReason(_ candidate: MachineMode) -> String {
        switch candidate {
        case .virtualise: return "iOS has no hypervisor API."
        case .teleoperate: return "Remote transport not built yet."
        default: return candidate.detail
        }
    }

    private func modeRow(_ candidate: MachineMode) -> some View {
        let selected = mode == candidate
        let enabled = candidate.isSupported

        return Button {
            guard enabled else { return }
            mode = candidate
            if candidate == .simulate, importedURL == nil {
                discURL = nil
                discInfo = nil
                discBootable = false
            }
        } label: {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: selected ? "largecircle.fill.circle" : (enabled ? "circle" : "lock.circle"))
                    .font(.system(size: 18))
                    .foregroundStyle(selected ? Theme.mintDeep : Color.secondary.opacity(enabled ? 0.5 : 0.35))
                    .padding(.top, 1)

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 7) {
                        Text(candidate.title)
                            .font(.system(size: 15.5, weight: .semibold, design: .rounded))
                            .foregroundStyle(enabled ? .primary : .secondary)

                        Text(candidate.badge)
                            .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                            .foregroundStyle(badgeColor(candidate))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 3)
                            .background(badgeColor(candidate).opacity(0.12), in: Capsule())
                    }

                    Text(enabled ? candidate.detail : shortReason(candidate))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(enabled ? 3 : 1)
                        .fixedSize(horizontal: false, vertical: true)
                        .multilineTextAlignment(.leading)
                }

                Spacer(minLength: 0)
            }
            .padding(14)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.65)
    }

    private func badgeColor(_ candidate: MachineMode) -> Color {
        switch candidate {
        case .emulate: return Theme.mintDeep
        case .simulate: return .blue
        case .virtualise: return .secondary
        case .teleoperate: return .orange
        }
    }

    // MARK: - Name

    private var nameSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionTitle(text: "Name")
            TextField(mode == .simulate ? "banner printer" : "Alpine sandbox", text: $name)
                .font(.system(size: 17, weight: .medium, design: .rounded))
                .textInputAutocapitalization(.words)
                .submitLabel(.done)
                .padding(.horizontal, 16)
                .padding(.vertical, 15)
                .background(Theme.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
    }

    // MARK: - Hardware

    private var hardwareSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionTitle(text: "Hardware")
            VStack(alignment: .leading, spacing: 16) {
                HStack(alignment: .firstTextBaseline) {
                    Text("\(memoryMB) MB")
                        .font(.system(size: 22, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                    Spacer()
                    Text("1 vCPU · RV32IMA")
                        .font(.system(size: 12, weight: .medium, design: .monospaced))
                        .foregroundStyle(.secondary)
                }

                Slider(
                    value: Binding(
                        get: { Double(memoryMB) },
                        set: { memoryMB = Int($0) }
                    ),
                    in: Double(MachineSpec.memoryRange.lowerBound)...Double(MachineSpec.memoryRange.upperBound),
                    step: Double(MachineSpec.memoryStep)
                )
                .tint(Theme.mintDeep)

                Divider()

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
                Text("RAM is allocated when the machine starts.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(16)
            .cardSurface()
        }
    }

    private var simulateSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionTitle(text: "No machine")
            VStack(alignment: .leading, spacing: 6) {
                Text("Simulate runs one program in place.")
                    .font(.system(size: 15, weight: .semibold, design: .rounded))
                Text("There is no firmware, no RAM image and no boot: your program starts at its first instruction and its ecall becomes a call into the app. write (64) and exit (93).")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(16)
            .cardSurface()
        }
    }

    // MARK: - Boot media

    private var bootSection: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 8) {
                SectionTitle(text: mode == .simulate ? "Program" : "What boots")

                VStack(spacing: 0) {
                    if mode == .emulate {
                        bootRow(
                            title: "Demo firmware",
                            detail: "iVM's RV32IMA image: banner, then echo",
                            selected: bootSource == .demo,
                            accessory: nil,
                            action: { bootSource = .demo },
                            accessoryAction: {}
                        )
                        Divider().padding(.leading, 16)
                    }

                    bootRow(
                        title: importedURL?.lastPathComponent ?? "Import a .bin or ELF",
                        detail: importedURL == nil
                            ? (mode == .simulate ? "A RISC-V program using ecall" : "A flat .bin or ELF32 RISC-V build at 0x8000_0000")
                            : "Copied into this machine's folder",
                        selected: bootSource == .image,
                        accessory: importedURL == nil ? nil : "Replace",
                        action: {
                            if importedURL == nil {
                                pendingImport = .boot
                            } else {
                                bootSource = .image
                            }
                        },
                        accessoryAction: { pendingImport = .boot }
                    )

                    if mode == .emulate, discURL != nil, discBootable {
                        Divider().padding(.leading, 16)

                        bootRow(
                            title: "The disc's El Torito image",
                            detail: "No .bin: the machine starts at the disc's boot entry",
                            selected: bootSource == .disc,
                            accessory: nil,
                            action: { bootSource = .disc },
                            accessoryAction: {}
                        )
                    }
                }
                .cardSurface()

                if let info = discInfo, info.bootable, discBootable, info.architectureHint == .pc {
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.system(size: 12))
                            .foregroundStyle(.orange)
                        Text("This looks like \(info.preferredBootEntry?.platform ?? "PC") media. iVM will still load the catalog's boot image and run it as RISC-V; x86 or ARM code will almost certainly stop, and a boot that prints nothing is stopped after 30 seconds.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 4)
                }
            }

            if mode == .emulate {
                discSection
            }

            Text(footerText)
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 4)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var discSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionTitle(text: "Disc")

            VStack(alignment: .leading, spacing: 0) {
                bootRow(
                    title: discURL?.lastPathComponent ?? "Attach an ISO or .img",
                    detail: discURL == nil
                        ? "ISO 9660, El Torito and raw images · read-only at 0x1000_2000"
                        : (discInfo == nil ? "Reading the volume…" : "Attached read-only"),
                    selected: false,
                    accessory: discURL == nil ? nil : "Replace",
                    action: { pendingImport = .disc },
                    accessoryAction: { pendingImport = .disc }
                )

                if isReadingDisc {
                    Divider().padding(.leading, 16)
                    HStack(spacing: 10) {
                        ProgressView()
                        Text("Reading the boot catalog…")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer(minLength: 0)
                    }
                    .padding(14)
                } else if let info = discInfo {
                    Divider().padding(.leading, 16)
                    discInspection(info)
                }

                if discURL != nil {
                    Divider().padding(.leading, 16)

                    Button(role: .destructive) {
                        discURL = nil
                        discInfo = nil
                        discBootable = false
                        if bootSource == .disc { bootSource = .demo }
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: "minus.circle")
                                .font(.system(size: 15))
                            Text("Detach the disc")
                                .font(.system(size: 15, weight: .medium, design: .rounded))
                            Spacer(minLength: 0)
                        }
                        .padding(14)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .cardSurface()
        }
    }

    private func discInspection(_ info: DiscInfo) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(info.volumeLabel)
                    .font(.system(size: 15, weight: .semibold, design: .rounded))
                    .lineLimit(1)
                Spacer(minLength: 0)
                Text("\(info.format.rawValue.uppercased()) · \(byteText(info.sectorCount * info.sectorSize))")
                    .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                    .foregroundStyle(.tertiary)
            }

            HStack(spacing: 6) {
                Image(systemName: "doc.on.doc")
                    .font(.system(size: 10))
                Text("\(info.files.count) file\(info.files.count == 1 ? "" : "s") read")
                if let boot = info.preferredBootEntry {
                    Text("· El Torito \(boot.platform) · \(byteText(info.bootImageBytes ?? 0))")
                }
            }
            .font(.system(size: 11, weight: .medium, design: .monospaced))
            .foregroundStyle(.secondary)

            if let example = info.files.first(where: { $0.path.lowercased().contains("isolinux") || $0.path.lowercased().contains("grub") || $0.path.lowercased().contains("efi/boot") }) {
                Text(example.path)
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
            }

            HStack(alignment: .top, spacing: 7) {
                Image(systemName: info.architectureHint == .pc ? "exclamationmark.triangle.fill" : "info.circle")
                    .font(.system(size: 11))
                    .foregroundStyle(info.architectureHint == .pc ? Color.orange : Color.secondary)
                Text(info.bootNote)
                    .font(.caption)
                    .foregroundStyle(info.architectureHint == .pc ? Color.orange : Color.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.top, 2)
        }
        .padding(14)
    }

    private var footerText: String {
        switch mode {
        case .simulate:
            return "Simulate needs a program, not firmware. The app answers write and exit directly — no kernel, no bootloader."
        case .emulate:
            switch bootSource {
            case .demo:
                if let info = discInfo, info.architectureHint == .pc, discBootable {
                    return "The bundled firmware boots. This disc looks like PC/EFI media; choose its El Torito entry to try the image as RISC-V."
                }
                if let info = discInfo, info.bootable, !discBootable {
                    return "The bundled firmware boots. This disc's boot entry points past the end of the file, or its ELF is truncated, so the image cannot be loaded."
                }
                if discURL != nil, !discBootable {
                    return "The bundled firmware boots. This disc has no El Torito boot catalog, so it is readable but cannot boot."
                }
                return "The bundled firmware boots. A disc, if attached, is readable by the guest."
            case .image:
                return "Your .bin or ELF is loaded at 0x8000_0000 with the stack at the top of RAM. ELF segments are flattened; PIE and other architectures are refused."
            case .disc:
                return "No .bin: the disc's El Torito image is loaded at 0x8000_0000 and run, and an ELF image is flattened first. A disc built for RV32IMA boots; x86 or ARM code stops, and a silent boot is stopped after 30 seconds."
            }
        case .virtualise, .teleoperate:
            return mode.unavailableReason ?? ""
        }
    }

    private func bootRow(
        title: String,
        detail: String,
        selected: Bool,
        accessory: String?,
        action: @escaping () -> Void,
        accessoryAction: @escaping () -> Void
    ) -> some View {
        HStack(spacing: 8) {
            Button(action: action) {
                HStack(spacing: 12) {
                    Image(systemName: selected ? "largecircle.fill.circle" : "circle")
                        .font(.system(size: 18))
                        .foregroundStyle(selected ? Theme.mintDeep : Color.secondary.opacity(0.5))

                    VStack(alignment: .leading, spacing: 2) {
                        Text(title)
                            .font(.system(size: 15, weight: .medium, design: .rounded))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        Text(detail)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }

                    Spacer(minLength: 0)
                }
                .padding(.vertical, 14)
                .padding(.leading, 14)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if let accessory = accessory {
                Button(accessory, action: accessoryAction)
                    .font(.system(size: 12.5, weight: .semibold, design: .rounded))
                    .padding(.trailing, 14)
            }
        }
    }

    // MARK: - Input

    private func readInitialFileIfNeeded() {
        guard !didReadInitialFile, let url = initialFile else { return }
        didReadInitialFile = true
        if ["iso", "img"].contains(url.pathExtension.lowercased()) {
            attachDisc(url)
        } else {
            importedURL = url
            bootSource = .image
            if name.trimmingCharacters(in: .whitespaces).isEmpty {
                name = url.deletingPathExtension().lastPathComponent
            }
        }
    }

    private func attachDisc(_ url: URL) {
        discURL = url
        discInfo = nil
        discBootable = false
        isReadingDisc = true
        if name.trimmingCharacters(in: .whitespaces).isEmpty {
            name = url.deletingPathExtension().lastPathComponent
        }

        Task {
            let info = await Task.detached(priority: .userInitiated) {
                DiscImage.probe(url: url)
            }.value
            isReadingDisc = false
            discInfo = info
            discBootable = info?.canBootEngine == true
            if let info = info, name.trimmingCharacters(in: .whitespaces).isEmpty || name == url.deletingPathExtension().lastPathComponent {
                if info.volumeLabel != "Untitled disc" { name = info.volumeLabel }
            }
            if info == nil {
                errorMessage = "That file could not be read as a disc image."
            }
            if bootSource != .image {
                // Every bootable disc is selected. PC-looking media is
                // attempted with a warning rather than silently replaced by
                // the demo firmware — the sheet has no way to know that a
                // flat image is not RISC-V.
                bootSource = discBootable ? .disc : .demo
            }
        }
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

    // MARK: - Actions

    private var canCreate: Bool {
        guard mode.isSupported else { return false }
        if mode == .simulate { return importedURL != nil }
        switch bootSource {
        case .demo:
            return true
        case .image:
            return importedURL != nil
        case .disc:
            return discURL != nil && discBootable
        }
    }

    private func create() {
        guard canCreate else { return }
        isSaving = true

        var spec = MachineSpec()
        spec.architecture = .riscv32
        spec.memoryMB = memoryMB
        spec.speed = speed
        spec.mode = mode
        spec.bootSource = mode == .simulate ? .image : bootSource
        spec.usesDemoFirmware = spec.bootSource == .demo

        let machine = library.create(name: name, spec: spec)
        let bootURL = importedURL
        let discURL = self.discURL
        let bootSource = spec.bootSource

        Task {
            do {
                try await Task.detached(priority: .userInitiated) {
                    if let bootURL = bootURL, bootSource != .disc {
                        try library.installBootImage(from: bootURL, for: machine)
                    }
                    if let discURL = discURL {
                        try library.installDisc(from: discURL, for: machine)
                    }
                }.value
                dismiss()
            } catch {
                library.delete(machine)
                errorMessage = error.localizedDescription
                isSaving = false
            }
        }
    }
}
