import SwiftUI

struct CardContainer<Content: View>: View {
    let content: Content
    init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }
    var body: some View {
        content
            .padding(14)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(AppTheme.bgCard)
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(AppTheme.border, lineWidth: 1)
                    )
            )
    }
}

struct SparklineShape: Shape {
    let values: [Double]

    func path(in rect: CGRect) -> Path {
        var path = Path()
        guard values.count >= 2 else { return path }
        var minV = values[0], maxV = values[0]
        for v in values {
            if v < minV { minV = v }
            if v > maxV { maxV = v }
        }
        if maxV - minV < 2.0 { minV -= 1; maxV += 1 }
        let pad: CGFloat = 1.5
        let w = max(1, rect.width - 2 * pad)
        let h = max(1, rect.height - 2 * pad)
        let span = maxV - minV
        for i in values.indices {
            let x = pad + w * CGFloat(i) / CGFloat(values.count - 1)
            let y = rect.height - pad - CGFloat((values[i] - minV) / span) * h
            if i == 0 { path.move(to: CGPoint(x: x, y: y)) }
            else { path.addLine(to: CGPoint(x: x, y: y)) }
        }
        return path
    }
}

struct SparklineView: View {
    let values: [Double]
    let color: Color

    var body: some View {
        SparklineShape(values: values)
            .stroke(color, style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
    }
}

struct ThermalHistoryChart: View {
    let history: [HistoryPoint]
    let fahrenheit: Bool
    let showCpuLoad: Bool
    let cpuP95C: Double

    @State private var hoverLocation: CGPoint?

    private static let timeFmt: DateFormatter = {
        let df = DateFormatter()
        df.dateFormat = "HH:mm:ss"
        return df
    }()

    var body: some View {
        GeometryReader { geo in
            let left: CGFloat = 44
            let right: CGFloat = geo.size.width - 42
            let top: CGFloat = 14
            let bottom: CGFloat = geo.size.height - 24
            let cw = max(10, right - left)
            let ch = max(10, bottom - top)

            let hoverIdx: Int? = {
                guard let loc = hoverLocation, history.count >= 2,
                      loc.x >= left, loc.x <= right else { return nil }
                let frac = (loc.x - left) / cw
                return max(0, min(history.count - 1, Int((frac * CGFloat(history.count - 1)).rounded())))
            }()

            ZStack(alignment: .topLeading) {
                Canvas { ctx, size in
                    var minC = 25.0
                    var maxC = 100.0
                    for s in history {
                        if s.cpuDiePeakC > maxC - 5 { maxC = min(115, ceil((s.cpuDiePeakC + 8) / 5.0) * 5.0) }
                        if s.gpuAvgC > 0 && s.gpuAvgC < minC + 3 { minC = max(15, floor((s.gpuAvgC - 5) / 5.0) * 5.0) }
                    }

                    for i in 0...4 {
                        let y = top + ch * CGFloat(i) / 4.0
                        let tempC = maxC - (maxC - minC) * Double(i) / 4.0
                        var grid = Path()
                        grid.move(to: CGPoint(x: left, y: y))
                        grid.addLine(to: CGPoint(x: right, y: y))
                        ctx.stroke(grid, with: .color(Color(red: 0.165, green: 0.192, blue: 0.251)), lineWidth: 1)

                        let lbl = String(format: "%.0f°", AppTheme.conv(tempC, fahrenheit: fahrenheit))
                        ctx.draw(Text(lbl).font(.system(size: 10, design: .monospaced)).foregroundStyle(AppTheme.textMuted),
                                 at: CGPoint(x: 6, y: y), anchor: .leading)
                        if showCpuLoad {
                            ctx.draw(Text("\(100 - i * 25)%").font(.system(size: 10, design: .monospaced)).foregroundStyle(AppTheme.textMuted),
                                     at: CGPoint(x: right + 6, y: y), anchor: .leading)
                        }
                    }

                    guard history.count >= 2 else {
                        ctx.draw(Text("Collecting thermal telemetry...").font(.system(size: 12)).foregroundStyle(AppTheme.textSecondary),
                                 at: CGPoint(x: left + 16, y: top + ch / 2), anchor: .leading)
                        return
                    }

                    if cpuP95C >= minC && cpuP95C <= maxC {
                        let py = bottom - CGFloat((cpuP95C - minC) / (maxC - minC)) * ch
                        var p95Path = Path()
                        p95Path.move(to: CGPoint(x: left, y: py))
                        p95Path.addLine(to: CGPoint(x: right, y: py))
                        ctx.stroke(p95Path, with: .color(AppTheme.amber.opacity(0.55)),
                                   style: StrokeStyle(lineWidth: 1, dash: [4, 4]))
                        ctx.draw(Text("P95 \(AppTheme.fmtTemp(cpuP95C, fahrenheit: fahrenheit))")
                            .font(.system(size: 10, weight: .medium, design: .monospaced))
                            .foregroundStyle(AppTheme.amber),
                            at: CGPoint(x: left + 6, y: py - 8), anchor: .leading)
                    }
                    func drawSeries(minV: Double, maxV: Double, fill: Bool, color: Color, width: CGFloat, dashed: Bool, _ value: (HistoryPoint) -> Double) {
                        var line = Path()
                        var area = Path()
                        for (i, s) in history.enumerated() {
                            let v = value(s)
                            let norm = max(0, min(1, (v - minV) / max(0.001, maxV - minV)))
                            let x = left + cw * CGFloat(i) / CGFloat(history.count - 1)
                            let y = bottom - CGFloat(norm) * ch
                            if i == 0 {
                                line.move(to: CGPoint(x: x, y: y))
                                area.move(to: CGPoint(x: x, y: bottom))
                                area.addLine(to: CGPoint(x: x, y: y))
                            } else {
                                line.addLine(to: CGPoint(x: x, y: y))
                                area.addLine(to: CGPoint(x: x, y: y))
                            }
                        }
                        area.addLine(to: CGPoint(x: right, y: bottom))
                        area.closeSubpath()
                        if fill {
                            ctx.fill(area, with: .linearGradient(
                                Gradient(colors: [color.opacity(0.20), color.opacity(0.0)]),
                                startPoint: CGPoint(x: 0, y: top),
                                endPoint: CGPoint(x: 0, y: bottom)
                            ))
                        }
                        ctx.stroke(line, with: .color(color),
                                   style: StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round, dash: dashed ? [4, 4] : []))
                    }

                    if showCpuLoad {
                        drawSeries(minV: 0, maxV: 100, fill: false, color: AppTheme.green.opacity(0.55), width: 1.3, dashed: true) { $0.cpuLoadPct }
                    }
                    drawSeries(minV: minC, maxV: maxC, fill: true, color: AppTheme.purple, width: 1.7, dashed: false) { $0.gpuAvgC }
                    drawSeries(minV: minC, maxV: maxC, fill: true, color: AppTheme.cyan, width: 2.1, dashed: false) { $0.cpuDieAvgC }
                    drawSeries(minV: minC, maxV: maxC, fill: false, color: AppTheme.orange, width: 1.9, dashed: false) { $0.cpuDiePeakC }

                    if let first = history.first, let last = history.last {
                        ctx.draw(Text(Self.timeFmt.string(from: first.timestamp)).font(.system(size: 10, design: .monospaced)).foregroundStyle(AppTheme.textMuted),
                                 at: CGPoint(x: left, y: size.height - 6), anchor: .leading)
                        ctx.draw(Text(Self.timeFmt.string(from: last.timestamp)).font(.system(size: 10, design: .monospaced)).foregroundStyle(AppTheme.textMuted),
                                 at: CGPoint(x: right, y: size.height - 6), anchor: .trailing)
                    }

                    if let idx = hoverIdx {
                        let hx = left + cw * CGFloat(idx) / CGFloat(history.count - 1)
                        var cross = Path()
                        cross.move(to: CGPoint(x: hx, y: top))
                        cross.addLine(to: CGPoint(x: hx, y: bottom))
                        ctx.stroke(cross, with: .color(.white.opacity(0.28)), lineWidth: 1)
                    }
                }

                if let idx = hoverIdx {
                    let hs = history[idx]
                    let hx = left + cw * CGFloat(idx) / CGFloat(history.count - 1)
                    let boxW: CGFloat = 195
                    let bx = (hx + boxW + 14 < right) ? (hx + 10) : (hx - boxW - 10)

                    VStack(alignment: .leading, spacing: 3) {
                        Text(Self.timeFmt.string(from: hs.timestamp)).foregroundStyle(AppTheme.textSecondary)
                        Text("CPU Peak: \(AppTheme.fmtTemp(hs.cpuDiePeakC, fahrenheit: fahrenheit))").foregroundStyle(AppTheme.orange)
                        Text("CPU Avg:  \(AppTheme.fmtTemp(hs.cpuDieAvgC, fahrenheit: fahrenheit))").foregroundStyle(AppTheme.cyan)
                        Text("GPU Avg:  \(AppTheme.fmtTemp(hs.gpuAvgC, fahrenheit: fahrenheit))").foregroundStyle(AppTheme.purple)
                        Text(String(format: "Load: %.1f%% • %.1f W", hs.cpuLoadPct, hs.systemWatts)).foregroundStyle(AppTheme.textPrimary)
                    }
                    .font(.system(size: 10.5, design: .monospaced))
                    .padding(8)
                    .frame(width: boxW, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 8).fill(Color(red: 0.06, green: 0.07, blue: 0.09, opacity: 0.94)))
                    .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(AppTheme.border, lineWidth: 1))
                    .offset(x: bx, y: top + 6)
                    .allowsHitTesting(false)
                }
            }
            .contentShape(Rectangle())
            .onContinuousHover { phase in
                switch phase {
                case .active(let pt): hoverLocation = pt
                case .ended: hoverLocation = nil
                }
            }
        }
    }
}

struct CoreClusterView: View {
    let cores: [CpuCoreSample]
    let fahrenheit: Bool

    var body: some View {
        let rowHeight: CGFloat = 21
        let canvasHeight = max(220, CGFloat(cores.count) * rowHeight)
        ScrollView {
            Canvas { ctx, size in
                guard !cores.isEmpty else { return }
                let rowH = size.height / CGFloat(cores.count)
                let labelW: CGFloat = 28
                let pctW: CGFloat = 38
                let tempW: CGFloat = 52
                let gap: CGFloat = 6
                let barX = labelW + gap
                let barW = max(20, size.width - barX - pctW - tempW - gap * 2)
                let barH: CGFloat = 8

                for (i, core) in cores.enumerated() {
                    let midY = rowH * (CGFloat(i) + 0.5)
                    let col = core.isPerformance ? AppTheme.cyan : AppTheme.green

                    ctx.draw(Text(core.label).font(.system(size: 11, weight: .bold, design: .monospaced)).foregroundStyle(col),
                             at: CGPoint(x: 0, y: midY), anchor: .leading)

                    let track = CGRect(x: barX, y: midY - barH / 2, width: barW, height: barH)
                    ctx.fill(Path(roundedRect: track, cornerRadius: 4), with: .color(AppTheme.bgCardAlt))

                    let frac = min(1.0, max(0.0, core.loadPercent / 100.0))
                    if frac > 0.01 {
                        let fillRect = CGRect(x: barX, y: midY - barH / 2, width: max(4, barW * frac), height: barH)
                        ctx.fill(Path(roundedRect: fillRect, cornerRadius: 4), with: .color(col.opacity(0.85)))
                    }

                    ctx.draw(Text(String(format: "%3.0f%%", core.loadPercent))
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(AppTheme.textSecondary),
                        at: CGPoint(x: barX + barW + pctW, y: midY), anchor: .trailing)

                    ctx.draw(Text(AppTheme.fmtTemp(core.tempCelsius, fahrenheit: fahrenheit))
                        .font(.system(size: 11, weight: .medium, design: .monospaced))
                        .foregroundStyle(AppTheme.tempColor(core.tempCelsius)),
                        at: CGPoint(x: size.width, y: midY), anchor: .trailing)
                }
            }
            .frame(height: canvasHeight)
        }
        .frame(height: 220)
    }
}


