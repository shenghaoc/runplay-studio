# Repository guidance

RunPlay Studio is a native macOS application for local, post-run GPS workout
visualization, replay, analysis, comparison, and export.
This file is the shared entry point for coding agents.
The linked documents define the project's engineering rules.
Read and follow the rules relevant to the task.

- [Constitution](docs/constitution.md) and [rulings](docs/rulings.md)
- [PRODUCT.md](PRODUCT.md) and [DESIGN.md](DESIGN.md)
- [Architecture](docs/architecture.md), including its
  [computational kernels](docs/architecture.md#computational-kernels)
- [Data model](docs/data-model.md)
- [Import formats](docs/import-formats.md), [training load](docs/training-load.md) and [DEM tiles](docs/dem-tiles.md)
- [Verification](docs/verification.md) and [manual testing](docs/manual-testing.md)
- [Localization](docs/localization.md)
- [Privacy](docs/privacy.md) and [private data](docs/private-data.md)
- [Demo assets](docs/demo-assets.md)
- [Contributing](CONTRIBUTING.md) and its [writing standard](CONTRIBUTING.md#writing)
- [Phase plan](docs/phase-plan.md) (planning context, not executable truth)

Source code, tests and CI are executable truth; fix documentation that
disagrees with them in the same change.
Keep the app local-only and commit no real workout data.
Every change passes its applicable verification on the final integrated tree.
