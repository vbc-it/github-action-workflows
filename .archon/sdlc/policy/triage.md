# Triage policy: github-action-workflows

Additions to the SDLC pack's default triage policy. `AGENTS.md` and `README.md` are this
project's direction documents.

- **Ready.** An item is ready when it names the reusable workflow it changes
  (`ansible-collection.yml`, `container-image.yml` or `test-self.yml`) and the behaviour
  a caller sees afterwards.
- **Breaking changes need a ruling.** Removing or renaming an input, secret or output,
  changing an input's default, or changing a job's permissions breaks callers. Such an
  item waits for a maintainer's ruling unless `rulings.md` or the item already records
  one.
- **Human-only items.** Creating tags or releases and changing repository or
  organisation settings are done by a maintainer, never by a run. An item that only
  asks for them waits for a maintainer.
