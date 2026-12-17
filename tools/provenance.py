"""Source identity for derived dialogue tracks and transcripts. No absolute paths."""
import hashlib
import json


def stamp(path):
    stat = path.stat()
    return [stat.st_size, stat.st_mtime_ns, stat.st_ctime_ns, stat.st_dev, stat.st_ino]


def digest(path):
    checksum = hashlib.sha256()
    with path.open("rb") as stream:
        for block in iter(lambda: stream.read(1024 * 1024), b""):
            checksum.update(block)
    return checksum.hexdigest()


def same_source(src, receipt):
    # Cheap on the same machine. Verify bytes after a touch, copy or device change.
    return src.name == receipt.get("source") and (
        stamp(src) == receipt.get("stamp") or digest(src) == receipt.get("sha256"))


def voice_record(output):
    path = output.with_name("." + output.name + ".voice")
    if path.is_symlink():
        raise ValueError("Unsafe dialogue receipt path.")
    if not path.exists():
        return path, None
    record = json.loads(path.read_bytes())
    if not isinstance(record, dict) or record.get("schema") != 1:
        raise ValueError("Unknown dialogue receipt. Choose a new output.")
    return path, record


def validate_voice(src, output, *, require_record=False):
    """Explicitly authored audio is allowed. Automatic reuse needs a verified Rail track."""
    _, record = voice_record(output)
    if record is None:
        if require_record:
            raise ValueError(f"No known source for {output.name}. Choose a new voice output.")
        return
    if not same_source(src, record) or digest(output) != record.get("output"):
        raise ValueError(f"Cleaned dialogue {output.name} no longer matches {src.name}. "
                         "Clean the current source again or choose a different track.")
