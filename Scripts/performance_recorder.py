#!/usr/bin/env python3
"""macOS 26+, Python 3.9+. Run with start, status, stop or export.

One SQLite file per 24-hour recording. CPU and process rows use a 1 s
cadence, system rows 5 s. Times are UTC. Process CPU is per logical core;
machine CPU is normalized to 100%. NULL indicates an unavailable measurement.
"""

import csv
import ctypes as ct
import fcntl
import hashlib
import json
import os
import plistlib
import re
import signal
import socket
import sqlite3
import struct
import subprocess
import sys
import tempfile
import threading
import time
from datetime import datetime, timezone
from pathlib import Path

ROOT = Path.home() / "Library/Logs/Riai"
BUNDLE = "local.matsuri.Aster"  # Installed bundle ID retained across the rename.
ROLES = {
    b"Riai": "Riai",
    b"com.apple.WebKit.WebContent": "WebContent",
    b"com.apple.WebKit.GPU": "GPU",
    b"com.apple.WebKit.Networking": "Networking",
}
SYSTEM = ct.CDLL("/usr/lib/libSystem.B.dylib")
PROC = ct.CDLL("/usr/lib/libproc.dylib")
HOST = SYSTEM.mach_host_self()
TIMEBASE = (ct.c_uint32 * 2)()
SYSTEM.mach_timebase_info(TIMEBASE)
TICK = TIMEBASE[0] / TIMEBASE[1] / 1e9
SYSTEM.mach_continuous_time.restype = ct.c_uint64


def clock():
    # Unlike uptime, this includes sleep. Do not wake the Mac to take samples.
    return SYSTEM.mach_continuous_time() * TICK


def utc():
    return datetime.now(timezone.utc).isoformat(timespec="milliseconds")


def stats(flavor):
    # mach/host_info.h, mach/vm_statistics.h. Retain the full versioned buffer.
    data = (ct.c_uint32 * 256)()
    count = ct.c_uint32(len(data))
    read = SYSTEM.host_statistics if flavor == 3 else SYSTEM.host_statistics64
    if read(HOST, flavor, data, ct.byref(count)) or count.value < (
        4 if flavor == 3 else 33
    ):
        return None
    return data


def cpu_delta(before, after):
    if before is None or after is None:
        return None, None, None
    user, kernel, idle, nice = [(b - a) % 2**32 for a, b in zip(before[:4], after[:4])]
    total = user + kernel + idle + nice
    if not total:
        return None, None, None
    return tuple(
        round(100 * x / total, 2) for x in (user + kernel + nice, user + nice, kernel)
    )


def sys_value(name, offset=0, fmt="I"):
    data = ct.create_string_buffer(128)
    size = ct.c_size_t(len(data))
    status = SYSTEM.sysctlbyname(name, data, ct.byref(size), None, 0)
    if status == 0 and size.value >= offset + struct.calcsize(fmt):
        return struct.unpack_from(fmt, data, offset)[0]
    return None


def network():
    # NET_RT_IFLIST2 exposes the 64-bit counters of if_msghdr2. Only count
    # physical interfaces, avoiding loopback and duplicate VPN traffic.
    mib = (ct.c_int * 6)(4, 17, 0, 0, 6, 0)
    size = ct.c_size_t()
    if SYSTEM.sysctl(mib, 6, None, ct.byref(size), None, 0):
        return {}
    size.value += 4096
    data = ct.create_string_buffer(size.value)
    if SYSTEM.sysctl(mib, 6, data, ct.byref(size), None, 0):
        return {}
    counters = {}
    pos = 0
    while pos + 4 <= size.value:
        length, _, kind = struct.unpack_from("=HBB", data, pos)
        if length < 4 or pos + length > size.value:
            break
        if kind == 0x12 and length >= 112:  # RTM_IFINFO2
            index = struct.unpack_from("=H", data, pos + 12)[0]
            try:
                if socket.if_indextoname(index).startswith(("en", "pdp_ip")):
                    counters[index] = struct.unpack_from("=QQ", data, pos + 96)
            except OSError:
                pass  # Interface removed during enumeration.
        pos += length
    return counters


def bind(lib, name, result, *args):
    fn = getattr(lib, name)
    fn.restype, fn.argtypes = result, args
    return fn


# Direct registry reads avoid spawning ioreg or serializing full device trees.
PTR, UINT = ct.c_void_p, ct.c_uint32
IO = ct.CDLL("/System/Library/Frameworks/IOKit.framework/IOKit")
CF = ct.CDLL("/System/Library/Frameworks/CoreFoundation.framework/CoreFoundation")
matching = bind(IO, "IOServiceMatching", PTR, ct.c_char_p)
services = bind(IO, "IOServiceGetMatchingServices", UINT, UINT, PTR, ct.POINTER(UINT))
iterator_next = bind(IO, "IOIteratorNext", UINT, UINT)
io_release = bind(IO, "IOObjectRelease", UINT, UINT)
property_value = bind(IO, "IORegistryEntryCreateCFProperty", PTR, UINT, PTR, PTR, UINT)
entry_id = bind(
    IO, "IORegistryEntryGetRegistryEntryID", UINT, UINT, ct.POINTER(ct.c_uint64)
)
cf_string = bind(CF, "CFStringCreateWithCString", PTR, PTR, ct.c_char_p, UINT)
release = bind(CF, "CFRelease", None, PTR)
lookup = bind(CF, "CFDictionaryGetValue", PTR, PTR, PTR)
type_id = bind(CF, "CFGetTypeID", ct.c_ulong, PTR)
number = bind(CF, "CFNumberGetValue", ct.c_bool, PTR, ct.c_int, PTR)
boolean = bind(CF, "CFBooleanGetValue", ct.c_bool, PTR)


def value(ref):
    if ref:
        if type_id(ref) == CF.CFBooleanGetTypeID():
            return int(boolean(ref))
        if type_id(ref) == CF.CFNumberGetTypeID():
            result = ct.c_int64()
            if number(ref, 4, ct.byref(result)):  # kCFNumberSInt64Type
                return result.value
    return None


def registry(device, group, *fields):
    iterator = UINT()
    rows = {}
    if services(0, matching(device), ct.byref(iterator)):
        return rows
    try:
        while entry := iterator_next(iterator):
            key_id = ct.c_uint64()
            props = None
            try:
                if entry_id(entry, ct.byref(key_id)):
                    continue
                if group:
                    key = cf_string(None, group, 0x08000100)
                    props = property_value(entry, key, None, 0)
                    release(key)
                    if not props or type_id(props) != CF.CFDictionaryGetTypeID():
                        continue
                vals = []
                for field in fields:
                    key = cf_string(None, field, 0x08000100)
                    ref = (
                        lookup(props, key)
                        if props
                        else property_value(entry, key, None, 0)
                    )
                    vals.append(value(ref))
                    if ref and not props:
                        release(ref)
                    release(key)
                rows[key_id.value] = tuple(vals)
            finally:
                if props:
                    release(props)
                io_release(entry)
    finally:
        io_release(iterator)
    return rows


# NSProcessInfo.thermalState, using the system Objective-C runtime.
FOUNDATION = ct.CDLL("/System/Library/Frameworks/Foundation.framework/Foundation")
OBJC = ct.CDLL("/usr/lib/libobjc.A.dylib")
selector = bind(OBJC, "sel_registerName", PTR, ct.c_char_p)
get_class = bind(OBJC, "objc_getClass", PTR, ct.c_char_p)
send = bind(OBJC, "objc_msgSend", PTR, PTR, PTR)
thermal_state = ct.CFUNCTYPE(ct.c_long, PTR, PTR)(("objc_msgSend", OBJC))
pool_push = bind(OBJC, "objc_autoreleasePoolPush", PTR)
pool_pop = bind(OBJC, "objc_autoreleasePoolPop", None, PTR)


def thermal():
    pool = pool_push()
    try:
        info = send(get_class(b"NSProcessInfo"), selector(b"processInfo"))
        return thermal_state(info, selector(b"thermalState")) if info else None
    finally:
        pool_pop(pool)


def rates(previous, current, seconds):
    # Compare the same devices only, ignoring resets and hot-plugged disks.
    result = []
    for i in range(2):
        deltas = [
            vals[i] - previous[key][i]
            for key, vals in current.items()
            if key in previous
            and vals[i] is not None
            and previous[key][i] is not None
            and vals[i] >= previous[key][i]
        ]
        result.append(round(sum(deltas) / seconds, 1) if seconds and deltas else None)
    return result


def io_counters():
    return registry(
        b"IOBlockStorageDriver", b"Statistics", b"Bytes (Read)", b"Bytes (Write)"
    ), network()


def system_sample(previous, current, seconds):
    vm = stats(4)
    page = os.sysconf("SC_PAGE_SIZE")
    # HOST_VM_INFO64: active, wired, compressor_page_count in 32-bit words.
    memory = [vm[i] * page if vm is not None else None for i in (1, 3, 32)]
    gpu = registry(
        b"IOAccelerator",
        b"PerformanceStatistics",
        b"Device Utilization %",
        b"Renderer Utilization %",
        b"Tiler Utilization %",
    )
    battery = registry(
        b"AppleSmartBattery",
        None,
        b"CurrentCapacity",
        b"MaxCapacity",
        b"ExternalConnected",
    )
    charge, maximum, ac = next(iter(battery.values()), (None, None, None))
    percent = (
        round(100 * charge / maximum, 1) if maximum and charge is not None else None
    )
    return (
        *memory,
        sys_value(b"kern.memorystatus_vm_pressure_level"),
        sys_value(b"vm.swapusage", 16, "Q"),
        *next(iter(gpu.values()), (None,) * 3),
        thermal(),
        percent,
        ac,
        *rates(previous[0], current[0], seconds),
        *rates(previous[1], current[1], seconds),
    )


def coalition(pid):
    # WebKit helpers have launchd as parent. Match the actual resource group,
    # never infer ownership from the helper name or its launch time alone.
    try:
        result = subprocess.run(
            ["/bin/launchctl", "print", f"pid/{pid}"],
            check=False,
            capture_output=True,
            timeout=1,
            env={"PATH": "/usr/bin:/bin"},
        )
    except (OSError, subprocess.TimeoutExpired):
        return None
    block = re.search(rb"resource coalition = \{([^}]+)\}", result.stdout)
    if not block:
        return None
    identity = re.search(rb"bundle ID = (\S+)", block[1])
    group = re.search(rb"\bID = (\d+)", block[1])
    if not group or not identity:
        return 0
    return int(group[1]) if identity[1] == BUNDLE.encode() else 0


class Processes:
    def __init__(self):
        self.groups = {}
        self.times = {}
        self.name = ct.create_string_buffer(64)
        self.task = (ct.c_int32 * 24)()  # proc_taskinfo
        self.usage = (ct.c_uint64 * 32)()  # rusage_info_v2, including 16-byte UUID

    def sample(self, now):
        capacity = 2048
        while True:
            pids = (ct.c_int * capacity)()
            count = PROC.proc_listallpids(pids, ct.sizeof(pids))
            if count < capacity:
                break
            capacity *= 2
        groups, times, rows, owners = {}, {}, [], set()
        for pid in pids[: max(0, count)]:
            if PROC.proc_name(pid, self.name, len(self.name)) <= 0:
                continue
            role = ROLES.get(self.name.value)
            if not role or PROC.proc_pid_rusage(pid, 2, ct.byref(self.usage)):
                continue
            start_ticks = self.usage[10]
            key = pid, start_ticks
            group = self.groups.get(key)
            if group is None:
                group = coalition(pid)
                if group is None:
                    continue
            groups[key] = group
            if not group:
                continue
            if role == "Riai":
                owners.add(group)
            cpu = (self.usage[2] + self.usage[3]) * TICK
            percent = None
            if key in self.times:
                stamp, last = self.times[key]
                if now > stamp and cpu >= last:
                    percent = round(100 * (cpu - last) / (now - stamp), 2)
            times[key] = now, cpu
            size = ct.sizeof(self.task)
            threads = (
                self.task[21]
                if PROC.proc_pidinfo(pid, 4, 0, self.task, size) == size
                else None
            )
            rows.append(
                (
                    group,
                    pid,
                    start_ticks,
                    role,
                    percent,
                    self.usage[9],
                    self.usage[8],
                    threads,
                )
            )
        self.groups, self.times = groups, times
        return [row for row in rows if row[0] in owners]


SCHEMA = """
CREATE TABLE recording(start_utc TEXT, duration_s INTEGER, pid INTEGER, end_utc TEXT, state TEXT);
CREATE TABLE cpu(utc TEXT PRIMARY KEY, interval_s REAL, busy_pct REAL, user_pct REAL, kernel_pct REAL,
                 load_1m REAL, load_5m REAL, load_15m REAL) WITHOUT ROWID;
CREATE TABLE processes(utc TEXT, coalition INTEGER, pid INTEGER, start_ticks INTEGER, role TEXT,
                       cpu_pct REAL, footprint_bytes INTEGER, rss_bytes INTEGER, threads INTEGER,
                       PRIMARY KEY(utc,pid)) WITHOUT ROWID;
CREATE TABLE system(utc TEXT PRIMARY KEY, interval_s REAL, active_bytes INTEGER, wired_bytes INTEGER,
                    compressed_bytes INTEGER, pressure_level INTEGER, swap_used_bytes INTEGER,
                    gpu_pct INTEGER, renderer_pct INTEGER, tiler_pct INTEGER, thermal_state INTEGER,
                    battery_pct REAL, external_power INTEGER, disk_read_Bps REAL, disk_write_Bps REAL,
                    net_rx_Bps REAL, net_tx_Bps REAL) WITHOUT ROWID;
"""


def record(path, duration):
    stopping = threading.Event()
    for sig in (signal.SIGTERM, signal.SIGINT):
        signal.signal(sig, lambda *_: stopping.set())
    started = clock()
    db = sqlite3.connect(path)
    try:
        db.execute("PRAGMA journal_mode=WAL")
        db.execute("PRAGMA synchronous=NORMAL")
        db.executescript(SCHEMA)
        db.execute(
            "INSERT INTO recording VALUES (?,?,?,NULL,'running')",
            (utc(), duration, os.getpid()),
        )
        db.commit()
        tracker = Processes()
        before = stats(3)
        counters = io_counters()
        last = slow = clock()
        tracker.sample(last)
        next_tick = started + 1
        next_slow = started + 5
        deadline = started + duration
        state = "complete"
        while True:
            if stopping.wait(max(0, min(next_tick, deadline) - clock())):
                state = "stopped"
                break
            now = clock()
            if now >= deadline + 1 or (now >= deadline and next_tick > deadline):
                break
            if now < next_tick:
                continue
            stamp = utc()
            after = stats(3)
            processes = tracker.sample(now)
            with db:
                db.execute(
                    "INSERT INTO cpu VALUES (?,?,?,?,?,?,?,?)",
                    (
                        stamp,
                        round(now - last, 4),
                        *cpu_delta(before, after),
                        *os.getloadavg(),
                    ),
                )
                db.executemany(
                    "INSERT INTO processes VALUES (?,?,?,?,?,?,?,?,?)",
                    ((stamp, *row) for row in processes),
                )
                if now >= next_slow:
                    latest = io_counters()
                    db.execute(
                        "INSERT INTO system VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)",
                        (
                            stamp,
                            round(now - slow, 4),
                            *system_sample(counters, latest, now - slow),
                        ),
                    )
                    slow, counters = now, latest
                    next_slow += 5 * (1 + int((now - next_slow) // 5))
            before, last = after, now
            # No burst of backfilled samples after sleep or a delayed tick.
            next_tick += 1 + int(now - next_tick)
            if now >= deadline:
                break
        with db:
            db.execute("UPDATE recording SET state=?, end_utc=?", (state, utc()))
    finally:
        db.close()


def label(root):
    suffix = hashlib.sha256(os.fsencode(root)).hexdigest()[:12]
    return "local.matsuri.Riai.performance." + suffix


def target(root):
    return f"gui/{os.getuid()}/{label(root)}"


def running(root):
    proc = subprocess.run(
        ["/bin/launchctl", "print", target(root)], check=False, capture_output=True
    )
    match = re.search(rb"(?m)^\s*pid = (\d+)$", proc.stdout)
    return int(match[1]) if match else None


def latest(root):
    return max(
        root.glob("performance-*.sqlite3"),
        default=None,
        key=lambda f: f.stat().st_mtime_ns,
    )


def status(root):
    pid = running(root)
    path = latest(root)
    if not path:
        return {"pid": pid, "state": "starting" if pid else "idle"}
    try:
        with sqlite3.connect(path.as_uri() + "?mode=ro", uri=True) as db:
            db.row_factory = sqlite3.Row
            row = db.execute("SELECT * FROM recording").fetchone()
            if not row:
                return {"pid": pid, "state": "starting"}
            result = dict(row)
            result["database"] = str(path)
            result["samples"], result["last_utc"] = db.execute(
                "SELECT count(*),max(utc) FROM cpu"
            ).fetchone()
    except sqlite3.OperationalError:
        return {"pid": pid, "state": "starting" if pid else "unavailable"}
    if result["state"] == "running" and result["pid"] != pid:
        result["state"] = "interrupted"
    return result


def start(root, duration=86400):
    root.mkdir(mode=0o700, parents=True, exist_ok=True)
    with (root / ".start.lock").open("a") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        if running(root):
            return status(root)
        # An exited one-shot job can remain registered until logout.
        subprocess.run(
            ["/bin/launchctl", "bootout", target(root)],
            check=False,
            capture_output=True,
        )
        path = root / datetime.now(timezone.utc).strftime(
            "performance-%Y%m%dT%H%M%S%fZ.sqlite3"
        )
        errors = path.with_suffix(".stderr")
        errors.touch(mode=0o600, exist_ok=False)
        # launchctl submit implies KeepAlive. Bootstrap a temporary, one-shot
        # user job instead, without registering anything for the next login.
        with tempfile.NamedTemporaryFile(dir=root, suffix=".plist") as job:
            plistlib.dump(
                {
                    "Label": label(root),
                    "RunAtLoad": True,
                    "KeepAlive": False,
                    "StandardErrorPath": str(errors),
                    "ProgramArguments": [
                        sys.executable,
                        "-B",
                        str(Path(__file__).resolve()),
                        "_record",
                        str(path),
                        str(duration),
                    ],
                },
                job,
            )
            job.flush()
            subprocess.run(
                ["/bin/launchctl", "bootstrap", f"gui/{os.getuid()}", job.name],
                check=True,
            )
        for _ in range(60):
            time.sleep(0.1)
            result = status(root)
            if result.get("database") == str(path) and result["state"] == "running":
                return result
        raise RuntimeError(str(errors))


def stop(root):
    if running(root):
        subprocess.run(["/bin/launchctl", "bootout", target(root)], check=True)
        for _ in range(50):
            if status(root)["state"] in ("complete", "stopped"):
                break
            time.sleep(0.1)
    return status(root)


def export(root):
    path = latest(root)
    if not path:
        return {"state": "idle"}
    folder = path.with_name(
        path.stem + datetime.now(timezone.utc).strftime("-%H%M%S%f")
    )
    folder.mkdir(mode=0o700)
    with sqlite3.connect(path.as_uri() + "?mode=ro", uri=True) as db:
        db.execute("BEGIN")  # The CSVs describe the same instant, even while recording.
        for table in ("recording", "cpu", "processes", "system"):
            rows = db.execute("SELECT * FROM " + table)
            with (folder / (table + ".csv")).open(
                "w", newline="", encoding="utf-8"
            ) as file:
                writer = csv.writer(file)
                writer.writerow([col[0] for col in rows.description])
                writer.writerows(rows)
    return {"export": str(folder)}


if __name__ == "__main__":
    os.umask(0o077)
    actions = {"start": start, "status": status, "stop": stop, "export": export}
    if len(sys.argv) == 4 and sys.argv[1] == "_record":
        record(Path(sys.argv[2]), int(sys.argv[3]))
    elif len(sys.argv) == 2 and sys.argv[1] in actions:
        print(json.dumps(actions[sys.argv[1]](ROOT)))
    else:
        sys.exit(json.dumps({"actions": list(actions)}))
