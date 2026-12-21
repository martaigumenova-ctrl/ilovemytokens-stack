---
description: Install the agent tooling into a repository, step by step. Asks what is specific to the project.
argument-hint: <path-to-repo>
---

Install i-love-my-tokens-stack into the repository at `$ARGUMENTS`. If no path is given, ask for it.

`<kit>` is the folder of this kit, the one that holds `install.sh`. You may run from another folder, such as the user's repository: use the full path to `<kit>/install.sh` then. `install.sh` does the mechanical work. You ask the questions and fill what needs judgment. In step-by-step mode do not guess an answer. Show what you detected and ask the user to confirm or correct it, one section at a time. Keep each question short.

## 1. Detect

Run `<kit>/install.sh detect <repo>`. It writes `<repo>/.agents/answers.json` with detected defaults. Read the file. Do not edit it yet.

Never ask which language a project uses. `detect` reads it from the files (`package.json`, `pom.xml`, `build.gradle`, `go.mod`, `pyproject.toml`). A folder with `package.json` is JavaScript: treat it as the frontend. If `areas` is empty or an area has no `verify`, or the stack is not on that list (Rust, .NET, Ruby, PHP), read the project files and the CI config yourself. Write the area and its verification command into `answers.json`. Ask the user only to confirm the command, never for the language.

Read `questions` in `answers.json`. Each entry is something the files could not answer (for example no script runs the tests once without watch mode). Ask each one in both modes, even in "just do it", in the `/restate` format: what you understood, what is not clear, and the assumption you take if the user does not answer. Write the answer into the named field of that area (`testScript` is an npm script name) and remove the question.

The rule of the install: what exists is used as it is and never deleted or overwritten, what is missing is added, what is unclear is asked. Say this to the user in one sentence before the first question.

## 2. Choose the mode

From `areas` in `answers.json`, say in one line what you found. Name the layout and the verification command of each area, not the language: "one project, verified by `npm run lint`", or "3 areas: backend (`./mvnw verify`), frontend (`npm run lint`), worker (`go test`)". Then ask:

> Continue step by step, or just do it?

- **Step by step.** Go to section 3.
- **Just do it.** Go to section 3b. No more questions.

## 3. Ask, one section at a time (step by step)

For each section, show what was detected, then ask. Write the confirmed answer into `answers.json`.

1. **Agents.** Which agents does the team use: Claude Code, OpenCode (Lumen), Kiro? Remove the others from `agents`.
2. **Areas.** Show each area (name, path, stack). Is it right? Is anything missing, such as a Java service in another folder? Do people start an agent inside an area folder? That sets `startInAreaFolders`.
3. **Verification.** For each area, show the steps (`name=command`, run in the area folder). Is this what a developer runs before handing work over? It runs after every agent turn, so it must cover everything (lint, types, all tests once) and never wait (no watch mode). For a JavaScript area the step is `npm run verify`: show what `apply` will put in it, from `testScript` and the existing scripts, and ask if a check is missing. A Java area needs its own command (Maven `mvn -q verify`, Gradle `gradle check`). Fix `verify`. Set `verifyCheck` only when a check-only variant exists, one that changes no files.
   **Environments.** Ask whether a step needs something not every machine has: a browser, a database, Docker, a secret. Mark it in the step label: `e2e@ci=...` runs only in the `ci` profile (`CI` set, or `--profile ci`), `db?docker+DATABASE_URL=...` runs only where `docker` exists and `DATABASE_URL` is set. Elsewhere the step is reported as `SKIP` with the reason, never as a pass.
4. **Migrations.** Does the repo have database migrations? Where? A change in this folder is shown by `git-context.sh` and `handoff.sh`. Set `migrationsPath`, or `null`.
5. **Architecture and other docs.** `detect` looks for architecture, structure, rules and conventions docs, including `.agents/*.md`. For each doc found, ask: is this the document that explains the architecture of that area? If the repo has a file that serves the same purpose under another name, ask for its path and add it to `docs`. If the repo has no such document, ask: do you want a stub now, or later? Never write a stub without a yes. A stub uses `.agents/commands/technical-writing.md`.
6. **Feature list.** Is there already a file that lists the product features, such as `docs/features/README.md`? If yes, set `features.mode` to `map` and `features.existingFile` to its path. If no, keep `create`.
7. **Instruction file.** Which file do agents read, `AGENTS.md` or `CLAUDE.md`? Set `agentsMd.file`. The installer adds a managed block between `i-love-my-tokens-stack` markers and leaves the rest of the file alone.
8. **Optional modules.** Does an area use Figma mockups? If yes, set `figma` to `true` for that area. The script then needs `FIGMA_TOKEN` in `<area>/.env.local`.
9. **Context limit.** The context guard warns the user and writes a handoff when the context is nearly full. Read `contextGuard` in `answers.json`. If `limit` has a value, show it with `limitSource` and ask to confirm. If `limit` is `null`, first try to find it yourself: the model in use (check your own model name and the agent's settings, such as `model` in `.claude/settings.json` or `limit.context` in the OpenCode config) and the context window in its documentation. Ask the user only if you cannot find it, or if sources disagree. Ask two short questions: "What is the context window of the model the team uses, in tokens?" (for example 200000 or 1000000) and "At what percent should the agent warn and write the handoff?" (default 80). Write them to `contextGuard.limit` and `contextGuard.warnPct`. Kiro has no token data in its hooks, so the guard works in Claude Code and OpenCode only: tell the user this if Kiro is in `agents`. Set `enabled` to `false` only if the user declines.
10. **Logs.** Should the task logs and handoffs stay out of git? If yes, set `ignoreLogs` to `true`. They may hold quotes from chats.

11. **Lint tooling.** For each Node area, say what exists (eslint, prettier, husky) and that it stays as it is. The install adds only what is missing: a config, a dev dependency, or a husky pre-commit that runs `npm run verify`. Ask whether to keep that. If not, set `lintTooling` to `false` for that area. Areas of other stacks get a plain git pre-commit instead: say so.

## 3b. Just do it

Take every detected default. Fill each gap yourself, so nothing is skipped:

- **Verification.** Keep the detected steps. A Java or Go area with no command keeps the stack default.
- **Docs.** Keep the detected architecture docs. For an area with none, write a stub `docs/<AREA>_ARCHITECTURE.md` with the headings and the facts you can read from the code, following `.agents/commands/technical-writing.md`. Add it to `docs`.
- **Feature list.** Set `features.mode` to `map` if a feature list file exists, else keep `create`. Write one row per feature folder, as in section 5, with real entry files, and keep it without asking.
- **Context limit.** Use the detected value. If there is none, find the model's window yourself as in item 9. If you cannot, use 200000 and 80 percent.
- **Lint tooling.** Leave `lintTooling` on for Node areas.
- **Figma.** Leave `figma` off. **Logs.** Leave `ignoreLogs` off.
- **Agents, instruction file.** Keep the detected ones.

Then run `apply` without the preview, run `<pm> install && <pm> run format` in each Node area with lint tooling (`<pm>` as in section 6), fill the feature table as in section 5 without asking, then do sections 6 and 7. In the report, list every value you chose without asking, so the user can change it in `answers.json` and run `<kit>/install.sh update <repo>`.

## 4. Preview and install (step by step)

Run `<kit>/install.sh apply <repo> --dry-run`. Show the list of files. Ask for a yes. Then run `<kit>/install.sh apply <repo>`.

Existing files are never overwritten or deleted. A file of the user's that the kit would also write stays; the kit's version is saved as `<file>.kit-new` and a warning explains it. If `apply` kept files of the user's as `*.kit-new`, run `<kit>/install.sh adopt <repo>` and show the list. For each file, read the diff and say in one line what the user's version has that the kit's does not (project-specific rules, names, paths). Recommend taking the kit's version only where theirs has nothing of its own, and ask. Run `adopt <repo> <file> --yes` only for the files the user names. Show the user the `Suggestions` list at the end of `apply`: each item is a change the installer did not make, such as adding `npm run verify` to their own pre-commit or moving a prose instruction from `AGENTS.md` into a script. Ask which to apply. Apply only those. Settings files are merged: the user's hooks and permissions stay. `config.env`, `features.md` and `answers.json` belong to the user.

## 5. Fill the feature table

Open `<repo>/.agents/features.md`. It has a header and no rows.

- If `features.mode` is `map`, read the existing file and write one row per feature. Put the existing file in the docs column.
- Otherwise find the feature folders for each area (for example `src/features/*`, or the packages of a Java service) and draft one row each. Each row has: key (lowercase, hyphens), area, summary, entry files (real paths in backticks), docs.

Show the draft. Ask what to remove, rename or add. Write only what the user confirms. Check every entry file exists.

## 6. Check

For each Node area with lint tooling, ask whether to run `<pm> install && <pm> run format` there now. `<pm>` is the project's package manager: `yarn` when `yarn.lock` is the newer lock file, `pnpm` for `pnpm-lock.yaml` alone, else `npm`. The project's own `CLAUDE.md` or README names it too. If `npm install` fails with `ERESOLVE` (a peer dependency conflict that exists before the kit), run it again as `npm install --legacy-peer-deps`. The first `npm run verify` fails on unformatted code until `format` has run. Run it only after a yes.

Run `<kit>/install.sh doctor <repo>`. Then in the repo run `.agents/scripts/welcome.sh` and `.agents/scripts/feature.sh <one key>`. Show both outputs.

## 7. Report

Say in a few lines: what was installed, which answers were taken from existing files, what is still empty (docs stubs, rows), and how to start each agent. For Kiro: `kiro-cli chat --agent <name>`.

Leave the changes uncommitted. Do not push.
