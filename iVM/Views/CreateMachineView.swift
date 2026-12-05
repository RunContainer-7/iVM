import SwiftUI
import UniformTypeIdentifiers

struct CreateMachineView: View {
    @EnvironmentObject private var library: VMLibrary
    @Environment(\.dismiss) private var dismiss

    private enum ImportKind: String, Identifiable {
        case boot
        case disc

        var id: String { rawValue }
    }

    @State private var name = ""
    @State private var memoryMB = 64
    @State private var mode: MachineMode = .emulate
    @State private var bootSource: BootSource = .demo
    @State private var importedURL: URL?
    @State private var discURL: URL?
    @State private var discBootable = false
    @State private var pendingImport: ImportKind?
    @State private var errorMessage: String?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 18) {
                    modeSection
                    nameSection

                    if mode == .simulate {
                        simulateSection
                    } else {
                        memorySection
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
                        .disabled(!canCreate)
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
                    case .disc:
                        // Parse at attach time, not at Start: a disc with no boot
                        // catalog must not be offered as a boot medium.
                        let parsed = try? DiscImage(url: url)
                        discURL = url
                        discBootable = parsed?.info.bootable == true
                        if importedURL == nil {
                            bootSource = discBootable ? .disc : .demo
                        }
                    case .none:
                        break
                    }
                case .failure(let error):
                    errorMessage = error.localizedDescription
                }
            }

        }
    }

    // MARK: - Mode

    private var modeSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionTitle(text: "Mode")

            VStack(spacing: 0) {
                ForEach(Array(MachineMode.allCases.indices), id: \.self) { index in
                    if index > 0 { Divider().padding(.leading, 56) }
                    modeRow(MachineMode.allCases[index])
                }
            }
            .cardSurface()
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

                    Text(enabled ? candidate.detail : (candidate.unavailableReason ?? candidate.detail))
                        .font(.caption)
                        .foregroundStyle(.secondary)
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

    // MARK: - Memory

    private var memorySection: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionTitle(text: "Memory")
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .firstTextBaseline) {
                    Text("\(memoryMB) MB")
                        .font(.system(size: 22, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                    Spacer()
                    Text("1 vCPU")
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
                            action: { bootSource = .demo }
                        )
                        Divider().padding(.leading, 16)
                    }

                    bootRow(
                        title: importedURL?.lastPathComponent ?? "Import a .bin image",
                        detail: importedURL == nil
                            ? (mode == .simulate ? "A RISC-V program using ecall" : "Any RV32IMA binary, loaded at 0x8000_0000")
                            : "Copied into this machine's folder",
                        selected: bootSource == .image,
                        action: { pendingImport = .boot }
                    )

                    if mode == .emulate, discURL != nil, discBootable {
                        Divider().padding(.leading, 16)

                        bootRow(
                            title: "The disc's El Torito image",
                            detail: "No .bin: the machine starts at the disc's boot entry",
                            selected: bootSource == .disc,
                            action: { bootSource = .disc }
                        )
                    }
                }
                .cardSurface()
            }

            if mode == .emulate {
                VStack(alignment: .leading, spacing: 8) {
                    SectionTitle(text: "Disc")

                    VStack(spacing: 0) {
                        bootRow(
                            title: discURL?.lastPathComponent ?? "Attach a .iso / .img",
                            detail: discURL == nil
                                ? "Read-only, readable at 0x1000_2000"
                                : "Copied into this machine's folder",
                            selected: false,
                            action: { pendingImport = .disc }
                        )

                        if discURL != nil {
                            Divider().padding(.leading, 16)

                            Button(role: .destructive) {
                                discURL = nil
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

            Text(footerText)
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 4)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var footerText: String {
        switch mode {
        case .simulate:
            return "Simulate needs a program, not firmware. The app answers write and exit directly — no kernel, no bootloader."
        case .emulate:
            switch bootSource {
            case .demo:
                if discURL != nil, !discBootable {
                    return "The bundled firmware boots. This disc has no El Torito boot catalog, so it is readable but cannot boot."
                }
                return "The bundled firmware boots. A disc, if attached, is readable by the guest."
            case .image:
                return "Your .bin is loaded at 0x8000_0000 with the stack at the top of RAM."
            case .disc:
                return "No .bin: the disc's El Torito image is loaded at 0x8000_0000 and run. A disc built for RV32IMA boots; an x86 or UEFI image runs as whatever those bytes decode to."
            }
        case .virtualise, .teleoperate:
            return mode.unavailableReason ?? ""
        }
    }

    private func bootRow(title: String, detail: String, selected: Bool, action: @escaping () -> Void) -> some View {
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
                        .lineLimit(1)
                }

                Spacer(minLength: 0)
            }
            .padding(14)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: - Actions

    private var canCreate: Bool {
        guard mode.isSupported else { return false }
        if mode == .simulate { return importedURL != nil }
        switch bootSource {
        case .demo: return true
        case .image: return importedURL != nil
                    case .disc:
                return discURL != nil && discBootable
            }
    }

    private func create() {
        var spec = MachineSpec()
        spec.architecture = .riscv32
        spec.memoryMB = memoryMB
        spec.mode = mode
        spec.bootSource = mode == .simulate ? .image : bootSource
        spec.usesDemoFirmware = spec.bootSource == .demo

        let machine = library.create(name: name, spec: spec)

        do {
            if let url = importedURL {
                try library.installBootImage(from: url, for: machine)
            }
            if let url = discURL {
                try library.installDisc(from: url, for: machine)
            }
        } catch {
            library.delete(machine)
            errorMessage = error.localizedDescription
            return
        }

        dismiss()
    }
}
