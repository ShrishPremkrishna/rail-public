"""Offline check for an agent working in the Rail folder. Never installs or downloads."""
import importlib.util
import json
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

root = Path(__file__).resolve().parent.parent


def main():
    failed = []
    print("Workspace", root)
    print("Launcher", root / "rail")
    report = root / ".rail/upgrade.json"
    if report.is_file() and not report.is_symlink():
        try:
            preserved = json.loads(report.read_text())
            if isinstance(preserved, list) and preserved:
                print("Upgrade kept local changes in", ", ".join(map(str, preserved)))
        except (ValueError, OSError):
            print("Could not read the workspace upgrade report.")
    for exe in ("ffmpeg", "ffprobe"):
        found = shutil.which(exe)
        ok = found and subprocess.run([found, "-version"], stdout=subprocess.DEVNULL).returncode == 0
        print(exe, found or "missing")
        if not ok:
            failed.append(exe)
    print("Git history", shutil.which("git") or "unavailable")
    print("Python", sys.executable)
    for module in ("PIL", "numpy", "faster_whisper"):
        found = importlib.util.find_spec(module)
        print(module, "installed" if found else "missing")
        if not found:
            failed.append(module)
    for name in ("tools/studio.py", "tools/project.py", "studio.md", "models/small/model.bin"):
        found = (root / name).is_file()
        print(name, "ready" if found else "missing")
        if not found:
            failed.append(name)
    with tempfile.TemporaryDirectory(dir=root / "projects", prefix=".check-"):
        pass
    print("Projects writable. Free disk: %.1f GiB" % (shutil.disk_usage(root).free / 2**30))
    if failed:
        print("Check the workspace environment:", ", ".join(failed))
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
