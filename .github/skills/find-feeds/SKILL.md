---
name: find-feeds
description: "Discover proxy-feed candidates, record them in proxy-feed-candidates.json, and create categorized tracking issues."
user-invocable: true
---

# Find Feeds

Discover candidate repositories for this project's `sources/` lists and register new candidates in the TODO database with a dedicated tracking issue. Use two complementary discovery lanes: the reusable scripted search for known feed patterns, and AI-led heuristic mining for useful sources the script's query list does not anticipate. Do not treat the script's query list as the boundary of discovery.

## Procedure

1. Establish the most recent 30 UTC calendar days, including today and the preceding 29 days. Read the source registry from `FIND_FEEDS_SOURCE_DIR` when set; otherwise read the current checkout's `sources/` files. Also read the structured records in `proxy-feed-candidates.json`. Deduplicate repository identities case-insensitively against both. Issue #21 is migration history only; do not query or update it during discovery.
2. **AI heuristic lane — unanticipated patterns.** Inspect the script's query list, then independently explore GitHub beyond those fixed queries; do not just repeat its searches. Use repository and code search with broad, changing terms, inspect descriptions/topics/READMEs and recent commit context, follow links to upstream publishers and aggregators, and search code or filenames for feed artifacts. Pivot searches from each useful hit: distinctive filenames, protocol labels, subscription URL patterns, config keys, and publishers mentioned in documentation. Look for less obvious naming, formats, protocols, language variants, and publishing styles, such as sing-box, Hysteria/Hy2, TUIC, WireGuard, subscription converters/providers, generated daily lists, raw endpoints, and protocol-neutral node collections. Treat each search result as a lead, not proof. Save discovered GitHub repository identities (one `owner/repo` or GitHub repository URL per line) to a temporary candidate file; do not add that file to the repository.
3. **Scripted lane — known patterns and shared validation.** Run the reusable search script with the AI-discovered candidate file. It checks those candidates first, then searches for known proxy-list, protocol, subscription, feed, pool, and aggregator patterns to fill any remaining room under the shared candidate limit. Use `--candidates-only` only when running the AI lane on its own. The script is the common final gate for both lanes: exclude forks, archived repositories, entries already in `sources/` or `proxy-feed-candidates.json`, stale pushes, inaccessible repositories, and trees without likely data files (`txt`, `yaml`, `yml`, or `json`) whose paths suggest proxy, node, subscription, protocol, or aggregated config data. Exclude workflow, docs, fixture, and dependency metadata files.
5. Confirm each retained repository's latest push is within the date window. Gather the repository, last-push date, and up to three candidate data paths.
6. By default, register at most 50 total new candidates from both lanes in `proxy-feed-candidates.json` and create categorized tracking issues containing batches of up to 10 candidates. When `FIND_FEEDS_DEFER_ISSUES=true`, record the candidates but leave issue creation to a later authorized `--create-pending-issues` step. This is a plain JSON database, not an instruction file. Each candidate record contains `repository`, `url`, `last_pushed_utc`, `candidate_paths`, `status`, `category`, `decision`, `tracking_issue`, and `source_issue`. New records use `status: "pending"`, one of `proxy-list`, `subscription`, `mtproto`, `structured-json`, or `triage` as `category`, and `source_issue: null`; after issue creation, store the shared issue number and URL in `tracking_issue` for every candidate in that batch. Issue-linked imports may add `imported_paths`, `duplicate_paths`, `imported_sources`, and import/review timestamps. `add-feeds.sh` marks partial imports as `partial` and removes complete candidate records in the PR that contains the source and database changes. Issue #21 is not updated and is not consulted by the script. `sources/` remains the registry of accepted feeds; do not add unvalidated candidates there. Categorized batches are handoffs for reachability, content-format, duplicate, and parser/transformer validation.
   The script owns database serialization and writes. Do not edit the JSON by adding prose or changing the schema. Use `--create-pending-issues` to create missing issues for existing pending records; it skips records that already have `tracking_issue`. Issues should include repository, push date, candidate paths, category label, and validation checklist.
7. If no new eligible candidates are found, do not change `proxy-feed-candidates.json` or create issues; report that none were found and the blocker. If GitHub search or repository inspection is unavailable, report the specific blocker rather than implying the search was exhaustive.

## Run

Use [the discovery script](./scripts/find-feeds.sh) for the planned search:

```bash
bash .github/skills/find-feeds/scripts/find-feeds.sh
```

For a full discovery run, save repositories found during AI-led exploration to a temporary file, then validate those first and let the planned search fill any remaining slots. New results are appended to the candidate database and grouped by category into tracking issues of up to 10 candidates:

```bash
bash .github/skills/find-feeds/scripts/find-feeds.sh \
  --candidates-file /path/to/ai-feed-candidates.txt
```

Candidate files accept one GitHub `owner/repo` identity or `https://github.com/owner/repo` URL per line; blank lines and lines beginning with `#` are ignored. To process only AI-discovered candidates:

```bash
bash .github/skills/find-feeds/scripts/find-feeds.sh \
  --candidates-file /path/to/ai-feed-candidates.txt \
  --candidates-only
```

Requirements: authenticated `gh`, `jq`, GNU-compatible `timeout` (or `gtimeout` on macOS), and a checkout of this repository. `FIND_FEEDS_LIMIT` sets a total limit from 1 to 50; `FIND_FEEDS_CANDIDATES_FILE` supplies a candidate file without the CLI option; `FIND_FEEDS_SOURCE_DIR` overrides the `sources/` directory used for duplicate checks; `FIND_FEEDS_ISSUE_REPOSITORY` overrides the repository where tracking issues and category labels are managed; `FIND_FEEDS_DEFER_ISSUES=true` records candidates without creating issues so an authorized follow-up step can create them; `FIND_FEEDS_JOBS` controls validation parallelism (1–16, default 8); and `FIND_FEEDS_HTTP_TIMEOUT` sets the per-request timeout in seconds (1–120, default 12). Both numeric settings accept leading zeroes and are interpreted as decimal. The configured timeout applies to every GitHub CLI request, including authentication, repository lookups, searches, label lookups/creation, and issue creation. The script prints search and validation progress to stderr, bounds concurrent GitHub requests, validates each search batch as it completes, stops searching once the requested limit is reached, and skips individual requests that fail or time out with a warning. Pass `--dry-run` to preview categorized records and tracking issues without changing the database or GitHub. Run `bash .github/skills/find-feeds/scripts/find-feeds.sh --create-pending-issues` to backfill missing issue references from pending records. Running the script without a candidate file performs only the planned search; a full discovery run also requires the independent AI-led GitHub exploration described above.

Treat results as leads, not validated proxy endpoints. Report the search cutoff in the completion summary. Candidate paths are stored in the JSON record; clearly state that feeds still need reachability, format, duplication, and parser/transformer checks.
