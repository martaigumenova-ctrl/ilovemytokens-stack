# Command reference

Reference. Every command, script, hook and setting of i-love-my-tokens-stack. For what the kit is for and how to install it, read the [README](../README.md).

Commands work in Claude Code and OpenCode. Kiro gets the same commands as prompts. Run scripts from the repository root.

## Slash commands

| Command | What it does | When to use it |
|---|---|---|
| `/setup-agents <path>` | Installs the kit into the repository at `<path>`. Asks about areas, verification, migrations, docs and features, then installs and runs `doctor`. | Once per repository. Run it from the kit folder. |
| `/restate` | The agent says what it understood, its plan, what is unclear and what it would improve. It changes no file. | Before work starts. The first-message hook also offers it. |
| `/feature <key>` | Prints a feature's summary, entry files, docs, author and last changes, read from git. Without a key it lists the keys. | When a task names a feature. |
| `/handoff` | The agent writes the task state: goal, state, decisions, dead ends, open questions, next step. The script adds the branch, commits, changed files and migrations. | Before you stop, change session, or when the context is full. |
| `/resume [task-key]` | Reads the saved handoff and answers in four lines: goal, state, open questions, next step. It also reports commits made since the handoff. | At the start of a new session on the same task. |
| `/technical-writing` | Loads the writing standard for docs, READMEs, ADRs, tickets, PR descriptions and commit messages. | Before you write or review text. |

## Scripts

All scripts live in `.agents/scripts/`.

| Script | Usage | Output |
|---|---|---|
| `welcome.sh` | `welcome.sh [root\|<area>]` | Task key, feature keys, commands and scripts. Without an argument the scope is the area of the current folder. |
| `feature.sh` | `feature.sh [<key>]` | Feature card from `features.md` and git. |
| `git-context.sh` | `git-context.sh [-b <base-ref>]` | Commits, files, migrations and the task log of the branch. Read-only. The base defaults to `origin/master`, then `origin/main`, then `master`. |
| `verify.sh` | `verify.sh <area> [--check] [--profile local\|ci]` or `verify.sh --changed [--check] [--profile local\|ci]` | Runs the steps of an area and stops at the first failure with the tail of its log. `--check` uses the variant that changes no files. `--changed` runs every area with changed files. The profile is `--profile`, else `VERIFY_PROFILE`, else `ci` when `CI` is set, else `local`. A step `name@ci=...` runs only in that profile; `name?tool+VAR=...` runs only when the command exists and the variable is set; `a|b` means either. `docker` and `podman` count only when `<tool> info` answers. With `--changed`, changes in `.claude/`, `.kiro/`, `.opencode/` and `.agents/` do not count as changes of an area. Other steps print `SKIP` with the reason, and the last line says the verification is not complete. |
| `handoff.sh` | `handoff.sh save [task]` or `handoff.sh show [task]` | `save` reads the agent's sections from stdin and writes `.agents/logs/<task>/handoff.md`. `show` prints it and what changed in git since. |
| `log.sh` | `log.sh add <kind> <what> <why> <evidence> <result>` | Appends to `.agents/logs/<task>/log.tsv`. `kind` is `decision`, `misread` or `correction`. |
| | `log.sh adhoc <key> <description> <command>` | Records an improvised operation. On the second time the same key appears, in any task, it prints `ASK_USER:` and the agent asks whether to turn it into a script. |
| | `log.sh show [task]` | Prints the log. |
| `restate.sh` | `restate.sh [--full]` | The instruction the first-message hook gives the agent. `--full` prints the body of `/restate`. |
| `explain.sh` | `explain.sh "<prompt>"` | The plain-explanation instruction, or nothing when the prompt is not an explain request. |
| `task-key.sh` | `task-key.sh` | The task key of the branch. `feature/CFG-123-foo` gives `CFG-123`. Other branches give the sanitized branch name. |
| `figma.sh` | `figma.sh <figma-url>` | Optional module. Saves a frame to `.agents/tmp/figma/<file-key>-<node>.png` and prints the path. Needs `FIGMA_TOKEN` in the environment or in `<area>/.env.local`. Without it the script exits 3. |

## Hooks

Hooks run the scripts at fixed moments. The agent does not choose to call them.

| Moment | Hook | Effect | Tools |
|---|---|---|---|
| Session start | `claude-session-start.sh`, `opencode-session-start.js` | Shows the welcome. | Claude Code, OpenCode |
| Every prompt | `prompt-submit.sh` | First message: adds the welcome in Kiro. A task message of 40 or more characters adds the restate question. A prompt that asks to explain adds the plain-explanation instruction. | Claude Code, Kiro |
| Agent stops | `claude-stop.sh`, `opencode-verify.js` | Runs `verify.sh --changed`. A failure goes back to the agent, which must fix it. Skipped when `stop_hook_active` is set, so an unfixable failure cannot loop. | Claude Code, OpenCode |
| Agent stops | `claude-context-guard.sh`, `opencode-context-guard.js` | At `CONTEXT_WARN_PCT` percent of `CONTEXT_LIMIT` tokens, blocks the stop once and tells the agent to warn you and write a handoff. | Claude Code, OpenCode |
| Git commit | `git-pre-commit.sh` | Runs `verify.sh <area> --check` for each non-Node area with staged changes. | Git |
| Git commit | `.husky/pre-commit` | Runs `npm run verify` in each Node area. | Git |

Skip the plain-explanation hook for one prompt with `[skip-explain]`, `in detail` or `подробно`. A prompt that starts with `/` is never treated as an explain request.

Kiro runs the hooks only for its own agent. Start it with `kiro-cli chat --agent <name>`.

## Installer

`install.sh` is in the kit folder. It needs `git` and `jq`.

| Command | What it does |
|---|---|
| `install.sh detect <repo> [--out FILE]` | Writes `<repo>/.agents/answers.json` with detected areas, verification steps, migrations, docs, agents and context limit. |
| `install.sh apply <repo> [--answers FILE] [--dry-run] [--copy-links] [--regen-config]` | Installs from the answers. `--dry-run` prints what it would do. `--copy-links` copies instead of symlinking, for Windows. `--regen-config` rewrites `config.env`. |
| `install.sh update <repo> [--dry-run] [--copy-links]` | Applies again from `<repo>/.agents/answers.json`. Use it after you update the kit. |
| `install.sh adopt <repo> [<file>...\|--all] [--yes]` | For a repo whose `.agents/` predates the kit or was edited. Without arguments lists every `*.kit-new` with the number of changed lines. With files or `--all` and `--yes` it takes the kit's version and keeps yours as `<file>.pre-kit`. Without `--yes` it only prints. |
| `install.sh doctor <repo>` | Checks that scripts run, JSON is valid, every area has verification steps, the context limit is set, and the lint tooling and git hooks are in place. Exits 1 on a failure. |

`apply` is safe to run again. It never deletes a file and never overwrites a file you edited. Each file the kit writes is listed with its checksum in `.agents/.kit-manifest`. On the next run a file whose checksum still matches is updated. Any other existing file is yours: it stays, the kit's version goes to `<file>.kit-new`, and a warning says so. `doctor` lists the pending `.kit-new` files. At the end `apply` prints `Suggestions`: changes it did not make, for you to decide.

### What `apply` adds for lint

For each Node area with `lintTooling` not set to `false`, `apply` adds what is missing and keeps what exists. A tool counts as existing when its config file or its dependency is there.

- eslint missing: `eslint.config.mjs`, the `lint` script and the dev dependencies `eslint`, `@eslint/js`, `globals`.
- prettier missing: `.prettierrc.json`, `.prettierignore`, the `format` and `format:check` scripts and `prettier`.
- husky missing: `husky`, the `prepare` script and `.husky/pre-commit`, which runs `npm run verify`. In a monorepo the hook first runs `cd <area>`. An existing pre-commit is never changed: the installer suggests the line to add.
- `typecheck` (`tsc --noEmit`) only in a TypeScript project with no type check script and no `tsc` in `lint` or `verify`.
- `verify`, built from your scripts by meaning: format check, lint, type check, tests. An existing `verify` keeps all its commands and gets only the checks it lacks. Tests use `testScript` from `answers.json`, the first of `test:once`, `test:run`, `test`, `test:ci`, `test:unit` that is not a watch mode (`--watch`, `--watchAll`, plain `vitest`).

`apply` prints each change to `package.json` and says nothing was removed. Then run `install` with the area's package manager (`npm`, `yarn` or `pnpm`, read from its lock file) if it added packages. `apply` does not run it.

For Java, Go and Python areas, and for Node areas with `lintTooling: false`, `apply` installs `git-pre-commit.sh` instead. It goes into the husky hook when one exists, else into `.git/hooks/pre-commit`. A hook it did not write is never replaced: the installer prints the line to add.

## Files in `.agents/`

| File | Owner | Content |
|---|---|---|
| `config.env` | repo | Settings, listed below. |
| `features.md` | repo | The feature table: key, area, summary, entry files, docs. |
| `answers.json` | repo | The choices from install time. `update` reads it. |
| `commands/`, `scripts/`, `hooks/`, `README.md` | kit | Updated on `apply` and `update` unless you edited them; then the new version goes to `<file>.kit-new`. |
| `.kit-manifest` | kit | Checksums of the files the kit wrote. |
| `logs/<task>/` | generated | `log.tsv` and `handoff.md`. |

### `config.env` settings

| Setting | Meaning |
|---|---|
| `AREAS` | Space-separated `name=path` pairs. |
| `VERIFY_<name>` | Steps for an area, as `step=command;step=command`. Each runs in the area folder. |
| `VERIFY_<name>_CHECK` | Same, in a variant that changes no files. Used by `--check`. |
| `MIGRATIONS_PATH` | Folder whose changes `git-context.sh` and `handoff.sh` report. |
| `DOCS` | One `path\|area\|description` per line. |
| `CONTEXT_LIMIT` | Token limit of the model. The environment variable `AGENT_CONTEXT_LIMIT` overrides it. |
| `CONTEXT_WARN_PCT` | Percent of the limit that triggers the guard. Default 80. The environment variable `AGENT_CONTEXT_WARN_PCT` overrides it. |

### `answers.json` area fields

| Field | Meaning |
|---|---|
| `name`, `path`, `stack` | Area name, folder, and stack: `node`, `maven`, `gradle`, `go` or `python`. A single-project repository has one area with path `.`. |
| `verify`, `verifyCheck` | Verification steps, as in `config.env`. A label can carry a profile and needs: `e2e@ci`, `db?docker+DATABASE_URL`. |
| `testScript` | npm script that runs every test once. Detected; `null` when none is safe, and then a question in `questions`. |
| `figma` | `true` installs `figma.sh` in the area. |
| `lintTooling` | `false` skips eslint, prettier and husky for a Node area. |

### `answers.json` top-level `questions`

What `detect` could not answer from the files, one entry per question: `area`, `key` (the area field the answer goes to), `question`, and `assumption` (what the install does when nobody answers). `/setup-agents` asks each one and removes it.
