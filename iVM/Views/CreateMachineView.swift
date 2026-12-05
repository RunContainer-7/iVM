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
    @State private var usesDemo = true
    @State private var importedURL: URL?
    @State private var discURL: URL?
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
                        usesDemo = false
                    case .disc:
                        discURL = url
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
            if candidate == .simulate {
                usesDemo = false
                if importedURL == nil { discURL = nil }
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
        VStack(alignment: .leading, spacing: 8) {
            SectionTitle(text: mode == .simulate ? "Program" : "Boot media")

            VStack(spacing: 0) {
                if mode == .emulate {
                    bootRow(
                        title: "Demo firmware",
                        detail: "iVM's RV32I image: banner, then echo",
                        selected: usesDemo && importedURL == nil,
                        action: {
                            usesDemo = true
                            importedURL = nil
                        }
                    )
                    Divider().padding(.leading, 16)
                }

                bootRow(
                    title: importedURL?.lastPathComponent ?? "Import a .bin image",
                    detail: importedURL == nil
                        ? (mode == .simulate ? "A RISC-V program using ecall" : "Any RV32I binary, loaded at 0x8000_0000")
                        : "Copied into this machine's folder",
                    selected: importedURL != nil || (mode == .simulate && usesDemo == false),
                    action: { pendingImport = .boot }
                )

                if mode == .emulate {
                    Divider().padding(.leading, 16)

                    bootRow(
                        title: discURL?.lastPathComponent ?? "Attach a .iso / .img",
                        detail: discURL == nil
                            ? "Read-only disc, mounted at 0x1000_1000"
                            : "Copied into this machine's folder",
                        selected: discURL != nil,
                        action: { pendingImport = .disc }
                    )
                }
            }
            .cardSurface()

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
            return "A disc is attached read-only: the guest can read its sectors, but booting it needs an engine for that architecture. 0.2 executes RISC-V only."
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
        if !usesDemo && importedURL == nil && discURL == nil { return false }
        return true
    }

    private func create() {
        var spec = MachineSpec()
        spec.architecture = .riscv32
        spec.memoryMB = memoryMB
        spec.mode = mode
        spec.usesDemoFirmware = mode == .emulate && usesDemo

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
