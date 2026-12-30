#!/usr/bin/env bash
set -euo pipefail
umask 077
: "${SSH_TARGET:?}" "${SSH_KEY:?}" "${SSH_KNOWN_HOSTS:?}"
if [[ ! "$SSH_TARGET" =~ ^[a-zA-Z0-9_][a-zA-Z0-9_-]*@[a-zA-Z0-9.-]+$ ]]; then
    echo '::error::Expected SSH target in the form user@host' >&2
    exit 1
fi
printf '::add-mask::%s\n' "$SSH_TARGET"

keys=$(mktemp -d "$RUNNER_TEMP/server-ssh.XXXXXXXX")
trap 'rm -rf "$keys"' EXIT
printf '%s\n' "$SSH_KEY" | tr -d '\r' > "$keys/key"
printf '%s\n' "$SSH_KNOWN_HOSTS" > "$keys/known_hosts"
unset SSH_KEY SSH_KNOWN_HOSTS
ssh-keygen -y -P '' -f "$keys/key" >/dev/null

# Both single commands and parallel upload workers use the same SSH policy.
ssh_command=(
    ssh -T -F /dev/null -i "$keys/key" -o IdentitiesOnly=yes -o BatchMode=yes
    -o StrictHostKeyChecking=yes -o UserKnownHostsFile="$keys/known_hosts"
    -o GlobalKnownHostsFile=/dev/null -o ConnectTimeout=20
    -o ServerAliveInterval=30 -o ServerAliveCountMax=4 "$SSH_TARGET"
)

deploy_ssh() {
    "${ssh_command[@]}" "$@"
}
