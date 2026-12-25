import SwiftUI

struct AboutView: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var library: VMLibrary
    @State private var attachJITState: String?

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
                    qemuSpike
                    section(
                        title: "The engine",
                        body: "iVM ships its own RV32IMA engine, written from scratch in Swift: multiply and divide, atomics, machine-mode CSRs, traps, a timer and a read-only disc device. No hypervisor entitlement and no private APIs, which is why it installs on any signing certificate and keeps working after the app is re-signed."
                    )
                    section(
                        title: "Remote desktop",
                        body: "Teleoperate is a second engine: an RFB (VNC) client written here, not a wrapper around a library. It speaks 3.3, 3.7 and 3.8, authenticates with None or VNC authentication (DES challenge-response), and decodes Raw, CopyRect, RRE and Hextile into a framebuffer this app draws. Pointer, drag, scroll, keys, modifiers and Unicode text go back over the same socket. The password lives in the Keychain, never in the library file."
                    )
                    section(
                        title: "JIT and StikDebug",
                        body: "iVM translates RISC-V basic blocks to ARM64 and runs them from executable memory. iOS 18.4 and later stopped allowing that page flip for third-party apps, and iOS 26 can let the flip report success and still fault when the first block runs. On those systems iVM keeps the interpreter on and says so in the console, so a machine cannot crash on generated code. On older iOS with StikDebug or SideStore's JIT action, tap Check again and a running machine upgrades to “Emulate · JIT · ARM64 blocks” between slices. No App Store entitlement is involved."
                    )
                    section(
                        title: "Modes",
                        body: "Emulate runs a whole modelled machine. Simulate runs one program with its syscalls handled here — no firmware, no boot. Teleoperate draws and controls another computer over VNC. Virtualise is the one mode iOS cannot do: there is no hypervisor API, so it is listed, disabled, with the reason attached."
                    )
                    section(
                        title: "Discs",
                        body: "A .iso or .img is attached read-only: ISO 9660 volumes are parsed, the whole El Torito catalog is read, and the sectors are mapped for the guest at 0x1000_1000. A boot image that is an ELF32 RISC-V executable is flattened and started at 0x8000_0000. A Windows or desktop-Linux installer is identified as such and told the truth: it is x86-64 code, and this engine is RISC-V, so it cannot run. UTM boots those only because it bundles QEMU and UEFI firmware."
                    )
                    section(
                        title: "What is not here yet",
                        body: "A Windows or desktop-Linux guest from the create flow still needs the x86 engine wired behind MachineSession, with more RAM and the devices an installer expects. The library, console, wizard and session handling are already engine-agnostic. The x86 engine test above is the first step: UTM SE's QEMU x86_64 engine, running in-process through its TCI interpreter (no JIT), with its screen shown over VNC. Since 0.7.0 it can attach an installer ISO and a writable virtual disk; since 0.8.0 it hands QEMU the staged edk2 UEFI firmware through pflash (or SeaBIOS for BIOS-era media), so the installer gets the boot services it expects. The create-flow wiring comes next. To drive a real PC from iVM today, use Teleoperate."
                    )
                    section(
                        title: "Sideloading",
                        body: "Grab the unsigned IPA from the GitHub Actions run. Install it on iOS 16 or later with a signer that re-signs nested code; Sideloadly does. A signer that only signs the main app will fail when QEMU loads, because the spike embeds 22 frameworks. TrollStore can install on supported firmware. The interpreter needs no entitlement; the ARM64 translator needs get-task-allow, which a development signature carries."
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
            factRow("Engine", "RV32IMA interpreter + ARM64 translator")
            Divider().padding(.leading, 16)
            factRow("Remote", "RFB client · VNC 3.3 / 3.7 / 3.8")
            Divider().padding(.leading, 16)
            factRow("JIT", jitFact)
            Divider().padding(.leading, 16)
            factRow("Entitlements", "get-task-allow (sideload)")
            Divider().padding(.leading, 16)
            Button {
                JITSupport.refresh()
                attachJITState = JITSupport.diagnosis.sentence
            } label: {
                HStack {
                    Text("Check JIT again")
                        .font(.system(size: 14, weight: .medium, design: .rounded))
                    Spacer()
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 13))
                }
                .padding(14)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if let attachJITState = attachJITState {
                Divider().padding(.leading, 16)
                Text(attachJITState)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(14)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .cardSurface()
    }

    /// The x86 engine spike is a test door, not a finished engine control.
    /// It starts QEMU immediately, so it stays out of the machine list.
    private var qemuSpike: some View {
        NavigationLink {
            QEMUSpikeView()
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "cpu")
                    .font(.system(size: 20, weight: .light))
                    .foregroundStyle(Theme.mint)
                VStack(alignment: .leading, spacing: 3) {
                    Text("x86 engine test (spike)")
                        .font(.system(size: 15, weight: .semibold, design: .rounded))
                        .foregroundStyle(.primary)
                    Text("QEMU x86_64 · BIOS or UEFI · TCI, no JIT")
                        .font(.system(size: 11.5, weight: .medium, design: .monospaced))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.tertiary)
            }
            .padding(14)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .cardSurface()
    }

    /// Read the cached answer only, so opening About cannot trigger a probe.
    private var jitFact: String {
        guard let diagnosis = JITSupport.lastDiagnosis else { return "not checked yet" }
        return diagnosis.isAvailable ? "ARM64 blocks" : "off · no executable pages"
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
