# Contributing

RunPlay Studio follows the rules in its [constitution](docs/constitution.md).

## Workflow

1. Find the module that owns the behavior in the
   [architecture](docs/architecture.md). The [engine policy](docs/engine.md#engine-policy)
   applies to `RunPlayEngine` and its Core adapters.
2. Make the change on its own branch, started from current `origin/main`.
   **Never commit directly to `main` and never rewrite or force-push it.**
3. Run the checks that [verification](docs/verification.md) selects for the
   change, on the final integrated tree.
4. Open a pull request with the [PR template](.github/pull_request_template.md).

## Pull requests

- One change equals one branch and one PR.
- Open the PR as a draft. In the PR body, record the objective, scope,
  non-goals, the validation that you ran, the remaining manual checks, and
  the dependent or conflicting PRs.
- A stacked PR describes only its own diff and names its direct parent PR.
- Do not store current commit hashes in committed documentation. `git log`,
  the live PR, and CI are the current-state sources.

## Writing

Use ASD-STE100 Simplified Technical English as a guide, without enforcing its dictionary or claiming compliance.
Write short, direct sentences with consistent technical terms.
Preserve identifiers, citations and requirement strength.
Keep machine-read content unchanged.
