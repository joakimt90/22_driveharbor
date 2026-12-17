import SwiftUI
import HarborCore

struct DriveGlyph: View {
    let used: Double?
    let mounted: Bool
    let solidState: Bool?
    var body: some View {
        ZStack(alignment: .bottom) {
            RoundedRectangle(cornerRadius: 10).fill(.quaternary)
            RoundedRectangle(cornerRadius: 10).strokeBorder(.secondary.opacity(0.3))
            VStack(spacing: 8) {
                Image(systemName: solidState == true ? "internaldrive" : "externaldrive")
                    .font(.system(size: 25, weight: .light)).foregroundStyle(mounted ? HarborStyle.accent : Color.secondary)
                HarborCapacityBar(used: used).frame(height: 5)
            }.padding(11)
            Circle().fill(mounted ? HarborStyle.accent : Color.secondary.opacity(0.4)).frame(width: 4, height: 4).offset(x: 23, y: -8)
        }.frame(width: 72, height: 70)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(mounted ? "Mounted external drive" : "Unmounted external drive")
        .accessibilityValue(DrivePresentation.usedAccessibilityText(used: used))
    }
}

struct DriveCard: View {
    @ObservedObject var store: HarborStore
    let drive: Drive
    @State private var showIdentity = false
    private var used: Double? {
        DrivePresentation.usedFraction(capacity: drive.capacity, free: drive.free)
    }
    private var trustChipText: String {
        DrivePresentation.trustChipText(
            isPreview: store.isPreview,
            mounted: drive.mount != nil,
            enrolled: store.enrolled(drive),
            trusted: store.trusted(drive)
        )
    }
    private var isSafeToRemove: Bool {
        store.disks.transitionStates[drive.id] == .safeToRemove
    }
    private var isEjectFailed: Bool {
        if case .failed = store.disks.transitionStates[drive.id] { return true }
        return false
    }
    private var isEjecting: Bool {
        switch store.disks.transitionStates[drive.id] {
        case .unmounting, .ejecting: return true
        default: return false
        }
    }
    private var isMounting: Bool {
        store.mountingDriveToken == drive.token
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if isSafeToRemove {
                safeRemoveCallout
            }
            if let revocation = store.revocationNotices[drive.id] {
                revocationCallout(revocation)
            }
            HStack(alignment: .top, spacing: 12) {
                DriveGlyph(used: used, mounted: drive.mount != nil, solidState: drive.solidState)
                VStack(alignment: .leading, spacing: 6) {
                    // Header row: name + solid-state badge (when known) + sticky trust chip.
                    HStack(spacing: 6) {
                        Text(drive.name).font(.headline).lineLimit(1).truncationMode(.middle)
                        if let badge = DrivePresentation.solidStateBadge(drive.solidState) {
                            Text(badge)
                                .font(.caption2.weight(.semibold))
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(Color.secondary.opacity(0.14), in: Capsule())
                                .foregroundStyle(.secondary)
                                .fixedSize()
                        }
                        if let fsBadge = DrivePresentation.filesystemBadge(drive.filesystemType) {
                            Text(fsBadge)
                                .font(.caption2.weight(.semibold))
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(HarborStyle.accent.opacity(0.14), in: Capsule())
                                .foregroundStyle(HarborStyle.accent)
                                .fixedSize()
                        }
                        Spacer(minLength: 4)
                        if isEjectFailed {
                            HarborChip(text: "Eject failed", kind: .danger)
                        }
                        HarborChip(text: trustChipText, kind: DrivePresentation.chipKind(forStatus: trustChipText))
                            .help(DrivePresentation.trustChipHelpText)
                            .accessibilityHint(DrivePresentation.trustChipHelpText)
                    }
                    // Capacity row: bar + "free free of capacity" in mono.
                    HarborCapacityBar(used: used).frame(height: 5)
                    Text(DrivePresentation.capacityText(capacity: drive.capacity, free: drive.free))
                        .font(.system(.caption, design: .monospaced)).foregroundStyle(.secondary)
                    // Health & filesystem caution lines.
                    if !drive.health.isEmpty {
                        Text(drive.health).font(.caption2).foregroundStyle(.secondary).lineLimit(2)
                    }
                    if let caution = DrivePresentation.cleanEjectCaution(filesystemType: drive.filesystemType) {
                        Text(caution).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
            }
            actionRow
        }.padding(12).background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 12))
        .disabled(store.isPreview)
        .alert("\(drive.name)", isPresented: $showIdentity) {
            if !store.enrolled(drive) {
                Button("Enrol this drive") { store.enrol(drive) }.disabled(!store.ready || store.busy || !drive.identity.canEnroll)
            }
            Button("Close", role: .cancel) {}
        } message: {
            Text("\(drive.identity.model)\nVolume UUID: \(drive.identity.volumeUUID)\nDevice: \(drive.id)\n\nEnrolment permits manual mounting and safe ejection. Automatic mounts are blocked while Drive Harbor runs. Existing mounts stay in place. SMART reporting cannot prove a drive is healthy. Ejection does not switch dock power off.")
        }
    }

    // MARK: - Callouts

    private var safeRemoveCallout: some View {
        HStack(spacing: 8) {
            Image(systemName: "checkmark.seal.fill")
                .foregroundStyle(HarborStyle.accent)
            VStack(alignment: .leading, spacing: 1) {
                Text("Safe to remove").font(.caption.weight(.semibold))
                Text("Ejection completed. You can unplug the drive now.")
                    .font(.caption2).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .padding(8)
        .background(HarborStyle.accent.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
        .accessibilityElement(children: .combine)
    }

    private func revocationCallout(_ message: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(HarborStyle.warning)
            Text(message)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(8)
        .background(HarborStyle.warning.opacity(0.10), in: RoundedRectangle(cornerRadius: 8))
        .accessibilityElement(children: .combine)
    }

    // MARK: - Actions

    /// One prominent primary action per state; kinetic OS state lives in the
    /// active button label while the header chip stays pinned to trust.
    @ViewBuilder
    private var actionRow: some View {
        HStack(spacing: 8) {
            if !store.enrolled(drive) {
                Button("Enrol drive…") { showIdentity = true }
                    .buttonStyle(.borderedProminent)
                    .disabled(!store.ready || store.busy || store.diskOperation || !drive.identity.canEnroll)
            } else if !store.trusted(drive) {
                Button("Review…") { store.confirm(drive) }
                    .buttonStyle(.borderedProminent)
                    .disabled(store.busy || store.diskOperation)
                if let hint = DrivePresentation.untrustedActionHint(enrolled: store.enrolled(drive), trusted: store.trusted(drive)) {
                    Text(hint)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .help("Confirm this drive first — every new connection needs a review.")
                        .accessibilityHint("Confirm this drive first — every new connection needs a review.")
                }
            } else {
                if drive.mount == nil {
                    Button(isMounting ? "Mounting…" : "Mount") { store.mount(drive) }
                        .buttonStyle(.borderedProminent)
                        .disabled(store.busy || store.diskOperation)
                } else {
                    Button("Copy here…") { store.addFolder(destination: drive) }
                        .buttonStyle(.bordered)
                        .disabled(store.busy || store.diskOperation || !drive.writable)
                        .help(drive.writable ? "Queue a folder from another confirmed drive to copy here" : "This volume is read-only")
                    Button(isEjecting ? "Ejecting…" : (store.busy ? "Checkpoint & eject" : "Safe eject")) { store.eject(drive) }
                        .buttonStyle(.borderedProminent)
                        .disabled(store.diskOperation)
                    Button {
                        if let mount = drive.mount {
                            NSWorkspace.shared.open(URL(fileURLWithPath: mount))
                        }
                    } label: {
                        Image(systemName: "folder")
                    }
                    .buttonStyle(.borderless)
                    .help("Open the mounted drive in Finder")
                    .accessibilityLabel("Open \(drive.name) in Finder")
                    .disabled(store.busy || store.diskOperation)
                }
            }
            Spacer()
            if drive.mount != nil {
                Button { store.showBlockers(drive) } label: {
                    if isEjectFailed {
                        Label("Blockers", systemImage: "hand.raised")
                    } else {
                        Image(systemName: "hand.raised")
                    }
                }
                .buttonStyle(.borderless).help("Inspect visible apps holding files open and quit non-writing apps safely")
                .accessibilityLabel("Inspect apps holding files open on \(drive.name)")
                .disabled(store.busy || store.diskOperation)
            }
            Button { store.disks.refresh(drive) } label: { Image(systemName: "arrow.clockwise") }
                .buttonStyle(.borderless).help("Refresh capacity and reported SMART status once")
                .accessibilityLabel("Refresh \(drive.name)")
                .disabled(store.busy || store.diskOperation)
            Button { showIdentity = true } label: { Image(systemName: "info.circle") }
                .buttonStyle(.borderless).help("Drive identity and safety limits")
                .accessibilityLabel("Drive identity and safety limits for \(drive.name)")
        }.controlSize(.small)
    }
}
