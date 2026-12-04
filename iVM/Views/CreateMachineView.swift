import SwiftUI
import UniformTypeIdentifiers

struct CreateMachineView: View {
    @EnvironmentObject private var library: VMLibrary
    @Environment(\.dismiss) private var dismiss

    @State private var name = ""
    @State private var memoryMB = 64
    @State private var usesDemo = true
    @State private var importedURL: URL?
    @State private var showingImporter = false
    @State private var errorMessage: String?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 18) {
                    nameSection
                    engineSection
                    memorySection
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
                        .disabled(memoryMB < MachineSpec.memoryRange.lowerBound)
                }
            }
            .fileImporter(
                isPresented: $showingImporter,
                allowedContentTypes: [.data],
                allowsMultipleSelection: false
            ) { result in
                switch result {
                case .success(let urls):
                    if let url = urls.first {
                        importedURL = url
                        usesDemo = false
                    }
                case .failure(let error):
                    errorMessage = error.localizedDescription
                }
            }
        }
    }

    // MARK: - Sections

    private var nameSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionTitle(text: "Name")
            TextField("Alpine sandbox", text: $name)
                .font(.system(size: 17, weight: .medium, design: .rounded))
                .textInputAutocapitalization(.words)
                .submitLabel(.done)
                .padding(.horizontal, 16)
                .padding(.vertical, 15)
                .background(Theme.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
    }

    private var engineSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionTitle(text: "Engine")
            VStack(spacing: 0) {
                HStack(spacing: 14) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(Theme.mint.opacity(0.16))
                        Image(systemName: "cpu")
                            .font(.system(size: 17, weight: .medium))
                            .foregroundStyle(Theme.mintDeep)
                    }
                    .frame(width: 40, height: 40)

                    VStack(alignment: .leading, spacing: 2) {
                        Text(Architecture.riscv32.title)
                            .font(.system(size: 16, weight: .semibold, design: .rounded))
                        Text(Architecture.riscv32.detail)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    Spacer()

                    Text("built in")
                        .font(.system(size: 10, weight: .semibold, design: .monospaced))
                        .foregroundStyle(Theme.mintDeep)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(Theme.mint.opacity(0.18), in: Capsule())
                }
                .padding(14)

                Divider().padding(.leading, 66)

                HStack(spacing: 8) {
                    Text("ARM64 · x86-64")
                        .font(.system(size: 12, weight: .medium, design: .monospaced))
                    Text("need the QEMU engine, which is not bundled")
                        .font(.caption)
                }
                .foregroundStyle(.tertiary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(14)
            }
            .cardSurface()
        }
    }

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

    private var bootSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionTitle(text: "Boot image")
            VStack(spacing: 0) {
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

                bootRow(
                    title: importedURL?.lastPathComponent ?? "Import a .bin image",
                    detail: importedURL?.lastPathComponent == nil
                        ? "Any RV32I binary, loaded at 0x8000_0000"
                        : "Copied into this machine's folder",
                    selected: !usesDemo || importedURL != nil,
                    action: { showingImporter = true }
                )
            }
            .cardSurface()

            Text("The built-in engine executes RISC-V machine code directly. Linux and Windows guests need a QEMU-backed engine, which is the next thing on the roadmap.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 4)
                .fixedSize(horizontal: false, vertical: true)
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

    private func create() {
        var spec = MachineSpec()
        spec.architecture = .riscv32
        spec.memoryMB = memoryMB
        spec.usesDemoFirmware = usesDemo

        let machine = library.create(name: name, spec: spec)

        if let url = importedURL {
            do {
                try library.installBootImage(from: url, for: machine)
            } catch {
                errorMessage = error.localizedDescription
                return
            }
        }

        dismiss()
    }
}
