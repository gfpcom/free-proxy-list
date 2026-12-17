#!/usr/bin/env bash
set -euo pipefail

usage() {
	cat <<'EOF'
Usage: bash add-feeds.sh [--dry-run] <manifest.tsv>
       bash add-feeds.sh [--dry-run] <issue-id> <manifest.tsv>

Manifest rows contain a source filename stem and a complete source entry,
separated by one tab. Validated entries are applied by default; use --dry-run
to validate and preview without writing changes.
An optional third column binds an issue-linked entry to a candidate path.
Issue IDs may optionally start with #; quote them if they do.
Legacy --apply and --issue options remain accepted.

Examples:
  http<TAB>https://example.com/http.txt,,ColonURL
  auto<TAB>https://example.com/subscription.txt,base64
  bash add-feeds.sh 136 candidates.tsv
  bash add-feeds.sh --dry-run 136 candidates.tsv
EOF
}

apply=true
issue_ref=""
declare -a positional=()
while (( $# > 0 )); do
	case "$1" in
		-h|--help) usage; exit 0 ;;
		--apply) apply=true ;;
		--dry-run) apply=false ;;
		--issue)
			(( $# >= 2 )) || { printf '%s\n' '--issue requires an issue number such as #136.' >&2; exit 2; }
			issue_ref="$2"
			shift
			;;
		--*) printf 'Unknown option: %s\n' "$1" >&2; usage >&2; exit 2 ;;
		*) positional+=("$1") ;;
	esac
	shift
done

if [[ ${#positional[@]} -eq 2 && -z "$issue_ref" ]]; then
	issue_ref="${positional[0]}"
	manifest="${positional[1]}"
elif [[ ${#positional[@]} -eq 1 ]]; then
	manifest="${positional[0]}"
elif [[ ${#positional[@]} -eq 0 ]]; then
	manifest=""
else
	usage >&2
	exit 2
fi

if [[ -z "$manifest" || ! -f "$manifest" ]]; then
	usage >&2
	exit 2
fi
if [[ -n "$issue_ref" ]]; then
	issue_number="${issue_ref#\#}"
	if ! [[ "$issue_number" =~ ^[1-9][0-9]*$ ]]; then
		printf 'Issue must be a positive number optionally prefixed with #.\n' >&2
		exit 2
	fi
fi

for required_command in curl base64 jq; do
	if ! command -v "$required_command" >/dev/null; then
		printf '%s is required.\n' "$required_command" >&2
		exit 2
	fi
done
if [[ -n "$issue_ref" ]]; then
	if ! command -v gh >/dev/null; then
		printf 'gh is required for issue-linked imports.\n' >&2
		exit 2
	fi
fi

root_dir="$(git rev-parse --show-toplevel)"
source_dir="$root_dir/sources"
candidate_db="$root_dir/proxy-feed-candidates.json"
script_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
source "$script_dir/../../feed-candidates-db.sh"
candidate_data="$(feed_candidates_db_read "$candidate_db")" || exit 1
candidate_record=""
if [[ -n "$issue_ref" ]]; then
	issue_json="$(gh issue view "$issue_number" --json number,title,body,state,url)"
	if [[ "$(jq -r '.number' <<< "$issue_json")" != "$issue_number" ]]; then
		printf 'GitHub returned a different issue than requested (#%s).\n' "$issue_number" >&2
		exit 1
	fi
	if [[ "$(jq -r '.state' <<< "$issue_json")" != "OPEN" ]]; then
		printf 'Issue #%s is not open; refusing to import its candidate.\n' "$issue_number" >&2
		exit 1
	fi
	candidate_record="$(jq -c --argjson issue_number "$issue_number" '
		[.candidates[] | select(.tracking_issue.number == $issue_number)]
	' <<< "$candidate_data")"
	if [[ "$(jq 'length' <<< "$candidate_record")" -eq 0 ]]; then
		printf 'Issue #%s is not linked from the feed candidate database.\n' "$issue_number" >&2
		exit 1
	fi
	issue_body="$(jq -r '.body // ""' <<< "$issue_json")"
	has_legacy_marker=false
	while IFS= read -r candidate_repository; do
		[[ -z "$candidate_repository" ]] && continue
		expected_marker="<!-- feed-candidate:${candidate_repository,,} -->"
		if [[ "$issue_body" == *"$expected_marker"* ]]; then
			has_legacy_marker=true
			break
		fi
	done < <(jq -r '.[].repository // empty' <<< "$candidate_record")
	has_batch_marker="$(
		jq -r --arg body "$issue_body" '
			if any(.[]; ($body | contains("<!-- feed-candidate-batch:"))) then "true" else "false" end
		' <<< "$candidate_record"
	)"
	if [[ "$has_legacy_marker" != true && "$has_batch_marker" != true ]]; then
		printf 'Issue #%s does not match its candidate database record.\n' "$issue_number" >&2
		exit 1
	fi
fi
timeout_seconds="${ADD_FEEDS_TIMEOUT:-20}"
if ! [[ "$timeout_seconds" =~ ^[1-9][0-9]*$ ]]; then
	printf 'ADD_FEEDS_TIMEOUT must be a positive integer.\n' >&2
	exit 2
fi

temp_dir="$(mktemp -d)"
trap 'rm -rf "$temp_dir"' EXIT

declare -a validated_entries=()
declare -a duplicate_paths=()
declare -A seen_urls=()
has_errors=false

source_url_exists() {
	local protocol="$1"
	local target_url="$2"
	local source_file="$source_dir/$protocol.txt"
	local source_line
	[[ -f "$source_file" ]] || return 1
	while IFS= read -r source_line || [[ -n "$source_line" ]]; do
		[[ "${source_line%%,*}" == "$target_url" ]] && return 0
	done < "$source_file"
	return 1
}

is_first_party_url() {
	local url="$1"
	local host path
	if [[ "$url" =~ ^https?://([^/:?#]+)([^?#]*) ]]; then
		host="${BASH_REMATCH[1],,}"
		path="${BASH_REMATCH[2],,}"
	else
		return 1
	fi
	host="${host##*@}"
	host="${host%.}"
	host="${host%%:*}"

	if [[ "$host" == getfreeproxy.com || "$host" == *.getfreeproxy.com ]]; then
		return 0
	fi
	if [[ "$host" == github.com || "$host" == www.github.com || "$host" == raw.githubusercontent.com ]] &&
		[[ "$path" =~ ^/gfpcom/free-proxy-list(\.git)?(/|$) ]]; then
		return 0
	fi
	return 1
}

matches_expected_format() {
	local sample_file="$1"
	local parser_name="$2"
	local transformer_name="$3"
	case "$transformer_name" in
		clash)
			grep -Eiq '^[[:space:]]*proxies[[:space:]]*:' "$sample_file"
			;;
		link)
			grep -Eiq "https?://[^[:space:]<>\"']+" "$sample_file"
			;;
		curl)
			grep -Eiq '<(!doctype|html|a|input)([[:space:]>])' "$sample_file"
			;;
		*)
			case "$parser_name" in
				ColonURL)
					grep -Eq '^[[:space:]]*([[:alnum:]_.-]+):[0-9]{1,5}([[:space:]]|$)' "$sample_file"
					;;
				SpaceURL)
					grep -Eq '^[[:space:]]*[^[:space:]]+[[:space:]]+[0-9]{1,5}([[:space:]]|$)' "$sample_file"
					;;
				*)
					grep -Eiq '^[[:space:]]*(https?|tg|socks4a?|socks5a?|ssr?|vmess|vless|trojan|hy2?|hysteria2?|anytls|tuic)://[^[:space:]]+' "$sample_file"
					;;
			esac
			;;
	esac
}

line_number=0
while IFS= read -r manifest_line || [[ -n "$manifest_line" ]]; do
	line_number=$((line_number + 1))
	manifest_line="${manifest_line%$'\r'}"
	[[ -z "$manifest_line" || "$manifest_line" == \#* ]] && continue

	if [[ "$manifest_line" != *$'\t'* ]]; then
		printf 'Line %s: expected protocol and source-entry columns separated by a tab.\n' "$line_number" >&2
		has_errors=true
		continue
	fi
	protocol="${manifest_line%%$'\t'*}"
	manifest_remainder="${manifest_line#*$'\t'}"
	candidate_path=""
	if [[ "$manifest_remainder" == *$'\t'* ]]; then
		source_entry="${manifest_remainder%%$'\t'*}"
		candidate_path="${manifest_remainder#*$'\t'}"
		if [[ "$candidate_path" == *$'\t'* ]]; then
			printf 'Line %s: expected at most three tab-separated columns.\n' "$line_number" >&2
			has_errors=true
			continue
		fi
	else
		source_entry="$manifest_remainder"
	fi
	if [[ -n "$candidate_path" && -z "$issue_ref" ]]; then
		printf 'Line %s: candidate-path mapping requires an issue reference.\n' "$line_number" >&2
		has_errors=true
		continue
	fi
	if ! [[ "$protocol" =~ ^[a-z0-9][a-z0-9_-]*$ ]] || [[ ! -f "$source_dir/$protocol.txt" ]]; then
		printf 'Line %s: unsupported or missing source file for protocol "%s".\n' "$line_number" "$protocol" >&2
		has_errors=true
		continue
	fi
	if [[ -z "$source_entry" ]]; then
		printf 'Line %s: source entry is empty.\n' "$line_number" >&2
		has_errors=true
		continue
	fi

	url="${source_entry%%,*}"
	transformer_spec=""
	parser_name=""
	if [[ "$source_entry" == *,* ]]; then
		remainder="${source_entry#*,}"
		transformer_spec="${remainder%%,*}"
		if [[ "$remainder" == *,* ]]; then
			parser_name="${remainder#*,}"
			if [[ "$parser_name" == *,* ]]; then
				printf 'Line %s: source entries support at most URL, transformer, parser.\n' "$line_number" >&2
				has_errors=true
				continue
			fi
		fi
	fi
	if [[ "$url" != https://* && "$url" != http://* ]]; then
		printf 'Line %s: feed URL must use HTTP or HTTPS.\n' "$line_number" >&2
		has_errors=true
		continue
	fi
	if is_first_party_url "$url"; then
		printf 'Line %s: first-party feed URL is excluded: %s\n' "$line_number" "$url" >&2
		has_errors=true
		continue
	fi
	if [[ -n "$issue_ref" ]]; then
		candidate_paths_json="$(jq -c '[.[].candidate_paths[]] | unique' <<< "$candidate_record")"
		candidate_paths_count="$(jq 'length' <<< "$candidate_paths_json")"
		if (( candidate_paths_count > 0 )); then
			if [[ -z "$candidate_path" ]]; then
				while IFS= read -r known_path; do
					if [[ "$url" == *"/$known_path" ]]; then
						if [[ -n "$candidate_path" && "$candidate_path" != "$known_path" ]]; then
							printf 'Line %s: source URL matches multiple candidate paths; specify the path column.\n' "$line_number" >&2
							has_errors=true
							candidate_path=""
							break
						fi
						candidate_path="$known_path"
					fi
				done < <(jq -r '.[]' <<< "$candidate_paths_json")
				if [[ -z "$candidate_path" && "$candidate_paths_count" -eq 1 ]]; then
					candidate_path="$(jq -r '.[0]' <<< "$candidate_paths_json")"
				elif [[ -z "$candidate_path" ]]; then
					printf 'Line %s: specify a candidate path in the third column for issue #%s.\n' "$line_number" "$issue_number" >&2
					has_errors=true
					continue
				fi
			fi
			if ! jq -e --arg path "$candidate_path" 'any(.[]; . == $path)' >/dev/null <<< "$candidate_paths_json"; then
				printf 'Line %s: candidate path is not listed in issue #%s: %s\n' "$line_number" "$issue_number" "$candidate_path" >&2
				has_errors=true
				continue
			fi
		fi
	fi

	transformer_name="${transformer_spec%%:*}"
	case "$transformer_name" in
		""|raw|base64|mtproto|json|clash|singbox|link|list|curl) ;;
		*)
			printf 'Line %s: transformer "%s" is not registered by this project.\n' "$line_number" "$transformer_name" >&2
			has_errors=true
			continue
			;;
	esac
	parser_type="${parser_name%%:*}"
	case "$parser_type" in
		""|ColonURL|SpaceURL|Split|MTProto) ;;
		*)
			printf 'Line %s: parser "%s" is not registered by this project.\n' "$line_number" "$parser_type" >&2
			has_errors=true
			continue
			;;
	esac
	if [[ -n "$transformer_spec" && "$transformer_name" == link && "$transformer_spec" == link: ]]; then
		printf 'Line %s: link transformer options cannot be empty.\n' "$line_number" >&2
		has_errors=true
		continue
	fi

	source_key="$protocol"$'\t'"$url"
	if [[ -n "${seen_urls[$source_key]:-}" ]] || source_url_exists "$protocol" "$url"; then
		printf 'Line %s: duplicate source URL for %s, skipped: %s\n' "$line_number" "$protocol" "$url"
		if [[ -n "$issue_ref" && -n "$candidate_path" ]]; then
			duplicate_paths+=("$candidate_path")
		fi
		continue
	fi
	seen_urls["$source_key"]=1

	body_file="$temp_dir/body"
	fetch_client=curl
	if [[ "$transformer_name" == curl ]]; then
		fetch_client="${CURL_IMPERSONATE_BIN:-}"
		if [[ -z "$fetch_client" ]]; then
			fetch_client="$(command -v curl_chrome116 || true)"
		fi
		if [[ -z "$fetch_client" && -x "${HOME:-}/.local/bin/curl_chrome116" ]]; then
			fetch_client="${HOME}/.local/bin/curl_chrome116"
		fi
		if [[ -z "$fetch_client" ]]; then
			printf 'Line %s: curl transformer requires curl_chrome116.\n' "$line_number" >&2
			has_errors=true
			continue
		fi
	fi
	if [[ "$transformer_name" != curl ]]; then
		if ! "$fetch_client" --fail --location --silent --show-error \
			--proto '=http,https' --proto-redir '=http,https' \
			--connect-timeout 10 --max-time "$timeout_seconds" \
			--output "$body_file" "$url"; then
			printf 'Line %s: feed request failed: %s\n' "$line_number" "$url" >&2
			has_errors=true
			continue
		fi
		if [[ ! -s "$body_file" ]]; then
			printf 'Line %s: feed response is empty: %s\n' "$line_number" "$url" >&2
			has_errors=true
			continue
		fi
	fi

	preview_file="$body_file"
	if [[ "$transformer_name" == base64 ]]; then
		preview_file="$temp_dir/decoded"
		if ! base64 --decode "$body_file" > "$preview_file" 2>/dev/null || [[ ! -s "$preview_file" ]]; then
			printf 'Line %s: response is not valid non-empty Base64 content.\n' "$line_number" >&2
			has_errors=true
			continue
		fi
	fi
	if [[ "$transformer_name" == curl || "$transformer_name" == json || "$transformer_name" == mtproto || "$transformer_name" == singbox || "$transformer_name" == list || "$transformer_name" == clash || "$transformer_name" == base64 || "$parser_type" == Split || "$parser_type" == MTProto ]]; then
		validation_dir="$temp_dir/transformer-validation-$line_number"
		mkdir -p "$validation_dir/sources"
		printf '%s\n' "$source_entry" > "$validation_dir/sources/$protocol.txt"
		if ! go run "$root_dir/cmd" -dir "$validation_dir" -dry-run; then
			printf 'Line %s: configured transformer/parser produced no valid proxies.\n' "$line_number" >&2
			has_errors=true
			continue
		fi
	fi
	if [[ "$transformer_name" != curl && "$transformer_name" != json && "$transformer_name" != mtproto && "$transformer_name" != singbox && "$transformer_name" != list && "$transformer_name" != clash && "$transformer_name" != base64 && "$parser_type" != Split && "$parser_type" != MTProto ]] && ! matches_expected_format "$preview_file" "$parser_type" "$transformer_name"; then
		printf 'Line %s: response sample does not match the configured format.\n' "$line_number" >&2
		has_errors=true
		continue
	fi

	printf 'Validated %s: %s\n' "$protocol" "$source_entry"
	if [[ "$transformer_name" != curl && "$transformer_name" != json && "$transformer_name" != singbox ]]; then
		sed -n '1,4p' "$preview_file" | cut -c1-180 | sed 's/^/  /'
	fi
	if [[ "$transformer_name" == link ]]; then
		printf '  Note: inspect linked child feeds and their formats manually.\n'
	fi
	validated_entries+=("$protocol"$'\t'"$source_entry"$'\t'"$candidate_path")
done < "$manifest"

if [[ "$has_errors" == true ]]; then
	printf 'No entries were written because at least one manifest row failed validation.\n' >&2
	exit 1
fi

update_candidate_database() {
	local imports_json="$1"
	local imported_paths_json="$2"
	local duplicate_paths_json="$3"
	local timestamp updated_candidate_data statuses
	timestamp="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
	updated_candidate_data="$(jq \
		--argjson issue_number "$issue_number" \
		--argjson imports "$imports_json" \
		--argjson imported_paths "$imported_paths_json" \
		--argjson duplicate_paths "$duplicate_paths_json" \
		--arg timestamp "$timestamp" '
		.candidates |= map(
			if .tracking_issue.number == $issue_number then
				. as $record
				| (($record.candidate_paths // []) as $paths
					| ($imported_paths | map(select(. as $path | $paths | index($path) != null)))) as $matching_imported_paths
				| (($record.candidate_paths // []) as $paths
					| ($duplicate_paths | map(select(. as $path | $paths | index($path) != null)))) as $matching_duplicate_paths
				| (((($record.imported_paths // []) + $matching_imported_paths) | unique)) as $all_imported_paths
				| (((($record.duplicate_paths // []) + $matching_duplicate_paths) | unique)) as $all_duplicate_paths
				| (($record.imported_sources // []) + ($imports | map(select(.candidate_path as $path | ($record.candidate_paths // []) | index($path) != null)))) as $all_imports
				| (($record.candidate_paths // []) - ($all_imported_paths + $all_duplicate_paths)) as $remaining_paths
				| ($remaining_paths | length == 0) as $complete
				| ((($record.candidate_paths // []) | length) > 0) as $has_paths
				| .imported_paths = $all_imported_paths
				| .duplicate_paths = $all_duplicate_paths
				| .imported_sources = $all_imports
				| .last_reviewed_at = $timestamp
				| if ($imports | length) > 0 then .last_imported_at = $timestamp else . end
				| .status = (
					if $complete then "awaiting_pr"
					elif $has_paths then "partial"
					else "reviewed"
					end
				)
				| .decision = (
					if .status == "awaiting_pr"
					then "Validated source entries are added or already registered; newly added entries are awaiting pull request."
					elif .status == "reviewed"
					then "Duplicate: candidate source URL(s) are already registered."
					else "Partial: imported and duplicate paths are recorded; these paths were not included and will not be pursued: \($remaining_paths | join(", "))."
					end
				)
			else .
			end
		)
		| .candidates |= map(
			select(
				.tracking_issue.number != $issue_number
				or .status != "awaiting_pr"
			)
		)
	' <<< "$candidate_data")"
	if ! feed_candidates_db_validate "$updated_candidate_data"; then
		printf 'Sources were updated, but candidate database validation failed for issue #%s; manual reconciliation is required.\n' "$issue_number" >&2
		return 1
	fi
	if ! feed_candidates_db_write "$candidate_db" "$updated_candidate_data"; then
		printf 'Sources were updated, but candidate database write failed for issue #%s; manual reconciliation is required.\n' "$issue_number" >&2
		return 1
	fi
	candidate_data="$updated_candidate_data"
	statuses="$(jq -r --argjson issue_number "$issue_number" '[.candidates[] | select(.tracking_issue.number == $issue_number) | .status] | unique | join(",")' <<< "$candidate_data")"
	printf 'Updated candidate database for issue #%s: %s\n' "$issue_number" "$statuses"
	if [[ -z "$statuses" ]]; then
		printf 'Candidate import is complete. Ensure the PR body ends with this final line: Closes: #%s\n' "$issue_number"
	else
		printf 'Some candidate paths remain (%s) and will not be pursued further. Ensure the PR body ends with this final line: Closes: #%s\n' "$statuses" "$issue_number"
	fi
}

if (( ${#validated_entries[@]} == 0 )); then
	if [[ -n "$issue_ref" && "$apply" == true && ${#duplicate_paths[@]} -gt 0 ]]; then
		duplicate_paths_json="$(printf '%s\n' "${duplicate_paths[@]}" | jq -R . | jq -s 'unique')"
		update_candidate_database '[]' '[]' "$duplicate_paths_json"
		exit $?
	fi
	printf 'No new feed entries to add.\n'
	exit 0
fi

if [[ "$apply" == false ]]; then
	printf 'Dry run only: %s entries passed preflight. Re-run without --dry-run to apply them.\n' "${#validated_entries[@]}"
	exit 0
fi

declare -a imported_records=()
declare -A imported_path_set=()
for validated_entry in "${validated_entries[@]}"; do
	protocol="${validated_entry%%$'\t'*}"
	entry_remainder="${validated_entry#*$'\t'}"
	source_entry="${entry_remainder%%$'\t'*}"
	candidate_path="${entry_remainder#*$'\t'}"
	destination="$source_dir/$protocol.txt"
	if [[ -s "$destination" && "$(tail -c 1 "$destination" | wc -l)" -eq 0 ]]; then
		printf '\n' >> "$destination"
	fi
	printf '%s\n' "$source_entry" >> "$destination"
	printf 'Added %s to %s\n' "$source_entry" "$destination"
	if [[ -n "$issue_ref" ]]; then
		imported_records+=("$(jq -cn \
			--arg protocol "$protocol" \
			--arg source_entry "$source_entry" \
			--arg candidate_path "$candidate_path" \
			--arg imported_at "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
			'{protocol:$protocol,source_entry:$source_entry,candidate_path:($candidate_path | if . == "" then null else . end),imported_at:$imported_at}')")
		if [[ -n "$candidate_path" ]]; then
			imported_path_set["$candidate_path"]=1
		fi
	fi
done

if [[ -n "$issue_ref" ]]; then
	imports_json="$(printf '%s\n' "${imported_records[@]}" | jq -s '.')"
	if (( ${#imported_path_set[@]} > 0 )); then
		imported_paths_json="$(printf '%s\n' "${!imported_path_set[@]}" | jq -R . | jq -s .)"
	else
		imported_paths_json='[]'
	fi
	if (( ${#duplicate_paths[@]} > 0 )); then
		duplicate_paths_json="$(printf '%s\n' "${duplicate_paths[@]}" | jq -R . | jq -s 'unique')"
	else
		duplicate_paths_json='[]'
	fi
	update_candidate_database "$imports_json" "$imported_paths_json" "$duplicate_paths_json"
fi