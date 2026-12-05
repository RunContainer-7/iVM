import SwiftUI

/// Everything about one machine that can be changed without recreating it.
struct MachineSettingsView: View {
    @EnvironmentObject private var library: VMLibrary
    @Environment(\.dismiss) private var dismiss

    @ObservedObject var machine: VirtualMachine

    @State private var name: String
    @State private var memoryMB: Int
    @State private var speed: CPUSpeed
    @State private var showingDelete = false
    @State private var mediaNote: String?

    init(machine: VirtualMachine) {
        self.machine = machine
        _name = State(initialValue: machine.name)
        _memoryMB = State(initialValue: machine.spec.memoryMB)
        _speed = State(initialValue: machine.spec.speed)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 18) {
                    nameSection
                    hardwareSection
                    mediaSection
                    engineSection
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
                }
            }
            .confirmationDialog("Delete this machine?", isPresented: $showingDelete, titleVisibility: .visible) {
                Button("Delete", role: .destructive) {
                    library.delete(machine)
                    dismiss()
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Its folder, boot image and disc are removed too.")
            }
        }
    }

    private var nameSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionTitle(text: "Name")
            TextField("Machine name", text: $name)
                .font(.system(size: 17, weight: .medium, design: .rounded))
                .textInputAutocapitalization(.words)
                .submitLabel(.done)
                .padding(.horizontal, 16)
                .padding(.vertical, 15)
                .background(Theme.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
    }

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
                    in: Double(MachineSpec.memoryRange.lowerBound)...Double(MachineSpec.memoryRange.upperBound),
                    step: Double(MachineSpec.memoryStep)
                )
                .tint(Theme.mintDeep)

                if memoryMB != machine.spec.memoryMB {
                    Text("RAM is allocated when the machine starts: restart it to apply.")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }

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
            }
            .padding(16)
            .cardSurface()
        }
    }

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
                }

                if machine.hasDisc {
                    Divider()
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Disc attached")
                                .font(.system(size: 14, weight: .medium, design: .rounded))
                            Text(discSizeText)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Detach", role: .destructive) {
                            machine.session.stop()
                            library.removeDisc(for: machine)
                            mediaNote = "The disc was detached. Restart to boot again."
                        }
                        .font(.system(size: 13, weight: .semibold, design: .rounded))
                    }
                }

                if let mediaNote = mediaNote {
                    Text(mediaNote)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(16)
            .cardSurface()
        }
    }

    private var engineSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionTitle(text: "Engine")
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    Image(systemName: machine.session.engineKind.symbol)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Theme.mintDeep)
                    Text(machine.session.engineName)
                        .font(.system(size: 12.5, weight: .medium, design: .monospaced))
                    Spacer(minLength: 0)
                }
                Text(JITSupport.diagnosis.sentence)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Button("Check again") {
                    machine.session.recheckJIT()
                }
                .font(.system(size: 13, weight: .semibold, design: .rounded))
            }
            .padding(16)
            .cardSurface()
        }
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

    private func save() {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        machine.name = trimmed.isEmpty ? machine.name : trimmed
        machine.spec.memoryMB = memoryMB
        machine.spec.speed = speed
        machine.session.speed = speed
        library.save()
        dismiss()
    }
}
