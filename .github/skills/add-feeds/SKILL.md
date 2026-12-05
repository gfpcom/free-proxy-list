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

## Invocation

For an issue-driven import, invoke this skill as `/add-feeds <issue-id>` (for example, `/add-feeds 179`). The skill handles issue lookup, manifest creation, validation, and applying suitable entries by default. Do not require `--apply` or `--issue` in the user's command. Use a dry run internally before applying; `--dry-run` is an explicit script option for preview-only runs.

## Procedure

1. Check the current branch and `git status`. Start the work on a dedicated development branch based on the latest `origin/main` (for example, `git fetch origin main` followed by `git switch -c add-feeds/<short-topic> origin/main`). Do not work directly on `main`. If the worktree has existing changes, preserve them and isolate them from the new branch without discarding or accidentally committing them; if that cannot be done safely, stop and resolve the dirty worktree before proceeding.
2. Read the current `sources/*.txt` files before editing. Read `CONTRIBUTING.md` and inspect the relevant loader, parser, transformer, and nearby tests. Check registered parsers and parser factories (including their configurable options) against the feed format before calling it unsupported; existing format support may not be obvious from the file extension or an earlier issue status. Preserve existing and uncommitted user changes.
3. Read the requested candidate issue and its matching record in `proxy-feed-candidates.json`, or the user's supplied candidate list. For issue-driven imports, pass the issue ID as a positional argument to `add-feeds.sh` (for example, `179`) and bind each manifest row to a listed candidate path when the record has multiple paths. Identify candidate repositories and their likely feed paths. For source duplication, compare exact feed URL strings only, within the matching protocol file. Do not deduplicate by repository identity, downloaded feed contents, or proxy server IP:PORT records; the same URL may validly appear in different protocol files when protocol mapping requires it. Do not assume that every candidate in the issue is supported.
4. Verify each candidate endpoint directly. Prefer raw feed URLs over repository pages. Check the HTTP response, inspect a bounded sample of the body, and confirm that it contains actual proxy data rather than HTML, an empty file, documentation, or a dead link. Treat repository activity and candidate paths as leads, not proof that a feed works.
5. Match the feed's content to the current implementation and verify the exact configured parser/transformer against its implementation and tests. Reuse existing options or parser factories where suitable; do not mark a format unsupported based only on superficial format naming.
   - Standard proxy URIs can use the default parser. If a feed mixes protocols, place it in `sources/auto.txt` only when each line carries a URI scheme that the parser can infer.
   - Bare `IP:PORT` lines without a declared protocol are registered as both HTTP and HTTPS candidates: add the identical feed URL to `sources/http.txt` and `sources/https.txt`, using `,,ColonURL` in both files. Do not infer a single protocol or place these lines in `sources/auto.txt`.
   - Space-separated host and port lines require `,,SpaceURL`.
   - Base64 content requires `,base64`; inspect the decoded output to ensure it is a supported proxy feed.
   - Clash YAML may use `,clash` only if the current transformer handles that document shape. Confirm behavior in code or tests instead of assuming support from the extension alone.
   - Use other transformers or parsers only when they are registered and their behavior matches the source. **Required unsupported-format branch:** when a reachable candidate path contains useful proxy records but no registered parser/transformer can handle its format, create a separate development issue for format support immediately, without waiting for user confirmation. Do this before finalizing the candidate outcome, even if another path from the same repository is supported and will be imported. In the issue, include the feed URL, candidate repository/path, detected format, missing parser/transformer behavior, a bounded sample, and proposed implementation scope. In `proxy-feed-candidates.json`, state that this path is unsupported and link the new issue number in the record's `decision`; also link the issue from the candidate tracking issue. Keep a record-level status such as `partial` when other paths were imported. This support issue is required tracking, not a promise to import that path later. Do not implement the parser/transformer in the feed-import PR unless the user separately requests implementation support.
6. Add only reachable, non-empty feeds with a supported parser/transformer. Do not add mixed-scheme URI feeds to a protocol-specific file. For bare `IP:PORT` feeds, follow the HTTP-plus-HTTPS mapping in step 5. Keep the change to new source lines and preserve file conventions.
7. Put reviewed source entries in a TSV manifest with `protocol<TAB>source-entry` columns. For issue-driven imports with multiple candidate paths, add a third `candidate-path` column. Use the [add-feeds script](./scripts/add-feeds.sh) to check exact feed URL duplicates per protocol, fetch and preview feeds, and smoke-check transformer/parser format. The duplicate check does not inspect proxy server records or compare downloaded feed contents. The script is a preflight, not a substitute for inspecting the sample or confirming parser compatibility.
8. For a candidate issue, first run the script as a dry run with the issue ID and manifest, for example `add-feeds.sh --dry-run 179 candidates.tsv`. Inspect the samples and planned source entries. After confirming formats and destinations, run `add-feeds.sh 179 candidates.tsv`; applying is the default, so do not pass `--apply` or `--issue`. Import every reachable, supported, non-duplicate feed that is useful, but do not require every candidate path to be imported. Record a specific reason for each path not included. **For a useful reachable feed skipped because its format is unsupported, complete the separate format-support issue and link it as required in step 5; “do not pursue this path in the feed-import PR” does not mean “skip creating the support issue.”** Other remaining paths are intentionally not pursued later. When all paths are imported or their URLs are already registered, remove the completed record from `proxy-feed-candidates.json`. Partial imports retain the record and path history. The script may set a record-level status such as `partial`; it does not replace the required path-level outcome or support-issue link. A failed row prevents the script from writing any entries or updating the candidate record. Duplicate URLs are matched as exact URL strings, separately per protocol file and within manifest rows for that protocol. Thus, the same URL may be added once to each of `http.txt` and `https.txt`, while duplicates within either file are reported and skipped; proxy IP:PORT records and feed contents are not compared.
9. Run the narrowest relevant parser/transformer tests, then `go test ./...` when available. Run `git diff --check` and inspect the final diff to verify destinations, flags, duplicates, and that unrelated changes remain untouched.
10. After the candidate issue's reviewed scope has a final outcome, submit a PR and close the tracking issue through its `Closes: #<issue-id>` marker when the PR merges, including for partial imports. Do not add merge/pending-state checks to this workflow. Remove completed candidate records from `proxy-feed-candidates.json` in the same submitted PR. For a partial import, retain the record and path history, preserve `imported_paths`/`imported_sources`, and state which paths are included and which are not imported, with a specific reason. Do not plan a follow-up **feed-import PR** for remaining paths. A separate parser/transformer development issue required by step 5 is not a follow-up feed-import PR and must still be created and linked. Issue #21 is migration history only; do not edit it for routine imports. If the user explicitly requests legacy issue #21 cleanup, preserve its table structure and unrelated content.
11. Review the staged diff and stage only the intended files; never use `git add -A` or include unrelated user changes. Commit the feed changes on the development branch. **Submitting a pull request targeting `main` is required for every feed-import task:** push the branch and open the PR after validation without waiting for a separate request. Only omit the PR if the user explicitly asks not to submit one or asks to keep the changes local. The PR description must list the added repositories, destination files and parser/transformer settings, checks run, skipped candidates and reasons, and confirm which candidate records/issues were completed or retained. For every unsupported useful feed, also link the separate format-support issue and state that implementation is outside this PR. For issue-linked imports, including partial imports, end the PR body with the standalone line `Closes: #<issue-id>` and put nothing after it. For complete imports, remove completed candidate records; for partial imports, retain the record and document the paths intentionally not pursued. The `add-feeds.sh` script prints the required final-line marker for issue-linked imports. For batch tracking issues, validate and update only the records explicitly mapped by the manifest's candidate paths. If branch pushing or PR creation is unavailable, report the blocker and do not claim it succeeded.
12. Report the development branch and PR link, added repositories and source configuration, checks performed, skipped candidates and reasons, and whether candidate database/issue cleanup succeeded.

## Manifest and Run

Use one tab between the protocol filename stem and the complete source entry. An optional third tab-separated column identifies a candidate path for issue-linked imports. Blank lines and lines beginning with `#` are ignored. Applying is the script default; use `--dry-run` only for preview.

```text
auto	https://raw.githubusercontent.com/example/nodes/main/sub.txt,base64
http	https://raw.githubusercontent.com/example/proxies/main/http.txt,,ColonURL
http	https://raw.githubusercontent.com/example/repo/main/proxies.txt,,ColonURL	proxies.txt
```

The script applies validated entries by default. It requires `curl`, `base64`, and `jq`; issue-linked imports also require authenticated `gh`. `ADD_FEEDS_TIMEOUT` adjusts the request timeout. There is no feed-size limit.

```bash
bash .github/skills/add-feeds/scripts/add-feeds.sh candidates.tsv
bash .github/skills/add-feeds/scripts/add-feeds.sh 136 candidates.tsv
bash .github/skills/add-feeds/scripts/add-feeds.sh --dry-run 136 candidates.tsv
```

## Guardrails

- A URL returning HTTP 200 is not sufficient: validate the response body and sample format.
- Do not claim proxy reachability or quality based only on successful feed retrieval; this workflow validates feed availability and parse compatibility.
- Duplicate detection is based only on an exact feed URL match in the target protocol file (and among manifest rows for that protocol). It does not compare repository identity, downloaded feed contents, or proxy server IP:PORT records.
- Do not edit parser or transformer code just to accommodate a candidate unless the user asked for that broader change.
- When a useful, reachable candidate feed requires genuinely unsupported parser or transformer behavior, create and link a separate development issue immediately, even when other feeds from that candidate are imported. Include the candidate repository/path, URL, bounded format sample, missing behavior, and proposed implementation scope. Do not add implementation work to the feed-import PR. “Do not plan a follow-up feed-import PR” never waives the separate support issue.
- Do not discard, overwrite, or include unrelated worktree changes in the development branch or PR.
- Candidate issues close when their submitted PR merges. For complete and partial imports, end the PR body with the standalone line `Closes: #<issue-id>` and put nothing after it; explicitly record any paths not imported and not being pursued. Fully imported candidate records are removed from `proxy-feed-candidates.json` in that PR so they merge together with the source changes. Never close issue #21 as part of routine candidate cleanup.
- Never leave a reviewed-but-unimported candidate looking pending: record a specific outcome and reason in its database decision and tracking issue.
- Do not leave stale `Unsupported`/`Deferred` statuses when an already-registered parser, configurable parser factory, or transformer supports the feed. Once a complete import is submitted in a PR, remove it from `proxy-feed-candidates.json` in the same PR; for partial imports, keep a specific status that distinguishes submitted feeds from remaining candidates.
- When an untyped `IP:PORT` feed is selected, register it in both HTTP and HTTPS sources with `ColonURL`; never describe the missing scheme alone as a reason to skip it.