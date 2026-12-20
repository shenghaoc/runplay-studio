## Summary

<!--
Write one short paragraph. State the problem, the reason for the change,
and the result.
-->

## Changes

<!--
Use a few bullets for the substantive changes. Do not repeat the file list.
-->

## Results

<!--
State the results and the commands that reproduce them, on the final
integrated tree. CI on the PR head is the full gate; state the local checks
that CI does not run. Disclose any required check that failed or did not run
as a limitation. Omit checks that do not apply.
Follow the reporting rule in docs/verification.md#reporting: no raw logs,
before/after dumps or long tables.
-->

## Compatibility and impact

<!--
State the effects on:
- persisted data: the library manifest schema, the workout snapshot and
  analysis versions, and the session JSON;
- the RunPlayCore public API;
- import behaviour, per format;
- engine outputs and golden digests;
- performance, measured with the benchmark runners in
  docs/architecture.md#benchmark-and-profile-runners when the change can affect it;
- localization strings;
- privacy: no private workout data, screenshots or exports in the repository
  (docs/privacy.md#private-workout-files).
Write "None" when nothing applies.
-->

## Related work

<!--
Use "Fixes #N" when this PR fixes an issue.
For a stacked PR, name its direct parent PR.
-->
