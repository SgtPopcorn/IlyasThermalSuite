#include "CSensors.h"

#include <CoreFoundation/CoreFoundation.h>
#include <IOKit/IOKitLib.h>
#include <mach/mach.h>
#include <mach/mach_host.h>
#include <mach/processor_info.h>
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/sysctl.h>

typedef struct {
    uint8_t major, minor, build, reserved;
    uint16_t release;
} SMCKeyData_vers_t;

typedef struct {
    uint16_t version, length;
    uint32_t cpuPLimit, gpuPLimit, memPLimit;
} SMCKeyData_pLimitData_t;

typedef struct {
    uint32_t dataSize, dataType;
    uint8_t dataAttributes;
} SMCKeyData_keyInfo_t;

typedef struct {
    uint32_t key;
    SMCKeyData_vers_t vers;
    SMCKeyData_pLimitData_t pLimitData;
    SMCKeyData_keyInfo_t keyInfo;
    uint8_t result, status, data8;
    uint32_t data32;
    uint8_t bytes[32];
} SMCKeyData_t;

typedef struct {
    uint32_t key, dataSize, dataType;
    bool valid;
} smc_key_meta_t;

struct cs_context {
    io_connect_t smc_conn;
    io_service_t battery_svc;

    cs_machine_info_t machine;
    uint64_t page_size;
    bool has_prev_cpu;
    uint64_t prev_ticks[CS_MAX_CORES][CPU_STATE_MAX];

    int32_t smc_count;
    smc_key_meta_t smc_meta[CS_MAX_SMC_SENSORS];

    int32_t fan_count;
    smc_key_meta_t fan_ac_meta[CS_MAX_FANS];
    double fan_min[CS_MAX_FANS];
    double fan_max[CS_MAX_FANS];

    smc_key_meta_t pwr_meta[5];
    uint64_t poll_counter;
    cs_battery_t cached_battery;
};

static inline uint32_t fourcc(const char *s) {
    return ((uint32_t)(uint8_t)s[0] << 24) | ((uint32_t)(uint8_t)s[1] << 16)
         | ((uint32_t)(uint8_t)s[2] << 8)  | ((uint32_t)(uint8_t)s[3]);
}

static void read_sysctl_str(const char *name, char *buf, size_t len, const char *fallback) {
    size_t sz = len - 1;
    if (sysctlbyname(name, buf, &sz, NULL, 0) == 0 && sz > 0) {
        buf[sz < len ? sz : len - 1] = '\0';
    } else {
        snprintf(buf, len, "%s", fallback);
    }
}

static int64_t read_sysctl_int64(const char *name, int64_t fallback) {
    int64_t val64 = 0;
    size_t sz = sizeof(val64);
    if (sysctlbyname(name, &val64, &sz, NULL, 0) == 0) {
        if (sz == 4) {
            int32_t v32 = 0;
            memcpy(&v32, &val64, 4);
            return (int64_t)v32;
        }
        return val64;
    }
    return fallback;
}

static bool ensure_smc_open(cs_context_t *ctx) {
    if (ctx->smc_conn != MACH_PORT_NULL) return true;
    CFMutableDictionaryRef match = IOServiceMatching("AppleSMC");
    if (!match) return false;
    io_service_t svc = IOServiceGetMatchingService(kIOMainPortDefault, match);
    if (svc == IO_OBJECT_NULL) return false;
    kern_return_t kr = IOServiceOpen(svc, mach_task_self(), 0, &ctx->smc_conn);
    IOObjectRelease(svc);
    return kr == KERN_SUCCESS && ctx->smc_conn != MACH_PORT_NULL;
}

static smc_key_meta_t fetch_key_meta(cs_context_t *ctx, uint32_t key32) {
    smc_key_meta_t entry = {0};
    entry.key = key32;
    if (!ensure_smc_open(ctx)) return entry;
    SMCKeyData_t in = {0}, out = {0};
    size_t out_sz = sizeof(out);
    in.key = key32;
    in.data8 = 9;
    if (IOConnectCallStructMethod(ctx->smc_conn, 2, &in, sizeof(in), &out, &out_sz) == KERN_SUCCESS &&
        out.result == 0 && out.keyInfo.dataSize > 0) {
        entry.dataSize = out.keyInfo.dataSize;
        entry.dataType = out.keyInfo.dataType;
        entry.valid = true;
    }
    return entry;
}

static double read_smc_meta(cs_context_t *ctx, const smc_key_meta_t *meta) {
    if (!meta->valid || !ensure_smc_open(ctx)) return NAN;
    SMCKeyData_t in = {0}, out = {0};
    size_t out_sz = sizeof(out);
    in.key = meta->key;
    in.keyInfo.dataSize = meta->dataSize;
    in.data8 = 5;
    if (IOConnectCallStructMethod(ctx->smc_conn, 2, &in, sizeof(in), &out, &out_sz) != KERN_SUCCESS || out.result != 0) {
        return NAN;
    }
    uint32_t t = meta->dataType;
    if (t == 0x666c7420U && meta->dataSize == 4) {
        float f = 0.0f; memcpy(&f, out.bytes, 4); return (double)f;
    } else if (t == 0x75693820U && meta->dataSize >= 1) {
        return (double)out.bytes[0];
    } else if (t == 0x75693136U && meta->dataSize >= 2) {
        return (double)(((uint16_t)out.bytes[0] << 8) | (uint16_t)out.bytes[1]);
    } else if (t == 0x73703738U && meta->dataSize >= 2) {
        return (double)(int16_t)(((uint16_t)out.bytes[0] << 8) | (uint16_t)out.bytes[1]) / 256.0;
    } else if (t == 0x66706532U && meta->dataSize >= 2) {
        return (double)(((uint16_t)out.bytes[0] << 8) | (uint16_t)out.bytes[1]) / 4.0;
    }
    return NAN;
}

cs_context_t *cs_create(const char *const *smc_keys, int32_t smc_count) {
    cs_context_t *ctx = (cs_context_t *)calloc(1, sizeof(cs_context_t));
    if (!ctx) return NULL;
    read_sysctl_str("hw.model", ctx->machine.model_name, sizeof(ctx->machine.model_name), "MacBookPro");
    read_sysctl_str("machdep.cpu.brand_string", ctx->machine.chip_name, sizeof(ctx->machine.chip_name), "Apple Silicon");
    ctx->machine.total_cores = (int32_t)read_sysctl_int64("hw.ncpu", 10);
    ctx->machine.perf_cores = (int32_t)read_sysctl_int64("hw.perflevel0.physicalcpu", 8);
    ctx->machine.eff_cores = (int32_t)read_sysctl_int64("hw.perflevel1.physicalcpu", 2);
    int64_t mem = read_sysctl_int64("hw.memsize", 16LL * 1024 * 1024 * 1024);
    ctx->machine.total_memory_gb = (double)mem / (1024.0 * 1024.0 * 1024.0);
    int64_t pg = read_sysctl_int64("hw.pagesize", 16384);
    ctx->page_size = pg > 0 ? (uint64_t)pg : 16384ULL;

    ensure_smc_open(ctx);
    ctx->smc_count = smc_count < CS_MAX_SMC_SENSORS ? smc_count : CS_MAX_SMC_SENSORS;
    for (int32_t i = 0; i < ctx->smc_count; i++) {
        ctx->smc_meta[i] = fetch_key_meta(ctx, fourcc(smc_keys[i]));
    }

    smc_key_meta_t fnum_meta = fetch_key_meta(ctx, fourcc("FNum"));
    double fnum = read_smc_meta(ctx, &fnum_meta);
    int32_t fcnt = isnan(fnum) ? 2 : (int32_t)llround(fnum);
    if (fcnt < 0) fcnt = 0;
    if (fcnt > CS_MAX_FANS) fcnt = CS_MAX_FANS;
    ctx->fan_count = fcnt;
    for (int32_t i = 0; i < fcnt; i++) {
        char kAc[5], kMn[5], kMx[5];
        snprintf(kAc, sizeof(kAc), "F%dAc", i);
        snprintf(kMn, sizeof(kMn), "F%dMn", i);
        snprintf(kMx, sizeof(kMx), "F%dMx", i);
        ctx->fan_ac_meta[i] = fetch_key_meta(ctx, fourcc(kAc));
        smc_key_meta_t mn_m = fetch_key_meta(ctx, fourcc(kMn));
        smc_key_meta_t mx_m = fetch_key_meta(ctx, fourcc(kMx));
        double mn = read_smc_meta(ctx, &mn_m);
        double mx = read_smc_meta(ctx, &mx_m);
        ctx->fan_min[i] = isnan(mn) ? 1499.0 : mn;
        ctx->fan_max[i] = isnan(mx) ? 4500.0 : mx;
    }

    const char *pwr_keys[5] = {"PSTR", "PHPC", "PHPS", "PHPM", "PDTR"};
    for (int i = 0; i < 5; i++) ctx->pwr_meta[i] = fetch_key_meta(ctx, fourcc(pwr_keys[i]));

    CFMutableDictionaryRef bat_match = IOServiceMatching("AppleSmartBattery");
    if (bat_match) ctx->battery_svc = IOServiceGetMatchingService(kIOMainPortDefault, bat_match);
    return ctx;
}

void cs_destroy(cs_context_t *ctx) {
    if (!ctx) return;
    if (ctx->smc_conn != MACH_PORT_NULL) IOServiceClose(ctx->smc_conn);
    if (ctx->battery_svc != IO_OBJECT_NULL) IOObjectRelease(ctx->battery_svc);
    free(ctx);
}

cs_machine_info_t cs_get_machine_info(cs_context_t *ctx) {
    return ctx->machine;
}

static int64_t dict_int(CFDictionaryRef d, CFStringRef k) {
    CFTypeRef v = CFDictionaryGetValue(d, k);
    int64_t out = 0;
    if (v && CFGetTypeID(v) == CFNumberGetTypeID()) CFNumberGetValue((CFNumberRef)v, kCFNumberSInt64Type, &out);
    return out;
}

static bool dict_bool(CFDictionaryRef d, CFStringRef k) {
    CFTypeRef v = CFDictionaryGetValue(d, k);
    return v && CFGetTypeID(v) == CFBooleanGetTypeID() && CFBooleanGetValue((CFBooleanRef)v);
}

static void read_battery_cached(cs_context_t *ctx, cs_battery_t *out) {
    if ((ctx->poll_counter % 5) != 0 && ctx->cached_battery.present) {
        *out = ctx->cached_battery;
        return;
    }
    if (ctx->battery_svc == IO_OBJECT_NULL) {
        CFMutableDictionaryRef match = IOServiceMatching("AppleSmartBattery");
        if (match) ctx->battery_svc = IOServiceGetMatchingService(kIOMainPortDefault, match);
    }
    if (ctx->battery_svc == IO_OBJECT_NULL) { *out = ctx->cached_battery; return; }

    CFMutableDictionaryRef props = NULL;
    if (IORegistryEntryCreateCFProperties(ctx->battery_svc, &props, kCFAllocatorDefault, 0) == KERN_SUCCESS && props) {
        cs_battery_t b = {0};
        b.present = true;
        b.percent = (int32_t)dict_int(props, CFSTR("CurrentCapacity"));
        b.cycle_count = (int32_t)dict_int(props, CFSTR("CycleCount"));
        b.charging = dict_bool(props, CFSTR("IsCharging"));
        b.external_connected = dict_bool(props, CFSTR("ExternalConnected"));
        int64_t mv = dict_int(props, CFSTR("Voltage"));
        int64_t ma = dict_int(props, CFSTR("InstantAmperage"));
        b.watts = fabs(((double)mv / 1000.0) * ((double)ma / 1000.0));
        CFRelease(props);
        ctx->cached_battery = b;
    }
    *out = ctx->cached_battery;
}

void cs_poll(cs_context_t *ctx, cs_raw_sample_t *out, bool full_sensors) {
    memset(out, 0, sizeof(*out));
    if (!ctx) return;

    for (int32_t i = 0; i < ctx->smc_count; i++) {
        // Essential indices for menu bar: 0..12 (CPU cores + TCMb/z), 14 (GPU C2), 18 (SoC)
        if (!full_sensors && i > 12 && i != 14 && i != 18) continue;
        double v = read_smc_meta(ctx, &ctx->smc_meta[i]);
        if (!isnan(v) && v > 0.0 && v < 140.0) {
            out->smc_temps[i] = v;
            out->smc_valid[i] = true;
        }
    }

    out->fan_count = ctx->fan_count;
    for (int32_t i = 0; i < ctx->fan_count; i++) {
        double ac = read_smc_meta(ctx, &ctx->fan_ac_meta[i]);
        out->fans[i].rpm = isnan(ac) ? 0.0 : ac;
        out->fans[i].min_rpm = ctx->fan_min[i];
        out->fans[i].max_rpm = ctx->fan_max[i];
        out->fans[i].valid = true;
    }

    double p0 = read_smc_meta(ctx, &ctx->pwr_meta[0]);
    double p1 = full_sensors ? read_smc_meta(ctx, &ctx->pwr_meta[1]) : 0.0;
    double p2 = full_sensors ? read_smc_meta(ctx, &ctx->pwr_meta[2]) : 0.0;
    double p3 = full_sensors ? read_smc_meta(ctx, &ctx->pwr_meta[3]) : 0.0;
    double p4 = full_sensors ? read_smc_meta(ctx, &ctx->pwr_meta[4]) : 0.0;
    out->power.system_watts = isnan(p0) ? 0.0 : p0;
    out->power.cpu_pkg_watts = isnan(p1) ? 0.0 : p1;
    out->power.soc_watts = isnan(p2) ? 0.0 : p2;
    out->power.mem_watts = isnan(p3) ? 0.0 : p3;
    out->power.dcin_watts = isnan(p4) ? 0.0 : p4;

    out->cpu.idle_pct = 100.0;
    natural_t n_cpus = 0;
    processor_info_array_t info = NULL;
    mach_msg_type_number_t info_cnt = 0;
    if (host_processor_info(mach_host_self(), PROCESSOR_CPU_LOAD_INFO, &n_cpus, &info, &info_cnt) == KERN_SUCCESS && info) {
        int32_t cpus = (int32_t)(n_cpus < CS_MAX_CORES ? n_cpus : CS_MAX_CORES);
        out->cpu.core_count = cpus;
        uint64_t cur[CS_MAX_CORES][CPU_STATE_MAX];
        for (int32_t i = 0; i < cpus; i++) {
            for (int s = 0; s < CPU_STATE_MAX; s++) cur[i][s] = (uint64_t)(uint32_t)info[i * CPU_STATE_MAX + s];
        }
        vm_deallocate(mach_task_self(), (vm_address_t)info, (vm_size_t)(info_cnt * sizeof(integer_t)));

        if (ctx->has_prev_cpu) {
            uint64_t sum_u = 0, sum_s = 0, sum_i = 0;
            for (int32_t i = 0; i < cpus; i++) {
                uint64_t du = cur[i][CPU_STATE_USER] >= ctx->prev_ticks[i][CPU_STATE_USER] ? cur[i][CPU_STATE_USER] - ctx->prev_ticks[i][CPU_STATE_USER] : 0;
                uint64_t ds = cur[i][CPU_STATE_SYSTEM] >= ctx->prev_ticks[i][CPU_STATE_SYSTEM] ? cur[i][CPU_STATE_SYSTEM] - ctx->prev_ticks[i][CPU_STATE_SYSTEM] : 0;
                uint64_t di = cur[i][CPU_STATE_IDLE] >= ctx->prev_ticks[i][CPU_STATE_IDLE] ? cur[i][CPU_STATE_IDLE] - ctx->prev_ticks[i][CPU_STATE_IDLE] : 0;
                uint64_t dn = cur[i][CPU_STATE_NICE] >= ctx->prev_ticks[i][CPU_STATE_NICE] ? cur[i][CPU_STATE_NICE] - ctx->prev_ticks[i][CPU_STATE_NICE] : 0;
                uint64_t tot = du + ds + di + dn;
                out->cpu.core_pct[i] = tot > 0 ? ((double)(du + ds + dn) * 100.0) / (double)tot : 0.0;
                sum_u += du + dn; sum_s += ds; sum_i += di;
            }
            uint64_t grand = sum_u + sum_s + sum_i;
            if (grand > 0) {
                out->cpu.user_pct = ((double)sum_u * 100.0) / (double)grand;
                out->cpu.system_pct = ((double)sum_s * 100.0) / (double)grand;
                out->cpu.idle_pct = ((double)sum_i * 100.0) / (double)grand;
                out->cpu.total_pct = out->cpu.user_pct + out->cpu.system_pct;
            }
        }
        memcpy(ctx->prev_ticks, cur, sizeof(cur));
        ctx->has_prev_cpu = true;
    }
    double loads[3] = {0};
    if (getloadavg(loads, 3) >= 3) {
        out->cpu.load1m = loads[0]; out->cpu.load5m = loads[1]; out->cpu.load15m = loads[2];
    }

    out->memory.total_gb = ctx->machine.total_memory_gb;
    out->memory.free_gb = out->memory.total_gb;
    vm_statistics64_data_t vm;
    mach_msg_type_number_t cnt = HOST_VM_INFO64_COUNT;
    if (host_statistics64(mach_host_self(), HOST_VM_INFO64, (host_info64_t)&vm, &cnt) == KERN_SUCCESS) {
        double gb = (double)ctx->page_size / (1024.0 * 1024.0 * 1024.0);
        double internal = (double)vm.internal_page_count;
        double purgeable = (double)vm.purgeable_count;
        double wired = (double)vm.wire_count;
        double comp = (double)vm.compressor_page_count;
        out->memory.active_gb = (double)vm.active_count * gb;
        out->memory.wired_gb = wired * gb;
        out->memory.compressed_gb = comp * gb;
        out->memory.used_gb = fmax(0.0, (internal - purgeable + wired + comp) * gb);
        out->memory.free_gb = fmax(0.0, out->memory.total_gb - out->memory.used_gb);
    }

    if (full_sensors) {
        read_battery_cached(ctx, &out->battery);
    } else {
        out->battery = ctx->cached_battery;
    }
    ctx->poll_counter++;
}

