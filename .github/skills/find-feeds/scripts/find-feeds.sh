#!/usr/bin/env bash
set -euo pipefail

limit="${FIND_FEEDS_LIMIT:-50}"
issue_number="${FIND_FEEDS_ISSUE:-21}"
parallelism="${FIND_FEEDS_JOBS:-8}"
http_timeout="${FIND_FEEDS_HTTP_TIMEOUT:-12}"
dry_run=false
candidates_file="${FIND_FEEDS_CANDIDATES_FILE:-}"
candidates_only=false

while (( $# > 0 )); do
	case "$1" in
		--dry-run) dry_run=true ;;
		--candidates-only) candidates_only=true ;;
		--candidates-file)
			(( $# >= 2 )) || { printf '%s\n' '--candidates-file requires a path.' >&2; exit 2; }
			candidates_file="$2"
			shift
			;;
		*)
			printf 'Unknown argument: %s\n' "$1" >&2
			exit 2
			;;
	esac
	shift
done

if ! [[ "$limit" =~ ^[1-9][0-9]*$ ]]; then
	printf 'FIND_FEEDS_LIMIT must be a positive integer.\n' >&2
	exit 2
fi
if (( limit > 50 )); then
	printf 'FIND_FEEDS_LIMIT must not exceed 50.\n' >&2
	exit 2
fi
if ! [[ "$parallelism" =~ ^[0-9]+$ ]]; then
	printf 'FIND_FEEDS_JOBS must be an integer from 1 to 16.\n' >&2
	exit 2
fi
while [[ ${#parallelism} -gt 1 && "${parallelism:0:1}" == 0 ]]; do
	parallelism="${parallelism:1}"
done
if (( ${#parallelism} > 2 )) || (( parallelism < 1 || parallelism > 16 )); then
	printf 'FIND_FEEDS_JOBS must be an integer from 1 to 16.\n' >&2
	exit 2
fi
if ! [[ "$http_timeout" =~ ^[0-9]+$ ]]; then
	printf 'FIND_FEEDS_HTTP_TIMEOUT must be an integer from 1 to 120 seconds.\n' >&2
	exit 2
fi
while [[ ${#http_timeout} -gt 1 && "${http_timeout:0:1}" == 0 ]]; do
	http_timeout="${http_timeout:1}"
done
if (( ${#http_timeout} > 3 )) || (( http_timeout < 1 || http_timeout > 120 )); then
	printf 'FIND_FEEDS_HTTP_TIMEOUT must be an integer from 1 to 120 seconds.\n' >&2
	exit 2
fi
if ! [[ "$issue_number" =~ ^[1-9][0-9]*$ ]]; then
	printf 'FIND_FEEDS_ISSUE must be a positive integer.\n' >&2
	exit 2
fi
if [[ "$candidates_only" == true && -z "$candidates_file" ]]; then
	printf '%s\n' '--candidates-only requires --candidates-file or FIND_FEEDS_CANDIDATES_FILE.' >&2
	exit 2
fi
if [[ -n "$candidates_file" && ! -r "$candidates_file" ]]; then
	printf 'Candidate file is not readable: %s\n' "$candidates_file" >&2
	exit 2
fi

command -v gh >/dev/null
command -v jq >/dev/null
timeout_bin="$(command -v timeout || command -v gtimeout || true)"
[[ -n "$timeout_bin" ]] || { printf '%s\n' 'GNU-compatible timeout (timeout or gtimeout) is required.' >&2; exit 2; }
run_gh() {
	"$timeout_bin" --kill-after=2s "${http_timeout}s" gh "$@"
}

run_gh auth status >/dev/null

repo_slug="$(run_gh repo view --json nameWithOwner --jq .nameWithOwner)"
window_end="$(date -u +%F)"
if date -u -v-29d +%F >/dev/null 2>&1; then
	window_start="$(date -u -v-29d +%F)"
else
	window_start="$(date -u -d "$window_end -29 days" +%F)"
fi
source_dir="$(git rev-parse --show-toplevel)/sources"
todo_file="$(git rev-parse --show-toplevel)/TODO.md"
issue_json="$(run_gh issue view "$issue_number" --repo "$repo_slug" --json body,comments)"
issue_body="$(jq -r '.body // ""' <<< "$issue_json")"
work_dir="$(mktemp -d)"
trap 'rm -rf "$work_dir"' EXIT

declare -A seen_repositories=()

extract_repositories() {
	grep -Eho 'https?://(www\.)?(raw\.githubusercontent\.com|github\.com)/[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+|(^|[^A-Za-z0-9_./:-])[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+' \
		| sed -E 's#https?://(www\.)?(raw\.githubusercontent\.com|github\.com)/##; s#^[^A-Za-z0-9_.-]+##' \
		| sed -E 's#^([^/]+)/([^/]+).*#\1/\2#' \
		| sed -E 's/\.git$//' \
		| tr '[:upper:]' '[:lower:]' \
		| sort -u || true
}

fetch_tree_paths() {
	local repository="$1"
	local initial_tree tree_sha tree_json entry_type entry_sha entry_path prefix
	local -a tree_shas prefixes paths

	initial_tree="$(cat)"
	if ! jq -e '(.tree | type) == "array"' >/dev/null <<< "$initial_tree"; then
		return 1
	fi
	if jq -e '.truncated != true' >/dev/null <<< "$initial_tree"; then
		jq -c '[.tree[] | select(.type == "blob") | .path]' <<< "$initial_tree"
		return
	fi

	tree_shas=(HEAD)
	prefixes=("")
	paths=()
	while (( ${#tree_shas[@]} > 0 )); do
		tree_sha="${tree_shas[0]}"
		prefix="${prefixes[0]}"
		tree_shas=("${tree_shas[@]:1}")
		prefixes=("${prefixes[@]:1}")
		if ! tree_json="$("$timeout_bin" --kill-after=2s "${http_timeout}s" gh api "repos/$repository/git/trees/$tree_sha" 2>/dev/null)"; then
			return 1
		fi
		if ! jq -e '(.tree | type) == "array"' >/dev/null <<< "$tree_json"; then
			return 1
		fi
		if [[ "$(jq -r '.truncated // false' <<< "$tree_json")" == true ]]; then
			return 1
		fi

		while IFS=$'\t' read -r entry_type entry_sha entry_path; do
			if [[ "$entry_type" == tree ]]; then
				tree_shas+=("$entry_sha")
				prefixes+=("$prefix$entry_path/")
			elif [[ "$entry_type" == blob ]]; then
				paths+=("$prefix$entry_path")
			fi
		done < <(jq -r '.tree[] | [.type, .sha, .path] | @tsv' <<< "$tree_json")
	done

	printf '%s\0' "${paths[@]}" | jq -Rsc 'split("\u0000") | map(select(length > 0))'
}

while IFS= read -r repository; do
	[[ -n "$repository" ]] && seen_repositories["$repository"]=1
done < <(find "$source_dir" -maxdepth 1 -type f -exec cat {} + | extract_repositories)

while IFS= read -r repository; do
	[[ -n "$repository" ]] && seen_repositories["$repository"]=1
done < <(jq -r '[.body, (.comments[].body)] | join("\n")' <<< "$issue_json" | extract_repositories)

if [[ -f "$todo_file" ]]; then
	while IFS= read -r repository; do
		[[ -n "$repository" ]] && seen_repositories["$repository"]=1
	done < <(cat "$todo_file" | extract_repositories)
fi

queries=(
	"proxy list"
	"free proxy"
	"open proxy list"
	"public proxy list"
	"proxy subscription url"
	"proxy provider list"
	"free http proxy list"
	"free https proxy list"
	"free socks4 proxy list"
	"free socks5 proxy list"
	"ip port proxy list"
	"v2ray subscription"
	"v2ray nodes"
	"shadowsocks subscription"
	"ssr proxy list"
	"vless subscription"
	"vmess subscription"
	"trojan subscription"
	"xray subscription"
	"sing-box subscription"
	"hysteria2 subscription"
	"tuic subscription"
	"free nodes clash"
	"clash proxy subscription"
	"mihomo proxy list"
	"clash config nodes"
	"base64 proxy subscription"
	"http socks proxy list"
	"proxy collector"
	"proxy feed"
	"proxy pool"
	"proxy aggregator"
	"free v2ray config"
)

declare -A considered_repositories=()
rows=()
repositories=()
pushed_dates=()
candidate_paths=()
process_invocation=0

validate_candidate() {
	local repository="$1"
	local metadata pushed_at is_fork is_archived tree tree_paths paths

	if ! metadata="$("$timeout_bin" --kill-after=2s "${http_timeout}s" gh api "repos/$repository" --jq '[.pushed_at, .fork, .archived] | @tsv' 2>/dev/null)"; then
		printf 'Warning: timed out or failed reading metadata for %s; skipping.\n' "$repository" >&2
		return 0
	fi
	IFS=$'\t' read -r pushed_at is_fork is_archived <<< "$metadata"
	[[ -z "${pushed_at:-}" ]] && return 0
	local pushed_date="${pushed_at%%T*}"
	[[ "$pushed_date" < "$window_start" || "$pushed_date" > "$window_end" ]] && return 0
	[[ "$is_fork" == true || "$is_archived" == true ]] && return 0

	if ! tree="$("$timeout_bin" --kill-after=2s "${http_timeout}s" gh api "repos/$repository/git/trees/HEAD?recursive=1" 2>/dev/null)"; then
		printf 'Warning: timed out or failed reading the file tree for %s; skipping.\n' "$repository" >&2
		return 0
	fi
	if ! tree_paths="$(fetch_tree_paths "$repository" <<< "$tree")"; then
		printf 'Warning: could not fully inspect the file tree for %s; skipping.\n' "$repository" >&2
		return 0
	fi
	paths="$(jq -r '
		map(select(
			(test("\\.(txt|yaml|yml|json)$"; "i"))
			and (test("(^|/)(\\.github|docs?|tests?|fixtures?|node_modules)(/|$)"; "i") | not)
			and (test("(^|/)(package(-lock)?|tsconfig|manifest|version|info|metadata|stats|badges?)(\\.[^/]*)?\\.(json|yaml|yml)$"; "i") | not)
			and (test("(^|/)(configs?)(\\.prod)?\\.(yaml|yml|json)$"; "i") | not)
			and (test("(blocklist|blacklist|denylist|bot.?ips?)"; "i") | not)
			and (test("(^|/)(protocols|countries)/[^/]+\\.(txt|yaml|yml|json)$"; "i") or test("(^|/)(all|sub|subscriptions|proxies?|nodes?|http|https|socks|vless|vmess|trojan|shadowsocks|clash|mix|raw|result|servers?|vpn|wireguard|sing[-_.]?box|hysteria2?|hy2|tuic|providers?|feeds?|pools?|exports?)([-_.][^/]*)?\\.(txt|yaml|yml|json)$"; "i") or test("[^/]*(proxy|proxies|node|nodes|subscription|sub|http|https|socks|vless|vmess|trojan|shadowsocks|clash|mix|raw|result|server|vpn|wireguard|sing[-_.]?box|hysteria2?|hy2|tuic|provider|feed|pool|export)[^/]*\\.(txt|yaml|yml|json)$"; "i"))
		))
		| unique | .[0:3] | join(", ")
	' <<< "$tree_paths")"
	[[ -z "$paths" ]] && return 0

	printf '%s\t%s\t%s\t| https://github.com/%s | %s | \`%s\` | Pending: candidate discovered; verify reachability, content format, duplicates, and parser/transformer support before import. |\n' \
		"$repository" "$pushed_date" "$paths" "$repository" "$pushed_date" "$paths"
}

process_candidates() {
	local candidate_list="$1"
	local repository key index batch_end completed=0 run_id
	local -a candidates=() pids=() launched=()
	((process_invocation += 1))
	run_id="$process_invocation"
	mapfile -t candidates <<< "$candidate_list"
	local total="${#candidates[@]}"

	for ((index = 0; index < total && ${#rows[@]} < limit; index += parallelism)); do
		batch_end=$((index + parallelism))
		(( batch_end > total )) && batch_end="$total"
		pids=()
		launched=()
		printf '[validate] Checking candidates %d-%d of %d (%d already eligible).\n' \
			"$((index + 1))" "$batch_end" "$total" "${#rows[@]}" >&2

		for ((batch_index = index; batch_index < batch_end; batch_index++)); do
			repository="${candidates[$batch_index]}"
			[[ -z "$repository" ]] && continue
			key="$(tr '[:upper:]' '[:lower:]' <<< "$repository")"
			if [[ -n "${considered_repositories[$key]:-}" || -n "${seen_repositories[$key]:-}" ]]; then
				continue
			fi
			considered_repositories["$key"]=1
			launched+=("$batch_index")
			(
				validate_candidate "$repository" > "$work_dir/candidate-$run_id-$batch_index"
			) &
			pids+=("$!")
		done

		for pid in "${pids[@]}"; do
			if ! wait "$pid"; then
				printf 'Warning: candidate validation worker %s failed.\n' "$pid" >&2
			fi
		done
		for batch_index in "${launched[@]}"; do
			[[ -r "$work_dir/candidate-$run_id-$batch_index" ]] || continue
			while IFS=$'\t' read -r repository pushed_date paths row; do
				[[ -z "$repository" || -z "$row" ]] && continue
				if (( ${#rows[@]} < limit )); then
					rows+=("$row")
					repositories+=("$repository")
					pushed_dates+=("$pushed_date")
					candidate_paths+=("$paths")
					seen_repositories["$(tr '[:upper:]' '[:lower:]' <<< "$repository")"]=1
				fi
			done < "$work_dir/candidate-$run_id-$batch_index"
			rm -f "$work_dir/candidate-$run_id-$batch_index"
		done
		completed="$batch_end"
		printf '[validate] Finished %d/%d; %d eligible candidate(s) retained.\n' \
			"$completed" "$total" "${#rows[@]}" >&2
	done
}

read_candidate_file() {
	local line owner repository
	while IFS= read -r line || [[ -n "$line" ]]; do
		[[ "$line" =~ ^[[:space:]]*(#|$) ]] && continue
		line="${line#"${line%%[![:space:]]*}"}"
		line="${line%"${line##*[![:space:]]}"}"
		if [[ "$line" =~ ^https?://(www\.)?github\.com/([A-Za-z0-9_.-]+)/([A-Za-z0-9_.-]+)(\.git)?/?$ ]]; then
			owner="${BASH_REMATCH[2]}"
			repository="${BASH_REMATCH[3]}"
			printf '%s/%s\n' "$owner" "${repository%.git}"
		elif [[ "$line" =~ ^([A-Za-z0-9_.-]+)/([A-Za-z0-9_.-]+)(\.git)?$ ]]; then
			owner="${BASH_REMATCH[1]}"
			repository="${BASH_REMATCH[2]}"
			printf '%s/%s\n' "$owner" "${repository%.git}"
		else
			printf 'Invalid candidate on line: %s\n' "$line" >&2
			return 1
		fi
	done < "$candidates_file"
}

if [[ -n "$candidates_file" ]]; then
	candidate_list="$(read_candidate_file)" || exit 2
	printf '[discover] Validating AI-discovered candidates.\n' >&2
	process_candidates "$candidate_list"
fi

if [[ "$candidates_only" != true ]] && (( ${#rows[@]} < limit )); then
	search_files=()
	search_index=0
	search_batch_size=0
	search_parallelism="$parallelism"
	(( search_parallelism > 4 )) && search_parallelism=4
	printf '[discover] Running %d planned GitHub searches.\n' "${#queries[@]}" >&2
	for query in "${queries[@]}"; do
		search_index=$((search_index + 1))
		search_file="$work_dir/search-$search_index.json"
		search_files+=("$search_file")
		(
			if ! run_gh search repos "$query pushed:$window_start..$window_end fork:false archived:false" \
				--sort updated --limit 100 \
				--json fullName,description,pushedAt,isFork,isArchived > "$search_file"; then
				printf 'Warning: GitHub search %d/%d failed or timed out: %s\n' \
					"$search_index" "${#queries[@]}" "$query" >&2
				printf '[]\n' > "$search_file"
			fi
		) &
		((search_batch_size += 1))
		if (( search_batch_size == search_parallelism || search_index == ${#queries[@]} )); then
			wait
			printf '[discover] Completed %d/%d GitHub searches.\n' "$search_index" "${#queries[@]}" >&2
			search_results="$(jq -s 'add' "${search_files[@]}")"
			candidate_repositories="$(jq -r --arg window_start "$window_start" --arg window_end "$window_end" '
				unique_by(.fullName | ascii_downcase)
				| map(select(.isFork == false and .isArchived == false and .pushedAt[:10] >= $window_start and .pushedAt[:10] <= $window_end))
				| map(select((.description // "" | test("bot[- _]?ips?|ips?[^.]{0,30}used[^.]{0,20}bots|blocklists?|blacklists?|deny lists?|proxy ips? addresses? used by bots"; "i")) | not))
				| sort_by(.pushedAt) | reverse | .[].fullName
			' <<< "$search_results")"
			printf '[discover] Validating planned-search results.\n' >&2
			process_candidates "$candidate_repositories"
			if (( ${#rows[@]} >= limit )); then
				break
			fi
			search_batch_size=0
		fi
	done
fi

if (( ${#rows[@]} == 0 )); then
	printf 'Found no eligible candidates for %s through %s; TODO.md was not updated.\n' \
		"$window_start" "$window_end" >&2
	exit 1
fi

issue_json="$(run_gh issue view "$issue_number" --repo "$repo_slug" --json body)"
issue_body="$(jq -r '.body // ""' <<< "$issue_json")"
declare -A latest_repositories=()
while IFS= read -r repository; do
	[[ -n "$repository" ]] && latest_repositories["$repository"]=1
done < <(printf '%s\n' "$issue_body" | extract_repositories)
if [[ -f "$todo_file" ]]; then
	while IFS= read -r repository; do
		[[ -n "$repository" ]] && latest_repositories["$repository"]=1
	done < <(cat "$todo_file" | extract_repositories)
fi
filtered_rows=()
filtered_repositories=()
filtered_pushed_dates=()
filtered_candidate_paths=()
for index in "${!rows[@]}"; do
	key="$(tr '[:upper:]' '[:lower:]' <<< "${repositories[$index]}")"
	[[ -n "${latest_repositories[$key]:-}" ]] && continue
	latest_repositories["$key"]=1
	filtered_rows+=("${rows[$index]}")
	filtered_repositories+=("${repositories[$index]}")
	filtered_pushed_dates+=("${pushed_dates[$index]}")
	filtered_candidate_paths+=("${candidate_paths[$index]}")
done
rows=("${filtered_rows[@]}")
repositories=("${filtered_repositories[@]}")
pushed_dates=("${filtered_pushed_dates[@]}")
candidate_paths=("${filtered_candidate_paths[@]}")
if (( ${#rows[@]} == 0 )); then
	printf 'No new candidates remain after refreshing issue #%s and TODO.md; nothing was updated.\n' \
		"$issue_number" >&2
	exit 1
fi

append_rows_to_table() {
	local body="$1"
	shift
	local line output="" in_table=false inserted=false found=false
	local expected_header='| Candidate repository / feed URL | Last pushed (UTC) | Candidate data path(s) | Validation status / decision |'

	while IFS= read -r line || [[ -n "$line" ]]; do
		if [[ "$line" == "$expected_header" ]]; then
			in_table=true
			found=true
		fi
		if [[ "$in_table" == true && "$line" != \|* ]]; then
			printf -v output '%s%s\n' "$output" "$(printf '%s\n' "$@")"
			inserted=true
			in_table=false
		fi
		output+="$line"$'\n'
	done <<< "$body"

	if [[ "$in_table" == true ]]; then
		printf -v output '%s%s\n' "$output" "$(printf '%s\n' "$@")"
		inserted=true
	fi
	if [[ "$found" != true || "$inserted" != true ]]; then
		printf 'Tracking list is missing the expected candidate table; refusing to add rows.\n' >&2
		return 1
	fi
	printf '%s' "${output%$'\n'}"
}

if [[ ! -f "$todo_file" ]]; then
	printf 'TODO.md is missing; refusing to create candidate issues without a local tracking list.\n' >&2
	exit 1
fi
if [[ ! -w "$todo_file" ]]; then
	printf 'TODO.md is not writable: %s\n' "$todo_file" >&2
	exit 1
fi
todo_body="$(cat "$todo_file")"
if ! append_rows_to_table "$todo_body" "${rows[@]}" >/dev/null; then
	exit 1
fi

if [[ "$dry_run" == true ]]; then
	for index in "${!rows[@]}"; do
		printf 'Would create issue: Review proxy feed candidate: %s\n' "${repositories[$index]}"
		printf '%s\n' "${rows[$index]}"
	done
	printf '\nProposed TODO.md:\n%s\n' "$(append_rows_to_table "$todo_body" "${rows[@]}")"
else
	for index in "${!rows[@]}"; do
		repository="${repositories[$index]}"
		title="Review proxy feed candidate: $repository"
		candidate_issue_body="$(printf '## Candidate proxy feed\n\n- Repository: https://github.com/%s\n- Last pushed (UTC): %s\n- Candidate data path(s): `%s`\n\nStatus: Pending reachability, content-format, duplicate, and parser/transformer validation.\n\n- [ ] Verify reachability and inspect the feed content\n- [ ] Check for duplicate coverage\n- [ ] Confirm parser/transformer support before import\n' \
			"$repository" "${pushed_dates[$index]}" "${candidate_paths[$index]}")"
		if ! issue_url="$(run_gh issue create --repo "$repo_slug" --title "$title" --body "$candidate_issue_body")"; then
			printf 'Failed to create a tracking issue for %s; previously completed candidates remain recorded in TODO.md.\n' \
				"$repository" >&2
			exit 1
		fi
		new_issue_number="${issue_url##*/}"
		row="| https://github.com/$repository | ${pushed_dates[$index]} | \`${candidate_paths[$index]}\` | Pending: candidate discovered; verify reachability, content format, duplicates, and parser/transformer support before import. Tracking issue [#$new_issue_number]($issue_url). |"
		if ! append_rows_to_table "$todo_body" "$row" >/dev/null; then
			printf 'Created tracking issue %s for %s, but could not append it to TODO.md.\n' \
				"$issue_url" "$repository" >&2
			exit 1
		fi
		printf '%s\n' "$row" >> "$todo_file"
		todo_body="$(cat "$todo_file")"
		printf 'Created %s and added %s to TODO.md.\n' "$issue_url" "$repository"
	done
fi
