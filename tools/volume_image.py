"""A throw-away disk image, plugged in and pulled out by the scenarios about volumes
(scenario_volume_eject.py, scenario_volume_return.py)."""

import os, plistlib, subprocess, time


class Image:
    """A throw-away APFS image. Attached WITHOUT -nobrowse (a hidden volume sends no notification)."""

    def __init__(self, folder, volname, size="512m"):
        self.dmg = os.path.join(folder, "objtest.dmg")
        self.mount = None
        self.dev = None
        self.last_output = ""
        subprocess.run(["hdiutil", "create", "-size", size, "-fs", "APFS", "-volname", volname,
                        "-o", self.dmg], check=True, capture_output=True)

    def attach(self):
        out = subprocess.run(["hdiutil", "attach", "-plist", self.dmg], check=True,
                             capture_output=True).stdout
        for ent in plistlib.loads(out).get("system-entities", []):
            if ent.get("mount-point"):
                self.mount = os.path.realpath(ent["mount-point"])
                self.dev = ent.get("dev-entry")
        if not self.mount:
            raise RuntimeError("the image did not mount")
        return self.mount

    def detach(self, force=False):
        """Returns hdiutil's return code (0 = the volume went)."""
        if not self.mount:
            return 0
        cmd = ["hdiutil", "detach", self.mount] + (["-force"] if force else [])
        done = subprocess.run(cmd, capture_output=True, text=True)
        rc = done.returncode
        self.last_output = (done.stdout + done.stderr).strip()
        if rc != 0:
            # Who is keeping the image? Printed, so that a refusal can be read without a second run.
            who = subprocess.run(["lsof", "+D", self.mount], capture_output=True, text=True).stdout.strip()
            print("      hdiutil said: %s\n      holders of %s:\n%s" % (
                self.last_output, self.mount, "\n".join("        " + l for l in who.splitlines()) or "        (none)"))
        if rc == 0:
            # the mount point disappears with the volume; wait for it to be certain
            end = time.time() + 10
            while os.path.ismount(self.mount) and time.time() < end:
                time.sleep(0.1)
        return rc

    def mounted(self):
        return bool(self.mount) and os.path.ismount(self.mount)

    def throw_away(self):
        """Whatever its state: detached by force. For the way out of a scenario."""
        if self.dev:
            subprocess.run(["hdiutil", "detach", self.dev, "-force"], capture_output=True)
