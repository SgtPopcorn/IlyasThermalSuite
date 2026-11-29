import Foundation
import SwiftUI

enum SensorCategory: String, CaseIterable, Identifiable, Sendable {
    case cpuPCore = "CPU P-Cores"
    case cpuECore = "CPU E-Cores"
    case gpu = "GPU"
    case socAne = "SoC / ANE"
    case memorySsd = "Memory & SSD"
    case boardAirflow = "Board & Airflow"
    case battery = "Battery"

    var id: String { rawValue }
}

enum AppThermalState: Int, Sendable {
    case nominal = 0
    case fair = 1
    case serious = 2
    case critical = 3

    var label: String {
        switch self {
        case .nominal: "Nominal"
        case .fair: "Fair"
        case .serious: "Serious"
        case .critical: "Critical"
        }
    }

    var color: Color {
        switch self {
        case .nominal: AppTheme.green
        case .fair: AppTheme.amber
        case .serious: AppTheme.orange
        case .critical: AppTheme.red
        }
    }

    init(processInfoState: ProcessInfo.ThermalState) {
        switch processInfoState {
        case .nominal: self = .nominal
        case .fair: self = .fair
        case .serious: self = .serious
        case .critical: self = .critical
        @unknown default: self = .nominal
        }
    }
}

struct SensorDef: Sendable {
    let key: String
    let name: String
    let category: SensorCategory
    let source: String
}

struct SensorReading: Sendable {
    let def: SensorDef
    let celsius: Double
}

struct FanReading: Identifiable, Sendable {
    let id: Int
    let name: String
    let rpm: Double
    let minRpm: Double
    let maxRpm: Double

    var percent: Double {
        guard maxRpm > 0, rpm > 0 else { return 0 }
        return min(100, max(0, (rpm / maxRpm) * 100))
    }
}

struct PowerReading: Sendable {
    let systemWatts: Double
    let cpuPackageWatts: Double
    let socWatts: Double
    let memWatts: Double
    let dcInWatts: Double
}

struct CpuCoreSample: Identifiable, Sendable {
    let id: Int
    let label: String
    let isPerformance: Bool
    let loadPercent: Double
    let tempCelsius: Double
}

struct CpuReading: Sendable {
    let totalPercent: Double
    let userPercent: Double
    let systemPercent: Double
    let idlePercent: Double
    let cores: [CpuCoreSample]
    let load1m: Double
    let load5m: Double
    let load15m: Double
}

struct MemoryReading: Sendable {
    let totalGB: Double
    let usedGB: Double
    let activeGB: Double
    let wiredGB: Double
    let compressedGB: Double
    let freeGB: Double
}

struct BatteryReading: Sendable {
    let present: Bool
    let percent: Int
    let charging: Bool
    let externalConnected: Bool
    let watts: Double
    let cycleCount: Int
}

struct HistoryPoint: Identifiable, Sendable {
    let id: UInt64
    let timestamp: Date
    let cpuDieAvgC: Double
    let cpuDiePeakC: Double
    let gpuAvgC: Double
    let socAvgC: Double
    let ssdTempC: Double
    let batteryTempC: Double
    let cpuLoadPct: Double
    let systemWatts: Double
    let cpuPkgWatts: Double
    let fan0Rpm: Double
    let fan1Rpm: Double
    let memUsedGB: Double
    let thermalState: AppThermalState
}

struct TelemetrySnapshot: Sendable {
    let timestamp: Date
    let cpuDieAvgC: Double
    let cpuDiePeakC: Double
    let gpuAvgC: Double
    let gpuPeakC: Double
    let socAvgC: Double
    let ssdTempC: Double
    let batteryTempC: Double
    let thermalState: AppThermalState
    let sensorCount: Int
    let fans: [FanReading]
    let power: PowerReading
    let cpu: CpuReading
    let memory: MemoryReading
    let battery: BatteryReading
}

struct StatSummary: Identifiable, Sendable {
    let id: String
    let name: String
    let category: SensorCategory
    let current: Double
    let min: Double
    let max: Double
    let mean: Double
    let stdDev: Double
    let p95: Double
    let trendPerMin: Double
    let sampleCount: Int
    let recentValues: [Double]

    var categoryName: String { category.rawValue }
}

struct MachineInfo: Sendable {
    let modelName: String
    let chipName: String
    let totalCores: Int
    let physicalCores: Int
    let perfCores: Int
    let effCores: Int
    let isAppleSilicon: Bool
    let totalMemoryGB: Double
}

enum AppTheme {
    static let bgWindow = Color(red: 0.075, green: 0.086, blue: 0.110)
    static let bgCard = Color(red: 0.106, green: 0.122, blue: 0.157)
    static let bgCardAlt = Color(red: 0.129, green: 0.149, blue: 0.192)
    static let border = Color(red: 0.180, green: 0.208, blue: 0.267)

    static let textPrimary = Color(red: 0.945, green: 0.961, blue: 0.976)
    static let textSecondary = Color(red: 0.580, green: 0.639, blue: 0.722)
    static let textMuted = Color(red: 0.392, green: 0.455, blue: 0.545)

    static let cyan = Color(red: 0.220, green: 0.741, blue: 0.973)
    static let green = Color(red: 0.204, green: 0.827, blue: 0.600)
    static let amber = Color(red: 0.984, green: 0.749, blue: 0.141)
    static let orange = Color(red: 0.984, green: 0.573, blue: 0.235)
    static let red = Color(red: 0.973, green: 0.443, blue: 0.443)
    static let purple = Color(red: 0.655, green: 0.545, blue: 0.980)

    static func tempColor(_ celsius: Double) -> Color {
        guard celsius > 0 else { return textMuted }
        if celsius < 48 { return cyan }
        if celsius < 62 { return green }
        if celsius < 76 { return amber }
        if celsius < 88 { return orange }
        return red
    }

    static func conv(_ celsius: Double, fahrenheit: Bool) -> Double {
        fahrenheit ? (celsius * 9.0 / 5.0 + 32.0) : celsius
    }

    static func fmtTemp(_ celsius: Double, fahrenheit: Bool) -> String {
        guard celsius > 0 else { return "--" }
        return String(format: "%.1f°%@", conv(celsius, fahrenheit: fahrenheit), fahrenheit ? "F" : "C")
    }
}
