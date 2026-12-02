"""Package the Linux player with Ludork's Windows/WSL2 toolchain."""
import os
from pathlib import Path
import re
import subprocess
import sys
import tarfile
import tempfile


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

    archive = temporary / 'ludork' / f'Ludork-BuildTools-windows-x64-{sha}.tar.gz'
    with tempfile.TemporaryDirectory(dir=temporary) as work:
        with tarfile.open(archive, 'r:gz') as bundle:
            bundle.extractall(work, filter='data')
        tools = Path(work) / 'BuildTools'
        build = tools / 'Toolchain/ludork-build.exe'
        pack = tools / 'Toolchain/ludork-pack.exe'
        if not (tools / 'linux_appimage_project.sh').is_file():
            raise ValueError(f'Windows BuildTools {sha} lacks Linux packaging support')
        subprocess.run([pack, 'linux-pack', '--probe'], check=True)
        # linux-pack consumes the host preview registry; it does not build PreviewHost.
        subprocess.run([build, 'native-build', project, 'Release', '--target', 'PreviewHost',
                        '--tools-directory', tools], check=True)
        subprocess.run([pack, 'linux-pack', '--tools-directory', tools, '--dev', '--encrypt-data',
                        '--compile-lua', '--use-ldpak', project, output], check=True)

    images = list(output.glob('*-linux-x86_64.AppImage'))
    if len(images) != 1 or not images[0].is_file():
        raise ValueError(f'Expected exactly one Linux AppImage in {output}')
    subprocess.run([*ci, 'metadata', project, output, 'linux-x86_64', '--artifact', images[0]], check=True)


if __name__ == '__main__':
    main()
