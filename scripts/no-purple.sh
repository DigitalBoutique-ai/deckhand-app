#!/bin/zsh
# Fail if any purple/violet/indigo/magenta color appears in the client CSS/JS or Swift color literals.
set -euo pipefail
cd "${0:A:h}/.."
files=(Resources/client/*.css Resources/client/*.js Resources/client/*.html Sources/**/*.swift)
bad=0
if grep -niE 'purple|violet|indigo|magenta|fuchsia|orchid|lavender|plum' $files | grep -v 'no-purple' ; then bad=1; fi
python3 - $files <<'PY' || bad=1
import re, sys, colorsys
bad = False
def check(r, g, b, where):
    global bad
    h, l, s = colorsys.rgb_to_hls(r/255, g/255, b/255)
    deg = h * 360
    if s > 0.25 and 0.12 < l < 0.92 and 255 <= deg <= 335:
        print(f"purple-ish color {r},{g},{b} (hue {deg:.0f}) in {where}"); bad = True
for f in sys.argv[1:]:
    t = open(f, encoding='utf-8', errors='ignore').read()
    for m in re.finditer(r'#([0-9a-fA-F]{6})\b', t):
        v = m.group(1); check(int(v[0:2],16), int(v[2:4],16), int(v[4:6],16), f)
    for m in re.finditer(r'rgba?\(\s*(\d+)\s*,\s*(\d+)\s*,\s*(\d+)', t):
        check(int(m.group(1)), int(m.group(2)), int(m.group(3)), f)
    for m in re.finditer(r'Color\(\s*red:\s*([\d.]+)\s*,\s*green:\s*([\d.]+)\s*,\s*blue:\s*([\d.]+)', t):
        check(float(m.group(1))*255, float(m.group(2))*255, float(m.group(3))*255, f)
sys.exit(1 if bad else 0)
PY
if (( bad )); then echo "Purple check failed" >&2; exit 1; fi
echo "No purple hues found"
