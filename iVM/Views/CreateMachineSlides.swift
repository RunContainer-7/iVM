import SwiftUI

// MARK: - Shared pieces

/// A warning or an explanation that has to be read, not skimmed.
struct InlineNote: View {
    let text: String
    var tint: Color = .secondary
    var symbol = "info.circle"

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(tint)
                .padding(.top, 1)
            Text(text)
                .font(.caption)
                .foregroundStyle(tint == .secondary ? Color.secondary : tint)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(13)
        .background(
            (tint == .secondary ? Theme.card : tint.opacity(0.10)),
            in: RoundedRectangle(cornerRadius: 14, style: .continuous)
        )
    }
}

/// A big choice with an icon, a title and a sentence: used by the mode page
/// and the system page, which are the two pages that decide everything else.
struct ChoiceCard: View {
    let symbol: String
    let title: String
    let detail: String
    var badge: String? = nil
    var badgeTint: Color = Theme.mintDeep
    let selected: Bool
    var enabled: Bool = true
    var disabledReason: String? = nil
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(alignment: .top, spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 13, style: .continuous)
                        .fill(selected ? Theme.mintDeep.opacity(0.14) : Theme.field)
                    Image(systemName: symbol)
                        .font(.system(size: 18, weight: .medium))
                        .foregroundStyle(selected ? Theme.mintDeep : Color.secondary)
                }
                .frame(width: 42, height: 42)

                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 7) {
                        Text(title)
                            .font(.system(size: 15.5, weight: .semibold, design: .rounded))
                            .foregroundStyle(enabled ? .primary : .secondary)
                        if let badge = badge {
                            Text(badge)
                                .font(.system(size: 9, weight: .semibold, design: .monospaced))
                                .foregroundStyle(badgeTint)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 3)
                                .background(badgeTint.opacity(0.12), in: Capsule())
                        }
                    }

                    Text(enabled ? detail : (disabledReason ?? detail))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .multilineTextAlignment(.leading)
                }

                Spacer(minLength: 4)

                Image(systemName: selected ? "checkmark.circle.fill" : (enabled ? "circle" : "lock.circle"))
                    .font(.system(size: 18))
                    .foregroundStyle(selected ? Theme.mintDeep : Color.secondary.opacity(enabled ? 0.45 : 0.3))
                    .padding(.top, 1)
            }
            .padding(14)
            .background(
                selected ? Theme.mintDeep.opacity(0.05) : Color.clear,
                in: RoundedRectangle(cornerRadius: Theme.radius, style: .continuous)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.68)
        .cardSurface()
        .accessibilityLabel(title)
        .accessibilityHint(enabled ? detail : (disabledReason ?? detail))
        .accessibilityAddTraits(selected ? .isSelected : AccessibilityTraits())
    }
}

/// A selectable row inside a card, for media and settings choices.
struct SelectRow: View {
    let title: String
    let detail: String
    let selected: Bool
    var accessory: String? = nil
    var symbol: String? = nil
    let action: () -> Void
    var accessoryAction: (() -> Void)? = nil

    var body: some View {
        HStack(spacing: 8) {
            Button(action: action) {
                HStack(spacing: 12) {
                    if let symbol = symbol {
                        Image(systemName: symbol)
                            .font(.system(size: 15, weight: .medium))
                            .foregroundStyle(selected ? Theme.mintDeep : .secondary)
                            .frame(width: 22)
                    }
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
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    Spacer(minLength: 0)
                }
                .padding(.vertical, 13)
                .padding(.leading, 14)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if let accessory = accessory, let accessoryAction = accessoryAction {
                Button(accessory, action: accessoryAction)
                    .font(.system(size: 12.5, weight: .semibold, design: .rounded))
                    .padding(.trailing, 14)
            }
        }
    }
}

// MARK: - 1. Mode

struct ModeSlide: View {
    @Binding var draft: CreateDraft

    /// The order the user asked for. Virtualise stays first because it is the
    /// honest answer to "why can't this be fast?", and it is disabled.
    private let order: [MachineMode] = [.virtualise, .emulate, .simulate, .teleoperate]

    var body: some View {
        VStack(spacing: 10) {
            ForEach(order) { mode in
                ChoiceCard(
                    symbol: mode.symbol,
                    title: mode.title,
                    detail: mode.detail,
                    badge: mode.badge,
                    badgeTint: tint(for: mode),
                    selected: draft.mode == mode,
                    enabled: mode.isSupported,
                    disabledReason: mode.unavailableReason,
                    action: { draft.chooseMode(mode) }
                )
            }

            InlineNote(
                text: "Emulate runs RISC-V code on iVM's own engine or x86-64 PC installers on QEMU. Simulate runs RISC-V only. ARM64 still needs an engine.",
                symbol: "exclamationmark.triangle"
            )

            InlineNote(
                text: "A machine keeps its mode. Virtualise is listed with its reason instead of being hidden: iOS has no hypervisor API, so no entitlement can make it work.",
                symbol: "lock.shield"
            )
        }
    }

    private func tint(for mode: MachineMode) -> Color {
        switch mode {
        case .emulate: return Theme.mintDeep
        case .simulate: return .blue
        case .virtualise: return .secondary
        case .teleoperate: return .orange
        }
    }
}

// MARK: - 2. System

struct SystemSlide: View {
    @Binding var draft: CreateDraft

    var body: some View {
        VStack(spacing: 10) {
            if draft.mode == .emulate {
                SectionTitle(text: "Architecture")
                ChoiceCard(
                    symbol: "cpu",
                    title: "RISC-V 32 (RV32IMA)",
                    detail: "iVM's own engine: 32–512 MB, your own code and discs built for RV32.",
                    selected: draft.architecture == .riscv32,
                    action: { draft.chooseArchitecture(.riscv32) }
                )
                ChoiceCard(
                    symbol: "pc",
                    title: "x86-64 (QEMU)",
                    detail: "QEMU's TCI interpreter: install Windows or desktop Linux from an ISO onto a writable disk.",
                    selected: draft.architecture == .x86_64,
                    action: { draft.chooseArchitecture(.x86_64) }
                )
                ChoiceCard(
                    symbol: "applelogo",
                    title: "ARM64",
                    detail: "Needs an ARM64 engine",
                    selected: false,
                    enabled: false,
                    disabledReason: "No ARM64 engine is bundled yet.",
                    action: {}
                )
                SectionTitle(text: "System")
            }

            ForEach(CreatePath.allCases) { path in
                let x86BlocksProgram = draft.isX86Installer && path == .customProgram
                let enabled = (path != .existingOS || draft.mode != .simulate) && !x86BlocksProgram
                ChoiceCard(
                    symbol: path.symbol,
                    title: path.title,
                    detail: path.detail,
                    selected: draft.path == path,
                    enabled: enabled,
                    disabledReason: x86BlocksProgram
                        ? "x86-64 machines boot a PC installer ISO in this release."
                        : "Simulate runs one program. There is no machine to install an OS into.",
                    action: { draft.choosePath(path) }
                )
            }

            InlineNote(
                text: systemNote,
                symbol: "questionmark.circle"
            )
        }
    }

    private var systemNote: String {
        if draft.isX86Installer {
            return "The x86-64 machine boots your ISO under UEFI or SeaBIOS in QEMU, with a writable disk for the installed system. The RV32 firmware and boot images are not used."
        }
        if draft.mode == .simulate {
            return "Simulate has no firmware and no boot: your program starts at its first instruction, and write (64) and exit (93) become calls into the app."
        }
        return "An existing OS is booted from its own medium through El Torito. A custom OS is your RV32IMA code, loaded at 0x8000_0000."
    }
}

// MARK: - 3. Media

struct MediaSlide: View {
    @Binding var draft: CreateDraft
    let isReadingDisc: Bool
    let onPickDisc: () -> Void
    let onPickProgram: () -> Void

    var body: some View {
        VStack(spacing: 16) {
            if draft.mode == .simulate {
                programCard(showsFirmware: false)
            } else if draft.isX86Installer {
                x86ISOCard
                firmwareCard
                x86DiskCard
                InlineNote(
                    text: "QEMU boots the ISO under the chosen firmware and writes to the sparse disk. Both files stay in this machine's folder, and efivars.fd keeps UEFI boot entries.",
                    symbol: "opticaldisc"
                )
            } else if draft.path == .existingOS {
                discCard(boots: true)
            } else {
                programCard(showsFirmware: true)
                // A custom-program machine can keep a disc as its boot medium
                // (when the engine can load it) or as readable media for the
                // guest. The card says which one it is.
                discCard(boots: false)
            }
        }
    }

    // MARK: x86-64 installer media

    /// The x86-64 media page is deliberately its own set of cards: the RV32
    /// verdict refuses PC media, and on QEMU that same media is the point.
    private var x86ISOCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionTitle(text: "Installer ISO")

            VStack(alignment: .leading, spacing: 0) {
                SelectRow(
                    title: draft.discURL?.lastPathComponent ?? "Attach an ISO",
                    detail: x86ISODetail,
                    selected: false,
                    accessory: draft.discURL == nil ? "Choose" : "Replace",
                    symbol: "opticaldisc",
                    action: onPickDisc,
                    accessoryAction: onPickDisc
                )

                if isReadingDisc {
                    Divider().padding(.leading, 16)
                    HStack(spacing: 10) {
                        ProgressView()
                        Text("Reading the volume…")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer(minLength: 0)
                    }
                    .padding(14)
                } else if let info = draft.discInfo {
                    Divider().padding(.leading, 16)
                    x86ISOInspection(info)
                }

                if draft.discURL != nil {
                    Divider().padding(.leading, 16)
                    Button(role: .destructive) {
                        draft.detachDisc()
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

            if let info = draft.discInfo {
                InlineNote(
                    text: x86MediaNote(info),
                    tint: info.bootable ? Theme.mintDeep : .orange,
                    symbol: info.bootable ? "checkmark.seal" : "exclamationmark.triangle.fill"
                )
            }
        }
    }

    private var x86ISODetail: String {
        guard draft.discURL != nil else {
            return "Read-only CD-ROM · .iso, up to 4 GB · Windows and desktop Linux ISOs welcome"
        }
        if isReadingDisc { return "Reading the volume…" }
        guard let info = draft.discInfo else {
            return "This file could not be read as a disc image."
        }
        if !info.bootable { return "Read-only · no El Torito boot catalog" }
        return "Read-only, bootable · \(info.guestMedia.title)"
    }

    private func x86ISOInspection(_ info: DiscInfo) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(info.volumeLabel)
                    .font(.system(size: 15, weight: .semibold, design: .rounded))
                    .lineLimit(1)
                Spacer(minLength: 0)
                Text("\(info.format.rawValue.uppercased()) · \(byteText(info.sectorCount * info.sectorSize))")
                    .font(.system(size: 10, weight: .medium, design: .monospaced))
                    .foregroundStyle(.tertiary)
            }

            HStack(spacing: 6) {
                Image(systemName: "doc.on.doc")
                    .font(.system(size: 10))
                Text("\(info.files.count) file\(info.files.count == 1 ? "" : "s") read")
                if let boot = info.preferredBootEntry {
                    Text("· \(boot.platform) El Torito · \(byteText(info.bootImageBytes ?? 0))")
                }
            }
            .font(.system(size: 10.5, weight: .medium, design: .monospaced))
            .foregroundStyle(.secondary)

            HStack(spacing: 6) {
                Text(info.guestMedia.title)
                    .font(.system(size: 10, weight: .semibold, design: .monospaced))
                    .foregroundStyle(Theme.mintDeep)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(Theme.mintDeep.opacity(0.12), in: Capsule())
                Spacer(minLength: 0)
            }
            .padding(.top, 1)
        }
        .padding(14)
    }

    private func x86MediaNote(_ info: DiscInfo) -> String {
        if !info.bootable {
            return "This ISO has no El Torito boot catalog. Some UEFI media boot from EFI files anyway, but most installers need one."
        }
        if info.bootArchitecture == .aarch64 {
            return "Its boot image is ARM64 code. This machine is x86-64, so it will not boot here — choose an x86-64 (amd64) ISO."
        }
        return "QEMU boots this ISO with \(draft.firmware.name) and a writable disk. TCI is slow, but the installer runs as on a PC, without a network adapter."
    }

    private var firmwareCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionTitle(text: "Firmware")
            VStack(spacing: 0) {
                ForEach(QEMUFirmware.allCases) { firmware in
                    SelectRow(
                        title: firmware.title,
                        detail: firmware.detail,
                        selected: draft.firmware == firmware,
                        symbol: firmware == .uefi ? "lock.shield" : "cpu",
                        action: { draft.firmware = firmware }
                    )
                    if firmware != QEMUFirmware.allCases.last {
                        Divider().padding(.leading, 16)
                    }
                }
            }
            .cardSurface()
        }
    }

    private var x86DiskCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionTitle(text: "Hard disk")
            VStack(spacing: 0) {
                ForEach(QEMUSpikeMedia.DiskSize.allCases) { size in
                    SelectRow(
                        title: "\(size.label) disk",
                        detail: "Sparse raw disk, writable · uses phone space only as the guest writes",
                        selected: draft.diskSize == size,
                        symbol: "externaldrive",
                        action: { draft.diskSize = size }
                    )
                    if size != QEMUSpikeMedia.DiskSize.allCases.last {
                        Divider().padding(.leading, 16)
                    }
                }
            }
            .cardSurface()
        }
    }

    private func discCard(boots: Bool) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionTitle(text: "Disc")

            VStack(alignment: .leading, spacing: 0) {
                SelectRow(
                    title: draft.discURL?.lastPathComponent ?? "Attach an ISO or .img",
                    detail: discDetail,
                    selected: false,
                    accessory: draft.discURL == nil ? "Choose" : "Replace",
                    symbol: "opticaldisc",
                    action: onPickDisc,
                    accessoryAction: onPickDisc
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
                } else if let info = draft.discInfo {
                    Divider().padding(.leading, 16)
                    discInspection(info, boots: boots)
                }

                if draft.discURL != nil {
                    Divider().padding(.leading, 16)
                    Button(role: .destructive) {
                        draft.detachDisc()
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

            if let info = draft.discInfo {
                if boots {
                    InlineNote(
                        text: info.compatibilityNote,
                        tint: verdictTint(info),
                        symbol: info.bootsOnThisEngine ? "info.circle" : "exclamationmark.triangle.fill"
                    )

                    if info.bootsOnThisEngine {
                        InlineNote(
                            text: "The machine will load \(info.preferredBootEntry?.platform ?? "this") El Torito image at 0x8000_0000 and run it as RISC-V.",
                            symbol: "arrow.down.to.line"
                        )
                    } else if info.canBootEngine {
                        InlineNote(
                            text: "The disc stays attached read-only, but this engine cannot boot its image, so the machine's Start button will be unavailable.",
                            symbol: "nosign"
                        )
                    }
                } else if info.bootsOnThisEngine {
                    InlineNote(
                        text: draft.bootSource == .disc
                            ? "This disc is the boot medium: its El Torito image loads at 0x8000_0000 and runs as RISC-V. The guest can also read its sectors."
                            : "This disc can boot here, but the medium above is selected. Choose “The attached disc” above to boot it instead.",
                        tint: draft.bootSource == .disc ? Theme.mintDeep : .secondary,
                        symbol: "opticaldisc"
                    )
                } else {
                    InlineNote(
                        text: "\(info.compatibilityNote) It stays attached read-only for the guest to read.",
                        tint: .orange,
                        symbol: "exclamationmark.triangle.fill"
                    )
                }
            }
        }
    }

    /// The row's second line, which must not keep saying "reading" after the
    /// read has failed.
    private var discDetail: String {
        guard draft.discURL != nil else {
            return "ISO 9660, El Torito and raw images — read-only for the guest"
        }
        if isReadingDisc { return "Reading the volume…" }
        guard let info = draft.discInfo else {
            return "This file could not be read as a disc image."
        }
        if !info.bootable { return "Read-only · no El Torito boot catalog" }
        if !info.canBootEngine { return "Read-only · its boot entry cannot be loaded" }
        return "Read-only, bootable · \(info.guestMedia.title)"
    }

    private func programCard(showsFirmware: Bool) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionTitle(text: showsFirmware ? "Boot medium" : "Program")

            VStack(spacing: 0) {
                if showsFirmware {
                    SelectRow(
                        title: "Bundled RV32IMA firmware",
                        detail: "Banner, then echo — proves fetch, decode, UART and keyboard",
                        selected: draft.bootSource == .demo,
                        symbol: "shippingbox",
                        action: { draft.bootSource = .demo }
                    )
                    Divider().padding(.leading, 16)
                    if let info = draft.discInfo, info.canBootEngine {
                        SelectRow(
                            title: "The attached disc",
                            detail: discBootDetail(info),
                            selected: draft.bootSource == .disc,
                            symbol: "opticaldisc",
                            action: { draft.bootSource = .disc }
                        )
                        Divider().padding(.leading, 16)
                    }
                }

                SelectRow(
                    title: draft.importedURL?.lastPathComponent ?? "Import a .bin or ELF",
                    detail: draft.importedURL == nil
                        ? (showsFirmware
                            ? "Your own code: flat .bin or ELF32 RISC-V at 0x8000_0000"
                            : "A RISC-V program using ecall; there is no machine to boot")
                        : "Copied into this machine's folder",
                    selected: draft.bootSource == .image,
                    accessory: draft.importedURL == nil ? nil : "Replace",
                    symbol: "chevron.left.forwardslash.chevron.right",
                    action: {
                        if draft.importedURL == nil {
                            onPickProgram()
                        } else {
                            draft.bootSource = .image
                        }
                    },
                    accessoryAction: onPickProgram
                )
            }
            .cardSurface()

            if showsFirmware {
                InlineNote(
                    text: "The firmware is the same image CI boots on a reference RV32 CPU on every push.",
                    symbol: "checkmark.seal"
                )
            }
        }
    }

    /// What booting the attached disc means, in the same verdict words the
    /// overview uses.
    private func discBootDetail(_ info: DiscInfo) -> String {
        if info.bootsOnThisEngine {
            let platform = info.preferredBootEntry?.platform ?? "El Torito"
            return "\(platform) boot image · loads at 0x8000_0000 and runs as RISC-V"
        }
        if let architecture = info.bootArchitecture, architecture != .flat {
            return "\(architecture.title) boot image · this engine cannot run it"
        }
        return "\(info.guestMedia.title) · this engine cannot boot this disc"
    }

    private func discInspection(_ info: DiscInfo, boots: Bool) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(info.volumeLabel)
                    .font(.system(size: 15, weight: .semibold, design: .rounded))
                    .lineLimit(1)
                Spacer(minLength: 0)
                Text("\(info.format.rawValue.uppercased()) · \(byteText(info.sectorCount * info.sectorSize))")
                    .font(.system(size: 10, weight: .medium, design: .monospaced))
                    .foregroundStyle(.tertiary)
            }

            HStack(spacing: 6) {
                Image(systemName: "doc.on.doc")
                    .font(.system(size: 10))
                Text("\(info.files.count) file\(info.files.count == 1 ? "" : "s") read")
                if let boot = info.preferredBootEntry {
                    Text("· \(boot.platform) El Torito · \(byteText(info.bootImageBytes ?? 0))")
                }
            }
            .font(.system(size: 10.5, weight: .medium, design: .monospaced))
            .foregroundStyle(.secondary)

            if let example = info.files.first(where: {
                $0.path.lowercased().contains("isolinux")
                    || $0.path.lowercased().contains("grub")
                    || $0.path.lowercased().contains("efi")
                    || $0.path.lowercased().contains("casper")
            }) {
                Text(example.path)
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
            }

            HStack(spacing: 6) {
                Text(info.guestMedia.title)
                    .font(.system(size: 10, weight: .semibold, design: .monospaced))
                    .foregroundStyle(boots ? verdictTint(info) : Color.secondary)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background((boots ? verdictTint(info) : Color.secondary).opacity(0.12), in: Capsule())
                Spacer(minLength: 0)
            }
            .padding(.top, 1)
        }
        .padding(14)
    }

    private func verdictTint(_ info: DiscInfo) -> Color {
        if !info.canBootEngine { return .red }
        return info.bootsOnThisEngine ? Theme.mintDeep : .orange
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

// MARK: - 4. Hardware

struct HardwareSlide: View {
    @Binding var draft: CreateDraft
    @State private var diagnosis: JITSupport.Diagnosis?

    var body: some View {
        VStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .firstTextBaseline) {
                    Text("\(draft.memoryMB) MB")
                        .font(.system(size: 22, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                    Spacer()
                    Text(cpuLabel)
                        .font(.system(size: 11.5, weight: .medium, design: .monospaced))
                        .foregroundStyle(.secondary)
                }

                Slider(
                    value: Binding(
                        get: { Double(draft.memoryMB) },
                        set: { draft.memoryMB = Int($0) }
                    ),
                    in: Double(draft.memoryRange.lowerBound)...Double(draft.memoryRange.upperBound),
                    step: Double(draft.memoryStep)
                )
                .tint(Theme.mintDeep)

                if draft.isX86Installer {
                    Divider()
                    Text("QEMU engine")
                        .font(.system(size: 13, weight: .semibold, design: .rounded))
                    Text("TCI interpreter, one vCPU, no JIT and no network adapter. The guest gets QEMU's standard VGA screen with a PS/2 keyboard and mouse.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    Divider()
                    Text("Speed")
                        .font(.system(size: 13, weight: .semibold, design: .rounded))
                    Picker("Speed", selection: $draft.speed) {
                        ForEach(CPUSpeed.allCases) { option in
                            Text(option.title).tag(option)
                        }
                    }
                    .pickerStyle(.segmented)
                    Text(draft.speed.detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                if draft.mode == .simulate {
                    Text("Simulate runs one program: RAM is still the machine's memory area, but nothing is booted into it.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    Text(memoryCaption)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(16)
            .cardSurface()

            if !draft.isX86Installer {
                VStack(alignment: .leading, spacing: 12) {
                    Toggle(isOn: $draft.wantsJIT) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Use the ARM64 translator")
                                .font(.system(size: 15, weight: .semibold, design: .rounded))
                            Text("JIT when the kernel allows executable pages; interpreter otherwise")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .tint(Theme.mintDeep)

                    Divider()

                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: jitSymbol)
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(jitTint)
                            .padding(.top, 1)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(jitTitle)
                                .font(.system(size: 12.5, weight: .semibold, design: .rounded))
                            Text(jitDetail)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: 0)
                    }

                    Button("Check again") {
                        JITSupport.refresh()
                        diagnosis = JITSupport.lastDiagnosis
                    }
                    .font(.system(size: 13, weight: .semibold, design: .rounded))
                }
                .padding(16)
                .cardSurface()
            }
        }
        .onAppear {
            diagnosis = JITSupport.lastDiagnosis
        }
    }

    private var cpuLabel: String {
        if draft.mode == .simulate { return "no machine · RV32IMA" }
        if draft.isX86Installer { return "1 vCPU · x86-64" }
        return "1 vCPU · RV32IMA"
    }

    private var memoryCaption: String {
        if draft.isX86Installer {
            return "512 MB to 4 GB in 512 MB steps. This phone has \(MemoryBudget.deviceMemoryText); 2 GB is the default because Windows and desktop Linux installers expect it. iVM checks what iOS lets it allocate before QEMU starts and stops with a message when the machine does not fit."
        }
        return "RAM is allocated when the machine starts. This phone has \(MemoryBudget.deviceMemoryText); iVM checks what iOS lets it allocate before starting and stops with a message when the machine does not fit."
    }

    private var jitTitle: String {
        guard let diagnosis = diagnosis else { return "Not checked yet" }
        return diagnosis.isAvailable ? "Executable pages are allowed" : "Interpreter only on this install"
    }

    private var jitDetail: String {
        if !draft.wantsJIT {
            return "The translator is off for this machine. The interpreter runs everything, at interpreter speed."
        }
        guard let diagnosis = diagnosis else {
            return "iVM asks the kernel at launch; the answer decides whether RISC-V blocks become ARM64."
        }
        return diagnosis.sentence
    }

    private var jitSymbol: String {
        guard let diagnosis = diagnosis else { return "questionmark.circle" }
        return diagnosis.isAvailable ? "bolt.fill" : "cpu"
    }

    private var jitTint: Color {
        guard let diagnosis = diagnosis else { return .secondary }
        return diagnosis.isAvailable ? Theme.mintDeep : .secondary
    }
}

// MARK: - 5. Review

struct ReviewSlide: View {
    @Binding var draft: CreateDraft

    var body: some View {
        VStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 8) {
                SectionTitle(text: "Name")
                TextField(namePlaceholder, text: $draft.name)
                    .font(.system(size: 17, weight: .medium, design: .rounded))
                    .textInputAutocapitalization(.words)
                    .submitLabel(.done)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 15)
                    .background(Theme.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            }

            VStack(alignment: .leading, spacing: 10) {
                SectionTitle(text: "Summary")
                VStack(spacing: 0) {
                    ForEach(draft.summaryRows.indices, id: \.self) { index in
                        if index > 0 {
                            Divider().padding(.leading, 14)
                        }
                        HStack(alignment: .top, spacing: 12) {
                            Text(draft.summaryRows[index].label)
                                .font(.system(size: 13, weight: .medium, design: .rounded))
                                .foregroundStyle(.secondary)
                                .frame(width: 74, alignment: .leading)
                            Text(draft.summaryRows[index].value)
                                .font(.system(size: 13, weight: .medium, design: .rounded))
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 11)
                    }
                }
                .cardSurface()
            }

            ForEach(draft.warnings, id: \.self) { warning in
                InlineNote(text: warning, tint: .orange, symbol: "exclamationmark.triangle.fill")
            }

            if draft.mode == .teleoperate {
                InlineNote(
                    text: draft.remotePassword.isEmpty
                        ? "No password was entered. A server without authentication connects immediately; one with VNC authentication will refuse."
                        : "The password is stored in the iOS Keychain for this machine, not in the library file.",
                    symbol: draft.remotePassword.isEmpty ? "key" : "lock.fill"
                )
            }

            if draft.mode.runsLocally {
                InlineNote(
                    text: draft.isX86Installer
                        ? "iVM boots this machine with QEMU's x86-64 TCI interpreter. The screen is QEMU's VGA output, shown in the console. QEMU can start only once per app launch, and the guest has no network adapter."
                        : "iVM boots this machine with its own RV32IMA CPU. A medium whose code is not RISC-V can be read, but it cannot execute here — the app will say so instead of pretending.",
                    symbol: draft.isX86Installer ? "pc" : "cpu"
                )
            }
        }
    }

    private var namePlaceholder: String {
        switch draft.mode {
        case .teleoperate: return "Remote desktop"
        case .simulate: return "banner printer"
        case .emulate, .virtualise: return "Alpine sandbox"
        }
    }
}

// MARK: - Teleoperate 2. Host

struct RemoteHostSlide: View {
    @Binding var draft: CreateDraft

    var body: some View {
        VStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 12) {
                Text("Address")
                    .font(.system(size: 13, weight: .semibold, design: .rounded))

                TextField("mac-mini.local", text: $draft.remote.host)
                    .font(.system(size: 17, weight: .medium, design: .monospaced))
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.URL)
                    .submitLabel(.next)
                    .onSubmit { draft.normalizeRemote() }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 13)
                    .background(Theme.field, in: RoundedRectangle(cornerRadius: 12, style: .continuous))

                HStack {
                    Text("Port")
                        .font(.system(size: 14, weight: .medium, design: .rounded))
                    Spacer()
                    TextField("5900", value: $draft.remote.port, format: .number.grouping(.never))
                        .font(.system(size: 15, weight: .medium, design: .monospaced))
                        .keyboardType(.numberPad)
                        .multilineTextAlignment(.trailing)
                        .frame(width: 88)
                }

                if !draft.remote.isValid, !draft.remote.host.isEmpty {
                    Text(draft.remote.validationMessage ?? "")
                        .font(.caption)
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Text("VNC answers on 5900. You can paste “host:port”; iVM splits it.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(16)
            .cardSurface()

            InlineNote(
                text: "On macOS: System Settings ▸ General ▸ Sharing ▸ Screen Sharing, then Computer Settings and turn on “VNC viewers may control screen with password”. iVM speaks that, not Apple Remote Management. On Windows or Linux, run TightVNC, RealVNC, TigerVNC or x11vnc. The two computers must be able to reach each other.",
                symbol: "display"
            )
        }
    }
}

// MARK: - Teleoperate 3. Access

struct RemoteAccessSlide: View {
    @Binding var draft: CreateDraft
    @ObservedObject var probe: RemoteProbe

    var body: some View {
        VStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 12) {
                Text("Password")
                    .font(.system(size: 13, weight: .semibold, design: .rounded))

                SecureField("VNC password (optional)", text: $draft.remotePassword)
                    .font(.system(size: 16, weight: .medium, design: .monospaced))
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .padding(.horizontal, 14)
                    .padding(.vertical, 13)
                    .background(Theme.field, in: RoundedRectangle(cornerRadius: 12, style: .continuous))

                Text("Kept in the iOS Keychain for this machine. Left empty for a server that needs no password.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                Divider()

                Toggle(isOn: $draft.remote.viewOnly) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("View only")
                            .font(.system(size: 15, weight: .semibold, design: .rounded))
                        Text("Show the screen, forward nothing")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .tint(Theme.mintDeep)
            }
            .padding(16)
            .cardSurface()

            VStack(alignment: .leading, spacing: 12) {
                Button {
                    draft.normalizeRemote()
                    probe.start(RemoteTarget(configuration: draft.remote, password: draft.remotePassword))
                } label: {
                    HStack(spacing: 8) {
                        if probe.isRunning {
                            ProgressView()
                                .controlSize(.small)
                        } else {
                            Image(systemName: "antenna.radiowaves.left.and.right")
                                .font(.system(size: 13, weight: .semibold))
                        }
                        Text(probe.isRunning ? "Testing…" : "Test connection")
                            .font(.system(size: 14, weight: .semibold, design: .rounded))
                        Spacer(minLength: 0)
                    }
                    .padding(.vertical, 12)
                    .padding(.horizontal, 14)
                    .background(Theme.field, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
                .buttonStyle(.plain)
                .disabled(!draft.remote.isValid || probe.isRunning)

                if let result = probe.result {
                    Label(result, systemImage: "checkmark.circle.fill")
                        .font(.system(size: 12.5, weight: .medium, design: .rounded))
                        .foregroundStyle(Theme.mintDeep)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let failure = probe.failure {
                    Label(failure, systemImage: "exclamationmark.triangle.fill")
                        .font(.system(size: 12.5, weight: .medium, design: .rounded))
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(16)
            .cardSurface()

            InlineNote(
                text: "iVM is an RFB (VNC) client: versions 3.3, 3.7 and 3.8; None and VNC authentication; Raw, CopyRect, RRE and Hextile encodings. A server that insists on TLS, VeNCrypt or Apple Remote Management authentication needs that turned off.",
                symbol: "network"
            )
        }
    }
}

// MARK: - Teleoperate 4. Display

struct RemoteDisplaySlide: View {
    @Binding var draft: CreateDraft

    var body: some View {
        VStack(spacing: 16) {
            VStack(spacing: 0) {
                ForEach(RemoteScaling.allCases) { option in
                    SelectRow(
                        title: option.title,
                        detail: option.detail,
                        selected: draft.remote.scaling == option,
                        symbol: option == .fit ? "rectangle.arrowtriangle.2.inward" : "rectangle.expand.vertical",
                        action: { draft.remote.scaling = option }
                    )
                    if option != RemoteScaling.allCases.last {
                        Divider().padding(.leading, 16)
                    }
                }
            }
            .cardSurface()

            InlineNote(
                text: "iVM asks the server for its own resolution and never resizes it. Fit scales that picture down to the phone; Actual size draws it 1:1 and pans with two fingers.",
                symbol: "arrow.up.left.and.arrow.down.right"
            )

            InlineNote(
                text: "Tap to click, drag to drag, long-press for a right click, two-finger drag to scroll. The key bar sends escape, tab, arrows and modifiers; the iOS keyboard types into the remote machine.",
                symbol: "hand.point.up.left"
            )
        }
    }
}
