import SwiftUI
import HarborCore

struct HarborPanel: View {
    @ObservedObject var store: HarborStore
    @State private var showCableComparison = false
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: "externaldrive.badge.checkmark").font(.title2).foregroundStyle(HarborStyle.accent)
                VStack(alignment: .leading, spacing: 1) {
                    Text("Drive Harbor").font(.headline)
                    Text("A quiet home for your drives").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                HarborChip(text: store.busy ? "Working" : "Idle", kind: store.busy ? .warning : .success)
            }
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    if store.drives.isEmpty {
                        VStack(spacing: 8) {
                            Image(systemName: "externaldrive").font(.largeTitle).foregroundStyle(.secondary)
                            Text("No external volumes detected").font(.headline)
                            Text("Connect a drive to review its identity. Locked or unsupported volumes may need Finder first.")
                                .font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
                        }.frame(maxWidth: .infinity).padding(.vertical, 20)
                    }
                    ForEach(store.drives) { drive in DriveCard(store: store, drive: drive) }
                    queue
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Label("Workload", systemImage: "leaf").font(.caption)
                            Spacer()
                            Picker("Rate limit", selection: $store.rateMB) {
                                Text("Quiet · 10 MB/s").tag(10)
                                Text("Balanced · 30 MB/s").tag(30)
                            }
                            .pickerStyle(.segmented)
                            .labelsHidden()
                            .frame(width: 220)
                            .disabled(store.busy)
                        }
                        Text("One job · utility priority · bounded buffers. Rate applies to managed file reads and writes; it is not a CPU cap.")
                            .font(.caption2).foregroundStyle(.secondary)
                        Toggle("Safely eject used drives after queue", isOn: $store.ejectAfterQueue)
                            .font(.caption).disabled(store.busy || store.diskOperation)
                    }.padding(.top, 3)
                }.padding(.trailing, 2)
            }.frame(minHeight: 280, idealHeight: 420, maxHeight: 495)
            Text(store.notice).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading).padding(9)
                .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 7))
            HStack {
                Button("Compare cables…") { showCableComparison = true }
                    .buttonStyle(.borderless).font(.caption)
                    .disabled(store.isPreview || store.busy || store.diskOperation)
                Spacer()
                Button("Open activity files") {
                    if let url = store.storageURL { NSWorkspace.shared.open(url) }
                }.buttonStyle(.borderless).font(.caption)
                Button("Quit") { NSApp.terminate(nil) }.buttonStyle(.borderless).font(.caption)
            }
            // MJ-104 version ticker: vX.Y.Z · B<build> · <short-sha>
            Text(verbatim: VersionTicker.text(info: Bundle.main.infoDictionary ?? [:]))
                .font(.system(size: 9, weight: .medium, design: .monospaced))
                .foregroundStyle(.tertiary)
                .frame(maxWidth: .infinity, alignment: .center)
                .accessibilityLabel("DriveHarbor version \(VersionTicker.text(info: Bundle.main.infoDictionary ?? [:]))")
        }.padding(16).frame(width: 432)
            .sheet(isPresented: $showCableComparison) { CableComparisonView(store: store) }
            .sheet(item: $store.activeBlockerSheet) { sheet in
                BlockerTriageView(store: store, sheet: sheet)
            }
    }
    private var queue: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("COPY & VERIFY").font(.system(.caption2, design: .monospaced).weight(.semibold)).foregroundStyle(.secondary)
                Spacer()
                if store.busy {
                    Button("Pause") { store.pause() }.controlSize(.small)
                } else {
                    Button("Start queue") { store.startQueue() }.controlSize(.small)
                        .disabled(!store.ready || store.diskOperation || !store.state.jobs.contains { $0.state == .queued })
                }
            }
            if store.state.jobs.isEmpty {
                Text("Choose “Copy here…” on a drive to queue a folder from another enrolled drive.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            ForEach(store.state.jobs) { job in
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Image(systemName: job.state == .complete ? "checkmark.circle" : job.needsReview ? "exclamationmark.circle" : "doc.on.doc")
                            .foregroundStyle(job.state == .complete ? HarborStyle.accent : Color.secondary)
                        Text(job.title).font(.caption.weight(.medium)).lineLimit(1)
                        Spacer(minLength: 4)
                        HarborChip(
                            text: job.state.rawValue.capitalized,
                            kind: DrivePresentation.chipKind(forJobState: job.state.rawValue, needsReview: job.needsReview)
                        )
                    }
                    if job.total > 0 {
                        ProgressView(value: Double(job.verified), total: Double(job.total)).tint(HarborStyle.accent)
                        Text("\(job.verified) / \(job.total) files verified").font(.caption2).foregroundStyle(.secondary)
                    }
                    Text(job.message).font(.caption2).foregroundStyle(.secondary).lineLimit(3)
                    if job.needsReview {
                        HStack {
                            Button("Review & resume") { store.reviewJob(job.id) }
                            Button("Remove from queue") { store.abandonJob(job.id) }
                        }.controlSize(.small).disabled(store.busy || store.diskOperation)
                    }
                }.padding(9).background(.quaternary.opacity(0.25), in: RoundedRectangle(cornerRadius: 7))
            }
            if store.state.jobs.contains(where: { $0.state == .complete }) {
                Button("Clear completed history") { store.clearCompleted() }.buttonStyle(.borderless).font(.caption2)
                    .disabled(store.busy || store.diskOperation)
            }
        }.padding(.vertical, 4)
    }
}

struct MenuDriveLabel: View {
    @ObservedObject var store: HarborStore
    var body: some View {
        HStack(spacing: 3) {
            Image(systemName: "externaldrive")
            ForEach(Array(store.drives.prefix(2))) { drive in
                ZStack(alignment: .bottom) {
                    RoundedRectangle(cornerRadius: 2).strokeBorder(.primary.opacity(0.6), lineWidth: 0.8)
                    if drive.mount != nil {
                        RoundedRectangle(cornerRadius: 1).fill(.primary)
                            .frame(height: fillHeight(drive)).padding(1.5)
                    }
                }.frame(width: 7, height: 15)
                    .accessibilityLabel(drive.name + (drive.mount == nil ? " unmounted" : " mounted"))
            }
            if store.busy { Image(systemName: "arrow.down").font(.system(size: 8)) }
            if store.diskOperation {
                Image(systemName: "arrow.triangle.2.circlepath").font(.system(size: 8))
                    .accessibilityLabel("Drive mount or eject in progress")
            }
        }.help("Drive Harbor — open drive controls")
    }
    private func fillHeight(_ drive: Drive) -> Double {
        guard let used = DrivePresentation.usedFraction(capacity: drive.capacity, free: drive.free) else { return 3 }
        return max(2, min(12, 12 * used))
    }
}
