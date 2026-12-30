#!/usr/bin/env bash
set -euo pipefail

repo="repos/$GITHUB_REPOSITORY"
head=$(gh api "$repo/branches/main" --jq .commit.sha)
[[ "$head" == "$GITHUB_SHA" ]] || { echo '::error::main has advanced. Rebuild Standalone.'; exit 1; }
pending=$(gh api "$repo/pulls?state=open&base=main&per_page=1" --jq '.[0].number // empty')
if [[ -n "$pending" ]]; then
    echo "::error::SVN replacement is blocked by open PR #$pending. Retry after resolving it."
    exit 1
fi

# Manual retries also select only the latest successful build of the current main HEAD.
run=$(gh api "$repo/actions/workflows/build-standalone-windows.yml/runs?branch=main&per_page=1" --jq '.workflow_runs[0]')
if ! jq -e '.status == "completed" and .conclusion == "success" and .head_branch == "main"
    and .head_repository.full_name == env.GITHUB_REPOSITORY and .head_sha == env.GITHUB_SHA
    and ((env.BUILD_RUN // "") == "" or
         ((.id | tostring) == env.BUILD_RUN and (.run_attempt | tostring) == env.BUILD_ATTEMPT))' <<< "$run" >/dev/null; then
    echo '::error::Expected the latest main Standalone run to be complete, successful and current.'
    exit 1
fi

cd "$RUNNER_TEMP"
run_id=$(jq -er .id <<< "$run")
gh api "$repo/actions/runs/$run_id/artifacts" |
    jq -e --argjson run "$run" '
        [.artifacts[] | select(.name == ("ProjectMT3-standalone-windows-x64-" + $run.head_sha)
            and (.expired | not) and .size_in_bytes > 0)] |
        if length != 1 then error("Expected one unexpired Standalone artifact") else .[0] end |
        {run_id: $run.id, run_attempt: $run.run_attempt, head_sha: $run.head_sha, artifact_id: .id, digest}
    ' > ProjectMT3.json
artifact=$(jq -er .artifact_id ProjectMT3.json)
digest=$(jq -er '.digest | select(test("^sha256:[0-9a-f]{64}$"))' ProjectMT3.json)
gh api "$repo/actions/artifacts/$artifact/zip" > ProjectMT3.zip
printf '%s  ProjectMT3.zip\n' "${digest#sha256:}" | sha256sum -c -
