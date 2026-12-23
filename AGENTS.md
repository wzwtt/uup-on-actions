# Repository guide

- Use PowerShell 7. Keep shared parsing, tag generation and release checks in `scripts/Common.psm1`. Watch and manual builds must agree on tags. Keep the existing `all+ve` format for scheduled builds.
- `watch` is an orphan configuration branch. Do not change its targets while editing the pipeline unless requested.
- The Windows job handles third-party scripts with read-only repository access. Never pass it a write token. The isolated publisher reads data files only. Never execute files from the staged artifact.
- Preserve existing releases on failure. A dry run must never change a release or tag. Test failures with fixtures and mocked GitHub calls. Do not dispatch live builds for unit testing.
- Update both README files when options or behavior change. Add regression tests under `tests/`.
- Run `Invoke-Pester -Path ./tests` with Pester 5.5 or later, `actionlint` and `git diff --check`. Report any untested Windows or network behavior.
- Sign commits with `git commit -S` and check `git verify-commit HEAD`. Do not change signing keys or bypass signing.
