import Foundation

final class StatsEngine: @unchecked Sendable {
    static let maxHistory = 600
    private static let winCap = 180
    private static let sparkCap = 60

    private final class Accumulator {
        let id: String
        let name: String
        let category: SensorCategory
        var count = 0
        var current = 0.0
        var minVal = Double.infinity
        var maxVal = -Double.infinity
        var mean = 0.0
        var m2 = 0.0

        private var ring = [Double](repeating: 0, count: StatsEngine.winCap)
        private var times = [Double](repeating: 0, count: StatsEngine.winCap)
        private var head = 0
        private var filled = 0

        init(id: String, name: String, category: SensorCategory) {
            self.id = id
            self.name = name
            self.category = category
        }

        func add(_ value: Double, atEpoch ts: Double) {
            current = value
            count += 1
            if value < minVal { minVal = value }
            if value > maxVal { maxVal = value }
            let delta = value - mean
            mean += delta / Double(count)
            m2 += delta * (value - mean)

            ring[head] = value
            times[head] = ts
            head = (head + 1) % StatsEngine.winCap
            if filled < StatsEngine.winCap { filled += 1 }
        }

        func summarize(scratch: inout [Double], includeSparkline: Bool) -> StatSummary {
            let stdDev = count > 1 ? sqrt(max(0, m2 / Double(count - 1))) : 0
            var p95 = current
            var trend = 0.0

            if filled > 0 {
                scratch.removeAll(keepingCapacity: true)
                let start = (head - filled + StatsEngine.winCap) % StatsEngine.winCap
                for i in 0..<filled {
                    scratch.append(ring[(start + i) % StatsEngine.winCap])
                }
                scratch.sort()
                let pos = 0.95 * Double(filled - 1)
                let lo = Int(floor(pos))
                let hi = Int(ceil(pos))
                p95 = scratch[lo] + (pos - Double(lo)) * (scratch[hi] - scratch[lo])

                if filled >= 4 {
                    let lookback = min(filled, 20)
                    let idx0 = (head - lookback + StatsEngine.winCap) % StatsEngine.winCap
                    let idx1 = (idx0 + 1) % StatsEngine.winCap
                    let idxN1 = (head - 1 + StatsEngine.winCap) % StatsEngine.winCap
                    let idxN2 = (head - 2 + StatsEngine.winCap) % StatsEngine.winCap
                    let dtMin = (times[idxN1] - times[idx0]) / 60.0
                    if dtMin > 0.03 {
                        let vStart = (ring[idx0] + ring[idx1]) * 0.5
                        let vEnd = (ring[idxN1] + ring[idxN2]) * 0.5
                        trend = (vEnd - vStart) / dtMin
                    }
                }
            }

            var spark: [Double] = []
            if includeSparkline && filled > 0 {
                let sc = min(filled, StatsEngine.sparkCap)
                spark.reserveCapacity(sc)
                let s0 = (head - sc + StatsEngine.winCap) % StatsEngine.winCap
                for i in 0..<sc {
                    spark.append(ring[(s0 + i) % StatsEngine.winCap])
                }
            }

            return StatSummary(
                id: id, name: name, category: category,
                current: current, min: minVal.isFinite ? minVal : current,
                max: maxVal.isFinite ? maxVal : current, mean: mean,
                stdDev: stdDev, p95: p95, trendPerMin: trend,
                sampleCount: count, recentValues: spark
            )
        }
    }

    private let lock = NSLock()
    private var historyRing: [HistoryPoint?] = Array(repeating: nil, count: maxHistory)
    private var histHead = 0
    private var histCount = 0
    private var seqId: UInt64 = 0

    private var sensorOrder: [String] = []
    private var sensorAccs: [String: Accumulator] = [:]
    private var sortScratch: [Double] = Array(repeating: 0, count: winCap)

    private var cpuAvgAcc = Accumulator(id: "_CPU_AVG", name: "CPU Die Average", category: .cpuPCore)
    private var cpuPeakAcc = Accumulator(id: "_CPU_PEAK", name: "CPU Die Hotspot", category: .cpuPCore)
    private var gpuAvgAcc = Accumulator(id: "_GPU_AVG", name: "GPU Average", category: .gpu)
    private var powerSysAcc = Accumulator(id: "_PWR_SYS", name: "System Power", category: .socAne)

    func record(
        sensors: [SensorReading],
        fans: [FanReading],
        power: PowerReading,
        cpu: CpuReading,
        memory: MemoryReading,
        battery: BatteryReading,
        thermalState: AppThermalState
    ) -> TelemetrySnapshot {
        lock.lock()
        defer { lock.unlock() }

        let now = Date()
        let epoch = now.timeIntervalSince1970
        var cpuSum = 0.0, cpuCnt = 0.0, cpuPeak = 0.0
        var gpuSum = 0.0, gpuCnt = 0.0, gpuPeak = 0.0
        var socSum = 0.0, socCnt = 0.0
        var ssdSum = 0.0, ssdCnt = 0.0
        var batSum = 0.0, batCnt = 0.0

        for r in sensors {
            let k = r.def.key
            let c = r.celsius
            let isDieAgg = (k == "TCMb" || k == "TCMz" || k == "TC0D" || k == "TC0P" || k == "TC0E" || k == "TC0F" || k == "TC0H" || k == "TCXC" || k == "TCXc")
            if (r.def.category == .cpuPCore || r.def.category == .cpuECore) && !isDieAgg {
                cpuSum += c; cpuCnt += 1
                if c > cpuPeak { cpuPeak = c }
            } else if k == "TCMz" || k == "TCXC" || k == "TCXc" {
                if c > cpuPeak { cpuPeak = c }
            } else if isDieAgg && cpuCnt == 0 {
                cpuSum += c; cpuCnt += 1
                if c > cpuPeak { cpuPeak = c }
            } else if r.def.category == .gpu {
                gpuSum += c; gpuCnt += 1
                if c > gpuPeak { gpuPeak = c }
            } else if r.def.category == .socAne {
                socSum += c; socCnt += 1
            } else if k.hasPrefix("TH") || k.hasPrefix("HID") && r.def.category == .memorySsd {
                ssdSum += c; ssdCnt += 1
            } else if r.def.category == .battery {
                batSum += c; batCnt += 1
            }
            if sensorAccs[k] == nil {
                sensorOrder.append(k)
                sensorAccs[k] = Accumulator(id: k, name: r.def.name, category: r.def.category)
            }
            sensorAccs[k]?.add(c, atEpoch: epoch)
        }

        let cpuAvg = cpuCnt > 0 ? cpuSum / cpuCnt : 0
        let gpuAvg = gpuCnt > 0 ? gpuSum / gpuCnt : 0
        let socAvg = socCnt > 0 ? socSum / socCnt : 0
        let ssdAvg = ssdCnt > 0 ? ssdSum / ssdCnt : 0
        let batAvg = batCnt > 0 ? batSum / batCnt : 0

        if cpuAvg > 0 { cpuAvgAcc.add(cpuAvg, atEpoch: epoch) }
        if cpuPeak > 0 { cpuPeakAcc.add(cpuPeak, atEpoch: epoch) }
        if gpuAvg > 0 { gpuAvgAcc.add(gpuAvg, atEpoch: epoch) }
        powerSysAcc.add(power.systemWatts, atEpoch: epoch)

        seqId &+= 1
        let pt = HistoryPoint(
            id: seqId, timestamp: now,
            cpuDieAvgC: cpuAvg, cpuDiePeakC: cpuPeak, gpuAvgC: gpuAvg,
            socAvgC: socAvg, ssdTempC: ssdAvg, batteryTempC: batAvg,
            cpuLoadPct: cpu.totalPercent, systemWatts: power.systemWatts, cpuPkgWatts: power.cpuPackageWatts,
            fan0Rpm: fans.count > 0 ? fans[0].rpm : 0,
            fan1Rpm: fans.count > 1 ? fans[1].rpm : 0,
            memUsedGB: memory.usedGB, thermalState: thermalState
        )
        historyRing[histHead] = pt
        histHead = (histHead + 1) % Self.maxHistory
        if histCount < Self.maxHistory { histCount += 1 }

        return TelemetrySnapshot(
            timestamp: now,
            cpuDieAvgC: cpuAvg, cpuDiePeakC: cpuPeak,
            gpuAvgC: gpuAvg, gpuPeakC: gpuPeak,
            socAvgC: socAvg, ssdTempC: ssdAvg, batteryTempC: batAvg,
            thermalState: thermalState,
            sensorCount: sensors.count, fans: fans, power: power,
            cpu: cpu, memory: memory, battery: battery
        )
    }

    func reset() {
        lock.lock()
        defer { lock.unlock() }
        historyRing = Array(repeating: nil, count: Self.maxHistory)
        histHead = 0; histCount = 0; seqId = 0
        sensorOrder.removeAll()
        sensorAccs.removeAll()
        cpuAvgAcc = Accumulator(id: "_CPU_AVG", name: "CPU Die Average", category: .cpuPCore)
        cpuPeakAcc = Accumulator(id: "_CPU_PEAK", name: "CPU Die Hotspot", category: .cpuPCore)
        gpuAvgAcc = Accumulator(id: "_GPU_AVG", name: "GPU Average", category: .gpu)
        powerSysAcc = Accumulator(id: "_PWR_SYS", name: "System Power", category: .socAne)
    }

    func snapshotHistory() -> [HistoryPoint] {
        lock.lock(); defer { lock.unlock() }
        var out: [HistoryPoint] = []
        out.reserveCapacity(histCount)
        let start = (histHead - histCount + Self.maxHistory) % Self.maxHistory
        for i in 0..<histCount {
            if let pt = historyRing[(start + i) % Self.maxHistory] { out.append(pt) }
        }
        return out
    }

    func summary(includeSensors: Bool) -> (cpuAvg: StatSummary, cpuPeak: StatSummary, gpuAvg: StatSummary, powerSys: StatSummary, sensors: [StatSummary]) {
        lock.lock(); defer { lock.unlock() }
        let ca = cpuAvgAcc.summarize(scratch: &sortScratch, includeSparkline: includeSensors)
        let cp = cpuPeakAcc.summarize(scratch: &sortScratch, includeSparkline: false)
        let ga = gpuAvgAcc.summarize(scratch: &sortScratch, includeSparkline: includeSensors)
        let ps = powerSysAcc.summarize(scratch: &sortScratch, includeSparkline: includeSensors)
        var list: [StatSummary] = []
        if includeSensors {
            list.reserveCapacity(sensorOrder.count)
            for k in sensorOrder {
                if let acc = sensorAccs[k] {
                    list.append(acc.summarize(scratch: &sortScratch, includeSparkline: true))
                }
            }
        }
        return (ca, cp, ga, ps, list)
    }

    func exportCsv(to url: URL, fahrenheit: Bool) throws {
        let snaps = snapshotHistory()
        let u = fahrenheit ? "F" : "C"
        let df = ISO8601DateFormatter()
        var out = "Timestamp,CPU_Die_Avg_\(u),CPU_Hotspot_\(u),GPU_Avg_\(u),SoC_Avg_\(u),SSD_\(u),Battery_\(u),CPU_Load_Pct,System_Watts,CPU_Pkg_Watts,Fan0_RPM,Fan1_RPM,Memory_Used_GB,Thermal_State\n"
        out.reserveCapacity(snaps.count * 96 + 160)
        for s in snaps {
            out += String(format: "%@,%.2f,%.2f,%.2f,%.2f,%.2f,%.2f,%.1f,%.2f,%.2f,%.0f,%.0f,%.2f,%@\n",
                df.string(from: s.timestamp),
                AppTheme.conv(s.cpuDieAvgC, fahrenheit: fahrenheit),
                AppTheme.conv(s.cpuDiePeakC, fahrenheit: fahrenheit),
                AppTheme.conv(s.gpuAvgC, fahrenheit: fahrenheit),
                AppTheme.conv(s.socAvgC, fahrenheit: fahrenheit),
                AppTheme.conv(s.ssdTempC, fahrenheit: fahrenheit),
                AppTheme.conv(s.batteryTempC, fahrenheit: fahrenheit),
                s.cpuLoadPct, s.systemWatts, s.cpuPkgWatts,
                s.fan0Rpm, s.fan1Rpm, s.memUsedGB, s.thermalState.label
            )
        }
        try out.write(to: url, atomically: true, encoding: .utf8)
    }
}

