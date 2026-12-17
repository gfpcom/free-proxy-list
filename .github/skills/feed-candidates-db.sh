#!/usr/bin/env bash

feed_candidates_db_validate() {
	local data="$1"
	jq -e '
		.schema_version == 1
		and (.candidates | type == "array")
		and all(.candidates[];
			(.url | type == "string")
			and (.repository == null or (.repository | type == "string"))
			and (.last_pushed_utc == null or (.last_pushed_utc | type == "string"))
			and (.candidate_paths | type == "array")
			and all(.candidate_paths[]; type == "string")
			and (.status | IN("pending", "partial", "retained", "unavailable", "unsupported", "skipped", "empty", "deferred", "reviewed", "invalid", "awaiting_pr"))
			and (.category == null or (.category | IN("proxy-list", "subscription", "mtproto", "structured-json", "triage")))
			and (.decision | type == "string")
			and (.tracking_issue == null or (
				(.tracking_issue.number | type == "number")
				and (.tracking_issue.url | type == "string")
			))
			and (.source_issue == null or (.source_issue | type == "number"))
		)
	' >/dev/null <<< "$data"
}

feed_candidates_db_normalize() {
	local data="$1"
	jq -c '
		if (.candidates | type) == "array" then
			.candidates |= map(
				if (.source_issue | type) == "object"
					and (.source_issue.number | type) == "number"
					and (.source_issue.url | type) == "string"
				then .source_issue = .source_issue.number
				else .
				end
			)
		else .
		end
	' <<< "$data"
}

feed_candidates_db_read() {
	local file="$1"
	local data
	if [[ ! -r "$file" ]]; then
		printf 'Feed candidate database is missing or unreadable: %s\n' "$file" >&2
		return 1
	fi
	if ! data="$(jq -c '.' "$file")"; then
		printf 'Feed candidate database is not valid JSON: %s\n' "$file" >&2
		return 1
	fi
	if ! data="$(feed_candidates_db_normalize "$data")"; then
		printf 'Unable to normalize feed candidate database: %s\n' "$file" >&2
		return 1
	fi
	if ! feed_candidates_db_validate "$data"; then
		printf 'Feed candidate database has an invalid or unsupported schema: %s\n' "$file" >&2
		return 1
	fi
	printf '%s\n' "$data"
}

feed_candidates_db_write() {
	local file="$1"
	local data="$2"
	local temp_file
	if ! data="$(feed_candidates_db_normalize "$data")"; then
		printf 'Unable to normalize feed candidate data for %s.\n' "$file" >&2
		return 1
	fi
	if ! feed_candidates_db_validate "$data"; then
		printf 'Refusing to write invalid feed candidate data to %s.\n' "$file" >&2
		return 1
	fi
	temp_file="$(mktemp "${file}.XXXXXX")"
	if ! jq '.' <<< "$data" > "$temp_file"; then
		rm -f "$temp_file"
		return 1
	fi
	chmod 644 "$temp_file"
	if ! mv "$temp_file" "$file"; then
		rm -f "$temp_file"
		return 1
	fi
}
