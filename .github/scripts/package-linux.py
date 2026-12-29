"""Package the Linux player with Ludork's Windows/WSL2 toolchain."""
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import tarfile
import tempfile

TARGET_DISTRO_ID = 'ubuntu'
TARGET_DISTRO_VERSION = '22.04'
MAX_GLIBC_VERSION = (2, 35)


def wsl_executable():
    return Path(os.environ['SystemRoot']) / 'System32' / 'wsl.exe'


def parse_version(text):
    return tuple(int(part) for part in text.split('.'))


def version_exceeds(actual, limit):
    width = max(len(actual), len(limit))
    return actual + (0,) * (width - len(actual)) > limit + (0,) * (width - len(limit))


def decode_wsl_output(raw):
    encoding = 'utf-16-le' if b'\0' in raw or raw.startswith(b'\xff\xfe') else 'utf-8'
    return raw.decode(encoding, errors='replace').lstrip('\ufeff')


def run_wsl(distribution, args):
    result = subprocess.run(
        [wsl_executable(), '--distribution', distribution, '--exec', *args],
        check=False,
        capture_output=True,
    )
    stdout = decode_wsl_output(result.stdout)
    stderr = decode_wsl_output(result.stderr)
    if result.returncode != 0:
        detail = (stderr or stdout).strip()
        raise RuntimeError(
            f'WSL command failed in {distribution} (exit {result.returncode}): {args[0]}'
            + (f'\n{detail}' if detail else '')
        )
    return stdout


def verify_wsl_baseline(distribution):
    output = run_wsl(distribution, [
        'sh', '-eu', '-c',
        '. /etc/os-release; printf "%s\\n%s\\n%s\\n" "${ID:-}" "${VERSION_ID:-}" "$(getconf GNU_LIBC_VERSION)"',
    ])
    lines = output.splitlines()
    if len(lines) < 3:
        raise ValueError(f'Unable to determine WSL2 baseline for {distribution}: {output!r}')
    distro_id, version_id, glibc_text = lines[0].strip(), lines[1].strip(), lines[2].strip()
    match = re.search(r'glibc\s+(\d+(?:\.\d+)+)', glibc_text)
    if not match:
        raise ValueError(f'Unable to parse glibc version for {distribution}: {glibc_text!r}')
    glibc_version = parse_version(match.group(1))
    if distro_id != TARGET_DISTRO_ID or version_id != TARGET_DISTRO_VERSION:
        raise ValueError(
            f'Linux packaging requires {TARGET_DISTRO_ID} {TARGET_DISTRO_VERSION}, '
            f'got {distro_id} {version_id} ({distribution})'
        )
    if version_exceeds(glibc_version, MAX_GLIBC_VERSION):
        raise ValueError(
            f'WSL2 distribution {distribution} uses {glibc_text}, '
            f'exceeding Ubuntu {TARGET_DISTRO_VERSION} baseline glibc '
            f'{".".join(map(str, MAX_GLIBC_VERSION))}'
        )
    print(f'Verified WSL2 baseline: {distribution} ({distro_id} {version_id}, {glibc_text})', flush=True)


def parse_glibc_requirements(readelf_dump):
    checked = []
    current = None
    in_needs = False
    max_version = None
    max_label = None
    violations = []
    for line in readelf_dump.splitlines():
        header = re.fullmatch(r'=== (.+) ===', line)
        if header:
            current = header.group(1)
            checked.append(current)
            in_needs = False
            continue
        if line.startswith('Version needs section'):
            in_needs = True
            continue
        if line.startswith('Version ') or line.startswith('No version information'):
            in_needs = False
            continue
        if not in_needs or current is None:
            continue
        match = re.search(r'Name:\s+GLIBC_(\d+(?:\.\d+)+)\b', line)
        if not match:
            continue
        label = match.group(1)
        version = parse_version(label)
        if max_version is None or version_exceeds(version, max_version):
            max_version = version
            max_label = label
        if version_exceeds(version, MAX_GLIBC_VERSION):
            violations.append(f'{current}: GLIBC_{label}')
    return checked, max_label, violations


def verify_appimage_glibc(distribution, image):
    guest_image = run_wsl(distribution, ['wslpath', '-a', '-u', str(image.resolve())]).strip()
    script = (
        'set -eu\n'
        'stage=$(mktemp -d /tmp/ludork-glibc-check.XXXXXXXXXX)\n'
        'trap \'rm -rf -- "$stage"\' EXIT\n'
        'cp -- "$1" "$stage/game.AppImage"\n'
        'chmod 755 "$stage/game.AppImage"\n'
        'cd "$stage"\n'
        './game.AppImage --appimage-extract >/dev/null\n'
        'for binary in squashfs-root/usr/game/Main squashfs-root/usr/game/Binaries/*.so*; do\n'
        '    [ -f "$binary" ] && [ ! -L "$binary" ] || continue\n'
        '    printf \'=== %s ===\\n\' "${binary#squashfs-root/}"\n'
        '    LC_ALL=C readelf -W --version-info "$binary"\n'
        'done\n'
    )
    dump = run_wsl(distribution, ['sh', '-c', script, 'verify-appimage-glibc', guest_image])
    checked, max_label, violations = parse_glibc_requirements(dump)
    if 'usr/game/Main' not in checked:
        raise ValueError(f'AppImage is missing usr/game/Main: {image}')
    if max_label is None:
        raise ValueError(f'Unable to inspect GLIBC requirements in {image}')
    limit_label = '.'.join(map(str, MAX_GLIBC_VERSION))
    if violations:
        raise ValueError(
            f'AppImage requires glibc newer than Ubuntu {TARGET_DISTRO_VERSION} '
            f'(GLIBC_{limit_label}): ' + ', '.join(violations)
        )
    print(
        f'Validated AppImage glibc compatibility: {len(checked)} binaries, '
        f'max GLIBC_{max_label} (limit GLIBC_{limit_label})',
        flush=True,
    )


def main():
    project = Path(os.environ['GITHUB_WORKSPACE'])
    temporary = Path(os.environ['RUNNER_TEMP'])
    output = temporary / 'projectmt3-linux-package'
    ci = [sys.executable, '-I', str(project / '.github/scripts/package-ci.py')]
    sha = os.environ['LUDORK_SHA']
    if not re.fullmatch(r'[0-9a-f]{40}', sha):
        raise ValueError('Invalid Windows BuildTools commit')
    if os.environ.get('LUDORK_SERVER_ENABLED') != '1' or not os.environ.get('LUDORK_SERVER_KEY'):
        raise ValueError('Release server configuration is required')
    os.environ['LUDORK_SERVER_URL'] = subprocess.check_output([*ci, 'server-url'], text=True).strip()
    subprocess.run([*ci, 'clean', project, output], check=True)

    archive = temporary / 'ludork' / 'Ludork-BuildTools-windows-x64.tar.gz'
    with tempfile.TemporaryDirectory(dir=temporary) as work:
        with tarfile.open(archive, 'r:gz') as bundle:
            bundle.extractall(work, filter='data')
        tools = Path(work) / 'BuildTools'
        toolchain = tools / 'Toolchain/ludork-toolchain.exe'
        if not toolchain.is_file():
            raise ValueError(f'Windows BuildTools {sha} is missing Toolchain/ludork-toolchain.exe')
        if not (tools / 'linux_appimage_project.sh').is_file():
            raise ValueError(f'Windows BuildTools {sha} lacks Linux packaging support')
        probe = subprocess.run([toolchain, 'pack', 'linux-pack', '--probe'], check=True, capture_output=True, text=True)
        print(probe.stdout.strip(), flush=True)
        distribution = json.loads(probe.stdout)['distribution']
        verify_wsl_baseline(distribution)
        # linux-pack consumes the host preview registry; it does not build PreviewHost.
        subprocess.run([toolchain, 'build', 'native-build', project, 'Release', '--target', 'PreviewHost',
                        '--tools-directory', tools], check=True)
        subprocess.run([toolchain, 'pack', 'linux-pack', '--distribution', distribution, '--tools-directory', tools,
                        '--dev', '--encrypt-data', '--compile-lua', '--use-ldpak', project, output], check=True)

    images = list(output.glob('*-linux-x86_64.AppImage'))
    if len(images) != 1 or not images[0].is_file():
        raise ValueError(f'Expected exactly one Linux AppImage in {output}')
    verify_appimage_glibc(distribution, images[0])
    subprocess.run([*ci, 'metadata', project, output, 'linux-x86_64', '--artifact', images[0]], check=True)


if __name__ == '__main__':
    main()
