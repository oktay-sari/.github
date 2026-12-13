# .github

Default issue forms, pull request template and community health files for the repositories of @oktay-sari.

GitHub uses a file from here only when a repository has no file of that kind itself. A repository with its own `.github/ISSUE_TEMPLATE/` folder uses none of the forms here.

Settings that are not inherited (Discussions, Dependabot, CODEOWNERS, the `main-needs-pr` ruleset) are applied per repository with [`scripts/repo-baseline.sh`](scripts/repo-baseline.sh). Run it without `--apply` first to see what it would change.
