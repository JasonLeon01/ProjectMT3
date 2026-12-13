#!/usr/bin/env bash
set -euo pipefail
umask 077
: "${WEBGL_SSH_TARGET_SERVER:?}" "${WEBGL_SSH_KEY:?}" "${WEBGL_KNOWN_HOSTS:?}"

# Accept exactly one directory relative to the SSH account's home.
if [[ ! "$WEBGL_SSH_TARGET_SERVER" =~ ^([a-zA-Z0-9_][a-zA-Z0-9_-]*@[a-zA-Z0-9.-]+):([a-zA-Z0-9_][a-zA-Z0-9._-]*)/?$ ]]; then
    echo '::error::Expected WEBGL_SSH_TARGET_SERVER in the form user@host:directory' >&2
    exit 1
fi
remote=${BASH_REMATCH[1]}
directory=${BASH_REMATCH[2]}
printf '::add-mask::%s\n' "$remote" "$directory"
shopt -s nullglob
packages=(server-package/ProjectMT3-Server-*.tar.gz)
[[ ${#packages[@]} == 1 && -s "${packages[0]}" ]] || { echo 'Expected one server package.' >&2; exit 1; }

keys=$(mktemp -d "$RUNNER_TEMP/server-ssh.XXXXXXXX")
trap 'rm -rf "$keys"' EXIT
printf '%s\n' "$WEBGL_SSH_KEY" | tr -d '\r' > "$keys/key"
printf '%s\n' "$WEBGL_KNOWN_HOSTS" > "$keys/known_hosts"
unset WEBGL_SSH_KEY WEBGL_KNOWN_HOSTS
ssh-keygen -y -P '' -f "$keys/key" >/dev/null

# Send the installer and this run's archive in one session, outside the live directory.
printf '%s' "$directory" > "$keys/destination"
cp "${packages[0]}" "$keys/server.tar.gz"
tar -cf - -C .github/scripts deploy-server.mjs -C "$keys" destination server.tar.gz |
    ssh -T -F /dev/null -i "$keys/key" -o IdentitiesOnly=yes -o BatchMode=yes \
        -o StrictHostKeyChecking=yes -o UserKnownHostsFile="$keys/known_hosts" \
        -o GlobalKnownHostsFile=/dev/null -o ConnectTimeout=20 \
        -o ServerAliveInterval=30 -o ServerAliveCountMax=4 "$remote" '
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
