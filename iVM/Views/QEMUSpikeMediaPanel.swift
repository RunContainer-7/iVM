import SwiftUI
import UniformTypeIdentifiers

/// The Boot media screen of the x86 engine test: one installer ISO and one
/// writable raw disk, chosen before QEMU starts. QEMU reads its drives once
/// when `qemu_init` runs, so this panel is only shown before the engine starts.
struct QEMUSpikeMediaPanel: View {
    @ObservedObject var media: QEMUSpikeMedia
    @State private var showISOPicker = false
    @State private var diskSize: QEMUSpikeMedia.DiskSize = .gb2
    @State private var confirmNewDisk = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text("BOOT MEDIA")
                    .font(.system(size: 9, weight: .bold, design: .monospaced))
                    .tracking(1.2)
                    .foregroundStyle(Theme.consoleDim)

                VStack(spacing: 0) {
                    isoRow
                    Divider().overlay(Color.white.opacity(0.08)).padding(.leading, 46)
                    diskRow
                }
                .mediaCard()

                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 6) {
                        Text("FIRMWARE")
                            .font(.system(size: 9, weight: .bold, design: .monospaced))
                            .tracking(1.1)
                            .foregroundStyle(Theme.consoleDim)
                        ForEach(QEMUFirmware.allCases) { firmware in
                            MediaChip(title: firmware.title, selected: media.firmware == firmware) {
                                media.errorMessage = nil
                                media.firmware = firmware
                            }
                        }
                        Spacer(minLength: 4)
                    }
                    Text(media.firmware.detail)
                        .font(.system(size: 10.5, weight: .regular, design: .rounded))
                        .foregroundStyle(Theme.consoleDim)
                        .fixedSize(horizontal: false, vertical: true)
                    if media.firmware == .uefi {
                        Text(media.hasVarsStore
                            ? "efivars.fd keeps UEFI boot entries. Erasing or removing the disk resets it."
                            : "efivars.fd is copied from the bundled edk2 template before Start.")
                            .font(.system(size: 10, weight: .regular, design: .monospaced))
                            .foregroundStyle(Theme.consoleDim)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .mediaCard()

                if let error = media.errorMessage {
                    HStack(alignment: .top, spacing: 7) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(Color.orange)
                            .padding(.top, 1)
                        Text(error)
                            .font(.system(size: 11.5, design: .rounded))
                            .foregroundStyle(Theme.consoleText.opacity(0.9))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text(bootNote)
                    Text("Media and firmware stay fixed once the engine starts.")
                    Text(storageLine)
                }
                .font(.system(size: 10.5, weight: .regular, design: .rounded))
                .foregroundStyle(Theme.consoleDim)
                .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 14)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(Color.black.opacity(0.18))
        .sheet(isPresented: $showISOPicker) {
            DocumentPicker(
                contentTypes: [.data],
                onPick: { url in
                    showISOPicker = false
                    Task { await media.importISO(from: url) }
                },
                onCancel: { showISOPicker = false }
            )
            .ignoresSafeArea()
        }
    }

    // MARK: - Installer ISO

    private var isoRow: some View {
        HStack(alignment: .center, spacing: 11) {
            Image(systemName: "opticaldisc")
                .font(.system(size: 17, weight: .light))
                .foregroundStyle(media.hasISO ? Theme.mint : Theme.consoleDim)
                .frame(width: 24)
            VStack(alignment: .leading, spacing: 2) {
                Text(media.hasISO ? media.isoDisplayName : "Installer ISO")
                    .font(.system(size: 13.5, weight: .semibold, design: .rounded))
                    .foregroundStyle(Theme.consoleText)
                    .lineLimit(1)
                Text(isoDetail)
                    .font(.system(size: 10.5, weight: .regular, design: .monospaced))
                    .foregroundStyle(Theme.consoleDim)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 6)
            if media.isBusy {
                ProgressView()
                    .controlSize(.small)
            } else {
                Button(media.hasISO ? "Replace" : "Choose") {
                    showISOPicker = true
                }
                .buttonStyle(MediaButtonStyle())
                if media.hasISO {
                    Button("Remove") { media.removeISO() }
                        .buttonStyle(MediaButtonStyle(destructive: true))
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 11)
    }

    private var isoDetail: String {
        if media.isBusy { return "Copying into the app…" }
        guard media.hasISO else { return "Read-only CD-ROM · .iso, up to 4 GB" }
        return "\(QEMUSpikeMedia.byteText(media.isoBytes)) · read-only CD-ROM"
    }

    // MARK: - Virtual disk

    private var diskRow: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .center, spacing: 11) {
                Image(systemName: "externaldrive")
                    .font(.system(size: 17, weight: .light))
                    .foregroundStyle(media.hasDisk ? Theme.mint : Theme.consoleDim)
                    .frame(width: 24)
                VStack(alignment: .leading, spacing: 2) {
                    Text(media.hasDisk ? "Virtual disk · \(QEMUSpikeMedia.byteText(media.diskBytes))" : "Virtual disk")
                        .font(.system(size: 13.5, weight: .semibold, design: .rounded))
                        .foregroundStyle(Theme.consoleText)
                        .lineLimit(1)
                    Text(media.hasDisk ? "Writable raw disk · grows as the guest writes" : "Writable · space is used only as the guest writes")
                        .font(.system(size: 10.5, weight: .regular, design: .monospaced))
                        .foregroundStyle(Theme.consoleDim)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 6)
                if media.hasDisk {
                    Button("Remove") { media.removeDisk() }
                        .buttonStyle(MediaButtonStyle(destructive: true))
                }
            }
            .padding(.horizontal, 12)
            .padding(.top, 11)
            .padding(.bottom, 8)

            HStack(spacing: 6) {
                Text("SIZE")
                    .font(.system(size: 9, weight: .bold, design: .monospaced))
                    .tracking(1.1)
                    .foregroundStyle(Theme.consoleDim)
                ForEach(QEMUSpikeMedia.DiskSize.allCases) { size in
                    MediaChip(title: size.label, selected: diskSize == size) { diskSize = size }
                }
                Spacer(minLength: 4)
                Button(media.hasDisk ? "Erase & new" : "Create disk") {
                    if media.hasDisk {
                        confirmNewDisk = true
                    } else {
                        media.createDisk(size: diskSize)
                    }
                }
                .buttonStyle(MediaButtonStyle())
                .disabled(media.isBusy)
            }
            .padding(.horizontal, 12)
            .padding(.bottom, 11)
        }
        .confirmationDialog("Replace the virtual disk?", isPresented: $confirmNewDisk, titleVisibility: .visible) {
            Button("Erase \(QEMUSpikeMedia.byteText(media.diskBytes)) and create a \(diskSize.label) disk", role: .destructive) {
                media.createDisk(size: diskSize)
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("The installed system and its files on the disk are lost. UEFI boot entries in efivars.fd are reset too.")
        }
    }

    /// Where the boot comes from, in words that hold for the chosen firmware.
    /// OVMF ignores QEMU's legacy `-boot once=d` and keeps its own order in
    /// `efivars.fd`, so UEFI gets the Esc advice instead of a promise.
    private var bootNote: String {
        switch media.firmware {
        case .bios:
            return "QEMU boots the ISO first, then the disk. The installer writes to the disk as it runs."
        case .uefi:
            return "UEFI starts the disc on a blank disk. If an OS is already installed, press Esc in UEFI and pick the CD, or erase the disk. The installer writes to the disk as it runs."
        }
    }

    private var storageLine: String {
        guard let free = QEMUSpikeMedia.volumeCapacity(at: media.directory) else {
            return "Files live in Documents/qemu-spike, visible in the Files app."
        }
        return "Phone storage free: \(QEMUSpikeMedia.byteText(free)) · files live in Documents/qemu-spike, visible in the Files app."
    }
}

private extension QEMUFirmware {
    /// Picker title.
    var title: String {
        switch self {
        case .uefi: return "UEFI (EDK2)"
        case .bios: return "BIOS (SeaBIOS)"
        }
    }

    /// One line that helps pick the firmware for the attached ISO.
    var detail: String {
        switch self {
        case .uefi:
            return "For media that only boots under UEFI, such as Windows 10/11 and recent Linux ISOs. Edk2 runs from pflash; boot entries persist in efivars.fd."
        case .bios:
            return "For older media such as FreeDOS and Windows XP. SeaBIOS is enough for a BIOS-only installer."
        }
    }
}

private extension View {
    /// The dark card the Boot media sections sit on.
    func mediaCard() -> some View {
        background(Color.white.opacity(0.04), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.07), lineWidth: 1)
            )
    }
}

private struct MediaChip: View {
    let title: String
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 11, weight: .semibold, design: .rounded))
                .foregroundStyle(selected ? Color.black.opacity(0.85) : Theme.consoleText.opacity(0.9))
                .padding(.horizontal, 9)
                .padding(.vertical, 5)
                .background(
                    selected ? Theme.mint : Color.white.opacity(0.06),
                    in: RoundedRectangle(cornerRadius: 7, style: .continuous)
                )
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : AccessibilityTraits())
    }
}

private struct MediaButtonStyle: ButtonStyle {
    var destructive = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 11.5, weight: .semibold, design: .rounded))
            .foregroundStyle(destructive ? Color.orange.opacity(0.95) : Theme.mint)
            .padding(.horizontal, 9)
            .padding(.vertical, 6)
            .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .opacity(configuration.isPressed ? 0.65 : 1)
    }
}
