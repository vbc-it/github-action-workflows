# Rulings: github-action-workflows

- **May a run push to, create or delete `molecule-lock/*` branches?** No. They are the
  live scenario lock of running CI jobs; only the workflow's lock jobs touch them.
- **May a run create a tag, a release or a changelog entry for a release?** No.
  Releases are cut by a maintainer.
- **May a run merge a pull request?** No. Merging is always a maintainer's action
  after review (`main` requires one approval and both `check` jobs).
- **Commit style?** Conventional Commits with a scope, for example
  `fix(discover): ...`, matching the existing history.
