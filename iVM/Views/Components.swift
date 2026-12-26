import SwiftUI

/// Small shared pieces: the status dot, the spec chips and the empty state.
struct StatusDot: View {
    let state: MachineSession.State

    private var color: Color {
        switch state {
        case .running: return Theme.mint
        case .paused: return Color.orange
        case .halted: return Color.red.opacity(0.85)
        case .stopped: return Color.secondary.opacity(0.5)
        }
    }

    var body: some View {
        Circle()
            .fill(color)
            .frame(width: 7, height: 7)
            .overlay {
                if state.isRunning {
                    Circle()
                        .stroke(color.opacity(0.35), lineWidth: 4)
                        .scaleEffect(1.9)
                }
            }
    }
}

struct SpecChip: View {
    let systemImage: String
    let text: String

    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: systemImage)
                .font(.system(size: 10, weight: .semibold))
            Text(text)
                .font(.system(size: 11.5, weight: .medium, design: .monospaced))
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
        }
        .foregroundStyle(.secondary)
        .padding(.horizontal, 9)
        .padding(.vertical, 5)
        .background(Theme.field, in: Capsule())
    }
}

struct EmptyLibraryView: View {
    let action: () -> Void

    var body: some View {
        VStack(spacing: 18) {
            ZStack {
                RoundedRectangle(cornerRadius: 26, style: .continuous)
                    .fill(Theme.card)
                    .frame(width: 96, height: 96)
                Image(systemName: "shippingbox")
                    .font(.system(size: 40, weight: .light))
                    .foregroundStyle(
                        LinearGradient(
                            colors: [Theme.mint, Theme.mintDeep],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
            }

            VStack(spacing: 6) {
                Text("No machines yet")
                    .font(.system(size: 20, weight: .semibold, design: .rounded))
                Text("A machine is a CPU, some memory and an image to boot. iVM brings its own interpreter, so the first one is instant.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Button(action: action) {
                Label("Create your first machine", systemImage: "plus")
                    .font(.system(size: 15, weight: .semibold, design: .rounded))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 14)
                    .background(Theme.mint, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .foregroundStyle(Color.black.opacity(0.85))
            }
            .buttonStyle(.plain)
            .padding(.top, 4)
        }
        .padding(22)
        .cardSurface()
    }
}

extension QEMUFirmware {
    /// Picker title, shared by the create flow, Settings and the test screen.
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

struct SectionTitle: View {
    let text: String

    var body: some View {
        Text(text.uppercased())
            .font(.system(size: 11, weight: .semibold, design: .rounded))
            .tracking(0.8)
            .foregroundStyle(.tertiary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 4)
    }
}
