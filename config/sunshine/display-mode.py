#!/usr/bin/env -S python3 -I
"""Match the host display to the Moonlight client while it streams.

Sunshine runs this before a stream ('on <width> <height> <fps>') and after it ('off').
It always exits 0: a failed switch should not stop the stream.
"""
import glob
import json
import os
import subprocess
import sys

STATE = os.path.join(os.environ.get("XDG_RUNTIME_DIR", "/tmp"), "sunshine-display-mode.json")


def doctor(*args):
    return subprocess.run(["kscreen-doctor", *args], capture_output=True, text=True, timeout=20).stdout


def is_virtual(name):
    """Whether this output is the display made by make-edid.py."""
    for path in glob.glob(f"/sys/class/drm/card*-{name}/edid"):
        with open(path, "rb") as f:
            if b"NautilusVD" in f.read():
                return True
    return False


def stream_output():
    """The virtual display if it is set up, else the HDMI dummy plug."""
    outputs = [o for o in json.loads(doctor("-j"))["outputs"] if o["connected"] and o["enabled"]]
    for wanted in (is_virtual, lambda name: name.startswith("HDMI")):
        for out in outputs:
            if wanted(out["name"]):
                return out
    sys.exit("no virtual or HDMI display is enabled")


def pick(modes, width, height, fps):
    """An exact size if there is one, else the smallest mode that covers the client."""
    def fast_enough(mode):
        return mode["refreshRate"] >= fps - 0.5

    def size(mode):
        return mode["size"]["width"], mode["size"]["height"]

    exact = [m for m in modes if size(m) == (width, height)]
    if not exact:
        larger = [m for m in modes if size(m)[0] >= width and size(m)[1] >= height]
        larger = [m for m in larger if fast_enough(m)] or larger
        if not larger:
            return None
        area = min(size(m)[0] * size(m)[1] for m in larger)
        exact = [m for m in larger if size(m)[0] * size(m)[1] == area]
    fast = [m for m in exact if fast_enough(m)]
    if fast:
        return min(fast, key=lambda m: abs(m["refreshRate"] - fps))
    return max(exact, key=lambda m: m["refreshRate"])


def apply(name, mode_id, scale):
    doctor(f"output.{name}.mode.{mode_id}", f"output.{name}.scale.{scale:g}")


def on(width, height, fps):
    out = stream_output()
    mode = pick(out["modes"], width, height, fps)
    if not mode:
        sys.exit(f"no mode covers {width}x{height}")
    # Keep the first saved mode if an earlier stream never restored it.
    if not os.path.exists(STATE):
        with open(STATE, "w") as f:
            json.dump({"name": out["name"], "mode": out["currentModeId"], "scale": out["scale"]}, f)
    # Keeps the desktop the same apparent size in every mode (800 lines at scale 1).
    apply(out["name"], mode["id"], max(1.0, round(mode["size"]["height"] / 800 * 20) / 20))
    print(f"{width}x{height}@{fps}: using {mode['name']}")


def off():
    if not os.path.exists(STATE):
        return
    with open(STATE) as f:
        saved = json.load(f)
    apply(saved["name"], saved["mode"], saved["scale"])
    os.remove(STATE)


if __name__ == "__main__":
    try:
        if sys.argv[1] == "on":
            on(*(int(float(a)) for a in sys.argv[2:5]))
        else:
            off()
    except (SystemExit, Exception) as error:  # noqa: B036
        print(f"display-mode: {error}", file=sys.stderr)
