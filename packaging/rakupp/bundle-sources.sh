#!/usr/bin/env bash
# Produce the same offline bundle manifest that OFE-Go doctor reads.
set -euo pipefail

output=${1:?usage: bundle-sources.sh OUTPUT_DIRECTORY}
mkdir -p "$output"
output=$(cd "$output" && pwd)
scratch=$(mktemp -d)
trap 'rm -rf -- "$scratch"' EXIT
here=$(cd "$(dirname "$0")" && pwd)

while read -r name branch ref commit repo; do
    [[ -z "$name" || "$name" = \#* ]] && continue
    checkout="$scratch/$name"
    git init -q "$checkout"
    git -C "$checkout" fetch -q --no-tags "$repo" "$ref"
    [[ $(git -C "$checkout" rev-parse 'FETCH_HEAD^{commit}') = "$commit" ]] || {
        printf 'Source pin mismatch for %s (%s)\n' "$name" "$ref" >&2
        exit 1
    }
    git -C "$checkout" checkout -q --detach "$commit"
    git -C "$checkout" bundle create --quiet "$output/$name.bundle" HEAD
    tag=""
    if [[ "$ref" = refs/tags/* ]]; then tag=${ref#refs/tags/}; fi
    jq -nc --arg name "$name" --arg branch "$branch" --arg tag "$tag" \
        --arg commit "$commit" --arg repo "$repo" --arg bundle "$name.bundle" \
        '{key: $name, value: {$repo, $branch, $tag, $commit, $bundle}}' >> "$scratch/entries.jsonl"
    printf 'Bundled %s at %s\n' "$name" "$commit"
done < "$here/sources.lock"

jq -es 'from_entries as $p | if $p.minuit and $p["onefite-c-code"] then
    {"minuit": $p.minuit, "onefite-c-code": $p["onefite-c-code"],
     "extensions": ($p | del(.minuit, .["onefite-c-code"]))}
    else error("missing required engine source pins") end' "$scratch/entries.jsonl" > "$output/sources.json"
