"""Offline check for an agent working in rail-headless. Never installs or downloads."""
import importlib.util
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

root = Path(__file__).resolve().parent.parent


def main():
    failed = []
    for exe in ("ffmpeg", "ffprobe"):
        found = shutil.which(exe)
        ok = found and subprocess.run([found, "-version"], stdout=subprocess.DEVNULL).returncode == 0
        print(exe, found or "missing")
        if not ok:
            failed.append(exe)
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
