# Issue tracker

Use the `gh` CLI for issues and specs in `sdvstark/Transcribator`. Check the target with `gh repo view --json nameWithOwner` before the first write in a session.

- Publish with `gh issue create --title "..." --body-file <file>`.
- Fetch with `gh issue view <number> --json number,title,body,labels,comments`.
- List with `gh issue list` and the relevant `--state` and `--label` filters.
- Add a sub-issue with `gh issue create --parent <number>` or `gh issue edit <parent> --add-sub-issue <child>`.
- Record blockers with `gh issue create --blocked-by <number>` or `gh issue edit <child> --add-blocked-by <blocker>`. A ticket is unblocked when its blockers are closed.
- Apply or remove labels with `gh issue edit <number> --add-label <label>` or `--remove-label <label>`. Use the role mapping in `triage-labels.md`.
- Leave comments with `gh issue comment <number>`. Record the reason before closing with `gh issue close <number>`.

**PRs as a request surface: no.**

## Wayfinding

Use a `wayfinder:map` issue with sub-issues labelled `wayfinder:<type>`. Take the first open, unassigned sub-issue with no open blocker in map order. Claim it with `gh issue edit <number> --add-assignee @me`. To resolve it, post the answer, close the sub-issue, and link the outcome in the map.
