# Ilya’s Thermal Suite

A lightweight, native macOS hardware temperature and system statistics app built for Apple Silicon (**Apple M1 Pro** / Apple Silicon Macs) using **Swift 6 + SwiftUI + C/IOKit** — with zero external dependencies and no root/sudo privileges required.

## Features

- **Direct AppleSMC Thermal Sensors (`CSensors`)**:
  - **CPU Cores**: Individual Performance core (`Tp01..Tp0T`) and Efficiency core (`Tp0X`, `Tp0b`) thermal diodes, plus Die Average (`TCMb`) and Hotspot (`TCMz`) with thermal headroom to 100°C.
  - **GPU & SoC**: GPU clusters (`Tg04/05`, `Tg0C/0D`), Neural Engine (`Te01/02`), SoC packages (`Ts01/05`), and Heatsinks (`Th02/09`).
  - **Memory, Storage, Board & Battery**: LPDDR5 memory (`Tm01/05`), NAND Flash SSD (`TH0a/0b/1a`), Left/Right Airflow (`TaLT/RT`), Palm Rests (`Ts0P/1P`), Wireless (`TW0P`), and Battery cells (`TB0T/1T/2T`).
- **Real-Time Statistics**:
  - Tracks **Current**, **Min**, **Mean**, **Max**, **P95**, **Std Dev (σ)**, and **Trend (°/min)** with a 600-sample circular history buffer.
  - Interactive GPU-accelerated SwiftUI `Canvas` multi-series chart with hover crosshair tooltips and dashed P95 reference line.
  - 10-core (`2E + 8P`) live CPU utilization + per-core temperature bars via Mach `host_processor_info`.
  - Dual fan RPM & speed bars (`F0Ac`/`F1Ac`), system & CPU power rails (`PSTR`, `PHPC`, `PDTR`), unified memory (`host_statistics64`), battery status, and macOS thermal pressure (`ProcessInfo.thermalState`).
- **Low-Overhead Menu Bar Mode**:
  - Native macOS `MenuBarExtra` showing live CPU temperature.
  - Automatically throttles background polling to essential sensors and pauses table/chart diffing when the dashboard window is closed or hidden.
- **CSV Export & Controls**:
  - `0.5s` / `1s` / `2s` / `5s` sampling intervals, `°C / °F` toggle, Pause/Resume, Reset, category filter + search, sortable sensor table, and CSV export.

## Build & Install

Requires macOS 14+ and Xcode / Swift 6 toolchain.

```bash
chmod +x build.sh
./build.sh
```

This compiles the optimized `arm64` release binary, runs `--self-test` against live hardware sensors, generates the `.icns` icon, and installs `/Applications/Ilya’s Thermal Suite.app`.

## CLI Self-Test

```bash
"/Applications/Ilya’s Thermal Suite.app/Contents/MacOS/IlyasThermalSuite" --self-test
```
