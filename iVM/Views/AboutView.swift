import SwiftUI

struct AboutView: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var library: VMLibrary

    private var version: String {
        let short = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.1"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "1"
        return "\(short) (\(build))"
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    header
                    facts
                    section(
                        title: "The engine",
                        body: "iVM ships its own RV32IMA engine, written from scratch in Swift: multiply and divide, machine-mode CSRs, traps, a timer and a read-only disc device. No hypervisor entitlement and no private APIs, which is why it installs on any signing certificate and keeps working after the app is re-signed."
                    )
                    section(
                        title: "JIT",
                        body: JITSupport.engineDetail
                    )
                    section(
                        title: "Modes",
                        body: "Emulate runs a whole modelled machine. Simulate runs one program with its syscalls handled here — no firmware, no boot. Virtualise is impossible on iOS (there is no hypervisor API) and Teleoperate needs a remote transport; both are listed, disabled, with the reason attached."
                    )
                    section(
                        title: "Discs",
                        body: "A .iso or .img is attached read-only: ISO 9660 volumes are parsed, the El Torito catalog is read, and the sectors are mapped for the guest at 0x1000_1000. Executing an x86 or ARM boot image still needs an engine for that architecture."
                    )
                    section(
                        title: "What is not here yet",
                        body: "Linux and Windows guests need a QEMU-backed engine for ARM64 and x86-64. The library, console and session handling are already engine-agnostic; the engine slot is the only missing piece."
                    )
                    section(
                        title: "Sideloading",
                        body: "Grab the unsigned IPA from the GitHub Actions run, then install it with TrollStore, SideStore, AltStore or Sideloadly. Because nothing here needs a special entitlement, re-signing does not break the app."
                    )
                    Text("Machines live in the app's Documents folder and are visible in the Files app.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                .padding(Theme.inset)
                .padding(.bottom, 20)
            }
            .background(Theme.canvas.ignoresSafeArea())
            .navigationTitle("About iVM")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }

    private var header: some View {
        HStack(spacing: 14) {
            ZStack {
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [Theme.mint, Theme.mintDeep],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                Image(systemName: "shippingbox")
                    .font(.system(size: 26, weight: .light))
                    .foregroundStyle(Color.black.opacity(0.65))
            }
            .frame(width: 66, height: 66)

            VStack(alignment: .leading, spacing: 3) {
                Text("iVM")
                    .font(.system(size: 24, weight: .bold, design: .rounded))
                Text("iOS Virtual Machine · \(version)")
                    .font(.system(size: 12.5, weight: .medium, design: .monospaced))
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var facts: some View {
        VStack(spacing: 0) {
            factRow("Machines", "\(library.machines.count)")
            Divider().padding(.leading, 16)
            factRow("Engine", "RV32IMA · interpreter")
            Divider().padding(.leading, 16)
            factRow("JIT", JITSupport.canCreateExecutableMemory ? "pages allowed · no translator" : "refused by iOS")
            Divider().padding(.leading, 16)
            factRow("Entitlements", "none required")
        }
        .cardSurface()
    }

    private func factRow(_ title: String, _ value: String) -> some View {
        HStack {
            Text(title)
                .font(.system(size: 14, weight: .medium, design: .rounded))
            Spacer()
            Text(value)
                .font(.system(size: 13, weight: .medium, design: .monospaced))
                .foregroundStyle(.secondary)
        }
        .padding(14)
    }

    private func section(title: String, body: String) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(title)
                .font(.system(size: 15, weight: .semibold, design: .rounded))
            Text(body)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .cardSurface()
    }
}
