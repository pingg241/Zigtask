# Cumulative v0.2.0 review

The main-target integration draft is a preview for review. Neither its opening
nor a green check approves a merge or creates a release.

1. Compare the exact integration head against `main`. Read the
   [release notes](releases/v0.2.0.md) and
   [desktop acceptance checklist](PREVIEW-ACCEPTANCE.md). Use the intermediate
   feature checks as evidence, not as permission to publish.
2. Confirm the native x64 and ARM64 checks on the intended build, independent
   test suites, extract-and-run smoke tests and the combined checksum check.
   A main-target draft may reuse the byte-identical ARM64 native preview as
   review evidence. The publish job must remain skipped on pull requests.
3. Obtain explicit approval before merging. A merge changes `main` and can
   trigger the automatic publication workflow. Do not merge partial stacks,
   retag a prior release or replace assets. If `v0.2.0` is already used, choose
   a new version and update its notes rather than reusing the tag.
4. After an approved main push, verify the workflow tested the actual
   `main` commit on both architectures. Check the new release tag points at
   that commit and that the released x64 ZIP, ARM64 ZIP and their shared
   `SHA256SUMS.txt` match the verified artifacts.

A green hosted workflow does not cover physical GPU or display hardware,
Narrator, or an equal-conditions performance comparison. Keep these results
and limitations separate from packaging.
