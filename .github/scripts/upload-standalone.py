"""Upload the verified Actions archive over independent, resumable SSH connections."""

from concurrent.futures import FIRST_COMPLETED, ThreadPoolExecutor, wait
from datetime import timedelta
import hashlib
import json
import os
from pathlib import Path
import re
import secrets
import subprocess
import sys
import time

PART_SIZE = 2 * 1024 * 1024
WORKERS = 8
ATTEMPTS = 4
REPORT_INTERVAL = 30

# Only completed parts are reusable. Rehash them on each run, even after a clean exit.
PREPARE = r"""
mkdir -p "$parts"
find ProjectMT3-uploads -mindepth 2 -maxdepth 2 -type f \
    \( -name '*.part' -o -name '*.tmp.*' \) -mtime +7 -delete
cd "$parts"
for part in *.part; do
    if test -f "$part"; then sha256sum "$part"; fi
done
"""

UPLOAD = """
cd "$parts"
tmp=$(mktemp '{name}.{session}.tmp.XXXXXXXX')
trap 'rm -f "$tmp"' EXIT
cat > "$tmp"
printf '%s  %s\\n' '{checksum}' "$tmp" | sha256sum -c --status -
mv -f "$tmp" '{name}.part'
"""


def transfer(ssh, directory, command, payload=b"", timeout=60, attempts=ATTEMPTS, label="inventory"):
    # The hostname and key path must not appear in CalledProcessError messages.
    script = f'set -eu\numask 077\ncd "$HOME/svn-artifact-sync"\nparts={directory}\n{command}'
    for attempt in range(1, attempts + 1):
        try:
            result = subprocess.run([*ssh, script], input=payload, stdout=subprocess.PIPE, timeout=timeout)
            if result.returncode == 0:
                return result.stdout.decode()
            reason = f"exit {result.returncode}"
        except subprocess.TimeoutExpired:
            reason = f"timeout after {timeout}s"
        if attempt == attempts:
            raise RuntimeError(f"{label}: {reason} after {attempts} attempt(s)")
        print(f"{label}: {reason}, retrying ({attempt + 1}/{attempts})")
        time.sleep(2 ** attempt)


def upload(ssh, directory, archive, session, index, checksum):
    with archive.open("rb") as stream:
        stream.seek(index * PART_SIZE)
        payload = stream.read(PART_SIZE)
    name = f"{index:06d}"
    command = UPLOAD.format(name=name, session=session, checksum=checksum)
    transfer(ssh, directory, command, payload, timeout=900, label=f"part {name}")


def report(ssh, directory, session, pending, sizes, resumed, started):
    total = sum(sizes)
    verified = total - sum(sizes[i] for i in pending)
    received = verified
    if pending:
        # Count bytes on the destination, not bytes buffered by the SSH client.
        command = f"""find "$parts" -maxdepth 1 -name '*.{session}.tmp.*' -printf '%f %s\\n'"""
        try:
            snapshot = transfer(ssh, directory, command, timeout=15, attempts=1, label="progress")
        except RuntimeError as error:
            print(f"{error}, reporting verified parts only")
        else:
            partial = {}
            for name, size in re.findall(r"^(\d+)\.\S+ (\d+)$", snapshot, re.MULTILINE):
                index = int(name)
                if index in pending:
                    partial[index] = max(partial.get(index, 0), min(int(size), sizes[index]))
            received += sum(partial.values())
    speed = (received - resumed) / max(time.monotonic() - started, 0.001)
    eta = "--:--:--"
    if received == total:
        eta = "0:00:00"
    elif speed:
        eta = str(timedelta(seconds=max(1, round((total - received) / speed))))
    print(f"Upload {100 * received / total:.1f}% ({received / 2**20:.2f}/{total / 2**20:.2f} MiB), "
          f"{len(sizes) - len(pending)}/{len(sizes)} parts verified, "
          f"{speed / 1024:.1f} KiB/s average, ETA {eta}")


def main(ssh):
    root = Path(os.environ["RUNNER_TEMP"])
    archive = root / "ProjectMT3.zip"
    receipt = json.loads((root / "ProjectMT3.json").read_text())
    digest = receipt["digest"]
    if not re.fullmatch(r"sha256:[a-f0-9]{64}", digest) or not archive.stat().st_size:
        raise ValueError("Expected a SHA-256 receipt and a non-empty archive")
    directory = "ProjectMT3-uploads/" + digest[7:]
    session = secrets.token_hex(8)
    sizes, checksums = [], []
    with archive.open("rb") as stream:
        while block := stream.read(PART_SIZE):
            sizes.append(len(block))
            checksums.append(hashlib.sha256(block).hexdigest())

    print(f"Checking {len(sizes)} parts on the server for artifact {receipt['artifact_id']}...")
    inventory = transfer(ssh, directory, PREPARE)
    cached = {int(i): sha for sha, i in re.findall(r"^([a-f0-9]{64})  (\d{6})\.part$", inventory, re.MULTILINE)}
    pending = {i for i, sha in enumerate(checksums) if cached.get(i) != sha}
    resumed = sum(size for i, size in enumerate(sizes) if i not in pending)
    print(f"Reusing {len(sizes) - len(pending)}/{len(sizes)} verified parts ({resumed / 2**20:.2f} MiB). "
          f"Uploading {len(pending)} parts with up to {WORKERS} SSH connections.")
    started = time.monotonic()
    next_report = started + REPORT_INTERVAL
    with ThreadPoolExecutor(max_workers=WORKERS) as pool:
        jobs = {pool.submit(upload, ssh, directory, archive, session, i, checksums[i]): i for i in sorted(pending)}
        try:
            while jobs:
                done, _ = wait(jobs, timeout=max(0, next_report - time.monotonic()), return_when=FIRST_COMPLETED)
                for job in done:
                    job.result()
                    pending.remove(jobs.pop(job))
                if jobs and time.monotonic() >= next_report:
                    report(ssh, directory, session, pending, sizes, resumed, started)
                    next_report += REPORT_INTERVAL
        finally:
            for job in jobs:
                job.cancel()
    report(ssh, directory, session, pending, sizes, resumed, started)


if __name__ == "__main__":
    main(sys.argv[1:])
