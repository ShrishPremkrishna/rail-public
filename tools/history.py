"""Private, project-local Git checkpoints. Only small editing documents enter history."""
import argparse
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile

if __package__:
    from .layout import is_project
    from .render_store import project_lock
else:
    from layout import is_project
    from render_store import project_lock

DOCUMENTS = ("project.json", "brief.md", "decisions.md")
VERSION = re.compile(r"[a-zA-Z0-9][a-zA-Z0-9_-]{0,63}")


def repository(project, *args, check=True, input=None):
    store = project / ".history.git"
    if store.is_symlink():
        raise ValueError("Invalid history location")
    # Only our own minimal repository configuration is needed. Do not load
    # arbitrary Git drivers, includes or aliases from an imported project.
    config = store / "config"
    if config.exists():
        for line in config.read_text().splitlines():
            if not re.fullmatch(r"\s*(?:\[core\]|(?:repositoryformatversion|filemode|bare|ignorecase|precomposeunicode|symlinks)\s*=\s*(?:0|true|false))\s*", line, re.I):
                raise ValueError("Unexpected Git configuration in project history")
    env = {k: v for k, v in os.environ.items() if not k.startswith("GIT_")}
    env.update(GIT_CONFIG_NOSYSTEM="1", GIT_CONFIG_GLOBAL=os.devnull, GIT_TERMINAL_PROMPT="0",
               GIT_AUTHOR_NAME="Rail", GIT_COMMITTER_NAME="Rail",
               GIT_AUTHOR_EMAIL="rail@localhost", GIT_COMMITTER_EMAIL="rail@localhost")
    cmd = ["git", "-c", "core.hooksPath=" + os.devnull, "-c", "core.fsmonitor=false",
           "-c", "commit.gpgsign=false", "-c", "gc.auto=0", "-c", "core.attributesFile=" + os.devnull]
    if not store.exists():
        subprocess.run(cmd + ["init", "-q", "--bare", "--template=", "-b", "main", str(store)],
                       cwd=project, env=env, check=True, capture_output=True)
    result = subprocess.run(cmd + ["--git-dir=" + str(store), "--work-tree=" + str(project), *args],
                            cwd=project, env=env, input=input, capture_output=True)
    if check and result.returncode:
        raise RuntimeError(result.stderr.decode(errors="replace").strip() or "Could not save project history")
    return result


def checkpoint(project, message):
    """Caller owns the project lock. Keep Git's private index independent of the source checkout."""
    project = Path(project).resolve()
    if not is_project(project):
        return
    files = [project / name for name in DOCUMENTS]
    folder = project / "versions"
    if folder.is_dir() and not folder.is_symlink():
        files.extend(p for p in folder.glob("*.json") if VERSION.fullmatch(p.stem))
    paths = [str(p.relative_to(project)) for p in files if p.is_file() and not p.is_symlink()]
    repository(project, "read-tree", "--empty")
    if paths:
        repository(project, "add", "-f", "--", *paths)
    if repository(project, "diff", "--cached", "--quiet", check=False).returncode:
        repository(project, "commit", "-qm", message)


def record(project, message):
    """Editing still works on machines without Git. Explicit history operations surface errors."""
    try:
        checkpoint(project, message)
    except (OSError, ValueError, RuntimeError, subprocess.CalledProcessError) as error:
        print(f"History unavailable: {error}", file=sys.stderr)


def log(project, version=None):
    if not (project / ".history.git").exists():
        return []
    args = ["log", "-100", "--format=%H%x09%aI%x09%s"]
    if version:
        if not VERSION.fullmatch(version):
            raise ValueError("Invalid version")
        args.extend(["--", f"versions/{version}.json"])
    result = repository(project, *args, check=False)
    return [dict(zip(("id", "date", "message"), line.split("\t", 2)))
            for line in result.stdout.decode().splitlines()]


def restore(project, commit, version, target):
    if not (re.fullmatch("[a-f0-9]{7,64}", commit) and VERSION.fullmatch(version) and VERSION.fullmatch(target)):
        raise ValueError("Choose a checkpoint ID, a version and a new version name")
    versions = project / "versions"
    if versions.is_symlink():
        raise ValueError("Invalid versions directory")
    versions.mkdir(exist_ok=True)
    dest = versions / (target + ".json")
    data = repository(project, "show", f"{commit}:versions/{version}.json").stdout
    if not isinstance(json.loads(data).get("layers"), list):
        raise ValueError("Invalid saved recipe")
    with tempfile.NamedTemporaryFile(dir=versions) as tmp:
        tmp.write(data)
        tmp.flush()
        os.link(tmp.name, dest)
    checkpoint(project, f"Restore {version} from {commit[:10]} as {target}")
    return dest


def main():
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("project", type=Path)
    group = ap.add_mutually_exclusive_group()
    group.add_argument("--save", metavar="MESSAGE")
    group.add_argument("--restore", nargs=3, metavar=("COMMIT", "VERSION", "NEW"))
    group.add_argument("--note", help="append a verbatim project decision")
    ap.add_argument("--version")
    ap.add_argument("--json", action="store_true")
    args = ap.parse_args()
    project = args.project.resolve()
    if not is_project(project):
        ap.error("Expected a Rail project")
    with project_lock(project):
        if args.restore:
            print(restore(project, *args.restore))
        elif args.save or args.note:
            if args.note:
                path = project / "decisions.md"
                if path.is_symlink():
                    ap.error("Invalid project note")
                text = path.read_text() if args.note and path.exists() else ""
                with tempfile.NamedTemporaryFile(mode="w", dir=project, delete=False) as f:
                    f.write(text + args.note + "\n")
                os.replace(f.name, path)
            checkpoint(project, args.save or "Save decision")
        else:
            entries = log(project, args.version)
            print(json.dumps(entries) if args.json else "\n".join(
                f"{row['id'][:10]}  {row['date']}  {row['message']}" for row in entries))


if __name__ == "__main__":
    try:
        main()
    except (RuntimeError, ValueError, OSError, subprocess.CalledProcessError) as err:
        sys.exit(f"history: {err}")
