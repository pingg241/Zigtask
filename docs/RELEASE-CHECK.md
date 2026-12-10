# Cumulative v0.2.0 review

The integration draft is a review candidate, not a release or approval to
merge. It must include the latest approved cumulative product scope; the
historical first review draft and intermediate feature PRs are not substitutes.
Diagnostic-only benchmark branches are evidence, not candidates to merge.
If v0.2.0 is already published, do not reuse it for another build; select a
new version and update the notes.

1. Review the exact integration head against `main` and the included
   scope in [the notes](releases/v0.2.0.md). Keep the feature previews
   as intermediate checks rather than treating them as the final build.
2. Review the Windows job logs for the integration head: all independent
   suites, release-contract tests, checksum packaging, and smoke run of the exact extracted EXE. Check that the named artifact
   ties to the expected head and test merge, hashes to its manifest, and
   contains the intended architecture. ARM64 remains a preview.
   The publish job should be skipped on the PR. This does not substitute
   for [desktop and hardware checks](PARITY.md).
3. Only after the intended scope is approved, merge the integration once.
   Applying the CPU/memory-only PR first can publish v0.2.0 without the
   later changes. Do not try to replace an already published tag.
4. Verify the new push-to-main workflow used the actual main SHA and all
   required jobs passed. After the automated publish step, compare
   `refs/tags/v0.2.0` with that SHA and check both released assets. The
   released ZIP must match its checksum. No manual tag movement or silent
   replacement of existing assets.

If Windows 10/11 hardware results or a performance claim are needed for the
release description, collect them first under the separate benchmark and
hardware protocols. A green hosted workflow does not produce those results.
