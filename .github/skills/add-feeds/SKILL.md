---
name: add-feeds
description: "Validate and add proxy-feed candidates from a candidate issue or supplied list to the correct sources/*.txt files. Use when asked to add, import, or merge proxy feeds into this repository; for discovering new repositories, use find-feeds instead."
user-invocable: true
---

# Add Feeds

Validate candidate proxy feeds against this repository's source format and parser support, then add suitable endpoints to `sources/`.

## When to Use

- The user asks to add or import feeds from a feed-candidate issue.
- The user supplies proxy-feed repositories or direct feed URLs to integrate.
- The user asks to remove successfully imported repositories from the tracking issue.

Use `find-feeds` when the task is to discover new candidate repositories rather than integrate known candidates.

## Procedure

1. Check the current branch and `git status`. Start the work on a dedicated development branch based on the latest `origin/main` (for example, `git fetch origin main` followed by `git switch -c add-feeds/<short-topic> origin/main`). Do not work directly on `main`. If the worktree has existing changes, preserve them and isolate them from the new branch without discarding or accidentally committing them; if that cannot be done safely, stop and resolve the dirty worktree before proceeding.
2. Read the current `sources/*.txt` files before editing. Read `CONTRIBUTING.md` and inspect the relevant loader, parser, transformer, and nearby tests. Check registered parsers and parser factories (including their configurable options) against the feed format before calling it unsupported; existing format support may not be obvious from the file extension or an earlier issue status. Preserve existing and uncommitted user changes.
3. Read the requested candidate issue and its matching record in `proxy-feed-candidates.json`, or the user's supplied candidate list. For issue-driven imports, pass the issue reference (for example `#136`) to `add-feeds.sh` and bind each manifest row to a listed candidate path when the record has multiple paths. Identify candidate repositories and their likely feed paths. Deduplicate by repository and by exact source URL against the current source files; do not assume that every candidate in the issue is supported.
4. Verify each candidate endpoint directly. Prefer raw feed URLs over repository pages. Check the HTTP response, inspect a bounded sample of the body, and confirm that it contains actual proxy data rather than HTML, an empty file, documentation, or a dead link. Treat repository activity and candidate paths as leads, not proof that a feed works.
5. Match the feed's content to the current implementation and verify the exact configured parser/transformer against its implementation and tests. Reuse existing options or parser factories where suitable; do not mark a format unsupported based only on superficial format naming.
   - Standard proxy URIs can use the default parser. If a feed mixes protocols, place it in `sources/auto.txt` only when each line carries a URI scheme that the parser can infer.
   - Bare `IP:PORT` lines without a declared protocol are registered as both HTTP and HTTPS candidates: add the identical feed URL to `sources/http.txt` and `sources/https.txt`, using `,,ColonURL` in both files. Do not infer a single protocol or place these lines in `sources/auto.txt`.
   - Space-separated host and port lines require `,,SpaceURL`.
   - Base64 content requires `,base64`; inspect the decoded output to ensure it is a supported proxy feed.
   - Clash YAML may use `,clash` only if the current transformer handles that document shape. Confirm behavior in code or tests instead of assuming support from the extension alone.
   - Use other transformers or parsers only when they are registered and their behavior matches the source. Skip unsupported formats unless the user also requested implementation support.
6. Add only reachable, non-empty feeds with a supported parser/transformer. Do not add mixed-scheme URI feeds to a protocol-specific file. For bare `IP:PORT` feeds, follow the HTTP-plus-HTTPS mapping in step 5. Keep the change to new source lines and preserve file conventions.
7. Put reviewed source entries in a TSV manifest with `protocol<TAB>source-entry` columns. For issue-driven imports with multiple candidate paths, add a third `candidate-path` column. Use the [add-feeds script](./scripts/add-feeds.sh) to check duplicates, fetch and preview feeds, and smoke-check transformer/parser format. The script is a preflight, not a substitute for inspecting the sample or confirming parser compatibility.
8. For a candidate issue, run the script with the issue ID and manifest without `--apply` first. Quote `#id` to prevent the shell interpreting it as a comment. Review each sample and the planned source entry. Only after the formats and destinations are confirmed, pass `--apply` to append the validated entries and update the matching candidate record. When a candidate is completely imported or fully duplicated, remove its completed record from `proxy-feed-candidates.json` so the completion is submitted with the PR and merged together with the source changes. Imports covering only some recorded paths become `partial` and retain the remaining paths. A failed row prevents the script from writing any entries or updating the candidate record. Duplicate URLs are checked per protocol file, so the same URL may be added once to each of `http.txt` and `https.txt`, while duplicates within either file are reported and skipped.
9. Run the narrowest relevant parser/transformer tests, then `go test ./...` when available. Run `git diff --check` and inspect the final diff to verify destinations, flags, duplicates, and that unrelated changes remain untouched.
10. After validated source entries are committed and submitted in a PR, GitHub closes the tracking issue through the PR's `Closes: #<issue-id>` marker when the PR merges. Do not add merge/pending-state checks to this workflow. Completed candidate records must be removed from `proxy-feed-candidates.json` in the same submitted PR. For a partial import, keep the record and issue, retain only not-yet-imported paths in `candidate_paths`, preserve `imported_paths`/`imported_sources`, and record which paths are included in the submitted PR and which still need review. Leave records not imported in their existing state with a specific decision. Issue #21 is migration history only; do not edit it for routine imports. If the user explicitly requests legacy issue #21 cleanup, preserve its table structure and unrelated content.
11. Review the staged diff and stage only the intended files; never use `git add -A` or include unrelated user changes. Commit the feed changes on the development branch. **Submitting a pull request targeting `main` is required for every feed-import task:** push the branch and open the PR after validation without waiting for a separate request. Only omit the PR if the user explicitly asks not to submit one or asks to keep the changes local. The PR description must list the added repositories, destination files and parser/transformer settings, checks run, skipped candidates and reasons, and confirm which candidate records/issues were completed or retained. For issue-linked imports whose candidate paths are complete, remove the completed candidate records and include `Closes: #<issue-id>` in the PR description. If the status is `partial`, do not include a closing marker: retain the remaining candidate paths and complete the issue in a later PR. The `add-feeds.sh` script removes complete candidate records and prints a closing-marker hint for complete imports. For batch tracking issues, validate and update only the records explicitly mapped by the manifest's candidate paths. If branch pushing or PR creation is unavailable, report the blocker and do not claim it succeeded.
12. Report the development branch and PR link, added repositories and source configuration, checks performed, skipped candidates and reasons, and whether candidate database/issue cleanup succeeded.

## Manifest and Run

Use one tab between the protocol filename stem and the complete source entry. An optional third tab-separated column identifies a candidate path for issue-linked imports. Blank lines and lines beginning with `#` are ignored.

```text
auto	https://raw.githubusercontent.com/example/nodes/main/sub.txt,base64
http	https://raw.githubusercontent.com/example/proxies/main/http.txt,,ColonURL
http	https://raw.githubusercontent.com/example/repo/main/proxies.txt,,ColonURL	proxies.txt
```

By default, the script only checks and previews entries. It requires `curl`, `base64`, and `jq`; issue-linked imports also require authenticated `gh`. Requests are limited to 30 MiB by default; `ADD_FEEDS_TIMEOUT` and `ADD_FEEDS_MAX_BYTES` can adjust the request limits.

```bash
bash .github/skills/add-feeds/scripts/add-feeds.sh candidates.tsv
bash .github/skills/add-feeds/scripts/add-feeds.sh --apply candidates.tsv
bash .github/skills/add-feeds/scripts/add-feeds.sh --issue '#136' candidates.tsv
bash .github/skills/add-feeds/scripts/add-feeds.sh --apply --issue '#136' candidates.tsv
```

## Guardrails

- A URL returning HTTP 200 is not sufficient: validate the response body and sample format.
- Do not claim proxy reachability or quality based only on successful feed retrieval; this workflow validates feed availability and parse compatibility.
- Avoid adding alternate endpoints that duplicate existing source URLs or source repositories without a distinct useful feed.
- Do not edit parser or transformer code just to accommodate a candidate unless the user asked for that broader change.
- Do not discard, overwrite, or include unrelated worktree changes in the development branch or PR.
- Candidate issues remain open until their PR is submitted; add `Closes: #<issue-id>` to a complete import's PR. Fully imported candidate records are removed from `proxy-feed-candidates.json` in that PR so they merge together with the source changes. Never close issue #21 as part of routine candidate cleanup.
- Never leave a reviewed-but-unimported candidate looking pending: record a specific outcome and reason in its database decision and tracking issue.
- Do not leave stale `Unsupported`/`Deferred` statuses when an already-registered parser, configurable parser factory, or transformer supports the feed. Once a complete import is submitted in a PR, remove it from `proxy-feed-candidates.json` in the same PR; for partial imports, keep a specific status that distinguishes submitted feeds from remaining candidates.
- When an untyped `IP:PORT` feed is selected, register it in both HTTP and HTTPS sources with `ColonURL`; never describe the missing scheme alone as a reason to skip it.