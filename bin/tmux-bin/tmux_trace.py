"""Bounded JSON Lines writer shared by tmux diagnostics."""

import fcntl
import json
import os
import sys


def write_record(directory, entry, limit=2 * 1024 * 1024, archives=4):
    line = json.dumps(entry, ensure_ascii=False) + "\n"
    try:
        directory.mkdir(mode=0o700, parents=True, exist_ok=True)
        # Open after acquiring the lock: rotation must not strand concurrent writers.
        with (directory / "trace.lock").open("a", encoding="utf-8") as lock:
            os.chmod(lock.name, 0o600)
            fcntl.flock(lock, fcntl.LOCK_EX)
            log = directory / "trace.log"
            if log.exists() and log.stat().st_size + len(line.encode("utf-8")) > limit:
                for number in range(archives, 0, -1):
                    source = directory / (
                        f"trace.log.{number - 1}" if number > 1 else "trace.log"
                    )
                    if source.exists():
                        source.replace(directory / f"trace.log.{number}")
            with log.open("a", encoding="utf-8") as out:
                os.chmod(log, 0o600)
                out.write(line)
    except OSError as error:
        # Observability must not turn a successful save/restore into a failure.
        print(f"tmux trace: cannot write trace log: {error}", file=sys.stderr)
