import AppKit
import Foundation
import Observation
import UniformTypeIdentifiers

@MainActor
@Observable
final class TelemetryViewModel {
    private let sampler = HardwareSampler()
    private let stats = StatsEngine()
    private let pollQueue = DispatchQueue(label: "ilyasthermalsuite.poller", qos: .utility)

    var machineInfo: MachineInfo { sampler.machineInfo }
    var latest: TelemetrySnapshot?
    var history: [HistoryPoint] = []
    var cpuAvgStats: StatSummary?
    var cpuPeakStats: StatSummary?
    var gpuAvgStats: StatSummary?
    var powerSysStats: StatSummary?
    var allSensorStats: [StatSummary] = []

    var fahrenheit = false
    var paused = false
    var intervalSeconds: Double = 1.0 {
        didSet { restartTimer() }
    }
    var showCpuLoad = true
    var selectedCategory: SensorCategory? = nil
    var searchQuery = ""
    var sortOrder = [KeyPathComparator(\StatSummary.current, order: .reverse)]
    var footerMessage = ""
    private(set) var isDashboardVisible = true

    private var timer: DispatchSourceTimer?

    var filteredSensors: [StatSummary] {
        let q = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let base = allSensorStats.filter { s in
            if let cat = selectedCategory, s.category != cat { return false }
            if !q.isEmpty && !s.name.lowercased().contains(q) && !s.id.lowercased().contains(q) { return false }
            return true
        }
        return base.sorted(using: sortOrder)
    }

    init() {
        NotificationCenter.default.addObserver(
            forName: NSWindow.didChangeOcclusionStateNotification,
            object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in self?.syncWindowVisibility() }
        }
        NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification,
            object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(50))
                self?.syncWindowVisibility()
            }
        }
        start()
    }

    func syncWindowVisibility() {
        let visible = NSApplication.shared.windows.contains {
            $0.frame.height >= 400 && $0.isVisible && !$0.isMiniaturized && $0.occlusionState.contains(.visible)
        }
        if visible != isDashboardVisible {
            setDashboardVisible(visible)
        }
    }

    func setDashboardVisible(_ visible: Bool) {
        isDashboardVisible = visible
        if visible {
            let hist = stats.snapshotHistory()
            let sum = stats.summary(includeSensors: true)
            self.history = hist
            self.cpuAvgStats = sum.cpuAvg
            self.cpuPeakStats = sum.cpuPeak
            self.gpuAvgStats = sum.gpuAvg
            self.powerSysStats = sum.powerSys
            self.allSensorStats = sum.sensors
        } else {
            self.history = []
            self.allSensorStats = []
        }
    }

    func start() {
        restartTimer()
    }

    func restartTimer() {
        timer?.cancel()
        let t = DispatchSource.makeTimerSource(queue: pollQueue)
        t.schedule(deadline: .now(), repeating: intervalSeconds, leeway: .milliseconds(150))
        t.setEventHandler { [weak self] in
            guard let self else { return }
            Task { @MainActor in
                guard !self.paused else { return }
                self.pollOnce()
            }
        }
        t.resume()
        timer = t
    }

    func pollOnce() {
        syncWindowVisibility()
        let sampler = self.sampler
        let stats = self.stats
        let fullUI = self.isDashboardVisible
        pollQueue.async { [weak self] in
            let snap = sampler.sample(into: stats, fullSensors: fullUI)
            if fullUI {
                let hist = stats.snapshotHistory()
                let sum = stats.summary(includeSensors: true)
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.latest = snap
                    self.history = hist
                    self.cpuAvgStats = sum.cpuAvg
                    self.cpuPeakStats = sum.cpuPeak
                    self.gpuAvgStats = sum.gpuAvg
                    self.powerSysStats = sum.powerSys
                    self.allSensorStats = sum.sensors
                }
            } else {
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.latest = snap
                }
            }
        }
    }

    func resetStats() {
        stats.reset()
        pollOnce()
    }

    func exportCsv() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.commaSeparatedText]
        panel.nameFieldStringValue = "ilyas-thermal-suite.csv"
        panel.title = "Export Thermal Telemetry CSV"
        if panel.runModal() == .OK, let url = panel.url {
            do {
                try stats.exportCsv(to: url, fahrenheit: fahrenheit)
                footerMessage = "Exported CSV to \(url.path)"
            } catch {
                footerMessage = "Export failed: \(error.localizedDescription)"
            }
        }
    }
}
