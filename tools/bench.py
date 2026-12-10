#!/usr/bin/env python3
"""Measure what the drift costs on this machine.

    bench.py <label> ['{"settings": "to apply"}'] [seconds]

Applies the settings (a JSON patch to ~/.config/omadrift/config.json) for
the run, waits for the drift to show, samples for the given time (10 s), and
prints one line: each process's share of GPU time (the kernel's per-client
figures, /proc/<pid>/fdinfo), how busy the GPU was and what that comes to at
its full clock, the machine's power draw, and the shell's and compositor's
CPU. The settings file is put back byte for byte afterwards.

The drift stops under a tiled window, so to measure on a desktop in use add
"behindWindows": true. That is the worst case: the compositor then redraws
the windows on top of every frame too. The last column says whether the
desktop was in view.

    bench.py "off" '{"enabled": false}'
    bench.py "balanced" '{"enabled": true, "behindWindows": true}'
    bench.py "full" '{"enabled": true, "behindWindows": true, "quality": "full"}'
    bench.py "efficient" '{"enabled": true, "behindWindows": true, "quality": "efficient"}'

Written for an AMD GPU (gpu_busy_percent, hwmon freq1 and power1); run it
inside the desktop session, or over SSH with the session's runtime directory:
it finds the Wayland socket itself.
"""
import glob
import json
import os
import re
import signal
import subprocess
import sys
import time

CONFIG = os.path.expanduser("~/.config/omadrift/config.json")


def session_env():
    env = dict(os.environ)
    runtime = env.setdefault("XDG_RUNTIME_DIR", f"/run/user/{os.getuid()}")
    if "WAYLAND_DISPLAY" not in env:
        sockets = sorted(glob.glob(os.path.join(runtime, "wayland-[0-9]")))
        if sockets:
            env["WAYLAND_DISPLAY"] = os.path.basename(sockets[0])
    return env


ENV = session_env()


def status():
    out = subprocess.run(["bash", "-lc", "omarchy-shell omadrift status"], capture_output=True, text=True, env=ENV).stdout
    try:
        return json.loads(out)
    except ValueError:
        return None


def gpu_time():
    """Nanoseconds of GPU time so far, by (process name, pid, client, engine)."""
    use = {}
    for fd in glob.glob("/proc/[0-9]*/fdinfo/*"):
        try:
            text = open(fd).read()
        except OSError:
            continue
        client = re.search(r"drm-client-id:\s*(\d+)", text)
        if not client:
            continue
        pid = fd.split("/")[2]
        try:
            name = open(f"/proc/{pid}/comm").read().strip()
        except OSError:
            continue
        for engine, ns in re.findall(r"drm-engine-(\w+):\s*(\d+) ns", text):
            use[(name, pid, client.group(1), engine)] = int(ns)
    return use


def cpu_ticks():
    out = {}
    for name in ("quickshell", "Hyprland"):
        for pid in subprocess.run(["pgrep", "-x", name], capture_output=True, text=True).stdout.split():
            fields = open(f"/proc/{pid}/stat").read().rsplit(")", 1)[1].split()
            out[name] = out.get(name, 0) + int(fields[11]) + int(fields[12])
    return out


def first(pattern):
    found = sorted(glob.glob(pattern))
    return found[0] if found else None


BUSY = first("/sys/class/drm/card*/device/gpu_busy_percent")
CARD = os.path.dirname(BUSY) if BUSY else None
CLOCK = first(f"{CARD}/hwmon/hwmon*/freq1_input") if CARD else None
POWER = (first(f"{CARD}/hwmon/hwmon*/power1_average") or first(f"{CARD}/hwmon/hwmon*/power1_input")) if CARD else None
# The GPU's top clock, to scale busy time to: the highest level it lists.
TOP = max((int(m) for m in re.findall(r"(\d+)Mhz", open(f"{CARD}/pp_dpm_sclk").read())), default=0) * 1e6 \
    if CARD and os.path.exists(f"{CARD}/pp_dpm_sclk") else 0


def read_number(path):
    try:
        return int(open(path).read())
    except (OSError, ValueError, TypeError):
        return 0


def main(argv):
    if len(argv) < 2:
        print(__doc__, file=sys.stderr)
        return 2
    label = argv[1]
    patch = json.loads(argv[2]) if len(argv) > 2 else {}
    seconds = float(argv[3]) if len(argv) > 3 else 10
    original = open(CONFIG, "rb").read()
    # A dropped SSH session or a kill still puts the settings back.
    for sig in (signal.SIGTERM, signal.SIGHUP):
        signal.signal(sig, lambda *_: sys.exit(1))
    try:
        config = json.loads(original)
        config.update(patch)
        with open(CONFIG, "w") as f:
            f.write(json.dumps(config, indent=2) + "\n")
        state = None
        for _ in range(40):
            time.sleep(0.5)
            state = status()
            screen = state["screens"][0] if state and state.get("screens") else None
            if screen and screen["shown"] and screen["tilesReady"] == screen["slots"]:
                break
        else:
            if config.get("enabled", True):
                print(f"{label}: the drift never showed: {json.dumps(state)[:300]}")
                return 1
        time.sleep(2)

        g0, c0, t0 = gpu_time(), cpu_ticks(), time.time()
        busy = at_full = watts = 0.0
        n = 0
        while time.time() - t0 < seconds:
            b = read_number(BUSY)
            busy += b
            at_full += b * read_number(CLOCK) / TOP if TOP else 0
            watts += read_number(POWER) / 1e6
            n += 1
            time.sleep(0.1)
        g1, c1, dt = gpu_time(), cpu_ticks(), time.time() - t0

        state = status()
        screen = state["screens"][0] if state and state.get("screens") else {}
        spent = {}
        for key, ns in g1.items():
            d = ns - g0.get(key, ns)
            if d > 0:
                spent[(key[0], key[3])] = spent.get((key[0], key[3]), 0) + d

        def gpu(name, engine="gfx"):
            return 100 * spent.get((name, engine), 0) / 1e9 / dt

        def cpu(name):
            return 100 * (c1.get(name, 0) - c0.get(name, 0)) / os.sysconf("SC_CLK_TCK") / dt

        where = "drift off" if not screen else "covered" if screen.get("covered") else "in view"
        print(f"{label:<28} gpu: shell {gpu('quickshell'):4.1f}%  hyprland {gpu('Hyprland'):4.1f}%  "
              f"owe {gpu('owe-render'):4.1f}%+{gpu('owe-render', 'enc'):4.1f}% video  "
              f"busy {busy / n:4.1f}% (at full clock {at_full / n:4.1f}%)  {watts / n:5.1f} W  "
              f"cpu: shell {cpu('quickshell'):4.1f}%  hyprland {cpu('Hyprland'):4.1f}%  "
              f"{where}  fps {screen.get('fps')}  pacing {screen.get('pacing')}")
        return 0
    finally:
        with open(CONFIG, "wb") as f:
            f.write(original)


if __name__ == "__main__":
    sys.exit(main(sys.argv))
