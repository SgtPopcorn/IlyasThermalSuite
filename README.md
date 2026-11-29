# Ilya’s Thermal Suite

A lightweight, native macOS hardware temperature and system statistics app built as a **Universal Binary (`arm64` + `x86_64`)** for **Apple Silicon (M1–M6, Air, Pro, Max, Ultra)** and **Intel Macs** using **Swift 6 + SwiftUI + C/IOKit** — with zero external dependencies and no root/sudo privileges required.

## Features

- **Universal Apple Silicon & Intel Sensor Discovery (`CSensors`)**:
  - Dynamically enumerates `AppleSMC` (`#KEY`) at startup to discover:
    - **Apple Silicon (M1–M6)**: CPU P-core & E-core diodes (`Tp*`), Die Avg/Hotspot (`TCMb`/`TCMz`), GPU clusters (`Tg*`), Neural Engine (`Te*`), SoC/Heatsinks (`Ts*`, `Th*`), LPDDR Memory (`Tm*`), NAND SSD (`TH*`), Airflow/Palm Rests (`Ta*`, `Ts0P`/`1P`), and Battery cells (`TB*`).
    - **Intel Macs (`x86_64`)**: Per-core CPU temperatures (`TC0C..TCzC`), CPU Die/Proximity/PECI (`TC0D`, `TC0P`, `TC0E`, `TC0H`, `TCXC`), Intel/AMD GPU (`TG0D`, `TG0P`, `TG0H`, `TG1D`), PCH/Northbridge (`TN0D`, `TN0P`), Memory (`TM*`), Storage (`TH*`), Ambient (`TA*`), and Intel SMC power rails (`PCPC`, `PCPG`, `PCPD`, `PSTR`, `PDTR`) with `sp78`/`sp87`/`sp96`/`spb4`/`fpe2` decoding.
  - Automatic `IOHIDEventSystemClient` fallback if a future chip does not expose `Tp*` via SMC.
- **Real-Time Statistics**:
  - Tracks **Current**, **Min**, **Mean**, **Max**, **P95**, **Std Dev (σ)**, and **Trend (°/min)** with a 600-sample circular history buffer.
  - Interactive GPU-accelerated SwiftUI `Canvas` multi-series chart with hover crosshair tooltips and dashed P95 reference line.
  - Dynamic per-core E/P-cluster CPU utilization + per-core temperature bars via Mach `host_processor_info` (supports up to 64 cores, scrolling cleanly for Max/Ultra chips).
  - Adaptive cooling card supporting fanless MacBook Air, single-fan, and dual-fan Macs (`FNum`), power rails (`PSTR`/`PHPC`/`PDTR`), unified memory (`host_statistics64`), battery status, and macOS thermal pressure (`ProcessInfo.thermalState`).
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

This compiles the optimized Universal Binary (`arm64` + `x86_64`), runs `--self-test` against live hardware sensors, generates the `.icns` icon, and installs `/Applications/Ilya’s Thermal Suite.app`.

## CLI Self-Test

```bash
"/Applications/Ilya’s Thermal Suite.app/Contents/MacOS/IlyasThermalSuite" --self-test
```
