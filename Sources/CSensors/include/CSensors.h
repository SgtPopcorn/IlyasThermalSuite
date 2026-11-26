#ifndef CSENSORS_H
#define CSENSORS_H

#include <stdbool.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

#define CS_MAX_SMC_SENSORS 40
#define CS_MAX_CORES 32
#define CS_MAX_FANS 4

typedef struct {
    int32_t total_cores;
    int32_t perf_cores;
    int32_t eff_cores;
    double total_memory_gb;
    char model_name[64];
    char chip_name[64];
} cs_machine_info_t;

typedef struct {
    double rpm;
    double min_rpm;
    double max_rpm;
    bool valid;
} cs_fan_t;

typedef struct {
    double system_watts;
    double cpu_pkg_watts;
    double soc_watts;
    double mem_watts;
    double dcin_watts;
} cs_power_t;

typedef struct {
    double total_pct;
    double user_pct;
    double system_pct;
    double idle_pct;
    int32_t core_count;
    double core_pct[CS_MAX_CORES];
    double load1m;
    double load5m;
    double load15m;
} cs_cpu_load_t;

typedef struct {
    double total_gb;
    double used_gb;
    double active_gb;
    double wired_gb;
    double compressed_gb;
    double free_gb;
} cs_memory_t;

typedef struct {
    bool present;
    int32_t percent;
    bool charging;
    bool external_connected;
    double watts;
    int32_t cycle_count;
} cs_battery_t;

typedef struct {
    double smc_temps[CS_MAX_SMC_SENSORS];
    bool smc_valid[CS_MAX_SMC_SENSORS];
    int32_t fan_count;
    cs_fan_t fans[CS_MAX_FANS];
    cs_power_t power;
    cs_cpu_load_t cpu;
    cs_memory_t memory;
    cs_battery_t battery;
} cs_raw_sample_t;

typedef struct cs_context cs_context_t;

cs_context_t *cs_create(const char *const *smc_keys, int32_t smc_count);
void cs_destroy(cs_context_t *ctx);

cs_machine_info_t cs_get_machine_info(cs_context_t *ctx);
void cs_poll(cs_context_t *ctx, cs_raw_sample_t *out, bool full_sensors);

#ifdef __cplusplus
}
#endif

#endif /* CSENSORS_H */
