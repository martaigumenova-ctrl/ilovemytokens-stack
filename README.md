# i-love-my-tokens-stack

Drop-in tooling that adapts a repository to work with coding agents (Claude Code, OpenCode, Kiro). The language does not matter. The agent stops re-reading your repo, checks its own work with your own commands, and keeps its state between sessions.

## Why you want it

- **Fewer tokens.** A session starts with a short welcome. Repo context loads on demand, not all at once.
- **No broken handoffs to you.** When the agent stops, your lint and tests run on the areas it changed. A failure goes back to the agent, not to you.
- **No broken commits.** A pre-commit hook runs the same checks, whatever the language.
- **Work survives a full context.** `/handoff` saves the task state. `/resume` continues it in a new session. A guard warns you before the context fills.
- **Fewer wrong guesses.** On a new task the agent offers to say first what it understood, its plan and its open questions.
- **One setup for every agent and every repo layout.** One project or several areas in one repo (frontend, backend, services).

## The rule: adapt, never break

- **Found it: adapt to it.** An existing config, script, hook, doc or agent setup is used as it is. Nothing of yours is deleted, overwritten or rewritten.
- **Missing: add it.** What the repo lacks is added, so the agent can work with it from the first session.
- **Unclear: ask.** When the kit cannot tell from the files (for example which script runs all tests once), `detect` writes the question to `questions` in `answers.json` and `/setup-agents` asks it, with the `/restate` format: what was understood, what is not clear, the assumption.
- **Better as a script: suggest it.** An instruction in prose ("run `npm run check-types` before you finish") is listed as a suggestion to move into a script. The installer never applies a suggestion itself.

Every warning says what was kept and why. A file of yours that the kit would also write stays as it is; the kit's version is saved next to it as `<file>.kit-new`.

## Install in your project

### With your agent (recommended)

Open your project in Claude Code, OpenCode or Kiro and send this message:

```
Install https://github.com/godoxyfair/ilovemytokens-stack into this repo.
```

The agent clones the kit outside your project, then follows `commands/setup-agents.md` from it. It names what it found (one project or several areas, and the verification command of each) and asks: **step by step, or just do it?**

- **Just do it.** No more questions. It takes the detected defaults, fills every gap (architecture doc stubs, feature table, context limit), installs everything, installs packages and runs the formatter for JavaScript areas, with the package manager it finds (npm, yarn or pnpm), and lists every value it chose so you can change it.
- **Step by step.** It shows what it detected and asks you, one section at a time: agents, areas, verification commands, migrations, architecture docs, feature list, instruction file, Figma, context limit, logs and lint tooling. It previews the files and installs after your yes.

Both modes run `doctor` and leave the changes uncommitted.

### By hand, without questions

You need `git` and `jq`. Run from any folder:

```sh
git clone https://github.com/godoxyfair/ilovemytokens-stack "${TMPDIR:-/tmp}/ilovemytokens-stack"
"${TMPDIR:-/tmp}/ilovemytokens-stack/install.sh" apply /path/to/your/repo
"${TMPDIR:-/tmp}/ilovemytokens-stack/install.sh" doctor /path/to/your/repo
```

`apply` detects your areas, the command that verifies each one (for example `npm run lint`, `mvn verify`, `go test`, `pytest`) and your agents, and installs with those defaults. It never deletes a file and is safe to run again. Add `--dry-run` to see what it would do.

Then do these steps. `doctor` reports a failure until you finish steps 1 and 2:

1. Set `CONTEXT_LIMIT` in `<your repo>/.agents/config.env` if `doctor` asks for it.
2. For a JavaScript area where `apply` added packages, run `install` once with your package manager (`npm install`, or the `yarn` or `pnpm` equivalent), then `run format` if it added prettier. If `npm install` fails with `ERESOLVE`, use `npm install --legacy-peer-deps`. `apply` does not run npm. When the area already has eslint, prettier or husky, nothing is added and there is nothing to install.
3. Commit `.agents/`, `AGENTS.md` and the tool folders.
4. Open your agent in the repo. You see the welcome.

### Review the answers before installing

Use this to change detected areas or verification commands without an agent. `K` is the folder of the kit.

```sh
K/install.sh detect /path/to/your/repo    # writes .agents/answers.json with detected defaults
$EDITOR /path/to/your/repo/.agents/answers.json
K/install.sh apply /path/to/your/repo --dry-run
K/install.sh apply /path/to/your/repo
K/install.sh doctor /path/to/your/repo
```

Every command, script, hook and setting is in the [command reference](docs/commands.md).

## All pieces

| Piece | What it does |
|---|---|
| Welcome | Shows the task, the feature keys, the commands and the scripts at session start. |
| `/restate` | On the first task message the agent asks whether to explain what it understood: plan, open questions, suggested improvements. |
| Plain explanations | A prompt that asks to explain gets a short answer without jargon. |
| `/feature <key>` | Entry files, docs, author and last changes of a feature, read from git. |
| `/handoff`, `/resume` | Save the state of a task and continue it in another session. |
| `log.sh` | Per-task log of decisions, misunderstandings and corrections. Suggests a script when the agent improvises the same operation twice. |
| `verify.sh` | Runs the verification steps of each area. A Stop hook runs it for the areas with changed files and sends a failure back to the agent, so the agent never says "done" on a failing check. Steps can be limited to a profile (`local`, `ci`) or need a tool or variable; a step that cannot run here is reported as `SKIP` with the reason, and the result says the verification is not complete. |
| `npm run verify` | For a JavaScript area the single entry point. `apply` builds it from your own scripts by meaning: format check, lint, type check, and the test script that runs every test once (`test:once`, `test:run`, `test`, `test:ci`; never a watch mode). An existing `verify` is extended with what it lacks; nothing in it is removed. No `tsc` step is added when lint already runs `tsc`. End-to-end scripts (`test:e2e`, `cypress`, `playwright`) run only in the `ci` profile. |
| JS lint tooling | For each JavaScript area without eslint, prettier or husky (`lintTooling` in `answers.json`, default true) `apply` adds the missing one: config, dev dependency, scripts, and a husky `pre-commit` that runs `npm run verify`. When the area already has them, nothing is added and the installer only suggests, for example adding `npm run verify` to your own pre-commit. `doctor` checks it. |
| Git pre-commit | Areas husky does not cover (any non-JavaScript area, or a JavaScript one with `lintTooling: false`) get a pre-commit that runs `verify.sh <area> --check` when the area has staged changes. It goes into the husky hook when there is one, else into `.git/hooks/pre-commit`. An existing hook is never replaced: the installer prints the line to add. |
| `/technical-writing` | Writing standard for docs, tickets, PRs and commits. |

Everything deterministic is a script. The agent only does what needs judgment.

## What is yours and what is the kit's

| In `<repo>/.agents/` | Owner | On update |
|---|---|---|
| `config.env`, `features.md`, `answers.json` | repo | Kept. |
| `commands/`, `scripts/`, `hooks/`, `README.md` | kit | Updated when you have not edited them. An edited file is kept; the new version goes to `<file>.kit-new`. `.kit-manifest` holds the checksums that tell the two apart. |
| `logs/` | generated | Kept. |

Outside `.agents/`, the installer merges hooks into `.claude/settings.json` (your own hooks and permissions stay), adds a managed block to `AGENTS.md`, writes `.opencode/plugins/*.js` and a Kiro agent in `.kiro/agents/`. It never deletes a file and never overwrites one you edited.

A repo with its own older agent setup keeps it: every file of the kit that would replace one of yours waits as `*.kit-new`. `./install.sh adopt <repo>` lists them with the size of each difference; `adopt <repo> <file> --yes` (or `--all --yes`) takes the kit's version and keeps yours as `<file>.pre-kit`.

Update the repo later with `./install.sh update <repo>`. Use `--copy-links` on Windows, where symlinks can break.

## Tests

`tests/run.sh` installs the kit into a scratch Java and Node repo and checks the result: detection, merge of existing settings, idempotence, update, and every script and hook.

## Known limits

- The hooks follow the APIs of Claude Code, OpenCode 1.19 and Kiro as tested on one machine. Check them in a live session after you install.
- Claude Code reads hooks only from the folder where it starts. The installer writes a copy of the settings into each area folder when `startInAreaFolders` is true.
- Kiro runs the hook only for its own agent. Start it with `kiro-cli chat --agent <name>`. The slash commands work with any Kiro agent: the installer links `.kiro/prompts` to `.agents/commands`. Kiro looks for `.kiro/` only in the folder where it starts, so the installer also links `prompts` and `agents` into each area folder.
