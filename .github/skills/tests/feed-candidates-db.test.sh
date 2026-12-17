#!/usr/bin/env bash
set -euo pipefail

script_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
source "$script_dir/../feed-candidates-db.sh"

temp_dir="$(mktemp -d)"
trap 'rm -rf "$temp_dir"' EXIT

database="$temp_dir/candidates.json"
cat > "$database" <<'JSON'
{
  "schema_version": 1,
  "candidates": [{
    "repository": "example/proxies",
    "url": "https://github.com/example/proxies",
    "last_pushed_utc": null,
    "candidate_paths": [],
    "status": "partial",
    "category": null,
    "decision": "Imported some paths.",
    "tracking_issue": null,
    "source_issue": {
      "number": 42,
      "url": "https://github.com/example/repo/issues/42"
    }
  }]
}
JSON

read_data="$(feed_candidates_db_read "$database")"
[[ "$(jq -r '.candidates[0].source_issue' <<< "$read_data")" == "42" ]]

feed_candidates_db_write "$database" "$(cat "$database")"
[[ "$(jq -r '.candidates[0].source_issue' "$database")" == "42" ]]

jq '.candidates[0].source_issue = {
  number: "42",
  url: "https://github.com/example/repo/issues/42"
}' "$database" > "$temp_dir/invalid.json"
if feed_candidates_db_read "$temp_dir/invalid.json" >/dev/null 2>&1; then
	printf '%s\n' 'Malformed legacy source_issue should be rejected.' >&2
	exit 1
fi

printf '%s\n' 'Feed candidate database tests passed.'
