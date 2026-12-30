#!/usr/bin/env bash
# Executed over SSH after the parallel upload. Only the receipt arrives on stdin.
set -euo pipefail
umask 077
cd "$HOME/svn-artifact-sync"
exec 9>ProjectMT3-upload.lock
flock -w 600 9
stage=$(mktemp -d inbox/ProjectMT3.XXXXXXXX)
cleanup() {
    # Leave other uploaders' files intact if the service was busy or SSH failed.
    for name in ProjectMT3.json ProjectMT3.zip; do
        if [[ "inbox/$name" -ef "$stage/$name" ]]; then
            rm -f "inbox/$name"
        fi
    done
    rm -rf "$stage"
}
trap cleanup EXIT
cat > "$stage/ProjectMT3.json"
digest=$(jq -er '.digest | select(test("^sha256:[0-9a-f]{64}$"))' "$stage/ProjectMT3.json")
parts="ProjectMT3-uploads/${digest#sha256:}"

published_revision() {
    jq -er --slurpfile receipt "$stage/ProjectMT3.json" '
        select(. == (. + $receipt[0]) and .sync_mode == "replace" and .excluded_paths == ["EditorCache"])
        | .svn_revision | numbers' ProjectMT3/state.json
}

# A previous SSH session may have been lost after a successful commit.
if [[ -f ProjectMT3/state.json ]] && revision=$(published_revision); then
    rm -f "$parts"/*.part
    echo "Already published ProjectMT3 at SVN r$revision."
    exit 0
fi
if [[ -e inbox/ProjectMT3.zip || -e inbox/ProjectMT3.json ]]; then
    echo 'ProjectMT3 inbox is occupied. Check the previous upload before retrying.' >&2
    exit 1
fi

# Zero-padded names sort in archive order. Keep parts for retry until SVN confirms.
echo 'Reassembling and verifying ProjectMT3.zip on the server...'
LC_ALL=C
cat "$parts"/*.part > "$stage/ProjectMT3.zip"
printf '%s  %s\n' "${digest#sha256:}" "$stage/ProjectMT3.zip" | sha256sum -c -

# The server checks the receipt and digest against GitHub again before committing.
ln "$stage/ProjectMT3.json" inbox/ProjectMT3.json
ln "$stage/ProjectMT3.zip" inbox/ProjectMT3.zip
"$HOME/update-projectmt3.sh" apply
revision=$(published_revision)
rm -f "$parts"/*.part
rmdir "$parts" 2>/dev/null || true
echo "Published ProjectMT3 at SVN r$revision."
