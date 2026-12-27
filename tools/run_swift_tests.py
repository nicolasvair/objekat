#!/usr/bin/env python3
"""Compiles and runs the pure tests `tools/test_*.swift`, several at once, from the command written in each header.

    run_swift_tests.py --work DIR [--jobs 5] [--limit 240] [NAME ...]        NAME: `test_NAME.swift`; none = all of them

The command is the first run of comment lines holding `swiftc`, up to the first line that does not end in a backslash.
The directory follows the paths it names: `../objekat` or `cd tools` = tools/, otherwise the root. Outputs written in
/tmp are redirected to DIR, so that two runs never overwrite each other. Exit: 0 when everything is green.
"""
import argparse, os, re, subprocess, sys, time
from concurrent.futures import ThreadPoolExecutor

TOOLS = os.path.dirname(os.path.abspath(__file__)); ROOT = os.path.dirname(TOOLS)
a = argparse.ArgumentParser()
a.add_argument("--work", required=True); a.add_argument("--jobs", type=int, default=5)
a.add_argument("--limit", type=float, default=240); a.add_argument("names", nargs="*")
o = a.parse_args(); W = os.path.abspath(o.work); os.makedirs(W, exist_ok=True)
names = o.names or sorted(f[5:-6] for f in os.listdir(TOOLS) if f.startswith("test_") and f.endswith(".swift"))


def command(name):
    lines, out = open("%s/test_%s.swift" % (TOOLS, name)).read().split("\n"), []
    for l in lines:
        body = re.sub(r"^\s*(//+|\*)\s?", "", l).strip()
        if not out and "swiftc " not in body: continue
        if out and not l.lstrip().startswith(("//", "*")): break
        out.append(body)
        if not body.endswith("\\"):
            # `-o x` then `&& x` on the next line, without a backslash
            nxt = lines[lines.index(l) + 1] if lines.index(l) + 1 < len(lines) else ""
            nb = re.sub(r"^\s*(//+|\*)\s?", "", nxt).strip()
            if nb.startswith("&&"): out[-1] += " \\"; continue
            break
    return "\n".join(out)


def one(name):
    t0, cmd = time.time(), command(name)
    if not cmd: return name, "no command", "", 0
    d = "%s/%s" % (W, name); os.makedirs(d, exist_ok=True)
    cwd = TOOLS if "../objekat" in cmd or "cd tools" in cmd else ROOT
    cmd = re.sub(r"\bcd tools\s*&&\s*", "", cmd)
    cmd = re.sub(r"/tmp\b", d, cmd)
    cmd = re.sub(r"\s\[[^\]]*\]\s*$", "", cmd)      # an optional argument, as a header writes it
    if " -o " not in cmd: cmd = cmd.replace("swiftc ", "swiftc -o %s/a.out " % d, 1)
    if "&&" not in cmd.split("swiftc", 1)[1]: cmd += " && " + re.search(r" -o (\S+)", cmd).group(1)
    try:
        r = subprocess.run(["/bin/bash", "-c", cmd], cwd=cwd, capture_output=True, text=True, timeout=o.limit)
        text, code = r.stdout + r.stderr, r.returncode
    except subprocess.TimeoutExpired as e: text, code = str(e), "timeout"
    open(d + "/log.txt", "w").write(cmd + "\n\n" + text)
    compiled = "error:" not in text
    state = "ok" if code == 0 else ("does not compile" if not compiled else "FAILED (%s)" % code)
    first = next((l for l in text.split("\n") if "error:" in l or re.search(r"FAIL|KO|✗", l)), "")
    return name, state, first.strip()[-170:] if state != "ok" else "", time.time() - t0


with ThreadPoolExecutor(o.jobs) as ex: res = list(ex.map(one, names))
bad = [r for r in res if r[1] != "ok"]
for r in bad: print("%-32s %s   %s" % r[:3])
print("%d green out of %d" % (len(res) - len(bad), len(res))); sys.exit(bool(bad))
