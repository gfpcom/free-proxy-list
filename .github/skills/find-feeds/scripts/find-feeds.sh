#!/usr/bin/env bash
set -euo pipefail

limit="${FIND_FEEDS_LIMIT:-50}"
parallelism="${FIND_FEEDS_JOBS:-8}"
http_timeout="${FIND_FEEDS_HTTP_TIMEOUT:-12}"
dry_run=false
candidates_file="${FIND_FEEDS_CANDIDATES_FILE:-}"
candidates_only=false
create_pending_issues=false
defer_issues="${FIND_FEEDS_DEFER_ISSUES:-false}"

while (( $# > 0 )); do
	case "$1" in
		--dry-run) dry_run=true ;;
		--candidates-only) candidates_only=true ;;
		--create-pending-issues) create_pending_issues=true ;;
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
if [[ "$defer_issues" != true && "$defer_issues" != false ]]; then
	printf 'FIND_FEEDS_DEFER_ISSUES must be true or false.\n' >&2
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
if [[ "$candidates_only" == true && -z "$candidates_file" ]]; then
	printf '%s\n' '--candidates-only requires --candidates-file or FIND_FEEDS_CANDIDATES_FILE.' >&2
	exit 2
fi
if [[ "$create_pending_issues" == true && ( "$candidates_only" == true || -n "$candidates_file" ) ]]; then
	printf '%s\n' '--create-pending-issues cannot be combined with candidate-file options.' >&2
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
script_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
source "$script_dir/../../feed-candidates-db.sh"
run_gh() {
	"$timeout_bin" --kill-after=2s "${http_timeout}s" gh "$@"
}

run_gh auth status >/dev/null

repo_slug="${FIND_FEEDS_ISSUE_REPOSITORY:-$(run_gh repo view --json nameWithOwner --jq .nameWithOwner)}"
source_dir="${FIND_FEEDS_SOURCE_DIR:-$(git rev-parse --show-toplevel)/sources}"
todo_file="$(git rev-parse --show-toplevel)/proxy-feed-candidates.json"
if [[ ! -d "$source_dir" ]]; then
	printf 'Source registry directory does not exist: %s\n' "$source_dir" >&2
	exit 1
fi
todo_data="$(feed_candidates_db_read "$todo_file")" || exit 1

category_label() {
	case "$1" in
		proxy-list) printf 'feed-review/proxy-list\n' ;;
		subscription) printf 'feed-review/subscription\n' ;;
		mtproto) printf 'feed-review/mtproto\n' ;;
		structured-json) printf 'feed-review/structured-json\n' ;;
		triage) printf 'feed-review/triage\n' ;;
		*)
			printf 'Unknown feed category: %s\n' "$1" >&2
			return 1
			;;
	esac
}

category_title() {
	case "$1" in
		proxy-list) printf 'HTTP/SOCKS proxy list' ;;
		subscription) printf 'Proxy subscription/config' ;;
		mtproto) printf 'Telegram MTProto proxy' ;;
		structured-json) printf 'Structured JSON/config feed' ;;
		triage) printf 'Feed candidate triage' ;;
		*)
			printf 'Unknown feed category: %s\n' "$1" >&2
			return 1
			;;
	esac
}

classify_candidate() {
	local text="${1,,} ${2,,}"
	if [[ "$text" =~ (mtproto|telegram) ]]; then
		printf 'mtproto\n'
	elif [[ "$text" =~ (benchmark|ablation|sensitivity|disclosure|server-page|example|news/feed|grep-results|openai|ebay|routre|matrixhunt|firewall) ]]; then
		printf 'triage\n'
	elif [[ "$text" =~ (vmess|vless|v2ray|clash|mihomo|singbox|sing-box|hysteria|subscription|free-sub|proxy-sub|vpn-node|nodes_|(^|[-_/])sub([._/-]|[[:space:]]|$)) ]]; then
		printf 'subscription\n'
	elif [[ "$text" =~ (http|socks|proxy-list|proxies?\.txt|proxy-pool|proxy\.txt) ]]; then
		printf 'proxy-list\n'
	elif [[ "$text" =~ \.(json|yaml|yml)([^[:alnum:]_]|$) ]]; then
		printf 'structured-json\n'
	elif [[ "$text" =~ (proxy|proxies) ]]; then
		printf 'proxy-list\n'
	else
		printf 'triage\n'
	fi
}

declare -A known_labels=()
labels_loaded=false
ensure_category_label() {
	local category="$1"
	local label color description label_json
	label="$(category_label "$category")"
	if [[ "$labels_loaded" != true ]]; then
		label_json="$(run_gh label list --repo "$repo_slug" --limit 1000 --json name)"
		while IFS= read -r known_label; do
			known_labels["$known_label"]=1
		done < <(jq -r '.[].name' <<< "$label_json")
		labels_loaded=true
	fi
	[[ -n "${known_labels[$label]:-}" ]] && return 0
	case "$category" in
		proxy-list) color=1d76db; description='HTTP/SOCKS proxy-list candidates' ;;
		subscription) color=5319e7; description='Proxy subscription and client-config candidates' ;;
		mtproto) color=7057ff; description='Telegram MTProto proxy candidates' ;;
		structured-json) color=d876e3; description='Structured JSON/config candidates requiring format review' ;;
		triage) color=fbca04; description='Candidates whose feed type or relevance needs triage' ;;
	esac
	run_gh label create "$label" --repo "$repo_slug" --color "$color" --description "$description" >/dev/null
	known_labels["$label"]=1
}

save_todo_data() {
	feed_candidates_db_write "$todo_file" "$1"
}

create_pending_issue() {
	local records="$1"
	local issue_catalog="$2"
	local record_count category label title marker issue_url issue_number issue_body candidate_rows candidate_urls
	record_count="$(jq 'length' <<< "$records")"
	(( record_count > 0 )) || return 0
	category="$(jq -r '.[0].category // "triage"' <<< "$records")"
	label="$(category_label "$category")"
	if (( record_count == 1)); then
		title="[$(category_title "$category")] Review feed candidate: $(jq -r '.[0].repository // .[0].url' <<< "$records")"
	else
		title="[$(category_title "$category")] Review feed candidate batch (${record_count} candidates)"
	fi
	marker="<!-- feed-candidate-batch:${category}:$(jq -r '.[0].repository // .[0].url' <<< "$records" | tr '[:upper:]' '[:lower:]') -->"

	if [[ "$dry_run" == true ]]; then
		printf 'Would create [%s] %s\n' "$label" "$title"
		return 0
	fi

	ensure_category_label "$category"
	issue_url="$(jq -r --arg marker "$marker" '[.[] | select((.body // "") | contains($marker))][0].url // empty' <<< "$issue_catalog")"
	if [[ -z "$issue_url" && "$record_count" == 1 ]]; then
		local legacy_marker
		legacy_marker="<!-- feed-candidate:$(jq -r '.[0].repository // .[0].url' <<< "$records" | tr '[:upper:]' '[:lower:]') -->"
		issue_url="$(jq -r --arg marker "$legacy_marker" '[.[] | select((.body // "") | contains($marker))][0].url // empty' <<< "$issue_catalog")"
	fi
	if [[ -z "$issue_url" ]]; then
		candidate_rows="$(jq -r '.[] |
			"| " + (.repository // .url) +
			" | " + (.last_pushed_utc // "N/A") +
			" | " + (((.candidate_paths // []) | join("<br>")) // "N/A") +
			" | " + (.url // "") + " |"
		' <<< "$records")"
		issue_body="$(printf '## Feed candidates\n\n| Repository | Last pushed (UTC) | Candidate data path(s) | URL |\n|---|---|---|---|\n%s\n\nThis batch is based on the recorded repository/path metadata and is provisional. The feed content, reachability, uniqueness, and parser support have not yet been validated.\n\n- [ ] Verify each candidate is a reachable proxy feed\n- [ ] Inspect and classify each content/protocol\n- [ ] Check for duplicate coverage between candidates\n- [ ] Confirm parser/transformer support before import\n\n%s\n' \
			"$candidate_rows" "$marker")"
		if ! issue_url="$(run_gh issue create --repo "$repo_slug" --title "$title" --body "$issue_body" --label "$label")"; then
			printf 'Failed to create a tracking issue for %d candidates.\n' "$record_count" >&2
			return 1
		fi
	fi
	issue_number="${issue_url##*/}"
	candidate_urls="$(jq -c '[.[].url]' <<< "$records")"
	todo_data="$(jq --argjson candidate_urls "$candidate_urls" --arg issue_url "$issue_url" --argjson issue_number "$issue_number" '
		.candidates |= map(
			if ((.url as $url | $candidate_urls | index($url)) != null) and .status == "pending" then
				.tracking_issue = {number: $issue_number, url: $issue_url}
			else .
			end
		)
	' <<< "$todo_data")"
	if ! save_todo_data "$todo_data"; then
		printf 'Tracking issue %s exists, but TODO database could not be updated for its candidate batch.\n' \
			"$issue_url" >&2
		return 1
	fi
	printf 'Tracked %d candidate(s) with %s.\n' "$record_count" "$issue_url"
}

if [[ "$create_pending_issues" == true ]]; then
	mapfile -t pending_records < <(jq -c '.candidates[] | select(.status == "pending" and .tracking_issue == null)' <<< "$todo_data")
	if (( ${#pending_records[@]} == 0 )); then
		printf 'No pending candidates without tracking issues in proxy-feed-candidates.json.\n'
		exit 0
	fi
	declare -A pending_categories=()
	for record in "${pending_records[@]}"; do
		category="$(jq -r '.category // "triage"' <<< "$record")"
		pending_categories["$category"]="${pending_categories[$category]:-}"$'\n'"$record"
	done
	if [[ "$dry_run" == true ]]; then
		issue_catalog='[]'
	else
		issue_catalog="$(run_gh issue list --repo "$repo_slug" --state all --limit 1000 --json number,title,body,url)"
	fi
	for category in "${!pending_categories[@]}"; do
		mapfile -t category_records <<< "${pending_categories[$category]}"
		category_records=("${category_records[@]:1}")
		for ((batch_start=0; batch_start<${#category_records[@]}; batch_start+=10)); do
			batch_records="$(printf '%s\n' "${category_records[@]:batch_start:10}" | jq -sc '.')"
			create_pending_issue "$batch_records" "$issue_catalog"
		done
	done
	exit 0
fi

window_end="$(date -u +%F)"
if date -u -v-29d +%F >/dev/null 2>&1; then
	window_start="$(date -u -v-29d +%F)"
else
	window_start="$(date -u -d "$window_end -29 days" +%F)"
fi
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
done < <(jq -r '.candidates[] | .repository // empty | ascii_downcase' <<< "$todo_data")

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

	jq -cn --arg repository "$repository" --arg pushed_date "$pushed_date" --arg paths "$paths" '{
		repository: $repository,
		last_pushed_utc: $pushed_date,
		candidate_paths: ($paths | split(", "))
	}'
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
			while IFS= read -r row; do
				[[ -z "$row" ]] && continue
				repository="$(jq -r '.repository' <<< "$row")"
				pushed_date="$(jq -r '.last_pushed_utc' <<< "$row")"
				paths="$(jq -r '.candidate_paths | join(", ")' <<< "$row")"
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
	printf 'Found no eligible candidates for %s through %s; proxy-feed-candidates.json was not updated.\n' \
		"$window_start" "$window_end" >&2
	exit 1
fi

declare -A latest_repositories=()
todo_data="$(feed_candidates_db_read "$todo_file")" || exit 1
while IFS= read -r repository; do
	[[ -n "$repository" ]] && latest_repositories["$repository"]=1
done < <(jq -r '.candidates[] | .repository // empty | ascii_downcase' <<< "$todo_data")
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
	printf 'No new candidates remain after refreshing proxy-feed-candidates.json; nothing was updated.\n' >&2
	exit 1
fi

if [[ "$dry_run" == true ]]; then
	declare -A dry_batches=()
	for index in "${!rows[@]}"; do
		category="$(classify_candidate "${repositories[$index]}" "${candidate_paths[$index]}")"
		candidate_record="$(jq -cn \
			--arg repository "${repositories[$index]}" \
			--arg pushed_date "${pushed_dates[$index]}" \
			--arg paths "${candidate_paths[$index]}" \
			--arg category "$category" \
			'{repository:$repository, url:("https://github.com/" + $repository), last_pushed_utc:$pushed_date, candidate_paths:($paths | split(", ")), status:"pending", category:$category, tracking_issue:null, source_issue:null}')"
		dry_batches["$category"]="${dry_batches[$category]:-}"$'\n'"$candidate_record"
	done
	for category in "${!dry_batches[@]}"; do
		mapfile -t category_records <<< "${dry_batches[$category]}"
		category_records=("${category_records[@]:1}")
		for ((batch_start=0; batch_start<${#category_records[@]}; batch_start+=10)); do
			batch_records="$(printf '%s\n' "${category_records[@]:batch_start:10}" | jq -sc '.')"
			create_pending_issue "$batch_records" '[]'
			printf '%s\n' "$batch_records" | jq -c '.[]'
		done
	done
else
	if [[ "$defer_issues" == true ]]; then
		printf 'Recorded %d candidate(s); tracking issue creation deferred.\n' "${#rows[@]}"
		exit 0
	fi
	issue_catalog="$(run_gh issue list --repo "$repo_slug" --state all --limit 1000 --json number,title,body,url)"
	declare -A discovered_batches=()
	for index in "${!rows[@]}"; do
		repository="${repositories[$index]}"
		category="$(classify_candidate "$repository" "${candidate_paths[$index]}")"
		candidate_record="$(jq -cn \
			--arg repository "$repository" \
			--arg pushed_date "${pushed_dates[$index]}" \
			--arg paths "${candidate_paths[$index]}" \
			--arg category "$category" \
			'{
				repository:$repository,
				url:("https://github.com/" + $repository),
				last_pushed_utc:$pushed_date,
				candidate_paths:($paths | split(", ")),
				status:"pending",
				category:$category,
				decision:"Candidate discovered; verify reachability, content format, duplicates, and parser/transformer support before import.",
				tracking_issue:null,
				source_issue:null
			}')"
		todo_data="$(jq --argjson candidate "$candidate_record" '.candidates += [$candidate]' <<< "$todo_data")"
		if ! save_todo_data "$todo_data"; then
			printf 'Could not add %s to the TODO database; refusing to create its issue.\n' "$repository" >&2
			exit 1
		fi
		discovered_batches["$category"]="${discovered_batches[$category]:-}"$'\n'"$candidate_record"
	done
	for category in "${!discovered_batches[@]}"; do
		mapfile -t category_records <<< "${discovered_batches[$category]}"
		category_records=("${category_records[@]:1}")
		for ((batch_start=0; batch_start<${#category_records[@]}; batch_start+=10)); do
			batch_records="$(printf '%s\n' "${category_records[@]:batch_start:10}" | jq -sc '.')"
			if ! create_pending_issue "$batch_records" "$issue_catalog"; then
				exit 1
			fi
		done
	done
fi
