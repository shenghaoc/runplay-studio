# Contributing

RunPlay Studio follows the rules in its [constitution](docs/constitution.md).

## Workflow

1. Find the module that owns the behavior in the
   [architecture](docs/architecture.md). The
   [kernel policy](docs/architecture.md#kernel-policy) applies to the
   computational kernels in `RunPlayCore/Sources/Kernels` and the Core
   services that call them.
2. Make the change on its own branch, started from current `origin/main`.
   **Never commit directly to `main` and never rewrite or force-push it.**
3. Run the checks that [verification](docs/verification.md) selects for the
   change, on the final integrated tree.
4. Open a pull request with the [PR template](.github/pull_request_template.md).

## Pull requests

- One change equals one branch and one PR.
- Open the PR as a draft. Fill in the
  [PR template](.github/pull_request_template.md), and report results as the
  [reporting rule](docs/verification.md#reporting) says.
- A stacked PR describes only its own diff and names its direct parent PR.
- Do not store current commit hashes in committed documentation. `git log`,
  the live PR, and CI are the current-state sources.

## Writing

Use ASD-STE100 Simplified Technical English as a guide, without enforcing its dictionary or claiming compliance.
Write short, direct sentences with consistent technical terms.
Preserve identifiers, citations and requirement strength.
Keep machine-read content unchanged.
