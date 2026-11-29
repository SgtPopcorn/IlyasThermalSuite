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

typedef struct __IOHIDEventSystemClient *IOHIDEventSystemClientRef;
typedef struct __IOHIDServiceClient *IOHIDServiceClientRef;
typedef struct __IOHIDEvent *IOHIDEventRef;

extern IOHIDEventSystemClientRef IOHIDEventSystemClientCreate(CFAllocatorRef allocator);
extern int IOHIDEventSystemClientSetMatching(IOHIDEventSystemClientRef client, CFDictionaryRef match);
extern CFArrayRef IOHIDEventSystemClientCopyServices(IOHIDEventSystemClientRef client);
extern CFTypeRef IOHIDServiceClientCopyProperty(IOHIDServiceClientRef service, CFStringRef key);
extern IOHIDEventRef IOHIDServiceClientCopyEvent(IOHIDServiceClientRef service, int64_t type, int32_t options, int64_t timeout);
extern double IOHIDEventGetFloatValue(IOHIDEventRef event, int32_t field);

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

typedef struct {
    smc_key_meta_t meta;
    cs_sensor_desc_t desc;
    IOHIDServiceClientRef hid_svc;
    bool is_hid;
} discovered_sensor_t;

struct cs_context {
    io_connect_t smc_conn;
    io_service_t battery_svc;
    IOHIDEventSystemClientRef hid_client;

    cs_machine_info_t machine;
    uint64_t page_size;
    bool has_prev_cpu;
    uint64_t prev_ticks[CS_MAX_CORES][CPU_STATE_MAX];

    int32_t sensor_count;
    discovered_sensor_t sensors[CS_MAX_SMC_SENSORS];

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

static inline void unfourcc(uint32_t v, char out[5]) {
    out[0] = (char)((v >> 24) & 0xFF);
    out[1] = (char)((v >> 16) & 0xFF);
    out[2] = (char)((v >> 8) & 0xFF);
    out[3] = (char)(v & 0xFF);
    out[4] = '\0';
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
    } else if (t == 0x73703738U && meta->dataSize >= 2) { // sp78
        return (double)(int16_t)(((uint16_t)out.bytes[0] << 8) | (uint16_t)out.bytes[1]) / 256.0;
    } else if (t == 0x73703837U && meta->dataSize >= 2) { // sp87
        return (double)(int16_t)(((uint16_t)out.bytes[0] << 8) | (uint16_t)out.bytes[1]) / 128.0;
    } else if (t == 0x73703936U && meta->dataSize >= 2) { // sp96
        return (double)(int16_t)(((uint16_t)out.bytes[0] << 8) | (uint16_t)out.bytes[1]) / 64.0;
    } else if (t == 0x73706234U && meta->dataSize >= 2) { // spb4
        return (double)(int16_t)(((uint16_t)out.bytes[0] << 8) | (uint16_t)out.bytes[1]) / 16.0;
    } else if (t == 0x66706532U && meta->dataSize >= 2) { // fpe2
        return (double)(((uint16_t)out.bytes[0] << 8) | (uint16_t)out.bytes[1]) / 4.0;
    }
    return NAN;
}

static void add_smc_sensor(cs_context_t *ctx, const char *key, const char *name, cs_sensor_cat_t cat, bool essential, smc_key_meta_t meta) {
    if (ctx->sensor_count >= CS_MAX_SMC_SENSORS) return;
    for (int32_t i = 0; i < ctx->sensor_count; i++) {
        if (strcmp(ctx->sensors[i].desc.key, key) == 0) return;
    }
    discovered_sensor_t *s = &ctx->sensors[ctx->sensor_count++];
    memset(s, 0, sizeof(*s));
    s->meta = meta;
    snprintf(s->desc.key, sizeof(s->desc.key), "%s", key);
    snprintf(s->desc.name, sizeof(s->desc.name), "%s", name);
    s->desc.category = (int32_t)cat;
    s->desc.essential = essential;
}

static bool is_core_avg_suffix(char c) {
    return c == '1' || c == '5' || c == '9' || c == 'D' || c == 'H' || c == 'L' ||
           c == 'P' || c == 'T' || c == 'X' || c == 'b' || c == 'f' || c == 'j' ||
           c == 'n' || c == 'r' || c == 'v' || c == 'z';
}

static bool is_gpu_pair_suffix(char c) {
    return c == '4' || c == '5' || c == 'C' || c == 'D' || c == 'L' || c == 'M' ||
           c == 'T' || c == 'U' || c == 'c' || c == 'd' || c == 'k' || c == 'l';
}

static void classify_and_add_smc_key(
    cs_context_t *ctx, const char *key, smc_key_meta_t m,
    int32_t *tg_cnt, int32_t *te_cnt, int32_t *ts_cnt, int32_t *th_cnt, int32_t *tm_cnt, int32_t *thd_cnt, int32_t *tb_cnt
) {
    if (strcmp(key, "TCMb") == 0 || strcmp(key, "TC0D") == 0) {
        add_smc_sensor(ctx, key, "CPU Die Average", CS_CAT_CPU_P, true, m);
    } else if (strcmp(key, "TCMz") == 0 || strcmp(key, "TCXC") == 0 || strcmp(key, "TCXc") == 0) {
        add_smc_sensor(ctx, key, "CPU Die Hotspot", CS_CAT_CPU_P, true, m);
    } else if (strcmp(key, "TC0P") == 0) {
        add_smc_sensor(ctx, key, "CPU Proximity", CS_CAT_CPU_P, true, m);
    } else if (strcmp(key, "TC0E") == 0 || strcmp(key, "TC0F") == 0 || strcmp(key, "TC0H") == 0) {
        add_smc_sensor(ctx, key, strcmp(key, "TC0H") == 0 ? "CPU Heatsink" : "CPU PECI Die", CS_CAT_CPU_P, true, m);
    } else if ((key[1] == 'g' || key[1] == 'G') && *tg_cnt < 10 &&
               (is_gpu_pair_suffix(key[3]) || key[3] == 'D' || key[3] == 'P' || key[3] == 'H' || key[3] == 'T' || *tg_cnt < 4)) {
        char nm[40]; snprintf(nm, sizeof(nm), "GPU Sensor %d (%s)", *tg_cnt + 1, key);
        add_smc_sensor(ctx, key, nm, CS_CAT_GPU, *tg_cnt < 4, m);
        (*tg_cnt)++;
    } else if (key[1] == 'e' && (key[3] == '1' || key[3] == '2' || key[3] == '5' || key[3] == '6') && *te_cnt < 4) {
        char nm[40]; snprintf(nm, sizeof(nm), *te_cnt == 0 ? "Neural Engine / Media" : "Neural Engine %d", *te_cnt + 1);
        add_smc_sensor(ctx, key, nm, CS_CAT_SOC_ANE, false, m);
        (*te_cnt)++;
    } else if (strcmp(key, "TN0D") == 0 || strcmp(key, "TN0P") == 0) {
        add_smc_sensor(ctx, key, strcmp(key, "TN0D") == 0 ? "PCH / Northbridge Die" : "PCH Proximity", CS_CAT_SOC_ANE, true, m);
    } else if (strcmp(key, "Ts0P") == 0) {
        add_smc_sensor(ctx, key, "Palm Rest Left", CS_CAT_BOARD, false, m);
    } else if (strcmp(key, "Ts1P") == 0) {
        add_smc_sensor(ctx, key, "Palm Rest Right", CS_CAT_BOARD, false, m);
    } else if (key[1] == 's' && (key[3] == '1' || key[3] == '5' || key[3] == '9' || key[3] == 'D') && *ts_cnt < 4) {
        char nm[40]; snprintf(nm, sizeof(nm), "SoC Package %d", *ts_cnt + 1);
        add_smc_sensor(ctx, key, nm, CS_CAT_SOC_ANE, *ts_cnt == 0, m);
        (*ts_cnt)++;
    } else if (key[1] == 'h' && (key[3] == '1' || key[3] == '2' || key[3] == '5' || key[3] == '9' || key[3] == 'H') && *th_cnt < 4) {
        char nm[40]; snprintf(nm, sizeof(nm), "Heatsink %d", *th_cnt + 1);
        add_smc_sensor(ctx, key, nm, CS_CAT_SOC_ANE, false, m);
        (*th_cnt)++;
    } else if ((key[1] == 'm' || key[1] == 'M') && (key[3] == '1' || key[3] == '5' || key[3] == '9' || key[3] == 'P' || key[3] == 'S') && *tm_cnt < 4) {
        char nm[40]; snprintf(nm, sizeof(nm), "Memory %d (%s)", *tm_cnt + 1, key);
        add_smc_sensor(ctx, key, nm, CS_CAT_MEM_SSD, false, m);
        (*tm_cnt)++;
    } else if (key[1] == 'H' && *thd_cnt < 6) {
        char nm[40]; snprintf(nm, sizeof(nm), "Storage / SSD %d", *thd_cnt + 1);
        add_smc_sensor(ctx, key, nm, CS_CAT_MEM_SSD, false, m);
        (*thd_cnt)++;
    } else if (strcmp(key, "TaLT") == 0 || strcmp(key, "TA0P") == 0 || strcmp(key, "Ta0P") == 0) {
        add_smc_sensor(ctx, key, strcmp(key, "TaLT") == 0 ? "Airflow Left" : "Ambient / Airflow", CS_CAT_BOARD, false, m);
    } else if (strcmp(key, "TaRT") == 0 || strcmp(key, "TA1P") == 0) {
        add_smc_sensor(ctx, key, "Airflow Right", CS_CAT_BOARD, false, m);
    } else if (strcmp(key, "TW0P") == 0) {
        add_smc_sensor(ctx, key, "Wireless / Airport", CS_CAT_BOARD, false, m);
    } else if (strcmp(key, "TCHP") == 0 || (!ctx->machine.is_apple_silicon && strcmp(key, "Tp0P") == 0)) {
        add_smc_sensor(ctx, key, "Charging / Power Supply", CS_CAT_BOARD, false, m);
    } else if (key[1] == 'B' && key[3] == 'T' && *tb_cnt < 4) {
        char nm[40]; snprintf(nm, sizeof(nm), "Battery Cell %d", *tb_cnt);
        add_smc_sensor(ctx, key, nm, CS_CAT_BATTERY, false, m);
        (*tb_cnt)++;
    }
}

static void discover_smc_sensors(cs_context_t *ctx, int32_t *tp_found) {
    *tp_found = 0;
    if (!ensure_smc_open(ctx)) return;
    smc_key_meta_t cnt_meta = fetch_key_meta(ctx, fourcc("#KEY"));
    int32_t total_keys = 0;
    if (cnt_meta.valid && cnt_meta.dataSize == 4) {
        SMCKeyData_t in = {0}, out = {0}; size_t osz = sizeof(out);
        in.key = fourcc("#KEY"); in.keyInfo.dataSize = 4; in.data8 = 5;
        if (IOConnectCallStructMethod(ctx->smc_conn, 2, &in, sizeof(in), &out, &osz) == KERN_SUCCESS && out.result == 0) {
            total_keys = (int32_t)(((uint32_t)out.bytes[0] << 24) | ((uint32_t)out.bytes[1] << 16)
                                 | ((uint32_t)out.bytes[2] << 8) | (uint32_t)out.bytes[3]);
        }
    }
    if (total_keys <= 0 || total_keys > 8192) return;

    char tp_keys[48][5]; int32_t tp_cnt = 0; smc_key_meta_t tp_meta[48];
    char tp_all[48][5]; int32_t tp_all_cnt = 0; smc_key_meta_t tp_all_meta[48];
    int32_t tg_cnt = 0, te_cnt = 0, ts_cnt = 0, th_cnt = 0, tm_cnt = 0, thd_cnt = 0, tb_cnt = 0;

    for (int32_t i = 0; i < total_keys; i++) {
        SMCKeyData_t in = {0}, out = {0}; size_t osz = sizeof(out);
        in.data32 = (uint32_t)i;
        in.data8 = 8;
        if (IOConnectCallStructMethod(ctx->smc_conn, 2, &in, sizeof(in), &out, &osz) != KERN_SUCCESS || out.result != 0) continue;
        char key[5];
        unfourcc(out.key, key);
        if (key[0] != 'T') continue;

        smc_key_meta_t m = fetch_key_meta(ctx, out.key);
        if (!m.valid || (m.dataType != 0x666c7420U && m.dataType != 0x73703738U)) continue;
        double v = read_smc_meta(ctx, &m);
        if (isnan(v) || v < 5.0 || v > 130.0) continue;

        if (ctx->machine.is_apple_silicon && key[1] == 'p') {
            if (is_core_avg_suffix(key[3]) && tp_cnt < 48) {
                memcpy(tp_keys[tp_cnt], key, 5); tp_meta[tp_cnt++] = m;
            }
            if (tp_all_cnt < 48) {
                memcpy(tp_all[tp_all_cnt], key, 5); tp_all_meta[tp_all_cnt++] = m;
            }
        } else if (!ctx->machine.is_apple_silicon && key[1] == 'C' && (key[3] == 'C' || key[3] == 'c') &&
                   ((key[2] >= '0' && key[2] <= '9') || (key[2] >= 'a' && key[2] <= 'f') || (key[2] >= 'A' && key[2] <= 'F'))) {
            if (tp_cnt < 48) {
                memcpy(tp_keys[tp_cnt], key, 5); tp_meta[tp_cnt++] = m;
            }
        } else {
            classify_and_add_smc_key(ctx, key, m, &tg_cnt, &te_cnt, &ts_cnt, &th_cnt, &tm_cnt, &thd_cnt, &tb_cnt);
        }
    }

    int32_t use_cnt = tp_cnt > 0 ? tp_cnt : tp_all_cnt;
    *tp_found = use_cnt;
    for (int32_t i = 0; i < use_cnt; i++) {
        const char *k = tp_cnt > 0 ? tp_keys[i] : tp_all[i];
        smc_key_meta_t m = tp_cnt > 0 ? tp_meta[i] : tp_all_meta[i];
        bool is_p = !ctx->machine.is_apple_silicon || (i < ctx->machine.perf_cores);
        char nm[40];
        if (!ctx->machine.is_apple_silicon) snprintf(nm, sizeof(nm), "CPU Core %d", i + 1);
        else if (is_p) snprintf(nm, sizeof(nm), "CPU P-Core %d", i + 1);
        else snprintf(nm, sizeof(nm), "CPU E-Core %d", i - ctx->machine.perf_cores + 1);
        add_smc_sensor(ctx, k, nm, is_p ? CS_CAT_CPU_P : CS_CAT_CPU_E, true, m);
    }
    if (!ctx->machine.is_apple_silicon && *tp_found == 0) {
        // Intel single-die fallback if TC0D/TC0P/TC0E/TCXC were found
        for (int32_t i = 0; i < ctx->sensor_count; i++) {
            if (ctx->sensors[i].desc.category == CS_CAT_CPU_P) { *tp_found = 1; break; }
        }
    }
}

static void discover_hid_fallback(cs_context_t *ctx) {
    CFMutableDictionaryRef dict = CFDictionaryCreateMutable(
        kCFAllocatorDefault, 2, &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
    int32_t page = 0xFF00, usage = 5;
    CFNumberRef nPage = CFNumberCreate(kCFAllocatorDefault, kCFNumberSInt32Type, &page);
    CFNumberRef nUsage = CFNumberCreate(kCFAllocatorDefault, kCFNumberSInt32Type, &usage);
    CFDictionarySetValue(dict, CFSTR("PrimaryUsagePage"), nPage);
    CFDictionarySetValue(dict, CFSTR("PrimaryUsage"), nUsage);
    ctx->hid_client = IOHIDEventSystemClientCreate(kCFAllocatorDefault);
    if (ctx->hid_client) {
        IOHIDEventSystemClientSetMatching(ctx->hid_client, dict);
        CFArrayRef svcs = IOHIDEventSystemClientCopyServices(ctx->hid_client);
        if (svcs) {
            CFIndex cnt = CFArrayGetCount(svcs);
            char name_buf[128];
            int die_idx = 0, gpu_idx = 0, nand_idx = 0;
            for (CFIndex i = 0; i < cnt && ctx->sensor_count < CS_MAX_SMC_SENSORS; i++) {
                IOHIDServiceClientRef svc = (IOHIDServiceClientRef)CFArrayGetValueAtIndex(svcs, i);
                CFTypeRef prop = IOHIDServiceClientCopyProperty(svc, CFSTR("Product"));
                if (!prop) continue;
                bool ok = (CFGetTypeID(prop) == CFStringGetTypeID()) &&
                          CFStringGetCString((CFStringRef)prop, name_buf, sizeof(name_buf), kCFStringEncodingUTF8);
                CFRelease(prop);
                if (!ok) continue;

                cs_sensor_cat_t cat;
                bool essential = false;
                if (strstr(name_buf, "tdie") || strstr(name_buf, "TP0s") || strstr(name_buf, "TP1s")) {
                    cat = (die_idx < ctx->machine.perf_cores) ? CS_CAT_CPU_P : CS_CAT_CPU_E;
                    essential = true;
                    die_idx++;
                } else if (strstr(name_buf, "TP1g") || strstr(name_buf, "TP2g") || strstr(name_buf, "TP3g")) {
                    cat = CS_CAT_GPU;
                    essential = (gpu_idx++ < 2);
                } else if (strncmp(name_buf, "NAND", 4) == 0 && nand_idx++ < 2) {
                    cat = CS_CAT_MEM_SSD;
                } else if (strstr(name_buf, "battery")) {
                    cat = CS_CAT_BATTERY;
                } else {
                    continue;
                }

                discovered_sensor_t *s = &ctx->sensors[ctx->sensor_count++];
                memset(s, 0, sizeof(*s));
                CFRetain(svc);
                s->hid_svc = svc;
                s->is_hid = true;
                snprintf(s->desc.key, sizeof(s->desc.key), "HID%02d", ctx->sensor_count);
                snprintf(s->desc.name, sizeof(s->desc.name), "%s", name_buf);
                s->desc.category = (int32_t)cat;
                s->desc.essential = essential;
            }
            CFRelease(svcs);
        }
    }
    CFRelease(nPage);
    CFRelease(nUsage);
    CFRelease(dict);
}

static smc_key_meta_t fetch_first_valid(cs_context_t *ctx, const char *const *candidates, int count) {
    for (int i = 0; i < count; i++) {
        smc_key_meta_t m = fetch_key_meta(ctx, fourcc(candidates[i]));
        if (m.valid) return m;
    }
    smc_key_meta_t empty = {0};
    return empty;
}

cs_context_t *cs_create(void) {
    cs_context_t *ctx = (cs_context_t *)calloc(1, sizeof(cs_context_t));
    if (!ctx) return NULL;
    read_sysctl_str("hw.model", ctx->machine.model_name, sizeof(ctx->machine.model_name), "Mac");
    read_sysctl_str("machdep.cpu.brand_string", ctx->machine.chip_name, sizeof(ctx->machine.chip_name), "Apple Mac");
    ctx->machine.total_cores = (int32_t)read_sysctl_int64("hw.ncpu", 8);
    ctx->machine.physical_cores = (int32_t)read_sysctl_int64("hw.physicalcpu", ctx->machine.total_cores);
    int64_t p0 = read_sysctl_int64("hw.perflevel0.physicalcpu", -1);
    int64_t p1 = read_sysctl_int64("hw.perflevel1.physicalcpu", -1);
#if defined(__arm64__) || defined(__aarch64__)
    ctx->machine.is_apple_silicon = true;
#else
    ctx->machine.is_apple_silicon = (strstr(ctx->machine.chip_name, "Apple") != NULL);
#endif
    if (ctx->machine.is_apple_silicon && p0 > 0) {
        ctx->machine.perf_cores = (int32_t)p0;
        ctx->machine.eff_cores = p1 > 0 ? (int32_t)p1 : 0;
    } else {
        ctx->machine.perf_cores = ctx->machine.physical_cores;
        ctx->machine.eff_cores = 0;
    }
    int64_t mem = read_sysctl_int64("hw.memsize", 16LL * 1024 * 1024 * 1024);
    ctx->machine.total_memory_gb = (double)mem / (1024.0 * 1024.0 * 1024.0);
    int64_t pg = read_sysctl_int64("hw.pagesize", 4096);
    ctx->page_size = pg > 0 ? (uint64_t)pg : 4096ULL;

    int32_t tp_found = 0;
    discover_smc_sensors(ctx, &tp_found);
    if (tp_found == 0) {
        discover_hid_fallback(ctx);
    }

    smc_key_meta_t fnum_meta = fetch_key_meta(ctx, fourcc("FNum"));
    double fnum = read_smc_meta(ctx, &fnum_meta);
    int32_t fcnt = isnan(fnum) ? 0 : (int32_t)llround(fnum);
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
        ctx->fan_min[i] = isnan(mn) ? 1200.0 : mn;
        ctx->fan_max[i] = isnan(mx) ? 4500.0 : mx;
    }

    const char *sys_cands[] = {"PSTR", "PDTR", "PC0R", "PB0R"};
    const char *cpu_cands[] = {"PHPC", "PCPC", "PC0C", "PCPR"};
    const char *soc_cands[] = {"PHPS", "PCPG", "PGTR", "PPSC"};
    const char *mem_cands[] = {"PHPM", "PCPD", "PMTR", "PPMC"};
    const char *dc_cands[]  = {"PDTR", "PBAT", "PPBR"};
    ctx->pwr_meta[0] = fetch_first_valid(ctx, sys_cands, 4);
    ctx->pwr_meta[1] = fetch_first_valid(ctx, cpu_cands, 4);
    ctx->pwr_meta[2] = fetch_first_valid(ctx, soc_cands, 4);
    ctx->pwr_meta[3] = fetch_first_valid(ctx, mem_cands, 4);
    ctx->pwr_meta[4] = fetch_first_valid(ctx, dc_cands, 3);

    CFMutableDictionaryRef bat_match = IOServiceMatching("AppleSmartBattery");
    if (bat_match) ctx->battery_svc = IOServiceGetMatchingService(kIOMainPortDefault, bat_match);
    return ctx;
}

void cs_destroy(cs_context_t *ctx) {
    if (!ctx) return;
    if (ctx->smc_conn != MACH_PORT_NULL) IOServiceClose(ctx->smc_conn);
    for (int32_t i = 0; i < ctx->sensor_count; i++) {
        if (ctx->sensors[i].is_hid && ctx->sensors[i].hid_svc) CFRelease(ctx->sensors[i].hid_svc);
    }
    if (ctx->hid_client) CFRelease(ctx->hid_client);
    if (ctx->battery_svc != IO_OBJECT_NULL) IOObjectRelease(ctx->battery_svc);
    free(ctx);
}

cs_machine_info_t cs_get_machine_info(cs_context_t *ctx) { return ctx->machine; }
int32_t cs_get_sensor_count(cs_context_t *ctx) { return ctx->sensor_count; }
cs_sensor_desc_t cs_get_sensor_desc(cs_context_t *ctx, int32_t index) {
    if (index >= 0 && index < ctx->sensor_count) return ctx->sensors[index].desc;
    cs_sensor_desc_t empty = {0};
    return empty;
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

    out->sensor_count = ctx->sensor_count;
    for (int32_t i = 0; i < ctx->sensor_count; i++) {
        discovered_sensor_t *s = &ctx->sensors[i];
        if (!full_sensors && !s->desc.essential) continue;
        double v = NAN;
        if (s->is_hid && s->hid_svc) {
            IOHIDEventRef evt = IOHIDServiceClientCopyEvent(s->hid_svc, 15LL, 0, 0LL);
            if (evt) {
                v = IOHIDEventGetFloatValue(evt, 15 << 16);
                CFRelease(evt);
            }
        } else {
            v = read_smc_meta(ctx, &s->meta);
        }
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

