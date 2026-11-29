import CSensors
import Foundation

final class HardwareSampler: @unchecked Sendable {
    private let ctx: OpaquePointer
    let machineInfo: MachineInfo
    private let sensorDefs: [SensorDef]
    private let pCoreSlots: [Int]
    private let eCoreSlots: [Int]
    private var rawSample = cs_raw_sample_t()

    init() {
        self.ctx = cs_create()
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
            physicalCores: Int(mi.physical_cores),
            perfCores: Int(mi.perf_cores),
            effCores: Int(mi.eff_cores),
            isAppleSilicon: mi.is_apple_silicon,
            totalMemoryGB: mi.total_memory_gb
        )

        let count = Int(cs_get_sensor_count(ctx))
        var defs: [SensorDef] = []
        defs.reserveCapacity(count)
        var pSlots: [Int] = []
        var eSlots: [Int] = []
        let dieKeys: Set<String> = ["TCMb", "TCMz", "TC0D", "TC0P", "TC0E", "TC0F", "TC0H", "TCXC", "TCXc"]

        for i in 0..<count {
            var d = cs_get_sensor_desc(ctx, Int32(i))
            let key = withUnsafePointer(to: &d.key) {
                $0.withMemoryRebound(to: CChar.self, capacity: 8) { String(cString: $0) }
            }
            let name = withUnsafePointer(to: &d.name) {
                $0.withMemoryRebound(to: CChar.self, capacity: 40) { String(cString: $0) }
            }
            let cat: SensorCategory = switch d.category {
            case 0: .cpuPCore
            case 1: .cpuECore
            case 2: .gpu
            case 3: .socAne
            case 4: .memorySsd
            case 5: .boardAirflow
            default: .battery
            }
            let src = key.hasPrefix("HID") ? "HID" : "SMC"
            defs.append(SensorDef(key: key, name: name, category: cat, source: src))
            if cat == .cpuPCore && !dieKeys.contains(key) {
                pSlots.append(i)
            } else if cat == .cpuECore {
                eSlots.append(i)
            }
        }
        self.sensorDefs = defs
        self.pCoreSlots = pSlots
        self.eCoreSlots = eSlots
    }

    deinit {
        cs_destroy(ctx)
    }

    func sample(into stats: StatsEngine, fullSensors: Bool = true) -> TelemetrySnapshot {
        cs_poll(ctx, &rawSample, fullSensors)

        var sensors: [SensorReading] = []
        sensors.reserveCapacity(sensorDefs.count)

        let smcTemps = withUnsafePointer(to: rawSample.smc_temps) {
            $0.withMemoryRebound(to: Double.self, capacity: Int(CS_MAX_SMC_SENSORS)) {
                Array(UnsafeBufferPointer(start: $0, count: sensorDefs.count))
            }
        }
        let smcValid = withUnsafePointer(to: rawSample.smc_valid) {
            $0.withMemoryRebound(to: Bool.self, capacity: Int(CS_MAX_SMC_SENSORS)) {
                Array(UnsafeBufferPointer(start: $0, count: sensorDefs.count))
            }
        }

        var cpuSum = 0.0
        var cpuCnt = 0
        var dieSum = 0.0
        var dieCnt = 0
        for i in 0..<sensorDefs.count where smcValid[i] {
            let val = smcTemps[i]
            sensors.append(SensorReading(def: sensorDefs[i], celsius: val))
            let k = sensorDefs[i].key
            if sensorDefs[i].category == .cpuPCore || sensorDefs[i].category == .cpuECore {
                if k == "TCMb" || k == "TCMz" || k == "TC0D" || k == "TC0P" || k == "TC0E" || k == "TC0F" || k == "TC0H" || k == "TCXC" || k == "TCXc" {
                    dieSum += val; dieCnt += 1
                } else {
                    cpuSum += val; cpuCnt += 1
                }
            }
        }
        let fallbackCoreTemp = cpuCnt > 0 ? (cpuSum / Double(cpuCnt)) : (dieCnt > 0 ? dieSum / Double(dieCnt) : 0.0)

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
        let threadsPerCore = max(1, nCores / max(1, machineInfo.physicalCores))
        for i in 0..<nCores {
            let isP = !machineInfo.isAppleSilicon || (i >= effCnt)
            let label: String
            if !machineInfo.isAppleSilicon {
                label = threadsPerCore > 1 ? "T\(i + 1)" : "C\(i + 1)"
            } else {
                label = isP ? "P\(i - effCnt + 1)" : "E\(i + 1)"
            }
            var tempC = fallbackCoreTemp
            if isP, !pCoreSlots.isEmpty {
                let pIdx = machineInfo.isAppleSilicon ? (i - effCnt) : (i / threadsPerCore)
                let slot = pCoreSlots[pIdx % pCoreSlots.count]
                if smcValid[slot] { tempC = smcTemps[slot] }
            } else if !isP, !eCoreSlots.isEmpty {
                let slot = eCoreSlots[i % eCoreSlots.count]
                if smcValid[slot] { tempC = smcTemps[slot] }
            }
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

