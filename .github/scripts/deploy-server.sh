#!/usr/bin/env bash
set -euo pipefail
: "${WEBGL_SSH_TARGET_SERVER:?}" "${WEBGL_SSH_KEY:?}" "${WEBGL_KNOWN_HOSTS:?}"

# Accept exactly one directory relative to the SSH account's home.
if [[ ! "$WEBGL_SSH_TARGET_SERVER" =~ ^([a-zA-Z0-9_][a-zA-Z0-9_-]*@[a-zA-Z0-9.-]+):([a-zA-Z0-9_][a-zA-Z0-9._-]*)/?$ ]]; then
    echo '::error::Expected WEBGL_SSH_TARGET_SERVER in the form user@host:directory' >&2
    exit 1
fi
SSH_TARGET=${BASH_REMATCH[1]}
directory=${BASH_REMATCH[2]}
printf '::add-mask::%s\n' "$directory"
SSH_KEY=$WEBGL_SSH_KEY
SSH_KNOWN_HOSTS=$WEBGL_KNOWN_HOSTS
unset WEBGL_SSH_KEY WEBGL_KNOWN_HOSTS
source "$(dirname "$0")/deploy-ssh.sh"

shopt -s nullglob
packages=(server-package/ProjectMT3-Server-*.tar.gz)
[[ ${#packages[@]} == 1 && -s "${packages[0]}" ]] || { echo 'Expected one server package.' >&2; exit 1; }

# Send the installer and this run's archive in one session, outside the live directory.
printf '%s' "$directory" > "$keys/destination"
cp "${packages[0]}" "$keys/server.tar.gz"
tar -cf - -C .github/scripts deploy-server.mjs -C "$keys" destination server.tar.gz |
    deploy_ssh '
        set -eu
        umask 077
        cd "$HOME"
        # Non-interactive SSH may skip the login profile that adds user-installed tools.
        export PATH="$HOME/.local/bin:$PATH"
        node --version
        npm --version
        stage=$(mktemp -d .server-install.XXXXXXXX)
        trap '\''rm -rf "$stage"'\'' EXIT
        tar -xf - -C "$stage"
        flock -w 600 -o .projectmt3-deploy.lock node "$stage/deploy-server.mjs"
    '
