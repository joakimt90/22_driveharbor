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
                    .font(.system(size: 25, weight: .light)).foregroundStyle(mounted ? Color.teal : Color.secondary)
                GeometryReader { geometry in
                    ZStack(alignment: .leading) {
                        Capsule().fill(.secondary.opacity(0.2))
                        if let used { Capsule().fill(used > 0.9 ? Color.orange : Color.teal).frame(width: geometry.size.width * used) }
                    }
                }.frame(height: 5)
            }.padding(11)
            Circle().fill(mounted ? Color.teal : Color.secondary.opacity(0.4)).frame(width: 4, height: 4).offset(x: 23, y: -8)
        }.frame(width: 72, height: 70)
        .accessibilityLabel(mounted ? "Mounted external drive" : "Unmounted external drive")
    }
}

struct DriveCard: View {
    @ObservedObject var store: HarborStore
    let drive: Drive
    @State private var showIdentity = false
    private var used: Double? {
        guard let total = drive.capacity, total > 0, let free = drive.free else { return nil }
        return min(1, max(0, 1 - Double(free) / Double(total)))
    }
    private var status: String {
        if store.isPreview { return drive.mount == nil ? "Unmounted" : "Mounted" }
        if !store.enrolled(drive) { return "Unmanaged" }
        if !store.trusted(drive) { return "Review drive" }
        if store.mountingDriveToken == drive.token { return "Mounting…" }
        switch store.disks.transitionStates[drive.id] {
        case .unmounting: return "Ejecting…"
        case .ejecting: return "Ejecting…"
        case .safeToRemove: return "Safe to remove"
        case .failed: return "Eject failed"
        default: break
        }
        return drive.mount == nil ? "Unmounted" : "Mounted"
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 12) {
                DriveGlyph(used: used, mounted: drive.mount != nil, solidState: drive.solidState)
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(drive.name).font(.headline).lineLimit(1).truncationMode(.middle)
                        Spacer()
                        Text(status).font(.caption).foregroundStyle(store.trusted(drive) ? Color.teal : Color.secondary)
                    }
                    Text(drive.solidState.map { $0 ? "SSD" : "Hard disk" } ?? "External volume")
                        .font(.caption).foregroundStyle(.secondary)
                    Text(capacityText).font(.system(.caption, design: .monospaced)).foregroundStyle(.secondary)
                    Text(drive.health).font(.caption2).foregroundStyle(.secondary).lineLimit(2)
                }
            }
            HStack(spacing: 8) {
                if !store.enrolled(drive) {
                    Button("Enrol drive") { showIdentity = true }
                        .disabled(!store.ready || store.busy || store.diskOperation || !drive.identity.canEnroll)
                } else if !store.trusted(drive) {
                    Button("Review drive") { store.confirm(drive) }.disabled(store.busy || store.diskOperation)
                } else {
                    if drive.mount == nil {
                        Button("Mount") { store.mount(drive) }.disabled(store.busy || store.diskOperation)
                        Button("Safe eject") { store.eject(drive) }.disabled(store.diskOperation)
                    } else {
                        Button("Copy here…") { store.addFolder(destination: drive) }
                            .disabled(store.busy || store.diskOperation || !drive.writable)
                        Button(store.busy ? "Checkpoint & eject" : "Safe eject") { store.eject(drive) }
                            .disabled(store.diskOperation)
                    }
                }
                Spacer()
                if drive.mount != nil {
                    Button { store.showBlockers(drive) } label: { Image(systemName: "hand.raised") }
                        .buttonStyle(.borderless).help("Show visible apps holding files open; does not stop them")
                        .disabled(store.busy || store.diskOperation)
                }
                Button { store.disks.refresh(drive) } label: { Image(systemName: "arrow.clockwise") }
                    .buttonStyle(.borderless).help("Refresh capacity and reported SMART status once")
                    .disabled(store.busy || store.diskOperation)
                Button { showIdentity = true } label: { Image(systemName: "info.circle") }
                    .buttonStyle(.borderless).help("Drive identity and safety limits")
            }.controlSize(.small)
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
    private var capacityText: String {
        guard let total = drive.capacity, total > 0, let free = drive.free else { return "Capacity not available" }
        return "\(ByteCountFormatter.string(fromByteCount: free, countStyle: .file)) free / \(ByteCountFormatter.string(fromByteCount: total, countStyle: .file))"
    }
}
