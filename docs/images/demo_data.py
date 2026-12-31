#!/usr/bin/env python3
"""Prints made-up metrics, for the documentation's screenshots and to test without a Mac.

A story of six hours on an invented Mac, in the format VictoriaMetrics imports. It
repeats for a longer time, and goes on for one hour after the end, so that a test can
last that long. No line comes from a real Mac. scripts/tests/demo-stack.sh shows it in
barograph's dashboards.

Usage: python3 -I docs/images/demo_data.py [END_UNIX_SECONDS [HOURS]]
"""
import math
import random
import sys
import time

HOURS, STEP, GB, MB = 6, 30, 1 << 30, 1 << 20
CORES, MEMORY = 10, 16 * GB
rng = random.Random(1)   # the same picture every time

# process: (CPU %, memory, disk writes per second, wakeups per second), when idle
PROCESSES = {
    "Web Browser": (22, 2.6 * GB, 0.2 * MB, 90),
    "Code Editor": (14, 1.7 * GB, 0.1 * MB, 60),
    "Video Editor": (2, 0.9 * GB, 0, 10),
    "Chat App": (5, 0.8 * GB, 0.05 * MB, 75),
    "Music Player": (3, 0.4 * GB, 0, 45),
    "Backup Tool": (0.5, 0.2 * GB, 0, 4),
    "WindowServer": (12, 0.7 * GB, 0, 110),
    "kernel_task": (8, 0.5 * GB, 0.3 * MB, 240),
    # barograph itself, near the costs in docs/explain/costs.md
    "grafana": (1.5, 190 * MB, 0.002 * MB, 180),
    "victoria-metrics": (1, 260 * MB, 0.02 * MB, 60),
    "telegraf": (0.4, 30 * MB, 0, 20),
    "barograph-exporter": (0.4, 10 * MB, 0, 10),
    "barograph": (0.2, 30 * MB, 0, 5),   # the menu bar view
}


def bump(hour, start, end):
    """0 outside [start, end], close to 1 inside, with soft edges."""
    return max(0.0, min(1.0, (hour - start) * 12, (end - hour) * 12))


def noise(amount):
    return max(0.05, rng.gauss(1, amount))


def sample(hour):
    """(metric with labels, value) for one moment of the story."""
    export = bump(hour, 3.1, 4.3)    # a video export: CPU, GPU, heat, memory pressure
    backup = bump(hour, 1.2, 1.7)    # a backup: disk
    battery = hour < 2               # then the adapter is plugged in
    total_cpu = 0
    for name, (cpu, memory, writes, wakeups) in PROCESSES.items():
        cpu, memory = cpu * noise(0.25), memory * noise(0.01)
        writes *= noise(0.4)
        if name == "Video Editor":
            cpu, memory, writes = cpu + 610 * export * noise(0.06), memory + 5.2 * GB * export, writes + 45 * MB * export
        if name == "Backup Tool":
            cpu, writes = cpu + 85 * backup * noise(0.1), writes + 120 * MB * backup * noise(0.2)
        if name == "Web Browser":
            memory += 0.35 * GB * hour   # it grows all afternoon
        total_cpu += cpu
        labels = '{process="%s",app="%s",user="demo"}' % (name, name)
        yield "barograph_process_cpu_percent" + labels, cpu
        yield "barograph_process_footprint_bytes" + labels, memory
        yield "barograph_process_disk_write_bytes_per_second" + labels, writes
        yield "barograph_process_disk_read_bytes_per_second" + labels, writes * 0.6 * noise(0.3)
        yield "barograph_process_energy_watts" + labels, cpu * 0.035
        yield "barograph_process_wakeups_per_second" + labels, wakeups * noise(0.2)
        yield "barograph_process_pageins_per_second" + labels, 3 * noise(0.5) * (1 + 20 * export)
        yield "barograph_process_threads" + labels, 40 + len(name)
        yield "barograph_process_count" + labels, 14 if name == "Web Browser" else 1

    busy = min(98, total_cpu / CORES)
    yield 'cpu_usage_active{cpu="cpu-total"}', busy
    yield 'cpu_usage_user{cpu="cpu-total"}', busy * 0.78
    yield 'cpu_usage_system{cpu="cpu-total"}', busy * 0.22
    for core in range(CORES):
        yield 'cpu_usage_active{cpu="cpu%d"}' % core, min(100, busy * noise(0.2))
    for minutes, spread in ((1, 0.12), (5, 0.05), (15, 0.02)):
        yield "system_load%d" % minutes, total_cpu / 100 * 1.25 * noise(spread)
    yield "system_n_cpus", CORES

    wired, compressed = 2.1 * GB, (1.1 + 2.2 * export) * GB
    app = (7.2 + 3.2 * export + 0.2 * hour) * GB
    cached = max(0.3 * GB, MEMORY - wired - compressed - app - 0.3 * GB)
    for kind, value in (("app", app), ("wired", wired), ("compressed", compressed),
                        ("cached_files", cached), ("free", 0.3 * GB)):
        yield 'barograph_memory_bytes{kind="%s"}' % kind, value
    yield "barograph_memory_used_bytes", min(MEMORY, app + wired + compressed)
    yield "barograph_memory_total_bytes", MEMORY
    yield "barograph_memory_pressure", 1 if export > 0.9 else 0
    yield "barograph_memory_available_percent", 62 - 38 * export + rng.gauss(0, 1)
    yield "barograph_swap_used_bytes", (0.2 + 1.6 * export) * GB
    yield "barograph_swap_total_bytes", 3 * GB
    yield "barograph_thermal_state", 1 if export > 0.9 else 0

    yield "barograph_fan_count", 1
    late = bump(hour, 3.2, 4.4)      # the fan follows the heat, some minutes later
    yield 'barograph_fan_speed_rpm{fan="0"}', 1350 + 3900 * late
    yield 'barograph_fan_min_rpm{fan="0"}', 1350
    yield 'barograph_fan_max_rpm{fan="0"}', 5800

    gpu = 9 * noise(0.4) + 70 * export * noise(0.05)
    yield 'barograph_gpu_device_utilization_percent{gpu="0"}', min(100, gpu)
    watts = 7 * noise(0.1) + total_cpu * 0.045 + gpu * 0.1
    yield "barograph_system_power_watts", watts
    yield "barograph_battery_power_watts", -watts if battery else 12 * (1 - hour / HOURS)
    yield "barograph_battery_charge_percent", 88 - 14 * hour if battery else min(100, 60 + 16 * (hour - 2))
    yield "barograph_power_adapter_connected", 0 if battery else 1
    yield 'disk_used_percent{path="/System/Volumes/Data"}', 71
    yield 'disk_free{path="/System/Volumes/Data"}', 290 * 1e9
    yield 'barograph_exporter_info{version="0.0.0-demo"}', 1
    yield "barograph_exporter_collect_seconds", 0.02 * noise(0.1)
    yield "barograph_exporter_running_as_root", 1

    # Claude Code runs two times, with hours between: a total must not count the time between.
    if 0.5 < hour < 0.8 or 4.5 < hour < 4.7:
        labels = '{process="claude",app="claude",user="demo"}'
        yield "barograph_process_cpu_percent" + labels, 40
        yield "barograph_process_footprint_bytes" + labels, 0.4 * GB
        yield "barograph_process_disk_write_bytes_per_second" + labels, 2 * MB
        yield "barograph_process_energy_watts" + labels, 1.4
        yield "barograph_process_count" + labels, 1


def main():
    end = int(float(sys.argv[1]) if len(sys.argv) > 1 else time.time())
    total = int(sys.argv[2]) if len(sys.argv) > 2 else HOURS
    for t in range(end - total * 3600, end + 3601, STEP):
        hour = ((t - end) / 3600) % HOURS
        for metric, value in sample(hour):
            if math.isfinite(value):
                print("%s %.4f %d" % (metric, value, t * 1000))


if __name__ == "__main__":
    main()
