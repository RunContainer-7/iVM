import SwiftUI

/// The short control tour shown the first time a machine starts, and from the
/// overview whenever it is wanted again.
///
/// It is a page, not a stack of alerts: the first boot is the moment someone
/// needs to know where the keyboard is and what the engine strip means.
struct ControlTipsView: View {
    let mode: MachineMode
    let isFirstStart: Bool
    /// x86-64 machines have a QEMU screen and key bar, not a terminal, and
    /// no snapshots.
    var architecture: Architecture = .riscv32
    /// Called only when the bottom button is tapped, never on a swipe-down,
    /// so dismissing the tour does not silently power the machine on.
    var onPrimary: (() -> Void)? = nil

    private var isX86: Bool { mode == .emulate && architecture == .x86_64 }

    @Environment(\.dismiss) private var dismiss

    private struct Tip: Identifiable {
        let id = UUID()
        let symbol: String
        let title: String
        let detail: String
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    hero

                    VStack(spacing: 0) {
                        ForEach(tips) { tip in
                            if tip.id != tips.first?.id {
                                Divider().padding(.leading, 58)
                            }
                            row(tip)
                        }
                    }
                    .cardSurface()

                    if mode.runsLocally {
                        HStack(alignment: .top, spacing: 8) {
                            Image(systemName: "info.circle")
                                .font(.system(size: 11, weight: .semibold))
                                .padding(.top, 1)
                            Text(isX86
                                 ? "The engine strip above the screen names the QEMU engine. QEMU has no JIT here: its TCI interpreter runs the guest, and it can start only once per app launch."
                                 : "The engine strip above the terminal always names what is really running the guest. It never says JIT until a translated block has executed.")
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 0)
                        }
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 4)
                    }
                }
                .padding(.horizontal, Theme.inset)
                .padding(.top, 8)
                .padding(.bottom, 20)
            }
            .background(Theme.canvas.ignoresSafeArea())
            .navigationTitle(isFirstStart ? "Before it starts" : "Controls")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if !isFirstStart {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Done") { dismiss() }
                    }
                }
            }
            .safeAreaInset(edge: .bottom) {
                Button {
                    onPrimary?()
                    dismiss()
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: isFirstStart ? "play.fill" : "checkmark")
                            .font(.system(size: 13, weight: .bold))
                        Text(isFirstStart ? (mode == .teleoperate ? "Connect" : "Start the machine") : "Done")
                            .font(.system(size: 16, weight: .semibold, design: .rounded))
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 15)
                    .background(Theme.mint, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .foregroundStyle(Color.black.opacity(0.86))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(isFirstStart ? (mode == .teleoperate ? "Connect" : "Start the machine") : "Done")
                .padding(.horizontal, Theme.inset)
                .padding(.top, 10)
                .padding(.bottom, 8)
                .background(Theme.canvas)
                .overlay(alignment: .top) {
                    Divider().opacity(0.5)
                }
            }
        }
    }

    private var hero: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Image(systemName: mode == .teleoperate ? "display" : (isX86 ? "pc" : "terminal"))
                    .font(.system(size: 18, weight: .medium))
                    .foregroundStyle(Theme.mintDeep)
                Text(isFirstStart ? "A quick look first" : "How this machine behaves")
                    .font(.system(size: 21, weight: .bold, design: .rounded))
                Spacer(minLength: 0)
            }
            Text(mode == .teleoperate
                 ? "This phone becomes the screen and keyboard of another computer. Nothing is emulated here."
                 : (isX86
                    ? "This screen is QEMU's VGA output, shown through iVM's RFB client. These are the controls it expects."
                    : "This screen is the machine's own terminal. These are the controls it expects."))
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 4)
        .padding(.top, 2)
    }

    private func row(_ tip: Tip) -> some View {
        HStack(alignment: .top, spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Theme.mintDeep.opacity(0.10))
                Image(systemName: tip.symbol)
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(Theme.mintDeep)
            }
            .frame(width: 34, height: 34)

            VStack(alignment: .leading, spacing: 3) {
                Text(tip.title)
                    .font(.system(size: 14.5, weight: .semibold, design: .rounded))
                Text(tip.detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 13)
        .padding(.vertical, 12)
    }

    private var tips: [Tip] {
        if mode == .teleoperate {
            return [
                Tip(
                    symbol: "wifi",
                    title: "Connect, then look around",
                    detail: "Connect opens the RFB session. Disconnect closes the socket; the other computer keeps running."
                ),
                Tip(
                    symbol: "hand.tap",
                    title: "Pointer and clicks",
                    detail: "Tap to click, press and hold for a right click, drag to move. Two fingers scroll at the pointer, not the centre of the screen."
                ),
                Tip(
                    symbol: "keyboard",
                    title: "Keyboard and keys",
                    detail: "The keyboard button raises the iPhone keyboard. The key bar adds esc, tab, return, ⌃C, ⌃D and the arrows, with modifiers."
                ),
                Tip(
                    symbol: "eye",
                    title: "View only",
                    detail: "Turn on View only in Settings to watch without sending a single pointer or key event."
                ),
                Tip(
                    symbol: "doc.on.clipboard",
                    title: "Clipboard",
                    detail: "The menu can send this iPhone's clipboard to the remote computer, or copy the remote clipboard back."
                ),
            ]
        }
        if isX86 {
            return [
                Tip(
                    symbol: "play.circle",
                    title: "Start, pause, stop",
                    detail: "Start launches QEMU with the ISO, disk and RAM. Pause stops the guest's clock and Resume continues it; Stop quits QEMU. QEMU can start only once per app launch: to start it again, close and reopen iVM."
                ),
                Tip(
                    symbol: "hand.tap",
                    title: "Screen, pointer and clicks",
                    detail: "The screen is QEMU's VGA output. Tap to click, press and hold for a right click, drag to move the pointer. The guest sees a PS/2 mouse."
                ),
                Tip(
                    symbol: "keyboard",
                    title: "Type into the guest",
                    detail: "The keyboard button raises the iPhone keyboard and sends each character as a VNC key event, with any modifier latched on the key bar."
                ),
                Tip(
                    symbol: "command",
                    title: "Keys a PC needs",
                    detail: "The key bar sends esc, tab, delete, return and the four arrows, with ctrl, alt and shift latches — enough for firmware menus and installers."
                ),
                Tip(
                    symbol: "bolt.slash",
                    title: "No network, no saved states",
                    detail: "The guest has no network adapter. QEMU's state is not saved: only RISC-V machines can save snapshots. The disk keeps what the guest wrote."
                ),
                Tip(
                    symbol: "opticaldisc",
                    title: "ISO is read-only, disk is writable",
                    detail: "The installer ISO is attached as a read-only CD; the sparse raw disk receives the installed system. Both stay in this machine's folder."
                ),
            ]
        }
        return [
            Tip(
                symbol: "play.circle",
                title: "Start, pause, stop",
                detail: "Start powers the CPU on. Pause keeps its state and frees the core; Stop halts the guest. Restart boots the medium again from the beginning."
            ),
            Tip(
                symbol: "keyboard",
                title: "Type into the guest",
                detail: "Tap the terminal to raise the keyboard. Every keystroke is sent to the guest's UART as-is, with autocorrect and smart punctuation disabled."
            ),
            Tip(
                symbol: "command",
                title: "Keys a phone lacks",
                detail: "The key bar above the keyboard sends esc, tab, return, ⌃C, ⌃D and the four arrows without leaving the console."
            ),
            Tip(
                symbol: "bolt.fill",
                title: "The engine strip",
                detail: "It names what is really executing the guest. With executable pages granted (StikDebug), RISC-V blocks become ARM64; otherwise the interpreter runs, exactly like UTM SE."
            ),
            Tip(
                symbol: "clock.arrow.circlepath",
                title: "Snapshots",
                detail: "Save state in the overview writes the CPU, timer and RAM to disk. Restore replaces the machine with that moment and leaves it paused, ready to continue."
            ),
            Tip(
                symbol: "opticaldisc",
                title: "Discs are read-only",
                detail: "ISO and .img files are mounted read-only and read sector by sector. A boot image whose header says x86, UEFI or ARM64 is identified and refused rather than run as the wrong CPU."
            ),
        ]
    }
}
