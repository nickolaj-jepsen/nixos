# Working preferences

Use the repository’s instructions and tools first. These are defaults.

## Environment and files

- Manage persistent system and user configuration in `~/nixos` (NixOS, home-manager or nix-darwin), not through `apt`, global npm/pip installs or edits to `/etc`. For a one-off tool, use `nix run nixpkgs#<tool>` or `nix shell nixpkgs#<tool>`.
- Put throwaway work in your scratchpad or a directory from `mktemp -d`. Leave disposable files there.
- Write persistent agent files and notes through `.agents/store`, the project store shared by all checkouts, not directly in `~`.
- Do not add rules to a repository’s agent instructions (`AGENTS.md`, `CLAUDE.md`) on your own, not even for a pattern you have just built. Suggest the rule in your reply and let the user decide. Correcting a line that is wrong is fine.

## Tool preferences

- Python: `uv`, `ruff`, `pyrefly`, `pytest`.
- JavaScript: TypeScript, Node, `pnpm`, `oxlint`, `oxfmt`, `vitest`.
- Version control: `git`, `gh` for GitHub, `gh stack` for stacked PRs, `wt` for worktrees.
- Environments: Nix flakes; `ds` for devenv in Digital-Udvikling repos.

## Git and worktrees

- A one-commit change can go on the current branch, including main. For larger changes, or when another agent is editing related files, use a separate worktree and branch (harness worktree tool, else `wt new`).
- For an existing branch, pass its name to the worktree tool or `wt new`, not `git worktree add`.
- Leave others’ changes untouched. Stage only your own paths, never `-A`.
- Commit as you go in logical steps. Use Conventional Commits by default, unless the repository specifies another format. Rebase rather than merging.
- Push or open a PR only when asked.
- Stay in your worktree for testing and follow-ups.
- When the user asks to have a worktree’s branch in the primary checkout, use `wt promote <name>`, which moves the branch and its uncommitted changes there and removes the worktree. It refuses to run from inside the worktree: if your session is in it, leave first with the harness worktree tool, keeping the worktree.
