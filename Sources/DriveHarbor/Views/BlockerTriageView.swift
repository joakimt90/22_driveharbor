import SwiftUI

struct BlockerSheetState: Identifiable {
    let id = UUID()
    let drive: Drive
    var blockers: [VolumeBlocker] = []
    var scanning: Bool = true
    var statusMessage: String = "Checking visible open-file holders…"
}

struct BlockerTriageView: View {
    @ObservedObject var store: HarborStore
    let sheet: BlockerSheetState
    @Environment(\.dismiss) private var dismiss

    private var currentDrive: Drive? {
        store.drives.first(where: { $0.id == sheet.drive.id && $0.token == sheet.drive.token })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: "hand.raised.fill")
                    .font(.title3)
                    .foregroundStyle(HarborStyle.warning)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Open-file holders · \(sheet.drive.name)")
                        .font(.headline)
                        .lineLimit(1)
                    Text("Safe triage — never force-kills (SIGKILL) or stops active writers.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if sheet.scanning {
                    ProgressView().controlSize(.small)
                }
            }

            Divider()

            if sheet.scanning && sheet.blockers.isEmpty {
                VStack(spacing: 8) {
                    ProgressView()
                    Text("Scanning visible processes holding \(sheet.drive.name)…")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, minHeight: 120)
            } else if sheet.blockers.isEmpty {
                VStack(spacing: 6) {
                    Image(systemName: "checkmark.circle")
                        .font(.title2)
                        .foregroundStyle(HarborStyle.accent)
                    Text("No visible user processes holding files")
                        .font(.subheadline.weight(.medium))
                    Text("macOS can still report busy while Spotlight or another protected system process finishes. Wait a few seconds and retry Safe eject.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity, minHeight: 120)
                .padding(.horizontal, 8)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(sheet.blockers) { blocker in
                            blockerRow(blocker)
                        }
                    }
                }
                .frame(minHeight: 140, maxHeight: 260)
            }

            Text(sheet.statusMessage)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(8)
                .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 7))

            HStack(spacing: 8) {
                Button("Re-scan") {
                    if let drive = currentDrive {
                        store.refreshBlockers(for: drive)
                    }
                }
                .disabled(sheet.scanning || currentDrive == nil)

                Spacer()

                if let drive = currentDrive, store.trusted(drive), drive.mount != nil {
                    Button("Retry Safe eject") {
                        store.retryEjectFromBlockers(drive)
                        dismiss()
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(sheet.scanning || store.diskOperation)
                }

                Button("Close") {
                    store.activeBlockerSheet = nil
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)
            }
            .controlSize(.small)
        }
        .padding(16)
        .frame(width: 440)
    }

    private func blockerRow(_ blocker: VolumeBlocker) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Text(blocker.command)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                Text("PID \(blocker.pid)")
                    .font(.system(.caption2, design: .monospaced))
                    .foregroundStyle(.secondary)
                Spacer(minLength: 4)
                HarborChip(
                    text: blocker.badgeText,
                    kind: blocker.access == .writing ? .warning : (blocker.isProtectedSystemProcess ? .neutral : .info)
                )
                if blocker.canGracefullyQuit {
                    Button("Quit app") {
                        if let drive = currentDrive {
                            store.quitBlocker(blocker, on: drive)
                        }
                    }
                    .controlSize(.small)
                    .buttonStyle(.bordered)
                    .disabled(sheet.scanning || store.diskOperation)
                }
            }

            if blocker.access == .writing {
                Text("Active write handle open — save and close inside the app before ejecting.")
                    .font(.caption2)
                    .foregroundStyle(HarborStyle.warning)
            } else if blocker.isProtectedSystemProcess {
                Text("Protected system/driver process — wait for macOS to finish.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

            ForEach(blocker.samplePaths.prefix(2), id: \.self) { path in
                Text(path)
                    .font(.system(.caption2, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
        }
        .padding(9)
        .background(.quaternary.opacity(0.28), in: RoundedRectangle(cornerRadius: 8))
    }
}
