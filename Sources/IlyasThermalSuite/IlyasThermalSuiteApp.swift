import AppKit
import SwiftUI

@main
struct IlyasThermalSuiteApp: App {
    @State private var vm = TelemetryViewModel()
    @Environment(\.openWindow) private var openWindow

    init() {
        if CommandLine.arguments.contains("--self-test") {
            let sampler = HardwareSampler()
            let stats = StatsEngine()
            let info = sampler.machineInfo
            print(String(format: "Machine: %@ | %@ | %d cores (%dP/%dE) | %.1f GB",
                info.modelName, info.chipName, info.totalCores, info.perfCores, info.effCores, info.totalMemoryGB))
            _ = sampler.sample(into: stats)
            Thread.sleep(forTimeInterval: 0.25)
            let snap = sampler.sample(into: stats)
            print(String(format: "Sensors=%d | CPU Avg=%.2fC Peak=%.2fC | GPU Avg=%.2fC | SoC=%.2fC | SSD=%.2fC | Bat=%.2fC",
                snap.sensorCount, snap.cpuDieAvgC, snap.cpuDiePeakC, snap.gpuAvgC, snap.socAvgC, snap.ssdTempC, snap.batteryTempC))
            print(String(format: "CPU Load=%.1f%% (U:%.1f%% S:%.1f%%) | Mem=%.2f/%.1f GB | Power=%.2fW (CPU=%.2fW) | Fans=%d | State=%@",
                snap.cpu.totalPercent, snap.cpu.userPercent, snap.cpu.systemPercent, snap.memory.usedGB, snap.memory.totalGB,
                snap.power.systemWatts, snap.power.cpuPackageWatts, snap.fans.count, snap.thermalState.label))
            Foundation.exit(0)
        }
    }

    var body: some Scene {
        Window("Ilya’s Thermal Suite", id: "dashboard") {
            ContentView(vm: vm)
                .preferredColorScheme(.dark)
                .frame(minWidth: 1060, minHeight: 740)
        }
        .defaultSize(width: 1180, height: 820)
        .windowStyle(.hiddenTitleBar)

        MenuBarExtra {
            if let s = vm.latest {
                Text("CPU: \(AppTheme.fmtTemp(s.cpuDieAvgC, fahrenheit: vm.fahrenheit)) (Peak \(AppTheme.fmtTemp(s.cpuDiePeakC, fahrenheit: vm.fahrenheit))) • \(String(format: "%.0f%%", s.cpu.totalPercent))")
                Text("GPU: \(AppTheme.fmtTemp(s.gpuAvgC, fahrenheit: vm.fahrenheit)) • SoC: \(AppTheme.fmtTemp(s.socAvgC, fahrenheit: vm.fahrenheit))")
                if s.fans.isEmpty {
                    Text("Cooling: Fanless")
                } else if s.fans.count == 1 {
                    Text(String(format: "Fan: %.0f RPM", s.fans[0].rpm))
                } else {
                    Text(String(format: "Fans: L %.0f / R %.0f RPM", s.fans[0].rpm, s.fans[1].rpm))
                }
                Text(String(format: "Power: %.1f W • Mem %.1f/%.0f GB", s.power.systemWatts, s.memory.usedGB, s.memory.totalGB))
                Divider()
            } else {
                Text("Reading sensors...")
                Divider()
            }
            Button("Show Dashboard") {
                NSApplication.shared.activate(ignoringOtherApps: true)
                openWindow(id: "dashboard")
            }
            Button("Toggle °C / °F") {
                vm.fahrenheit.toggle()
            }
            Divider()
            Button("Quit Ilya’s Thermal Suite") {
                NSApplication.shared.terminate(nil)
            }
            .keyboardShortcut("q")
        } label: {
            let txt = vm.latest.map { String(format: "%.0f°", AppTheme.conv($0.cpuDieAvgC, fahrenheit: vm.fahrenheit)) } ?? "--°"
            HStack(spacing: 3) {
                Image(systemName: "thermometer.medium")
                Text(txt).monospacedDigit()
            }
        }
    }
}
