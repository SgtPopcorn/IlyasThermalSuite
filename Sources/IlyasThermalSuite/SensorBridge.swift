import CSensors
import Foundation

final class HardwareSampler: @unchecked Sendable {
    private let ctx: OpaquePointer
    let machineInfo: MachineInfo

    private static let smcSensors: [SensorDef] = [
        SensorDef(key: "Tp01", name: "CPU P-Core 1", category: .cpuPCore, source: "SMC"),
        SensorDef(key: "Tp05", name: "CPU P-Core 2", category: .cpuPCore, source: "SMC"),
        SensorDef(key: "Tp09", name: "CPU P-Core 3", category: .cpuPCore, source: "SMC"),
        SensorDef(key: "Tp0D", name: "CPU P-Core 4", category: .cpuPCore, source: "SMC"),
        SensorDef(key: "Tp0H", name: "CPU P-Core 5", category: .cpuPCore, source: "SMC"),
        SensorDef(key: "Tp0L", name: "CPU P-Core 6", category: .cpuPCore, source: "SMC"),
        SensorDef(key: "Tp0P", name: "CPU P-Core 7", category: .cpuPCore, source: "SMC"),
        SensorDef(key: "Tp0T", name: "CPU P-Core 8", category: .cpuPCore, source: "SMC"),
        SensorDef(key: "Tp0X", name: "CPU E-Core 1", category: .cpuECore, source: "SMC"),
        SensorDef(key: "Tp0b", name: "CPU E-Core 2", category: .cpuECore, source: "SMC"),
        SensorDef(key: "TCMb", name: "CPU Die Average", category: .cpuPCore, source: "SMC"),
        SensorDef(key: "TCMz", name: "CPU Die Hotspot", category: .cpuPCore, source: "SMC"),
        SensorDef(key: "Tg04", name: "GPU Cluster 1 Avg", category: .gpu, source: "SMC"),
        SensorDef(key: "Tg05", name: "GPU Cluster 1 Peak", category: .gpu, source: "SMC"),
        SensorDef(key: "Tg0C", name: "GPU Cluster 2 Avg", category: .gpu, source: "SMC"),
        SensorDef(key: "Tg0D", name: "GPU Cluster 2 Peak", category: .gpu, source: "SMC"),
        SensorDef(key: "Te01", name: "Neural Engine / Media", category: .socAne, source: "SMC"),
        SensorDef(key: "Te02", name: "Neural Engine Peak", category: .socAne, source: "SMC"),
        SensorDef(key: "Ts01", name: "SoC Package 1", category: .socAne, source: "SMC"),
        SensorDef(key: "Ts05", name: "SoC Package 2", category: .socAne, source: "SMC"),
        SensorDef(key: "Th02", name: "SoC Heatsink Primary", category: .socAne, source: "SMC"),
        SensorDef(key: "Th09", name: "SoC Heatsink Secondary", category: .socAne, source: "SMC"),
        SensorDef(key: "Tm01", name: "Unified Memory (LPDDR5) 1", category: .memorySsd, source: "SMC"),
        SensorDef(key: "Tm05", name: "Unified Memory (LPDDR5) 2", category: .memorySsd, source: "SMC"),
        SensorDef(key: "TH0a", name: "NAND Flash SSD 1", category: .memorySsd, source: "SMC"),
        SensorDef(key: "TH0b", name: "NAND Flash SSD 2", category: .memorySsd, source: "SMC"),
        SensorDef(key: "TH1a", name: "NAND Flash SSD 3", category: .memorySsd, source: "SMC"),
        SensorDef(key: "TaLT", name: "Airflow Left", category: .boardAirflow, source: "SMC"),
        SensorDef(key: "TaRT", name: "Airflow Right", category: .boardAirflow, source: "SMC"),
        SensorDef(key: "Ts0P", name: "Palm Rest Left", category: .boardAirflow, source: "SMC"),
        SensorDef(key: "Ts1P", name: "Palm Rest Right", category: .boardAirflow, source: "SMC"),
        SensorDef(key: "TW0P", name: "Wireless / Airport", category: .boardAirflow, source: "SMC"),
        SensorDef(key: "TCHP", name: "Charging / PMU", category: .boardAirflow, source: "SMC"),
        SensorDef(key: "TB0T", name: "Battery Cell 0", category: .battery, source: "SMC"),
        SensorDef(key: "TB1T", name: "Battery Cell 1", category: .battery, source: "SMC"),
        SensorDef(key: "TB2T", name: "Battery Cell 2", category: .battery, source: "SMC")
    ]

    private var rawSample = cs_raw_sample_t()

    init() {
        let cKeys = Self.smcSensors.map { strdup($0.key) }
        defer { cKeys.forEach { free($0) } }
        self.ctx = cKeys.withUnsafeBufferPointer { kBuf in
            let ptrs = kBuf.map { UnsafePointer($0) }
            return ptrs.withUnsafeBufferPointer { pBuf in
                cs_create(pBuf.baseAddress, Int32(Self.smcSensors.count))
            }
        }
        let mi = cs_get_machine_info(ctx)
        let model = withUnsafePointer(to: mi.model_name) {
            $0.withMemoryRebound(to: CChar.self, capacity: 64) { String(cString: $0) }
        }
        let chip = withUnsafePointer(to: mi.chip_name) {
            $0.withMemoryRebound(to: CChar.self, capacity: 64) { String(cString: $0) }
        }
        self.machineInfo = MachineInfo(
            modelName: model,
            chipName: chip,
            totalCores: Int(mi.total_cores),
            perfCores: Int(mi.perf_cores),
            effCores: Int(mi.eff_cores),
            totalMemoryGB: mi.total_memory_gb
        )
    }

    deinit {
        cs_destroy(ctx)
    }

    func sample(into stats: StatsEngine, fullSensors: Bool = true) -> TelemetrySnapshot {
        cs_poll(ctx, &rawSample, fullSensors)

        var sensors: [SensorReading] = []
        sensors.reserveCapacity(Self.smcSensors.count + 2)

        let smcTemps = withUnsafePointer(to: rawSample.smc_temps) {
            $0.withMemoryRebound(to: Double.self, capacity: Int(CS_MAX_SMC_SENSORS)) {
                Array(UnsafeBufferPointer(start: $0, count: Self.smcSensors.count))
            }
        }
        let smcValid = withUnsafePointer(to: rawSample.smc_valid) {
            $0.withMemoryRebound(to: Bool.self, capacity: Int(CS_MAX_SMC_SENSORS)) {
                Array(UnsafeBufferPointer(start: $0, count: Self.smcSensors.count))
            }
        }

        for i in 0..<Self.smcSensors.count where smcValid[i] {
            sensors.append(SensorReading(def: Self.smcSensors[i], celsius: smcTemps[i]))
        }

        let fanCount = Int(rawSample.fan_count)
        let rawFans = withUnsafePointer(to: rawSample.fans) {
            $0.withMemoryRebound(to: cs_fan_t.self, capacity: Int(CS_MAX_FANS)) {
                Array(UnsafeBufferPointer(start: $0, count: fanCount))
            }
        }
        var fans: [FanReading] = []
        fans.reserveCapacity(fanCount)
        for i in 0..<fanCount where rawFans[i].valid {
            let label = fanCount == 2 ? (i == 0 ? "Left Fan" : "Right Fan") : "Fan \(i + 1)"
            fans.append(FanReading(id: i, name: label, rpm: rawFans[i].rpm, minRpm: rawFans[i].min_rpm, maxRpm: rawFans[i].max_rpm))
        }

        let power = PowerReading(
            systemWatts: rawSample.power.system_watts,
            cpuPackageWatts: rawSample.power.cpu_pkg_watts,
            socWatts: rawSample.power.soc_watts,
            memWatts: rawSample.power.mem_watts,
            dcInWatts: rawSample.power.dcin_watts
        )

        let effCnt = machineInfo.effCores
        let nCores = Int(rawSample.cpu.core_count)
        let pcts = withUnsafePointer(to: rawSample.cpu.core_pct) {
            $0.withMemoryRebound(to: Double.self, capacity: Int(CS_MAX_CORES)) {
                Array(UnsafeBufferPointer(start: $0, count: nCores))
            }
        }
        var cores: [CpuCoreSample] = []
        cores.reserveCapacity(nCores)
        for i in 0..<nCores {
            let isP = i >= effCnt
            let label = isP ? "P\(i - effCnt + 1)" : "E\(i + 1)"
            let slot = isP ? min(i - effCnt, 7) : (8 + min(i, 1))
            let tempC = smcValid[slot] ? smcTemps[slot] : 0
            cores.append(CpuCoreSample(id: i, label: label, isPerformance: isP, loadPercent: pcts[i], tempCelsius: tempC))
        }
        let cpu = CpuReading(
            totalPercent: rawSample.cpu.total_pct,
            userPercent: rawSample.cpu.user_pct,
            systemPercent: rawSample.cpu.system_pct,
            idlePercent: rawSample.cpu.idle_pct,
            cores: cores,
            load1m: rawSample.cpu.load1m,
            load5m: rawSample.cpu.load5m,
            load15m: rawSample.cpu.load15m
        )

        let m = rawSample.memory
        let mem = MemoryReading(
            totalGB: m.total_gb, usedGB: m.used_gb, activeGB: m.active_gb,
            wiredGB: m.wired_gb, compressedGB: m.compressed_gb, freeGB: m.free_gb
        )

        let b = rawSample.battery
        let bat = BatteryReading(
            present: b.present, percent: Int(b.percent), charging: b.charging,
            externalConnected: b.external_connected, watts: b.watts, cycleCount: Int(b.cycle_count)
        )

        let ts = AppThermalState(processInfoState: ProcessInfo.processInfo.thermalState)
        return stats.record(sensors: sensors, fans: fans, power: power, cpu: cpu, memory: mem, battery: bat, thermalState: ts)
    }
}

