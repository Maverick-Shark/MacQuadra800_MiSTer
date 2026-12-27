#!/usr/bin/env python3
"""Check board pins and multicorner timing before packaging a Chameleon96 RBF."""
from pathlib import Path
import hashlib
import re
import sys

project = "MacQuadra800_ch96"
root = Path(__file__).resolve().parents[2]
output = root / "output_files"


def report(name):
    return (output / (project + "." + name)).read_text(encoding="latin-1")


def require(ok, message):
    if not ok:
        sys.exit(message)


for stage in ("map", "fit", "asm", "sta"):
    require("was successful. 0 errors" in report(stage + ".rpt"), stage + " failed")
summary = report("fit.summary")
require("Device : 5CSEBA6U19I7" in summary and "Top-level Entity Name : ch96_top" in summary,
        "Wrong device or top level")
pins = (root / "template/sys/pins_ch96.tcl").read_text()
expected = {n: p for p, n in re.findall(r"^set_location_assignment PIN_(\w+)\s+-to (\S+)", pins, re.M)}
actual = dict(re.findall(r"^((?:LCD_|I2S_|I2C2_|LED_)\S+)\s+: (\w+)\s+:", report("pin"), re.M))
require(expected == actual and len(expected) == 28 and "Total pins : 28 /" in summary,
        "Fitted pins differ from the Chameleon96 template")
print("PASS device, top level and all 28 Chameleon96 pins")

sta = report("sta.rpt")
for label in ("Illegal Clocks", "Unconstrained Clocks"):
    require(re.search(rf"; {label} +; 0 +; 0 +;", sta), label + " found or missing report")
for label in ("Unconstrained Input Ports", "Unconstrained Output Ports"):
    row = re.search(rf"; {label} +; (\d+) +; (\d+) +;", sta)
    require(row, "Missing " + label)
    print(f"{label} (setup/hold) {row[1]}/{row[2]}")
print("Checking constrained paths only. Board I/O requires hardware verification.")
timing = report("sta.summary")
for kind in ("Setup", "Hold", "Recovery", "Removal", "Minimum Pulse Width"):
    paths = re.findall(r"Type +: +(.+?) Model " + kind + r" .*?\nSlack : +(-?[.0-9]+)", timing)
    require(len({corner for corner, slack in paths}) == 4, "Missing corners for " + kind)
    worst = min(float(s) for _, s in paths)
    require(worst >= 0, f"{kind} failed at {worst} ns")
    print(f"PASS {kind} worst slack {worst:.3f} ns")
for domain in ("|emu|pll|", "|emu|pllv|", "|pll_hdmi|", "|pll_audio|"):
    require(any(" Model Setup " in line and domain in line for line in timing.splitlines()),
            "Missing timing for " + domain)

stamp = re.search(r'BUILD_DATE "(\d{6})"', (root / "build_id.v").read_text()).group(1)
dest = root / "releases" / f"MacQuadra800_20{stamp}_ch96.rbf"
data = (output / (project + ".rbf")).read_bytes()
require(data and (not dest.exists() or dest.read_bytes() == data),
        "Empty RBF or different bytes already released under that date")
if sys.argv[1:] == ["--package"] and not dest.exists():
    dest.write_bytes(data)
print(dest.name, len(data), "bytes", hashlib.sha256(data).hexdigest())
