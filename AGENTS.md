# Agent Guidance

## Commits/PR
commit mesage/PR title should follow Conventional Commits specification


## Adding a protocol or feed format

1. Start from the requested behavior and acceptance criteria. Inspect the source format and the existing flow through `internal/load.go`, `internal/transformer.go`, and `internal/parser.go`, plus the related tests, source lists, and documentation.
2. Keep the responsibilities distinct:
   - A transformer converts a whole response into newline-separated proxy candidates.
   - A parser validates and normalizes one candidate into a `Proxy`.
   Reuse the standard URI parser whenever the source can be expressed as a supported proxy URI. Add a parser only when the candidate's line format cannot be handled by an existing parser.
3. Prefer extending an existing transformer when its option model can describe the mapping clearly. For JSON, preserve the current `path` conventions, validate option combinations up front, and keep new field mappings mutually exclusive with incompatible mappings. Add a dedicated transformer only when it materially simplifies format-specific behavior.
4. Reuse existing protocol validation and canonicalization rather than duplicating it in the transformer. Build query strings with URL-encoding helpers, reject malformed or incomplete records, and retain existing input-size and selected-record limits. Deduplicate normalized output where appropriate without changing unrelated formats' effective behavior.
5. Add focused tests for both the new mapping and its edge cases: valid direct URI and assembled fields, missing or wrong-typed fields, malformed values, invalid ports or credentials/secrets, prohibited addresses where applicable, mixed valid/invalid records, duplicates, malformed/oversized input, and conflicting or invalid options. Keep existing-format regression coverage.
6. Validate the exact feed before registering it: fetch the candidate endpoint, inspect a bounded sample, configure the intended protocol/transformer/parser, and run the project's feed preflight. A successful HTTP response is not proof that the body is a usable feed or that its proxies are reachable. Compare candidate feeds for duplicate coverage before adding more than one.
7. Document the final source syntax and behavior in `CONTRIBUTING.md` and `internal/transformers.md` before adding the source entry. Add only validated entries to the matching `sources/<protocol>.txt`.
8. If the work came from issue #21, refresh the issue before changing it. Preserve its table structure and unrelated rows; remove a candidate only after its complete validated import is in a submitted PR. For partial imports, name imported paths and explain remaining paths or why they were skipped.
9. Run the narrowest relevant tests first, then `go test ./...` and `git diff --check`. Review the final diff and source destinations; stage only task-related files and preserve unrelated worktree changes.

## Example: JSON-backed protocol feeds

An existing JSON transformer can often map either a URI field or protocol-specific fields to a standard URI. Validate these as distinct, mutually exclusive mapping modes; use the standard parser to enforce protocol rules and emit the canonical representation. Test the transformer mapping and the configured end-to-end feed separately.
