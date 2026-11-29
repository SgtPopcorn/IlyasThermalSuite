import SwiftUI

struct ContentView: View {
    @Bindable var vm: TelemetryViewModel

    var body: some View {
        VStack(spacing: 12) {
            headerBar
            kpiRow
            middleSplit
            sensorTableCard
            footerBar
        }
        .padding(.horizontal, 16)
        .padding(.top, 12)
        .padding(.bottom, 10)
        .background(AppTheme.bgWindow)
        .onAppear { vm.syncWindowVisibility() }
    }

    private var headerBar: some View {
        HStack(spacing: 10) {
            Text("Ilya’s Thermal Suite")
                .font(.system(size: 17, weight: .bold))
                .foregroundStyle(AppTheme.textPrimary)

            let coreSummary = vm.machineInfo.isAppleSilicon
                ? "\(vm.machineInfo.totalCores)-Core (\(vm.machineInfo.perfCores)P/\(vm.machineInfo.effCores)E)"
                : "\(vm.machineInfo.physicalCores)C / \(vm.machineInfo.totalCores)T"
            Text(String(format: "%@ • %@ • %.0f GB",
                        vm.machineInfo.chipName, coreSummary, vm.machineInfo.totalMemoryGB))
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(AppTheme.textSecondary)
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .background(Capsule().fill(AppTheme.bgCardAlt))

            let ts = vm.latest?.thermalState ?? .nominal
            Text("Thermal: \(ts.label)")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(ts.color)
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .background(Capsule().fill(ts.color.opacity(0.16)))

            Spacer()

            HStack(spacing: 8) {
                Picker("Rate", selection: $vm.intervalSeconds) {
                    Text("0.5s").tag(0.5)
                    Text("1s").tag(1.0)
                    Text("2s").tag(2.0)
                    Text("5s").tag(5.0)
                }
                .labelsHidden()
                .frame(width: 72)

                Button(vm.fahrenheit ? "°F" : "°C") { vm.fahrenheit.toggle() }
                    .buttonStyle(.bordered)
                Button(vm.paused ? "Resume" : "Pause") { vm.paused.toggle() }
                    .buttonStyle(.bordered)
                Button("Reset") { vm.resetStats() }
                    .buttonStyle(.bordered)
                Button("Export CSV") { vm.exportCsv() }
                    .buttonStyle(.bordered)
            }
            .controlSize(.small)
        }
    }

    private var kpiRow: some View {
        let s = vm.latest
        let f = vm.fahrenheit
        return HStack(spacing: 12) {
            CardContainer {
                VStack(alignment: .leading, spacing: 4) {
                    Text("CPU DIE TEMP").font(.system(size: 10.5, weight: .bold)).foregroundStyle(AppTheme.textSecondary)
                    Text(s.map { AppTheme.fmtTemp($0.cpuDieAvgC, fahrenheit: f) } ?? "--")
                        .font(.system(size: 28, weight: .bold, design: .rounded)).monospacedDigit()
                        .foregroundStyle(s.map { AppTheme.tempColor($0.cpuDieAvgC) } ?? AppTheme.cyan)
                    Text(s.map { String(format: "Hotspot: %@ • Headroom: %.0f°C",
                                        AppTheme.fmtTemp($0.cpuDiePeakC, fahrenheit: f), max(0, 100 - $0.cpuDiePeakC)) } ?? "Hotspot: --")
                        .font(.system(size: 11)).foregroundStyle(AppTheme.textSecondary)
                    SparklineView(values: vm.cpuAvgStats?.recentValues ?? [],
                                  color: s.map { AppTheme.tempColor($0.cpuDieAvgC) } ?? AppTheme.cyan).frame(height: 26)
                    if let avg = vm.cpuAvgStats, let pk = vm.cpuPeakStats {
                        Text(String(format: "Min %.1f°  Avg %.1f°  Max %.1f°  P95 %.1f°",
                                    AppTheme.conv(avg.min, fahrenheit: f), AppTheme.conv(avg.mean, fahrenheit: f),
                                    AppTheme.conv(avg.max, fahrenheit: f), AppTheme.conv(pk.p95, fahrenheit: f)))
                            .font(.system(size: 10.5, design: .monospaced)).foregroundStyle(AppTheme.textMuted)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }

            CardContainer {
                VStack(alignment: .leading, spacing: 4) {
                    Text("GPU & SOC TEMP").font(.system(size: 10.5, weight: .bold)).foregroundStyle(AppTheme.textSecondary)
                    Text(s.map { AppTheme.fmtTemp($0.gpuAvgC, fahrenheit: f) } ?? "--")
                        .font(.system(size: 28, weight: .bold, design: .rounded)).monospacedDigit()
                        .foregroundStyle(s.map { AppTheme.tempColor($0.gpuAvgC) } ?? AppTheme.purple)
                    Text(s.map { "SoC: \(AppTheme.fmtTemp($0.socAvgC, fahrenheit: f)) • SSD: \(AppTheme.fmtTemp($0.ssdTempC, fahrenheit: f))" } ?? "SoC: -- • SSD: --")
                        .font(.system(size: 11)).foregroundStyle(AppTheme.textSecondary)
                    SparklineView(values: vm.gpuAvgStats?.recentValues ?? [],
                                  color: s.map { AppTheme.tempColor($0.gpuAvgC) } ?? AppTheme.purple).frame(height: 26)
                    if let g = vm.gpuAvgStats, let s = s {
                        Text(String(format: "Min %.1f°  Avg %.1f°  Max %.1f°  Bat %@",
                                    AppTheme.conv(g.min, fahrenheit: f), AppTheme.conv(g.mean, fahrenheit: f),
                                    AppTheme.conv(g.max, fahrenheit: f), AppTheme.fmtTemp(s.batteryTempC, fahrenheit: f)))
                            .font(.system(size: 10.5, design: .monospaced)).foregroundStyle(AppTheme.textMuted)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }

            CardContainer {
                let fans = s?.fans ?? []
                let f0 = fans.count > 0 ? fans[0].rpm : 0
                let f1 = fans.count > 1 ? fans[1].rpm : 0
                let p0 = fans.count > 0 ? fans[0].percent : 0
                let p1 = fans.count > 1 ? fans[1].percent : 0
                let maxF = fans.map(\.rpm).max() ?? 0
                let avgF = fans.isEmpty ? 0 : fans.map(\.rpm).reduce(0, +) / Double(fans.count)
                VStack(alignment: .leading, spacing: 5) {
                    Text("COOLING FANS").font(.system(size: 10.5, weight: .bold)).foregroundStyle(AppTheme.textSecondary)
                    Text(fans.isEmpty ? "Fanless" : (maxF < 50 ? "0 RPM" : String(format: "%.0f RPM", avgF)))
                        .font(.system(size: 28, weight: .bold, design: .rounded)).monospacedDigit()
                        .foregroundStyle(fans.isEmpty || maxF < 50 ? AppTheme.green : (maxF > 3000 ? AppTheme.orange : AppTheme.cyan))
                    if fans.isEmpty {
                        Text("No internal cooling fans").font(.system(size: 11)).foregroundStyle(AppTheme.textSecondary)
                        Spacer().frame(height: 24)
                        Text("Passive chassis dissipation").font(.system(size: 10.5, design: .monospaced)).foregroundStyle(AppTheme.textMuted)
                    } else if fans.count == 1 {
                        Text(String(format: "Fan 1: %.0f RPM (%.0f%%)", f0, p0)).font(.system(size: 11)).foregroundStyle(AppTheme.textSecondary)
                        VStack(spacing: 5) {
                            ProgressView(value: p0, total: 100).tint(AppTheme.cyan)
                        }.frame(height: 24)
                        Text(maxF < 50 ? "Zero-RPM passive cooling active" : String(format: "Active cooling • %.0f RPM", maxF))
                            .font(.system(size: 10.5, design: .monospaced)).foregroundStyle(AppTheme.textMuted)
                    } else {
                        Text(String(format: "Left: %.0f RPM (%.0f%%) • Right: %.0f RPM (%.0f%%)", f0, p0, f1, p1))
                            .font(.system(size: 11)).foregroundStyle(AppTheme.textSecondary)
                        VStack(spacing: 5) {
                            ProgressView(value: p0, total: 100).tint(AppTheme.cyan)
                            ProgressView(value: p1, total: 100).tint(AppTheme.purple)
                        }.frame(height: 24)
                        Text(maxF < 50 ? "Zero-RPM passive cooling active" : String(format: "Active cooling • Peak %.0f RPM", maxF))
                            .font(.system(size: 10.5, design: .monospaced)).foregroundStyle(AppTheme.textMuted)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }

            CardContainer {
                VStack(alignment: .leading, spacing: 4) {
                    Text("POWER & SYSTEM").font(.system(size: 10.5, weight: .bold)).foregroundStyle(AppTheme.textSecondary)
                    Text(s.map { String(format: "%.1f W", $0.power.systemWatts) } ?? "-- W")
                        .font(.system(size: 28, weight: .bold, design: .rounded)).monospacedDigit()
                        .foregroundStyle(AppTheme.amber)
                    Text(s.map { String(format: "CPU: %.1f%% • Pkg: %.1f W • DC: %.1f W",
                                        $0.cpu.totalPercent, $0.power.cpuPackageWatts, $0.power.dcInWatts) } ?? "CPU: --")
                        .font(.system(size: 11)).foregroundStyle(AppTheme.textSecondary)
                    SparklineView(values: vm.powerSysStats?.recentValues ?? [], color: AppTheme.amber).frame(height: 26)
                    if let s = s {
                        Text(String(format: "Mem %.1f/%.0f GB • Load %.2f %.2f %.2f",
                                    s.memory.usedGB, s.memory.totalGB, s.cpu.load1m, s.cpu.load5m, s.cpu.load15m))
                            .font(.system(size: 10.5, design: .monospaced)).foregroundStyle(AppTheme.textMuted)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private var middleSplit: some View {
        HStack(spacing: 12) {
            CardContainer {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("REAL-TIME THERMAL & CPU LOAD HISTORY")
                            .font(.system(size: 10.5, weight: .bold))
                            .foregroundStyle(AppTheme.textSecondary)
                        Spacer()
                        HStack(spacing: 12) {
                            legendDot("CPU Hotspot", AppTheme.orange)
                            legendDot("CPU Avg", AppTheme.cyan)
                            legendDot("GPU Avg", AppTheme.purple)
                            Toggle("CPU Load %", isOn: $vm.showCpuLoad)
                                .toggleStyle(.checkbox)
                                .font(.system(size: 11))
                                .foregroundStyle(AppTheme.green)
                        }
                    }
                    ThermalHistoryChart(
                        history: vm.history,
                        fahrenheit: vm.fahrenheit,
                        showCpuLoad: vm.showCpuLoad,
                        cpuP95C: vm.cpuPeakStats?.p95 ?? 0
                    )
                    .frame(height: 220)
                }
            }

            CardContainer {
                VStack(alignment: .leading, spacing: 8) {
                    let coreHdr = vm.machineInfo.isAppleSilicon
                        ? "\(vm.machineInfo.chipName.uppercased()) CORES (\(vm.machineInfo.effCores)E + \(vm.machineInfo.perfCores)P)"
                        : "CPU THREADS (\(vm.machineInfo.physicalCores)C / \(vm.machineInfo.totalCores)T)"
                    Text(coreHdr)
                        .font(.system(size: 10.5, weight: .bold))
                        .foregroundStyle(AppTheme.textSecondary)
                    CoreClusterView(cores: vm.latest?.cpu.cores ?? [], fahrenheit: vm.fahrenheit)
                    Spacer(minLength: 0)
                }
            }
            .frame(width: 315)
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private var sensorTableCard: some View {
        let f = vm.fahrenheit
        return CardContainer {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 10) {
                    Text("ALL HARDWARE THERMAL SENSORS & STATISTICS")
                        .font(.system(size: 10.5, weight: .bold))
                        .foregroundStyle(AppTheme.textSecondary)
                    Spacer()
                    Picker("Category", selection: $vm.selectedCategory) {
                        Text("All Categories").tag(Optional<SensorCategory>.none)
                        ForEach(SensorCategory.allCases) { cat in
                            Text(cat.rawValue).tag(Optional(cat))
                        }
                    }
                    .labelsHidden()
                    .frame(width: 150)

                    TextField("Filter sensor...", text: $vm.searchQuery)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 160)
                }
                .controlSize(.small)

                Table(vm.filteredSensors, sortOrder: $vm.sortOrder) {
                    TableColumn("Sensor", value: \.name) { s in
                        Text("\(s.name) (\(s.id))")
                            .font(.system(size: 11.5))
                            .foregroundStyle(AppTheme.textPrimary)
                    }
                    .width(min: 170, ideal: 215)

                    TableColumn("Category", value: \.categoryName) { s in
                        Text(s.category.rawValue)
                            .font(.system(size: 11))
                            .foregroundStyle(AppTheme.textSecondary)
                    }
                    .width(min: 95, ideal: 115)

                    TableColumn("Current", value: \.current) { s in
                        Text(String(format: "%.1f°", AppTheme.conv(s.current, fahrenheit: f)))
                            .font(.system(size: 11.5, weight: .bold, design: .monospaced))
                            .foregroundStyle(AppTheme.tempColor(s.current))
                    }
                    .width(min: 62, ideal: 70)

                    TableColumn("Min", value: \.min) { s in monoNum(AppTheme.conv(s.min, fahrenheit: f)) }
                        .width(min: 55, ideal: 64)
                    TableColumn("Avg", value: \.mean) { s in monoNum(AppTheme.conv(s.mean, fahrenheit: f)) }
                        .width(min: 55, ideal: 64)
                    TableColumn("Max", value: \.max) { s in monoNum(AppTheme.conv(s.max, fahrenheit: f)) }
                        .width(min: 55, ideal: 64)
                    TableColumn("P95", value: \.p95) { s in monoNum(AppTheme.conv(s.p95, fahrenheit: f)) }
                        .width(min: 55, ideal: 64)

                    TableColumn("σ", value: \.stdDev) { s in
                        let sd = f ? s.stdDev * 9.0 / 5.0 : s.stdDev
                        Text(String(format: "%.2f°", sd))
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(AppTheme.textSecondary)
                    }
                    .width(min: 55, ideal: 62)

                    TableColumn("Trend", value: \.trendPerMin) { s in
                        let tr = f ? s.trendPerMin * 9.0 / 5.0 : s.trendPerMin
                        let arrow = tr > 0.4 ? "▲ +" : (tr < -0.4 ? "▼ " : "• ")
                        Text(String(format: "%@%.1f/m", arrow, tr))
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(tr > 0.6 ? AppTheme.orange : (tr < -0.6 ? AppTheme.cyan : AppTheme.textMuted))
                    }
                    .width(min: 68, ideal: 80)
                }
                .scrollContentBackground(.hidden)
                .background(AppTheme.bgCardAlt.opacity(0.4))
                .clipShape(RoundedRectangle(cornerRadius: 8))
            }
        }
    }

    private var footerBar: some View {
        HStack {
            if let s = vm.latest {
                let bat = s.battery.present
                    ? String(format: "Battery: %d%% (%@, %d cycles)", s.battery.percent,
                             s.battery.charging ? "Charging" : (s.battery.externalConnected ? "AC" : "Battery"),
                             s.battery.cycleCount)
                    : ""
                let samples = vm.cpuAvgStats?.sampleCount ?? 0
                Text("Samples: \(samples)  •  Sensors: \(s.sensorCount)  •  \(bat)")
            } else {
                Text("Initializing hardware sensors...")
            }
            Spacer()
            if !vm.footerMessage.isEmpty {
                Text(vm.footerMessage).foregroundStyle(AppTheme.cyan)
            }
        }
        .font(.system(size: 10.5, design: .monospaced))
        .foregroundStyle(AppTheme.textMuted)
    }

    private func monoNum(_ val: Double) -> some View {
        Text(String(format: "%.1f°", val))
            .font(.system(size: 11, design: .monospaced))
            .foregroundStyle(AppTheme.textSecondary)
    }

    private func legendDot(_ title: String, _ color: Color) -> some View {
        HStack(spacing: 5) {
            Circle().fill(color).frame(width: 7, height: 7)
            Text(title).font(.system(size: 11)).foregroundStyle(AppTheme.textSecondary)
        }
    }
}

