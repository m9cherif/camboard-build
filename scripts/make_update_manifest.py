#!/usr/bin/env python3
"""Stage a Windows release folder and write an incremental update manifest."""
from __future__ import annotations

import argparse
import hashlib
import json
import shutil
import urllib.parse
from datetime import datetime, timezone
from pathlib import Path


def sha256(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as handle:
        for chunk in iter(lambda: handle.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--release-dir", required=True)
    parser.add_argument("--output-dir", required=True)
    parser.add_argument("--version", required=True)
    args = parser.parse_args()

    release = Path(args.release_dir).resolve()
    output = Path(args.output_dir).resolve()
    files_dir = output / "files"
    if not release.is_dir():
        raise SystemExit(f"Release directory not found: {release}")
    if output.exists():
        shutil.rmtree(output)
    files_dir.mkdir(parents=True)

    entries = []
    for source in sorted(release.rglob("*")):
        if not source.is_file():
            continue
        relative = source.relative_to(release).as_posix()
        target = files_dir / relative
        target.parent.mkdir(parents=True, exist_ok=True)
        shutil.copy2(source, target)
        checksum = sha256(target)
        quoted = urllib.parse.quote(relative, safe="/")
        entries.append({
            "path": relative,
            "size": target.stat().st_size,
            "sha256": checksum,
            "url": f"files/{quoted}?v={checksum[:12]}",
        })

    manifest = {
        "version": args.version,
        "generatedAt": datetime.now(timezone.utc).isoformat(),
        "files": entries,
    }
    (output / "manifest.json").write_text(json.dumps(manifest, separators=(",", ":")))
    print(f"Wrote {len(entries)} files to {files_dir}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
