#!/usr/bin/env bash
# Executed over SSH. The tar stream contains the original ZIP and a small receipt.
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
tar -xf - -C "$stage" ProjectMT3.json ProjectMT3.zip

published_revision() {
    jq -er --slurpfile receipt "$stage/ProjectMT3.json" '
        select(. == (. + $receipt[0]) and .sync_mode == "replace" and .excluded_paths == ["EditorCache"])
        | .svn_revision | numbers' ProjectMT3/state.json
}

# A previous SSH session may have been lost after a successful commit.
if [[ -f ProjectMT3/state.json ]] && revision=$(published_revision); then
    echo "Already published ProjectMT3 at SVN r$revision."
    exit 0
fi
if [[ -e inbox/ProjectMT3.zip || -e inbox/ProjectMT3.json ]]; then
    echo 'ProjectMT3 inbox is occupied. Check the previous upload before retrying.' >&2
    exit 1
fi

# The server checks the receipt and digest against GitHub again before committing.
ln "$stage/ProjectMT3.json" inbox/ProjectMT3.json
ln "$stage/ProjectMT3.zip" inbox/ProjectMT3.zip
"$HOME/update-projectmt3.sh" apply
revision=$(published_revision)
echo "Published ProjectMT3 at SVN r$revision."
