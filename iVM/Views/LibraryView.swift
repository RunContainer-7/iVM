import SwiftUI

struct LibraryView: View {
    @EnvironmentObject private var library: VMLibrary

    @State private var showingCreate = false
    @State private var showingAbout = false

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(spacing: 14) {
                    if library.machines.isEmpty {
                        EmptyLibraryView { showingCreate = true }
                            .padding(.top, 28)
                    } else {
                        ForEach(library.machines) { machine in
                            NavigationLink {
                                ConsoleScreen(machine: machine)
                            } label: {
                                MachineCard(machine: machine)
                            }
                            .buttonStyle(.plain)
                            .contextMenu {
                                Button {
                                    machine.session.restart()
                                } label: {
                                    Label("Restart", systemImage: "arrow.clockwise")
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
                        showingAbout = true
                    } label: {
                        Image(systemName: "info.circle")
                    }
                    .accessibilityLabel("About iVM")
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button {
                        showingCreate = true
                    } label: {
                        Image(systemName: "plus")
                    }
                    .accessibilityLabel("New machine")
                }
            }
            .sheet(isPresented: $showingCreate) {
                CreateMachineView()
                    .environmentObject(library)
            }
            .sheet(isPresented: $showingAbout) {
                AboutView()
            }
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
                        StatusDot(state: machine.session.state)
                        Text(machine.session.state.label)
                            .font(.system(size: 12, weight: .medium, design: .rounded))
                            .foregroundStyle(.secondary)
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
                    Image(systemName: "shippingbox")
                        .font(.system(size: 20, weight: .light))
                        .foregroundStyle(Theme.tint(for: machine.id))
                }
                .frame(width: 46, height: 46)
            }

            Divider().opacity(0.5)

            HStack(spacing: 8) {
                SpecChip(systemImage: "cpu", text: machine.spec.architecture.title)
                SpecChip(systemImage: "memorychip", text: "\(machine.spec.memoryMB) MB")
                Spacer(minLength: 0)
                Text(machine.provenance)
                    .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
            }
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
}
