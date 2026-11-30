import SwiftUI
import HarborCore

private final class CableStopControl {
    private let lock = NSLock()
    private var stopped = false
    func stop() { lock.lock(); stopped = true; lock.unlock() }
    var isStopped: Bool { lock.lock(); defer { lock.unlock() }; return stopped }
}

private struct CableTrial: Identifiable {
    let id = UUID()
    let label: String
    let date: Date
    let link: String
    let result: CableReadResult?
    let failure: String?
}

private final class CableComparisonState: ObservableObject {
    @Published var running = false
    @Published var completedRounds: [Double] = []
    @Published var trials: [CableTrial] = []
    @Published var message = "Choose a file of at least 128 MB on the HDD. Tests only read the file."
    private var control: CableStopControl?
    private var driveToken: UUID?
    private var driveIdentity: DriveIdentity?
    private var sampleRelativePath: String?

    func stop() { control?.stop() }

    func driveChanged(_ drives: [Drive]) {
        guard running, let driveToken, let driveIdentity else { return }
        if !drives.contains(where: { $0.token == driveToken && $0.identity == driveIdentity && $0.mount != nil }) {
            control?.stop()
            message = "Drive disconnected or changed. This run is invalid; review the drive before another test."
        }
    }

    func start(store: HarborStore, drive: Drive, file: URL, label: String) {
        guard !running, !store.busy, !store.diskOperation, store.trusted(drive),
              let mount = drive.mount,
              store.drives.contains(where: { $0.token == drive.token && $0.identity == drive.identity }) else {
            message = "Confirm and mount the selected drive before testing."; return
        }
        let trimmed = label.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { message = "Give this cable a label first."; return }
        guard trials.isEmpty || driveIdentity == drive.identity else {
            message = "This comparison uses one HDD. Close and reopen the panel to test a different drive."; return
        }
        let root = URL(fileURLWithPath: mount).standardizedFileURL.path
        let path = file.standardizedFileURL.path
        guard path.hasPrefix(root + "/") else { message = "Choose a file on the selected drive."; return }
        let relative = String(path.dropFirst(root.count + 1))
        guard sampleRelativePath == nil || sampleRelativePath == relative else {
            message = "Use the same sample file for every cable in this comparison."; return
        }
        sampleRelativePath = relative
        let control = CableStopControl()
        self.control = control
        driveToken = drive.token
        driveIdentity = drive.identity
        completedRounds = []
        running = true
        store.diskOperation = true
        message = "Reading 128 MB three times. Keep the drive connected; do not run other disk work."
        DispatchQueue.global(qos: .utility).async {
            let link = CableComparisonState.usbSpeed(bsdName: drive.id)
            let outcome: Result<CableReadResult, Error>
            do {
                let value = try CableReadTest.run(file: file, mount: URL(fileURLWithPath: mount),
                    shouldStop: { control.isStopped }, progress: { _, speed in
                        DispatchQueue.main.async { self.completedRounds.append(speed) }
                    })
                outcome = .success(value)
            } catch { outcome = .failure(error) }
            DispatchQueue.main.async {
                self.running = false
                store.diskOperation = false
                self.control = nil
                switch outcome {
                case .success(let result) where !control.isStopped && store.trusted(drive) &&
                    store.drives.contains(where: { $0.token == drive.token && $0.identity == drive.identity && $0.mount == mount }):
                    self.trials.append(CableTrial(label: trimmed, date: Date(), link: link, result: result, failure: nil))
                    self.message = "Finished. Safely eject before changing cables; keep the same port and file."
                case .success:
                    self.trials.append(CableTrial(label: trimmed, date: Date(), link: link, result: nil, failure: "Drive changed or test was stopped."))
                    self.message = "Run invalid. Review the drive before testing another cable."
                case .failure(let error):
                    self.trials.append(CableTrial(label: trimmed, date: Date(), link: link, result: nil, failure: error.localizedDescription))
                    self.message = "Run failed. An error alone cannot identify whether the cable, drive, enclosure, or port caused it."
                }
            }
        }
    }

    // System Profiler exposes a USB device's reported connection speed when its
    // media tree includes the selected BSD volume. Unknown is preferable to
    // attributing a hub or another device's speed to this drive.
    private static func usbSpeed(bsdName: String) -> String {
        guard let data = ReadOnlyProcess.run("/usr/sbin/system_profiler", ["SPUSBDataType", "-json"]),
              let json = try? JSONSerialization.jsonObject(with: data) else { return "Unknown" }
        var matches: [String] = []
        func walk(_ value: Any, speed: String?) {
            if let array = value as? [Any] { array.forEach { walk($0, speed: speed) }; return }
            guard let object = value as? [String: Any] else { return }
            let current = object["speed"] as? String ?? speed
            if object["bsd_name"] as? String == bsdName, let current { matches.append(current) }
            for child in object.values where child is [String: Any] || child is [Any] {
                walk(child, speed: current)
            }
        }
        walk(json, speed: nil)
        return matches.count == 1 ? matches[0] : "Unknown"
    }
}

struct CableComparisonView: View {
    @ObservedObject var store: HarborStore
    @Environment(\.dismiss) private var dismiss
    @StateObject private var test = CableComparisonState()
    @State private var selectedID = ""
    @State private var cableLabel = ""
    @State private var sampleFile: URL?

    private var candidates: [Drive] { store.drives.filter { store.trusted($0) && $0.mount != nil } }
    private var selected: Drive? { candidates.first { $0.identity.volumeUUID == selectedID } }

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            HStack {
                Text("Compare HDD cables").font(.title3.weight(.semibold))
                Spacer()
                Button("Close") { dismiss() }.disabled(test.running)
            }
            Text("Use the same HDD, Mac port and sample file for every cable. Results compare observed behaviour; they cannot certify a cable or diagnose the disk.")
                .font(.caption).foregroundStyle(.secondary)
            Picker("Drive", selection: $selectedID) {
                Text("Select confirmed drive").tag("")
                ForEach(candidates) { drive in Text(drive.name).tag(drive.identity.volumeUUID) }
            }.disabled(test.running || !test.trials.isEmpty)
            TextField("Cable label (for example, Cable A)", text: $cableLabel)
                .disabled(test.running)
            HStack {
                Button("Choose sample file…") { chooseFile() }
                    .disabled(test.running || selected == nil)
                Text(sampleFile?.lastPathComponent ?? "No file selected")
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            HStack {
                if test.running {
                    Button("Stop test") { test.stop() }
                    Text("\(test.completedRounds.count) / 3 reads").font(.caption.monospacedDigit())
                } else {
                    Button("Run read test") {
                        if let selected, let sampleFile { test.start(store: store, drive: selected, file: sampleFile, label: cableLabel) }
                    }.disabled(selected == nil || sampleFile == nil || store.busy || store.diskOperation)
                }
                Spacer()
                Text("Read-only · 3 × 128 MB").font(.caption2).foregroundStyle(.secondary)
            }
            Text(test.message).font(.caption).fixedSize(horizontal: false, vertical: true)
            Divider()
            Text("THIS SESSION").font(.caption2.monospaced().weight(.semibold)).foregroundStyle(.secondary)
            ScrollView {
                VStack(alignment: .leading, spacing: 9) {
                    if test.trials.isEmpty { Text("No cable results yet.").font(.caption).foregroundStyle(.secondary) }
                    ForEach(test.trials) { trial in
                        VStack(alignment: .leading, spacing: 3) {
                            HStack { Text(trial.label).font(.caption.weight(.semibold)); Spacer(); Text(trial.date, style: .time).font(.caption2) }
                            Text("Reported USB speed: \(trial.link)").font(.caption2)
                            if let result = trial.result {
                                Text(String(format: "Median %.1f MB/s · reads %@ MB/s", result.median,
                                            result.megabytesPerSecond.map { String(format: "%.1f", $0) }.joined(separator: ", ")))
                                    .font(.caption2.monospacedDigit())
                            } else if let failure = trial.failure {
                                Text("Failed: \(failure)").font(.caption2).foregroundStyle(.orange)
                            }
                        }.padding(8).frame(maxWidth: .infinity, alignment: .leading)
                            .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 7))
                    }
                }
            }
            Text("Use Safe eject before swapping cables. A slower run can also reflect disk activity, thermal state or the enclosure. Results clear when this panel closes.")
                .font(.caption2).foregroundStyle(.secondary)
        }
        .padding(18).frame(width: 540, height: 485)
        .onReceive(store.disks.$drives) { test.driveChanged($0) }
        .interactiveDismissDisabled(test.running)
    }

    private func chooseFile() {
        guard let selected, let mount = selected.mount else { return }
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.directoryURL = URL(fileURLWithPath: mount)
        panel.message = "Select a regular file of at least 128 MB on \(selected.name). It will only be read."
        if panel.runModal() == .OK { sampleFile = panel.url }
    }
}
