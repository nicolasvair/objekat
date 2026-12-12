<!-- objekat-custom-scripts-readme v1 — written by OBJEKAT; delete this line to keep your own edits -->
# OBJEKAT custom scripts

A **custom script** is a small program of yours (Python, or anything executable) that drives OBJEKAT from external
controllers: several MIDI devices, OSC (TouchOSC…), a serial port (Arduino…), all at once. OBJEKAT launches it, hands it
what those controllers send, and the script answers by sending commands to OBJEKAT.

This file is for you **and for a language model writing a script for you**: give it this README and say what you want.

Not to be confused with **extensions** (menu *Extensions*, folder `../Extensions/`): those are launched from a menu to
do one job. A custom script runs in the background, for as long as its controllers are there.

---

## 1. Where it lives

```
Custom Scripts/
  README.md                 this file (rewritten by OBJEKAT unless you delete its first line)
  my-script/                one folder per script — its NAME is the script's identity
    manifest.json
    script.py               chmod +x, starts with  #!/usr/bin/env python3
```

In OBJEKAT: **MIDI mapping window → Custom scripts** lists the scripts of this folder. From there you open the folder,
create a script from a template (*New script*), open a script in your text editor, switch it on or off, bind its
controls, and read its log. *Reload* rereads the folder after you add or rename one.

## 2. manifest.json

```json
{
  "name": "Twister mixer",
  "description": "Knobs set the volume of the object under the playhead.",
  "executable": "script.py",
  "controls": ["volume", "pan", "play"],
  "serial": "usbmodem",
  "requires": ["object.set_gain"]
}
```

| key           | required | meaning |
|---------------|----------|---------|
| `executable`  | yes      | path RELATIVE to the folder (never outside it); must be executable |
| `name`        | no       | displayed name (default: the folder's name) |
| `description` | no       | one line shown in the sheet |
| `arguments`   | no       | command-line arguments, an array of strings |
| `controls`    | no       | the NAMES of the controls the script wants (see §3) |
| `serial`      | no       | a piece of a serial port's name, e.g. `"usbmodem"` (see §6) |
| `requires`    | no       | API commands it needs; the script is greyed out if this OBJEKAT lacks one |

## 3. Bindings: two ways to map

A script can be written in either of two ways — pick per script:

**A. The mapping lives in the script (a script for ONE controller).** Bind the **whole device** in the sheet; the
script receives every note and CC with its channel and number (`source.channel`, `source.number`) and decides itself
what each one does — "CC 0 = volume, CC 1 = pan, note 36 = play". It also owns the MIDI output of the same name, so it
can light the device's LEDs with `midi.out.send`. Best for a dedicated controller layout (a Midi Fighter Twister
script, a Launchpad grid). Write the device's numbers as constants at the top of the script, so they are easy to change.

**B. The script declares names, the user binds them (a script for ANY controller).** The manifest lists **names**
(`"controls"`), the code only uses those names, and the user binds each name to a real control **in the project**, with
*Learn*: click Learn beside the name, move the knob (or send the OSC message) — done. The same script then works with
any controller, or with several at once; change controller, learn again, nothing to edit. Light a named control back
with `control.send`. Best for logic that should not care which hardware drives it.

The two mix freely: a script can declare names AND take a whole device.

The three kinds of binding, all in the sheet (saved with the project):

- **Named control** (way B) — one MIDI CC, one MIDI note (device + channel + number), or one OSC address. Events carry
  the name.
- **Whole MIDI device** (way A) — every note and CC of every channel of that device goes to the script (`control` is
  `null`, read `source`). The MIDI output of the same name is the script's too (for LEDs).
- **OSC prefix** — an exact address (`/fader1`) or a prefix ending in `/` or `*` (`/twister/*`); `control` is `null`,
  read `source.address`. OSC must be switched on in the same window (port settings are per project).

Whatever is bound is **the script's alone** while it runs: the MIDI does not reach instruments or recording, and the
user's own mappings on the same controls are set aside.

## 4. Life of a script

- It runs when it is **switched on** in the project AND **at least one of its inputs is there** (a bound MIDI device
  plugged in, OSC listening with an OSC binding, its serial port present).
- When the last input goes, it is stopped (SIGTERM). When one comes back, it is launched again.
- When an input comes or goes while it runs, it receives a `device` event (§5) — it is not restarted.
- Switching it off then on relaunches it. Opening another project applies that project's bindings.
- If it **crashes** (exits on its own), OBJEKAT shows its last output and does NOT relaunch it until its inputs go and
  come back, or it is switched off and on.
- **It must exit when its socket closes** (the app quit or crashed). A `recv` returning empty bytes means exactly that:
  exit at once, never loop on it (a loop that keeps calling `recv` on a closed socket spins at 100 % CPU for ever).
  A script that waits on something else (a serial port, a long computation) must watch the socket too, with
  `select.select([..., sock], ...)`, and exit when it reads as ready with no bytes.
- OBJEKAT stops it when it quits, and a guardian process stops it (SIGTERM, then SIGKILL 2 s later, with its whole
  process group) if OBJEKAT crashes or is killed. So it never needs to watch the app's pid; handle SIGTERM to clean up.
- Everything it prints (stdout and stderr) shows in the sheet's **log**. Print freely: output is unbuffered
  (`PYTHONUNBUFFERED` is set), so lines show as they are printed.

Environment variables it receives:

| variable               | meaning |
|------------------------|---------|
| `OBJEKAT_SOCKET`       | path of the UNIX socket to connect to |
| `OBJEKAT_SCRIPT_TOKEN` | its identity, to pass as `token` to the commands of §5 |
| `OBJEKAT_SCRIPT_DIR`   | its own folder |
| `OBJEKAT_SERIAL_PORT`  | the serial port's path, when the manifest has `serial` and the port is there |
| `OBJEKAT_LANGUAGE`     | the interface language (`fr`, `en`, `es`) |

## 5. Talking to OBJEKAT

The socket speaks **JSON lines**: one request per line, one answer per line, in order.

```
→ {"id": 1, "cmd": "transport.state", "params": {}}
← {"id": 1, "ok": true, "result": {"playing": false, "position": 0.0, "displayed": 0.0, ...}}
← {"id": 2, "ok": false, "error": {"code": "not_found", "message": "..."}}
```

**The whole API** (~500 commands: objects, transport, mixing, plugins, markers, automation, export…) is described by the
app itself: `{"cmd": "help"}` lists every command with a summary, `{"cmd": "help", "params": {"name": "object.set_gain"}}`
gives one command's parameters. Ask it rather than guessing.

### Receiving what the controllers send

`control.events.wait {token, since, timeout_ms}` — a long poll: answers as soon as something arrived after `since`, or
after `timeout_ms` (≤ 5000) with an empty list. Loop on it, passing back `last`.

```json
{"events": [
   {"seq": 7, "type": "value",   "control": "volume", "value": 0.62, "raw": 79,
    "source": {"type": "midiCC", "device": {"id": "…", "name": "Midi Fighter Twister"}, "channel": 1, "number": 0}},
   {"seq": 8, "type": "press",   "control": "play",   "value": 1.0, "velocity": 1.0, "source": {…}},
   {"seq": 9, "type": "release", "control": "play",   "value": 0,   "source": {…}},
   {"seq": 10, "type": "value",  "control": null,     "value": 0.5,
    "source": {"type": "osc", "address": "/twister/3"}},
   {"seq": 11, "type": "device", "device": "Midi Fighter Twister", "present": false}
 ], "last": 11, "dropped": 0}
```

- `value` is always 0…1 (a CC: raw / 127; OSC: the first number; a note: its velocity). `raw` is the MIDI value
  0…127 (`null` for OSC); `timestamp` is when it arrived, in seconds (a monotonic clock: compare two, never read it as
  a date).
- A CC or an OSC address gives `value` events; a MIDI note gives `press` / `release`.
- `control` is the bound name, or `null` for a whole device / an OSC prefix — then read `source`.
- The first message of a relative or absolute knob is delivered as is: the script decides what it means.

### Sending back (LEDs, motor faders, TouchOSC)

- `control.send {token, control, value}` — lights a NAMED control: a CC gets `value × 127`, a note is on at ≥ 0.5, an OSC
  address gets the float. Preferred: it follows whatever the user bound.
- `midi.out.send {token, device?, status, data1, data2}` — one raw MIDI message to an output by name (default: the
  script's first bound device).
- `osc.send {address, args, host?, port?}` — one raw OSC message (default: back to the last sender, on the reply port).

### Commands a script typically uses

| command | what |
|---------|------|
| `transport.state` | `playing`, `position`, `displayed` (the cursor, stopped or playing) |
| `transport.play` / `transport.stop` / `transport.seek {seconds}` | the transport |
| `object.list` | every object: `id`, `kind`, `name`, `start`, `duration`, `lane`, `display_lane`, `volume_db`, `pan`, `muted`… |
| `object.get {id}` | one object in full |
| `object.set_gain {ids, db}` / `object.set_pan {ids, pan}` / `object.set_mute {ids, muted}` | mixing |
| `selection.get` / `selection.set {ids}` | the selection |
| `edit.undo` / `edit.redo` | undo |

Check the exact parameters with `help` before using a command.

**Undo**: a burst of the same edit on the same objects (`object.set_gain` with the same `ids`, several times less than
0.5 s apart — a knob being turned) is ONE undo point, as with a mapping. A pause, another command or another target
opens a new one.

## 6. Serial (Arduino…)

With `"serial": "usbmodem"` in the manifest, the script also runs while a `/dev/cu.*` port whose name contains
`usbmodem` is there, and gets its path in `OBJEKAT_SERIAL_PORT`. **OBJEKAT never opens the port**: the script does, in
whatever format it likes (text lines are easiest). Python's standard library is enough:

```python
import os, termios, tty
fd = os.open(os.environ["OBJEKAT_SERIAL_PORT"], os.O_RDWR | os.O_NOCTTY)
tty.setraw(fd)
attrs = termios.tcgetattr(fd); attrs[4] = attrs[5] = termios.B115200; termios.tcsetattr(fd, termios.TCSANOW, attrs)
```

Use `select.select([fd, sock], …)` to wait on the port and the socket at once (and exit when the socket closes).

## 7. A complete minimal script

```python
#!/usr/bin/env python3
import json, os, signal, socket, sys

class Objekat:
    def __init__(self, path):
        self.sock = socket.socket(socket.AF_UNIX); self.sock.connect(path); self.buf = b""; self.n = 0
    def send(self, cmd, params=None):
        self.n += 1
        self.sock.sendall((json.dumps({"id": self.n, "cmd": cmd, "params": params or {}}) + "\n").encode())
        while b"\n" not in self.buf:
            chunk = self.sock.recv(65536)
            if not chunk: sys.exit(0)                   # the app is gone
            self.buf += chunk
        line, self.buf = self.buf.split(b"\n", 1)
        r = json.loads(line)
        if not r["ok"]: raise RuntimeError(r["error"])
        return r["result"]

signal.signal(signal.SIGTERM, lambda *_: sys.exit(0))
app, token = Objekat(os.environ["OBJEKAT_SOCKET"]), os.environ["OBJEKAT_SCRIPT_TOKEN"]
since = 0
while True:
    r = app.send("control.events.wait", {"token": token, "since": since, "timeout_ms": 1000})
    since = r["last"]
    for e in r["events"]:
        if e.get("control") == "play" and e["type"] == "press":
            playing = app.send("transport.state")["playing"]
            app.send("transport.stop" if playing else "transport.play")
            app.send("control.send", {"token": token, "control": "play", "value": 0 if playing else 1})
```

## 8. Rules of thumb

- One loop, never blocking on anything but `control.events.wait` (or `select` on the socket + serial port).
- Keep requests few: read `object.list` once per batch of events, not once per event, and with a knob apply only the
  LAST value of a batch (a turn sends dozens).
- Write errors on stderr and exit with a non-zero code: OBJEKAT shows them.
- Standard library only is safest (the script runs with the system's `python3`); if you need packages, use a venv and
  point the shebang at its python.
- Test by hand: switch the script on, watch its log, move the controls.
