# Review lens conduct: github-action-workflows

Additions to the SDLC pack's default review-lens conduct.

- **Scratch installs.** The Python dependencies live in the two fixture collections:
  run `uv sync --locked --dev` in `tests/ansible_collections/legacy_collection` and in
  `tests/ansible_collections/native_collection`. The test scripts need bash 4 or later
  first in `PATH`.
- **The bar.** A change that breaks a rule in `AGENTS.md` ("Important CI Behavior To
  Preserve", "Change Checklist For Agents") is a blocking finding. So is any of these:
  - an action referenced by tag or branch instead of a full commit SHA with a
    `# vX.Y.Z` comment;
  - a job that gains token scope or secrets, or that runs repository code (`uv`,
    Molecule, pre-commit, Ansible) while it holds the caller's token or a write scope;
  - a discovery or Molecule change that handles only one of the two fixture layouts
    (legacy role-local `molecule/`, native `extensions/molecule/`);
  - a new or changed input, secret, output or default without the matching `README.md`
    change;
  - `test-self.yml` no longer exercising a path the change adds to a reusable workflow.
