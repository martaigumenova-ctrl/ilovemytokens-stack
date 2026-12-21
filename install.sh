#!/usr/bin/env bash
# i-love-my-tokens-stack installer: puts the agent tooling (commands, scripts, hooks) into a repository
# and sets up Claude Code, OpenCode and Kiro for it.
#
# Usage:
#   install.sh detect <repo> [--out FILE]   look at the repo and write answers.json with detected defaults
#   install.sh apply  <repo> [--answers FILE] [--dry-run] [--copy-links] [--regen-config]
#   install.sh update <repo> [--dry-run] [--copy-links]    apply again from <repo>/.agents/answers.json
#   install.sh doctor <repo>                check that the installed tooling runs
#   install.sh adopt  <repo> [<file>...|--all] [--yes]   take the kit's version of files kept as *.kit-new
#
#   The kit owns commands/, scripts/, hooks/ and README.md in <repo>/.agents/. apply and update
#   replace them. config.env, features.md and answers.json are yours: they are created once and
#   never overwritten (config.env is rewritten only with --regen-config).
#   Needs git and jq. Safe to run again.
set -euo pipefail

KIT="$(cd "$(dirname "$0")" && pwd)"
DRY=0
COPY_LINKS=0
REGEN=0

die() { echo "error: $*" >&2; exit 1; }
need() { command -v "$1" >/dev/null 2>&1 || die "$1 is required"; }
say() { echo "$*"; }

usage() { sed -n '2,/^set -euo/p' "$0" | sed '$d; s/^# \{0,1\}//' >&2; exit "${1:-2}"; }

# ---------- helpers ----------

# Run a command, or only print it with --dry-run.
act() { if [ "$DRY" = 1 ]; then say "would: $*"; else "$@"; fi; }

# Files the kit wrote are listed in .agents/.kit-manifest with their checksum. A file whose checksum
# still matches was never edited, so the kit may update it. Any other existing file is yours.
sha_of() { shasum -a 256 "$1" | cut -d' ' -f1; }
rel_of() { printf '%s' "${1#"$REPO"/}"; }
manifest_sha() { [ -f "$REPO/.agents/.kit-manifest" ] && awk -v f="$(rel_of "$1")" '$2 == f { print $1 }' "$REPO/.agents/.kit-manifest" || true; }
manifest_set() {
	local m="$REPO/.agents/.kit-manifest" tmp
	tmp=$(mktemp)
	{ [ -f "$m" ] && awk -v f="$(rel_of "$1")" '$2 != f' "$m"; printf '%s  %s\n' "$(sha_of "$1")" "$(rel_of "$1")"; } | sort -k2 >"$tmp"
	cat "$tmp" >"$m"; rm -f "$tmp"
}
NEWFILES=0
SUGGESTIONS=""
suggest() { SUGGESTIONS="${SUGGESTIONS}  - $*"$'\n'; }

# Write stdin to a file. Never overwrites a file you own: when the file exists and differs, it is left
# as it is, the kit's version goes next to it as <file>.kit-new, and a warning explains why.
# With --dry-run only prints what would happen.
put() {
	local file="$1" tmp
	tmp=$(mktemp)
	cat >"$tmp"
	if [ -e "$file" ] && cmp -s "$tmp" "$file"; then
		[ "$DRY" = 1 ] || { [ -n "$(manifest_sha "$file")" ] || manifest_set "$file"; }
		rm -f "$tmp"; return 0
	fi
	if [ -e "$file" ] && [ "$(manifest_sha "$file")" != "$(sha_of "$file")" ]; then
		if [ "$DRY" = 1 ]; then
			say "would keep your $(rel_of "$file") and write the kit's version to $(rel_of "$file").kit-new"
		else
			cat "$tmp" >"$file.kit-new"
			NEWFILES=$((NEWFILES + 1))
			say "warning: $(rel_of "$file") already exists and is not the version this kit wrote, so it is yours and I left it untouched. The kit's version is in $(rel_of "$file").kit-new. Compare them, copy over what you want, then delete the .kit-new file."
		fi
		rm -f "$tmp"; return 0
	fi
	if [ "$DRY" = 1 ]; then say "would write: $(rel_of "$file")"; rm -f "$tmp"; return 0; fi
	mkdir -p "$(dirname "$file")"
	cat "$tmp" >"$file"; rm -f "$tmp"
	[ ! -d "$REPO/.agents" ] || manifest_set "$file"
}

# Shell-safe value for a double-quoted assignment.
q() { printf '%s' "$1" | sed 's/[\\"$`]/\\&/g'; }

abs_repo() {
	local d="${1:-}"
	[ -n "$d" ] || usage
	[ -d "$d" ] || die "not a folder: $d"
	d="$(cd "$d" && pwd)"
	git -C "$d" rev-parse --show-toplevel >/dev/null 2>&1 || die "not a git repository: $d"
	git -C "$d" rev-parse --show-toplevel
}

stack_of() {
	local d="$1"
	if [ -f "$d/package.json" ]; then echo node
	elif [ -f "$d/pom.xml" ]; then echo maven
	elif [ -f "$d/build.gradle" ] || [ -f "$d/build.gradle.kts" ]; then echo gradle
	elif [ -f "$d/go.mod" ]; then echo go
	elif [ -f "$d/pyproject.toml" ] || [ -f "$d/requirements.txt" ]; then echo python
	fi
}

# A TypeScript project: tsconfig.json and typescript in package.json.
ts_project() { [ -f "$1/tsconfig.json" ] && jq -e '((.devDependencies // {}) + (.dependencies // {})) | has("typescript")' "$1/package.json" >/dev/null 2>&1; }

# Package manager of a JS folder, from its lock files: pnpm, yarn (alone or newer than package-lock.json), else npm.
pm_of() {
	local d="$1"
	if [ -f "$d/pnpm-lock.yaml" ] && [ ! -f "$d/package-lock.json" ]; then echo pnpm
	elif [ -f "$d/yarn.lock" ] && { [ ! -f "$d/package-lock.json" ] || [ "$d/yarn.lock" -nt "$d/package-lock.json" ]; }; then echo yarn
	else echo npm; fi
}

# jq helpers that read package.json scripts by meaning. exs() expands "npm run x" references, so a
# script that calls other scripts is judged by everything it runs.
JQ_LIB='
def ex($pkg; $str; $d):
	$str + " " + (if $d > 0 then ([$str | scan("(?:npm run|yarn run|yarn|pnpm run|pnpm)(?: -s| --silent)? ([A-Za-z0-9:_-]+)") | .[0]] | map(ex($pkg; ($pkg.scripts[.] // ""); $d - 1)) | join(" ")) else "" end);
def exs($pkg; $name): ex($pkg; ($pkg.scripts[$name] // ""); 4);
def real($pkg; $s): (($pkg.scripts[$s] // "") | . != "" and (contains("no test specified") | not));
def is_watch($t): ($t | test("--watch|--watchAll(?!=false)|\\bvitest\\b(?! (run|bench|--run))|react-scripts test(?!.*--watchAll=false)"));
def test_choice($pkg): ([("test:once", "test:run", "test", "test:ci", "test:unit") | select(real($pkg; .) and (is_watch(exs($pkg; .)) | not))] | first) // null;
def has_runner($pkg): ((($pkg.devDependencies // {}) + ($pkg.dependencies // {})) | keys | any(. == "jest" or . == "vitest" or . == "mocha" or . == "react-scripts" or . == "@testing-library/react"));
'

# The npm script that runs every test once, without watch mode. Empty when none is safe.
test_script_of() { jq -r "$JQ_LIB"' test_choice(.) // empty' "$1/package.json" 2>/dev/null; }

# Scripts that need another environment (browser, server, database): run only in the ci profile.
env_steps_of() {
	jq -r '(.scripts // {}) | keys[] | select(test("^(test:)?(e2e|integration|it)(:.*)?$|^(cypress|playwright)"))' "$1/package.json" 2>/dev/null \
		| while IFS= read -r n; do printf '%s@ci=npm run %s;' "$n" "$n"; done | sed 's/;$//'
}

# Verification steps ("name=command;..."), run in the area folder. $2 = check mode (no file changes).
steps_for() {
	local d="$1" check="${2:-0}" st s out="" ts es
	st=$(stack_of "$d")
	case "$st" in
	node)
		# a script counts only when it exists and is not the npm placeholder ("no test specified")
		has() { jq -e --arg s "$1" '(.scripts[$s] // "") | . != "" and (contains("no test specified") | not)' "$d/package.json" >/dev/null 2>&1; }
		if [ "$check" = 1 ]; then
			has check && out="check=npm run check"
		else
			has format && out="format=npm run format"
		fi
		has lint && out="${out:+$out;}lint=npm run lint"
		# a typecheck step only when lint does not already run tsc
		if has typecheck; then
			out="${out:+$out;}typecheck=npm run typecheck"
		elif ts_project "$d" && ! jq -e "$JQ_LIB"' exs(.; "lint") | test("tsc")' "$d/package.json" >/dev/null 2>&1; then
			out="${out:+$out;}typecheck=npx tsc --noEmit"
		fi
		ts=$(test_script_of "$d")
		[ -z "$ts" ] || out="${out:+$out;}test=npm run $ts"
		if [ -z "$ts" ] && ! has typecheck && ! ts_project "$d" && has build; then
			out="${out:+$out;}build=npm run build"
		fi
		es=$(env_steps_of "$d")
		[ -z "$es" ] || out="${out:+$out;}$es"
		# nothing usable yet: the install adds a verify script (lint tooling), so point at it
		[ -n "$out" ] || out="verify=npm run verify"
		;;
	maven)
		if [ -x "$d/mvnw" ]; then out="build=./mvnw -q verify"; else out="build=mvn -q verify"; fi
		;;
	gradle)
		if [ -x "$d/gradlew" ]; then out="build=./gradlew check"; else out="build=gradle check"; fi
		;;
	go)
		out="vet=go vet ./..."
		# the repo's own test entry point wins: a root Makefile `test` target that runs this area
		local root mk_test=""
		root=$(git -C "$d" rev-parse --show-toplevel 2>/dev/null || echo "$d")
		if [ "$root" != "$d" ] && [ -f "$root/Makefile" ] && awk -v p="$(basename "$d")" '/^test:/ { t = 1; next } t && /^[^\t]/ { t = 0 } t && index($0, p) { f = 1 } END { exit !f }' "$root/Makefile"; then
			mk_test="make -C $(printf '%s' "${d#"$root"/}" | sed 's#[^/][^/]*#..#g') test"
		fi
		# testcontainers needs a container runtime: without one the step is skipped, not failed
		local needs=""
		grep -q 'testcontainers' "$d/go.mod" 2>/dev/null && needs="?docker|podman"
		out="$out;test$needs=${mk_test:-go test ./...}"
		;;
	python) out="test=python -m pytest" ;;
	esac
	printf '%s' "$out"
}

first_heading() { sed -n 's/^# *//p' "$1" | head -1 | cut -c1-80; }

# ---------- detect ----------

cmd_detect() {
	local repo out="" 
	repo=$(abs_repo "${1:-}"); shift || true
	while [ $# -gt 0 ]; do
		case "$1" in
		--out) out="${2:?--out needs a file}"; shift 2 ;;
		*) die "unknown option: $1" ;;
		esac
	done
	[ -n "$out" ] || out="$repo/.agents/answers.json"

	# areas
	local areas='[]' d name st path questions='[]' es
	local cands="."
	for d in "$repo"/*/; do
		d="${d%/}"; name=$(basename "$d")
		case "$name" in node_modules | .git | .agents | docs | dist | build | target | vendor) continue ;; esac
		cands="$cands $name"
	done
	for path in $cands; do
		d="$repo/$path"
		[ "$path" = "." ] && d="$repo"
		st=$(stack_of "$d")
		[ -n "$st" ] || continue
		if [ "$path" = "." ]; then name=$(basename "$repo" | tr -c 'A-Za-z0-9\n' '_'); else name=$(printf '%s' "$path" | tr -c 'A-Za-z0-9\n' '_'); fi
		local ts="" v c
		v=$(steps_for "$d" 0); c=$(steps_for "$d" 1)
		if [ "$st" = node ]; then
			ts=$(test_script_of "$d")
			# a test script exists, or a runner is installed, but nothing runs the tests once: ask
			if [ -z "$ts" ] && jq -e "$JQ_LIB"' has_runner(.) or ((.scripts.test // "") | . != "" and (contains("no test specified") | not))' "$d/package.json" >/dev/null 2>&1; then
				questions=$(printf '%s' "$questions" | jq -c --arg a "$name" --arg t "$(jq -r '.scripts.test // "none"' "$d/package.json")" \
					'. + [{area:$a, key:"testScript", question:("No npm script runs the tests once without watch mode (script test is: " + $t + "). Which npm script, or command, runs all tests once?"), assumption:"add no test step to verify and say so"}]')
			fi
			# the compound `npm run verify` is the single entry point; the install builds or extends it
			es=$(env_steps_of "$d")
			v="verify=npm run verify${es:+;$es}"; c="$v"
		fi
		local fig=false; [ -f "$d/.agents/scripts/figma.sh" ] && fig=true
		areas=$(printf '%s' "$areas" | jq -c --arg n "$name" --arg p "$path" --arg s "$st" --arg t "$ts" --argjson fig "$fig" \
			--arg v "$v" --arg c "$c" \
			'. + [{name:$n, path:$p, stack:$s, verify:$v, verifyCheck:(if $c == $v then "" else $c end), testScript:(if $t == "" then null else $t end), figma:$fig, lintTooling:($s == "node")}]')
	done

	# migrations
	local mig="" m
	for m in db/migration db/migrations migrations src/main/resources/db/migration src/main/resources/db/changelog; do
		if [ -d "$repo/$m" ]; then mig="$m"; break; fi
		for d in "$repo"/*/; do
			[ -d "${d}$m" ] && { mig="$(basename "${d%/}")/$m"; break 2; }
		done
	done

	# docs
	local docs='[]' f rel area desc n
	while IFS= read -r f; do
		[ -n "$f" ] || continue
		rel="${f#"$repo"/}"
		area=all
		n=$(printf '%s' "$areas" | jq -r 'length')
		if [ "$n" = 1 ]; then area=$(printf '%s' "$areas" | jq -r '.[0].name'); fi
		for path in $(printf '%s' "$areas" | jq -r '.[] | select(.path != ".") | .path'); do
			case "$rel" in "$path"/*) area=$(printf '%s' "$areas" | jq -r --arg p "$path" '.[] | select(.path == $p) | .name') ;; esac
		done
		for path in $(printf '%s' "$areas" | jq -r '.[].name'); do
			case "$(basename "$rel" | tr '[:upper:]' '[:lower:]')" in *"$(printf '%s' "$path" | tr '[:upper:]' '[:lower:]')"*) area="$path" ;; esac
		done
		desc=$(first_heading "$f")
		docs=$(printf '%s' "$docs" | jq -c --arg p "$rel" --arg a "$area" --arg d "$desc" '. + [{path:$p, area:$a, description:$d}]')
	done < <(find "$repo" -maxdepth 4 -type f \( -iname '*architecture*.md' -o -iname '*structure*.md' -o -iname '*rules*.md' -o -iname '*conventions*.md' -o -path '*/.agents/*.md' -o -path '*/.agents/rules/*.md' \) \
		-not -path '*/node_modules/*' -not -path '*/.git/*' -not -path '*/.agents/commands/*' -not -path '*/.agents/logs/*' \
		-not -path '*/.agents/README.md' -not -path '*/.agents/features.md' -not -name '*.kit-new' -not -path '*/.agents/*/README.md' | sort | head -16)
	[ "$docs" != '[]' ] || say "no architecture or rules docs found. /setup-agents will offer to write a stub for each area (never without your yes)."

	# an existing features.md whose area column does not use the area names
	if [ -f "$repo/.agents/features.md" ]; then
		local used unknown
		used=$(awk -F'|' 'NR > 2 && /^\|/ { gsub(/ /, "", $3); if ($3 != "" && $3 != "area" && $3 !~ /^-+$/) print $3 }' "$repo/.agents/features.md" | sort -u)
		unknown=$(for u in $used; do printf '%s' "$areas" | jq -e --arg u "$u" 'any(.[]; .name == $u)' >/dev/null || printf '%s ' "$u"; done)
		if [ -n "$unknown" ]; then
			questions=$(printf '%s' "$questions" | jq -c --arg u "${unknown% }" --arg a "$(printf '%s' "$areas" | jq -r '[.[].name] | join(", ")')" \
				'. + [{area:"all", key:"features.area", question:(".agents/features.md uses the area names " + $u + ", but the areas are " + $a + ". Welcome and /feature filter by area name. Rename them in features.md (for example FE to frontend)?"), assumption:"rename in features.md after a yes; until then those features show only in the root welcome"}]')
		fi
	fi

	# feature list candidates
	local cand='[]'
	for f in docs/features/README.md FEATURES.md docs/FEATURES.md; do
		[ -f "$repo/$f" ] && cand=$(printf '%s' "$cand" | jq -c --arg f "$f" '. + [$f]')
	done

	# agents
	local ag='[]'
	{ [ -d "$repo/.claude" ] || command -v claude >/dev/null 2>&1; } && ag=$(printf '%s' "$ag" | jq -c '. + ["claude"]')
	{ [ -d "$repo/.opencode" ] || command -v opencode >/dev/null 2>&1; } && ag=$(printf '%s' "$ag" | jq -c '. + ["opencode"]')
	{ [ -d "$repo/.kiro" ] || command -v kiro-cli >/dev/null 2>&1; } && ag=$(printf '%s' "$ag" | jq -c '. + ["kiro"]')
	[ "$ag" != '[]' ] || ag='["claude","opencode"]'

	local sub
	sub=$(printf '%s' "$areas" | jq '[.[] | select(.path != ".")] | length > 0')

	local md=AGENTS.md
	[ -f "$repo/AGENTS.md" ] || [ ! -f "$repo/CLAUDE.md" ] || md=CLAUDE.md

	# context limit: look where the agents keep it. Unknown stays null and /setup-agents asks.
	local ctx_limit="" ctx_src=""
	if [ -n "${AGENT_CONTEXT_LIMIT:-}" ]; then
		ctx_limit="$AGENT_CONTEXT_LIMIT"; ctx_src="env AGENT_CONTEXT_LIMIT"
	else
		local cf m
		for cf in "$repo/.claude/settings.json" "$repo/.claude/settings.local.json" "$HOME/.claude/settings.json"; do
			[ -f "$cf" ] || continue
			m=$(jq -r '.model // empty' "$cf" 2>/dev/null)
			case "$m" in *"[1m]"*) ctx_limit=1000000; ctx_src="$cf (model $m)"; break ;; esac
		done
		if [ -z "$ctx_limit" ]; then
			for cf in "$repo/opencode.json" "$HOME/.config/opencode/opencode.json"; do
				[ -f "$cf" ] || continue
				m=$(jq -r '[.. | objects | .limit?.context? | select(type == "number")] | min // empty' "$cf" 2>/dev/null)
				[ -z "$m" ] || { ctx_limit="$m"; ctx_src="$cf (limit.context)"; break; }
			done
		fi
	fi

	mkdir -p "$(dirname "$out")"
	jq -n --arg ctxl "$ctx_limit" --arg ctxs "$ctx_src" --argjson questions "$questions" --argjson agents "$ag" --argjson areas "$areas" --arg mig "$mig" --argjson docs "$docs" \
		--argjson cand "$cand" --argjson sub "$sub" --arg md "$md" \
		--arg kiro "$(basename "$repo" | tr '[:upper:]' '[:lower:]' | tr -c 'a-z0-9\n' '-')" '{
		"_help": "Edit, then run: install.sh apply <repo>. Each section answers one question of /setup-agents.",
		agents: $agents,
		questions: $questions,
		startInAreaFolders: $sub,
		areas: $areas,
		migrationsPath: (if $mig == "" then null else $mig end),
		docs: $docs,
		features: { mode: "create", existingFile: null, candidates: $cand },
		agentsMd: { file: $md },
		kiroAgentName: $kiro,
		ignoreLogs: false,
		contextGuard: {
			enabled: true,
			limit: (if $ctxl == "" then null else ($ctxl | tonumber) end),
			limitSource: (if $ctxs == "" then null else $ctxs end),
			warnPct: 80
		}
	}' >"$out"
	say "wrote $out"
	jq -r '"agents: " + (.agents | join(", ")),
		"areas: " + ((.areas | map(.name + " (" + .stack + ", path " + .path + ")")) | join("; ")),
		"migrations: " + (.migrationsPath // "none found"),
		"docs: " + ((.docs | map(.path)) | join(", ")),
		"feature list candidates: " + ((.features.candidates) | join(", ")),
		"context limit: " + (if .contextGuard.limit then ((.contextGuard.limit | tostring) + " tokens, from " + .contextGuard.limitSource) else "not found (ask the user)" end)' "$out"
}

# ---------- apply ----------

managed_block() {
	local file="$1" block="$KIT/templates/agents-block.md" tmp
	if [ ! -f "$file" ]; then
		{ printf '# %s\n\n' "$(basename "$REPO")"; cat "$block"; } | put "$file"
		return
	fi
	if grep -q '<!-- i-love-my-tokens-stack:start -->' "$file"; then
		[ "$DRY" = 1 ] && { say "would update block in: $file"; return; }
		tmp=$(mktemp)
		awk -v blockfile="$block" '
			/<!-- i-love-my-tokens-stack:start -->/ { while ((getline line < blockfile) > 0) print line; skip = 1; next }
			/<!-- i-love-my-tokens-stack:end -->/ { skip = 0; next }
			!skip { print }' "$file" >"$tmp"
		cat "$tmp" >"$file"; rm -f "$tmp"
		say "updated the managed block in $(rel_of "$file") (only the text between the i-love-my-tokens-stack markers; the rest is yours)"
	else
		[ "$DRY" = 1 ] && { say "would append a managed block to: $(rel_of "$file") (your text stays, the block is added at the end)"; return; }
		{ printf '\n'; cat "$block"; } >>"$file"
		say "added a managed block to the end of $(rel_of "$file"). Your text is unchanged. The block points agents to the kit's commands."
	fi
}

# Add a hook entry to a Claude Code settings file, replacing earlier kit entries of the same event.
claude_settings() {
	local dir="$1" depth="$2" verify="$3" guard="${4:-false}" prefix="" i file tmp
	for ((i = 0; i < depth; i++)); do prefix="../$prefix"; done
	prefix="\"\$CLAUDE_PROJECT_DIR\"/${prefix}.agents/hooks"
	file="$dir/.claude/settings.json"
	if [ "$DRY" = 1 ]; then say "would merge hooks into: $file"; return; fi
	mkdir -p "$dir/.claude"
	[ -s "$file" ] || echo '{}' >"$file"
	tmp=$(mktemp)
	jq --arg p "$prefix" --argjson verify "$verify" --argjson guard "$guard" '
		def add($ev; $cmd; $timeout):
			.hooks[$ev] = (((.hooks[$ev] // []) | map(select(((.hooks // []) | map(.command // "") | map(test("\\.agents/hooks/(claude-session-start|prompt-submit|claude-stop|claude-context-guard)")) | any) | not)))
				+ [{hooks: [{type: "command", command: $cmd} + (if $timeout > 0 then {timeout: $timeout} else {} end)]}]);
		.hooks = (.hooks // {})
		| add("SessionStart"; $p + "/claude-session-start.sh"; 0)
		| add("UserPromptSubmit"; $p + "/prompt-submit.sh claude"; 0)
		| (if $verify then add("Stop"; $p + "/claude-stop.sh"; 300) else . end)
		| (if $guard then .hooks.Stop = (((.hooks.Stop // []) | map(select(((.hooks // []) | map(.command // "") | map(contains("claude-context-guard")) | any) | not))) + [{hooks: [{type: "command", command: ($p + "/claude-context-guard.sh")}]}]) else . end)' "$file" >"$tmp" || { rm -f "$tmp"; die "cannot merge $file"; }
	cat "$tmp" >"$file"; rm -f "$tmp"
}

link_commands() {
	local tooldir="$1" name="${2:-commands}" target="$REPO/$1/${2:-commands}" f
	act mkdir -p "$REPO/$tooldir"
	if [ -L "$target" ]; then
		if [ "$(readlink "$target")" = "../.agents/commands" ] || [ "$(cd "$target" 2>/dev/null && pwd -P)" = "$(cd "$REPO/.agents/commands" && pwd -P)" ]; then return 0; fi
		say "warning: $tooldir/$name is a link to $(readlink "$target"), not to .agents/commands. I left it as it is, because replacing it would remove your link. The kit's commands are in .agents/commands: point the link there or copy them over."
		return 0
	elif [ -d "$target" ]; then
		# a real folder with your own commands: add the kit's commands next to them, never over them
		for f in "$REPO"/.agents/commands/*; do [ -f "$f" ] && put "$target/$(basename "$f")" <"$f"; done
		return 0
	fi
	if [ "$COPY_LINKS" = 1 ]; then
		act cp -R "$REPO/.agents/commands" "$target"
	else
		act ln -s ../.agents/commands "$target"
	fi
}

cmd_apply() {
	REPO=$(abs_repo "${1:-}"); shift || true
	local answers=""
	while [ $# -gt 0 ]; do
		case "$1" in
		--answers) answers="${2:?--answers needs a file}"; shift 2 ;;
		--dry-run) DRY=1; shift ;;
		--copy-links) COPY_LINKS=1; shift ;;
		--regen-config) REGEN=1; shift ;;
		*) die "unknown option: $1" ;;
		esac
	done
	[ -n "$answers" ] || answers="$REPO/.agents/answers.json"
	if [ ! -f "$answers" ]; then
		say "no answers file; using detected defaults"
		answers=$(mktemp)
		cmd_detect "$REPO" --out "$answers" >/dev/null
	fi
	jq -e . "$answers" >/dev/null 2>&1 || die "answers file is not valid JSON: $answers"

	local A="$REPO/.agents"
	say "installing i-love-my-tokens-stack $(cat "$KIT/VERSION") into $REPO"

	# 1. core files owned by the kit
	act mkdir -p "$A"
	local cf
	while IFS= read -r cf; do put "$A/${cf#"$KIT/core/"}" <"$cf"; done < <(find "$KIT/core" -type f | sort)
	[ "$DRY" = 1 ] || chmod +x "$A"/scripts/*.sh "$A"/hooks/*.sh 2>/dev/null || true
	cat "$KIT/templates/README.md.tmpl" | put "$A/README.md"
	printf '%s\n' "$(cat "$KIT/VERSION")" | put "$A/.kit-version"

	# 2. modules
	local name path
	while IFS=$'\t' read -r name path; do
		[ -n "$name" ] || continue
		act mkdir -p "$REPO/$path/.agents/scripts"
		put "$REPO/$path/.agents/scripts/figma.sh" <"$KIT/modules/figma/figma.sh"
		[ "$DRY" = 1 ] || chmod +x "$REPO/$path/.agents/scripts/figma.sh"
	done < <(jq -r '.areas[] | select(.figma == true) | [.name, .path] | @tsv' "$answers")

	# 3. config.env (yours: created once)
	if [ ! -f "$A/config.env" ] || [ "$REGEN" = 1 ]; then
		{
			echo "# Generated by i-love-my-tokens-stack. Yours: edit freely. Rewritten only with install.sh apply --regen-config."
			echo "# AREAS: name=path. VERIFY_<name>: steps \"step=command;step=command\", run in the area folder."
			printf 'AREAS="%s"\n' "$(jq -r '[.areas[] | .name + "=" + .path] | join(" ")' "$answers")"
			while IFS=$'\t' read -r name verify check; do
				[ -n "$name" ] || continue
				printf 'VERIFY_%s="%s"\n' "$name" "$(q "$verify")"
				[ -z "$check" ] || printf 'VERIFY_%s_CHECK="%s"\n' "$name" "$(q "$check")"
			done < <(jq -r '.areas[] | [.name, (.verify // ""), (.verifyCheck // "")] | @tsv' "$answers")
			printf 'MIGRATIONS_PATH="%s"\n' "$(q "$(jq -r '.migrationsPath // ""' "$answers")")"
			echo '# Context guard: warn and write a handoff at CONTEXT_WARN_PCT percent of CONTEXT_LIMIT tokens.'
			printf 'CONTEXT_LIMIT="%s"\n' "$(jq -r '.contextGuard.limit // ""' "$answers")"
			printf 'CONTEXT_WARN_PCT="%s"\n' "$(jq -r '.contextGuard.warnPct // 80' "$answers")"
			echo 'DOCS="'"$(jq -r '.docs[] | .path + "|" + .area + "|" + (.description // "")' "$answers" | while IFS= read -r l; do q "$l"; printf '\n'; done)"'"'
		} | put "$A/config.env"
	else
		say "kept $A/config.env (yours). Use --regen-config to rewrite it from the answers."
	fi

	# 4. features.md (yours: created once)
	if [ ! -f "$A/features.md" ]; then put "$A/features.md" <"$KIT/templates/features.md.tmpl"; else say "kept $A/features.md (yours)"; fi

	# 5. answers.json (yours)
	if [ "$answers" != "$A/answers.json" ]; then jq . "$answers" | put "$A/answers.json"; fi

	# 6. AGENTS.md block
	local mdfile
	mdfile="$REPO/$(jq -r '.agentsMd.file // "AGENTS.md"' "$answers")"
	managed_block "$mdfile"

	# 7. agent adapters
	local verify_any agents sub
	verify_any=$(jq '[.areas[] | select((.verify // "") != "")] | length > 0' "$answers")
	agents=$(jq -r '.agents[]' "$answers")
	sub=$(jq -r '.startInAreaFolders' "$answers")
	local guard
	guard=$(jq -r '.contextGuard.enabled // false' "$answers")

	for ag in $agents; do
		case "$ag" in
		claude)
			link_commands .claude
			claude_settings "$REPO" 0 "$verify_any" "$guard"
			if [ "$sub" = true ]; then
				while IFS=$'\t' read -r path depth; do
					[ "$path" = "." ] || claude_settings "$REPO/$path" "$depth" "$verify_any" "$guard"
				done < <(jq -r '.areas[] | [.path, (.path | split("/") | length)] | @tsv' "$answers")
			fi
			if [ "$(basename "$mdfile")" = AGENTS.md ] && [ ! -f "$REPO/CLAUDE.md" ]; then
				printf '@AGENTS.md\n' | put "$REPO/CLAUDE.md"
			fi
			;;
		opencode)
			link_commands .opencode
			printf 'export { SessionStart } from "../../.agents/hooks/opencode-session-start.js";\n' | put "$REPO/.opencode/plugins/session-start.js"
			if [ "$guard" = true ]; then
				printf 'export { ContextGuard } from "../../.agents/hooks/opencode-context-guard.js";\n' | put "$REPO/.opencode/plugins/context-guard.js"
			fi
			if [ "$verify_any" = true ]; then
				printf 'export { VerifyOnIdle } from "../../.agents/hooks/opencode-verify.js";\n' | put "$REPO/.opencode/plugins/verify.js"
			fi
			;;
		kiro)
			link_commands .kiro prompts
			kiro_agent "$answers" "$verify_any"
			# Kiro looks for .kiro/ only in the folder where it starts: link the same prompts and agents into each area.
			if [ "$sub" = true ]; then
				while IFS=$'\t' read -r path depth; do
					[ "$path" = "." ] && continue
					up="../"; for ((i = 0; i < depth; i++)); do up="../$up"; done
					act mkdir -p "$REPO/$path/.kiro"
					for item in prompts agents; do
						if [ -d "$REPO/$path/.kiro/$item" ] && [ ! -L "$REPO/$path/.kiro/$item" ]; then
							say "warning: $path/.kiro/$item is a real folder; left as it is. Copy the kit's files there to use them from $path/."
						else
							act ln -sfn "${up}.kiro/$item" "$REPO/$path/.kiro/$item"
						fi
					done
				done < <(jq -r '.areas[] | [.path, (.path | split("/") | length)] | @tsv' "$answers")
			fi
			;;
		*) say "warning: unknown agent in answers: $ag" ;;
		esac
	done

	# 8. .gitignore
	gitignore_add ".agents/tmp/"
	[ "$(jq -r '.ignoreLogs' "$answers")" != true ] || gitignore_add ".agents/logs/"

	# 9. JS lint tooling (eslint, prettier, husky pre-commit running `npm run verify`) for node areas
	# git has one core.hooksPath, so the first area owns husky and its hook runs the others too
	local owner=""
	local tscript
	while IFS=$'\t' read -r name path tscript; do
		[ -n "$name" ] || continue
		[ -n "$owner" ] || owner="$path"
		ensure_js_tooling "$name" "$path" "$owner" "$tscript"
	done < <(jq -r '.areas[] | select(.stack == "node" and .lintTooling != false) | [.name, .path, (.testScript // "")] | @tsv' "$answers")

	# 10. git pre-commit for areas husky does not cover (non-Node stacks, or lintTooling off)
	if [ "$(jq '[.areas[] | select(.stack != "node" or .lintTooling == false) | select((.verify // "") != "")] | length > 0' "$answers")" = true ]; then
		ensure_git_hook "$answers"
	fi

	# instructions in prose that a script could run for the agent
	local pa pp ref refs vtxt
	while IFS=$'\t' read -r pa pp; do
		[ -f "$REPO/$pp/package.json" ] || continue
		vtxt=$(jq -r "$JQ_LIB"' exs(.; "verify")' "$REPO/$pp/package.json" 2>/dev/null)
		refs=$({ grep -ho 'npm run [A-Za-z0-9:_-]*' "$mdfile" 2>/dev/null || true; } | sed 's/npm run //' | sort -u)
		for ref in $refs; do
			[ "$ref" != verify ] || continue
			jq -e --arg r "$ref" '.scripts | has($r)' "$REPO/$pp/package.json" >/dev/null 2>&1 || continue
			case "$vtxt" in *"npm run $ref"*) ;; *)
				suggest "$(basename "$mdfile") tells the agent to run 'npm run $ref' by hand. A script is more reliable than a sentence: if it should run before the agent reports done, add it to the verify script in $pp/package.json. Mutating commands (for example lint:fix) are better left out of verify." ;;
			esac
		done
	done < <(jq -r '.areas[] | select(.stack == "node") | [.name, .path] | @tsv' "$answers")

	if [ -n "$SUGGESTIONS" ]; then
		say ""
		say "Suggestions. I changed none of these, they are yours to decide:"
		printf '%s' "$SUGGESTIONS"
	fi
	[ "$NEWFILES" = 0 ] || say "$NEWFILES file(s) of yours were kept as they are; the kit's versions are in *.kit-new next to them."
	say "done. Next: fill .agents/features.md (run /setup-agents), then: $KIT/install.sh doctor $REPO"
}

gitignore_add() {
	local line="$1" gi="$REPO/.gitignore"
	[ "$DRY" = 1 ] && { say "would ensure .gitignore has: $line"; return; }
	[ -f "$gi" ] && grep -qxF "$line" "$gi" && return 0
	printf '\n%s\n' "$line" >>"$gi"
}

kiro_agent() {
	local answers="$1" name file tmp cmd
	name=$(jq -r '.kiroAgentName // "i-love-my-tokens-stack"' "$answers")
	file="$REPO/.kiro/agents/$name.json"
	cmd='bash "$(git rev-parse --show-toplevel)/.agents/hooks/prompt-submit.sh" kiro'
	if [ "$DRY" = 1 ]; then say "would write Kiro agent: $file"; else
		mkdir -p "$(dirname "$file")"
		[ -s "$file" ] || jq -n --arg n "$name" '{name: $n, description: "Agent with session welcome, restate question and plain explanations.", tools: ["*"]}' >"$file"
		tmp=$(mktemp)
		jq --arg c "$cmd" '.hooks = (.hooks // {}) | .hooks.userPromptSubmit = (((.hooks.userPromptSubmit // []) | map(select((.command // "") | test("\\.agents/hooks/prompt-submit") | not))) + [{command: $c}])' "$file" >"$tmp" \
			|| { rm -f "$tmp"; die "cannot merge $file"; }
		cat "$tmp" >"$file"; rm -f "$tmp"
	fi
	# Make sure git keeps the agent file and the prompts link when .kiro/ is ignored.
	if [ "$DRY" != 1 ] && git -C "$REPO" check-ignore -q ".kiro/agents/$name.json" 2>/dev/null; then
		if grep -qxE '\.kiro/?' "$REPO/.gitignore" 2>/dev/null; then
			sed -i.bak -E 's#^\.kiro/?$#.kiro/*\n!.kiro/agents/\n!.kiro/prompts#' "$REPO/.gitignore" && rm -f "$REPO/.gitignore.bak"
			say "changed the .gitignore rule '.kiro/' to '.kiro/*' with exceptions for agents and prompts. Reason: git would otherwise ignore the Kiro agent file. Nothing else in .gitignore changed."
		else
			say "warning: .kiro/agents/$name.json is git-ignored by a rule I could not change. Add '!.kiro/agents/' to .gitignore."
		fi
	fi
	say "Kiro: start it with: kiro-cli chat --agent $name"
}

# Make sure a node area has eslint, prettier and a husky pre-commit hook that runs `npm run verify`.
# Adds only what is missing; existing configs and scripts win. Does not run npm install.
# JS areas. Adds only what is missing and never changes what exists:
#  - eslint, prettier, husky: added only when the repo has none of them (config file or dependency).
#    When they exist, nothing is added and the install only suggests.
#  - package.json: missing scripts are appended; an existing `verify` is extended with the checks it
#    lacks (format, lint, types, tests), judged by what its commands run. Nothing is removed or changed.
ensure_js_tooling() {
	local name="$1" path="$2" owner="$3" testscript="${4:-}" d="$REPO/$2" up="" seg prepare hook pj tmp added="" is_owner=0
	pj="$d/package.json"
	[ -f "$pj" ] || return 0
	[ "$path" = "$owner" ] && is_owner=1
	has_file() { local g; for g in "$@"; do compgen -G "$d/$g" >/dev/null && return 0; done; return 1; }
	has_dep() { jq -e --arg n "$1" '((.devDependencies // {}) + (.dependencies // {})) | has($n)' "$pj" >/dev/null 2>&1; }

	local has_eslint=0 has_prettier=0 has_husky=0
	{ has_file 'eslint.config.*' '.eslintrc*' || jq -e '.eslintConfig' "$pj" >/dev/null 2>&1 || has_dep eslint; } && has_eslint=1
	{ has_file '.prettierrc*' 'prettier.config.*' || jq -e '.prettier' "$pj" >/dev/null 2>&1 || has_dep prettier; } && has_prettier=1
	{ [ -d "$d/.husky" ] || has_dep husky || [ -n "$(git -C "$REPO" config core.hooksPath 2>/dev/null)" ]; } && has_husky=1
	[ "$has_eslint" = 0 ] || say "found eslint in $path: I add no eslint config or packages there."
	[ "$has_prettier" = 0 ] || say "found prettier in $path: I add no prettier config or packages there."
	[ "$has_husky" = 0 ] || say "found husky in $path: I add no husky package or prepare script there."

	if [ "$has_prettier" = 0 ]; then
		printf '{\n\t"singleQuote": true\n}\n' | put "$d/.prettierrc.json"; added="$added prettier-config"
		has_file '.prettierignore' || printf 'dist\nbuild\ncoverage\n' | put "$d/.prettierignore"
	fi
	if [ "$has_eslint" = 0 ]; then
		printf 'import js from "@eslint/js";\nimport globals from "globals";\n\nexport default [\n\t{ ignores: ["dist", "build", "coverage"] },\n\tjs.configs.recommended,\n\t{ languageOptions: { globals: { ...globals.node, ...globals.browser } } },\n];\n' | put "$d/eslint.config.mjs"
		added="$added eslint-config"
	fi

	# husky: hooks run from the git root, so cd into the area first
	if [ "$path" != "." ]; then
		IFS=/ read -ra segs <<<"$path"
		for seg in "${segs[@]}"; do up="../$up"; done
		prepare="cd ${up%/} && husky $path/.husky"
		hook="cd $path && npm run verify"
		other='(cd "$(git rev-parse --show-toplevel)/'"$path"'" && npm run verify) || exit 1'
	else
		prepare="husky"
		hook="npm run verify"
		other='(cd "$(git rev-parse --show-toplevel)" && npm run verify) || exit 1'
	fi
	if [ "$is_owner" = 1 ]; then
		if [ ! -f "$d/.husky/pre-commit" ]; then
			if [ "$has_husky" = 1 ] && [ -d "$d/.husky" ]; then
				suggest "$path/.husky exists without a pre-commit hook. Add one that runs: $hook"
			else
				printf '%s\n' "$hook" | put "$d/.husky/pre-commit"
				[ "$DRY" = 1 ] || chmod +x "$d/.husky/pre-commit"
				added="$added husky-pre-commit"
			fi
		elif ! grep -q 'verify' "$d/.husky/pre-commit"; then
			suggest "$path/.husky/pre-commit does not run verify, so the agent's checks and your commit checks can differ. Your hook was not changed. To run the full check on commit, add this line: $hook"
		fi
	else
		# another area owns husky: its hook runs this area's verify too
		local oh="$REPO/$owner/.husky/pre-commit"
		if [ -f "$oh" ] && ! grep -qF "/$path\" && npm run verify" "$oh"; then
			if grep -q 'verify' "$oh"; then
				if [ "$DRY" = 1 ]; then say "would add $path to the husky hook of $owner"; else printf '%s\n' "$other" >>"$oh"; added="$added husky-hook-of-$owner"; fi
			else
				suggest "$owner/.husky/pre-commit is yours and does not run verify. To check $path on commit, add: $other"
			fi
		fi
	fi

	# what `verify` already runs, as text: its npm scripts expanded, plus local script files it calls,
	# plus the npm scripts those files name (for example a loop over "lint" "typecheck" "test")
	local vtext="" ref names n
	vtext=$(jq -r "$JQ_LIB"' exs(.; "verify")' "$pj")
	names=$(jq -r '.scripts // {} | keys[]' "$pj")
	for ref in $(printf '%s' "$vtext" | grep -oE '(\./|\.\./|\.agents/|scripts/|bin/)[A-Za-z0-9_./-]+' | sort -u); do
		[ -f "$d/$ref" ] || continue
		vtext="$vtext $(cat "$d/$ref")"
		for n in $names; do
			grep -qE "([\"' ]|npm run )$n([\"' ]|$)" "$d/$ref" && vtext="$vtext $(jq -r --arg n "$n" "$JQ_LIB"' exs(.; $n)' "$pj")"
		done
	done
	tmp=$(mktemp)
	local ts=false add_eslint=false add_prettier=false add_husky=false
	ts_project "$d" && ts=true
	[ "$has_eslint" = 1 ] || add_eslint=true
	[ "$has_prettier" = 1 ] || add_prettier=true
	{ [ "$is_owner" = 1 ] && [ "$has_husky" = 0 ]; } && add_husky=true
	jq --arg vtext "$vtext" --arg prep "$prepare" --arg ts_name "$testscript" --argjson ts "$ts" --argjson addEslint "$add_eslint" \
		--argjson addPrettier "$add_prettier" --argjson addHusky "$add_husky" "$JQ_LIB"'
		def missing($defaults; $have): $defaults | with_entries(select(.key | in($have) | not));
		def cats($p): [
			{re: "prettier|biome (format|check)|dprint", script: (if ($p.scripts["format:check"] // "") != "" then "format:check" elif (($p.scripts.check // "") | test("prettier")) then "check" else "format:check" end)},
			{re: "eslint|biome|oxlint|\\bxo\\b", script: "lint"},
			{re: "tsc|vue-tsc", script: "typecheck"},
			{re: "jest|vitest|mocha|\\bava\\b|react-scripts test|node --test|karma", script: $ts_name}];
		.scripts = ((.scripts // {}) as $e | $e + missing(
			(if $addEslint then {lint: "eslint ."} else {} end)
			+ (if $addPrettier then {format: "prettier --write .", "format:check": "prettier --check ."} else {} end); $e))
		| (if $ts and (.scripts.typecheck // "") == "" and (.scripts["check-types"] // "") == "" and (.scripts["type-check"] // "") == ""
				and (((exs(.; "lint") + exs(.; "verify")) | test("tsc")) | not)
			then .scripts.typecheck = "tsc --noEmit" else . end)
		| (if $addHusky then .scripts.prepare = (if (.scripts.prepare // "") == "" or .scripts.prepare == "husky" then $prep else .scripts.prepare end) else . end)
		| . as $p
		| .scripts.verify = (reduce cats($p)[] as $c (($p.scripts.verify // "");
			. as $acc
			| (if $c.script == "typecheck" then ([("typecheck", "check-types", "type-check") | select(real($p; .))] | first) // "" else $c.script end) as $sname
			| if $sname == "" or (real($p; $sname) | not) then $acc
			  elif ((ex($p; $acc; 4) + " " + (if $acc == ($p.scripts.verify // "") then $vtext else "" end)) | test($c.re)) or ($acc | test("(npm run|yarn|pnpm( run)?) " + $sname + "( |&|;|$)")) then $acc
			  elif $acc == "" then "npm run " + $sname
			  else $acc + " && npm run " + $sname end)
			| if . == "" then "echo \"verify: no lint, type check or test script found in this folder\"" else . end)
		| .devDependencies = ((.devDependencies // {}) as $e | $e + missing(
			(if $addEslint then {"@eslint/js": "^9", eslint: "^9", globals: "^15"} else {} end)
			+ (if $addPrettier then {prettier: "^3"} else {} end)
			+ (if $addHusky then {husky: "^9"} else {} end); $e) | to_entries | sort_by(.key) | from_entries)' "$pj" >"$tmp" \
		|| { rm -f "$tmp"; die "cannot update $pj"; }

	local diff_s="" diff_d=""
	# same content, other layout: keep the file as it is, byte for byte
	if jq -n -e --slurpfile o "$pj" --slurpfile n "$tmp" '$o == $n' >/dev/null 2>&1; then cat "$pj" >"$tmp"; fi
	if ! cmp -s "$tmp" "$pj"; then
		diff_s=$(jq -rn --slurpfile o "$pj" --slurpfile n "$tmp" '[$n[0].scripts | to_entries[] | select($o[0].scripts[.key] != .value) | .key as $k | (if $o[0].scripts[.key] == null then "added " elif (.value | startswith($o[0].scripts[$k])) then "extended " else "changed (was: " + $o[0].scripts[.key] + ") " end) + .key + ": " + .value + (if .key == "prepare" and $o[0].scripts[.key] then " [reason: husky must start from the git root, the old form did not install the hooks]" else "" end)] | join("; ")')
		diff_d=$(jq -rn --slurpfile o "$pj" --slurpfile n "$tmp" '[($n[0].devDependencies // {}) | to_entries[] | select(($o[0].devDependencies // {})[.key] == null) | .key] | join(", ")')
		if [ "$DRY" = 1 ]; then
			say "would change $path/package.json (only additions): ${diff_s:-no scripts}${diff_d:+; new devDependencies: $diff_d}"
			rm -f "$tmp"
		else
			cat "$tmp" >"$pj"; rm -f "$tmp"
			added="$added package.json"
			say "$path/package.json, additions only: ${diff_s:-no scripts}${diff_d:+; new devDependencies: $diff_d}. Nothing existing was removed."
		fi
	else
		rm -f "$tmp"
	fi
	[ "$has_eslint" = 0 ] || [ "$(jq -r '.scripts.lint // ""' "$pj")" != "" ] || suggest "$path has eslint but no lint script, so verify cannot lint. Add a lint script that fits your config (for example: eslint 'src/**/*.ts?(x)')."
	[ "$has_prettier" = 0 ] || [ "$(jq -r '.scripts["format:check"] // ""' "$pj")" != "" ] || jq -e '.scripts // {} | any(.[]; test("prettier (--check|-c)"))' "$pj" >/dev/null 2>&1 || suggest "$path has prettier but no format:check script. Add one (prettier --check .) if you want formatting in verify."
	if [ "$is_owner" = 1 ] && [ "$has_husky" = 1 ] && [ "$DRY" != 1 ]; then
		jq -e '.scripts.prepare // "" | contains("husky")' "$pj" >/dev/null 2>&1 || say "warning: $path/package.json has a prepare script without husky. Your script was not changed. Add '$prepare' to it if you want husky installed."
	fi
	local pm; pm=$(pm_of "$d")
	[ -z "${diff_d:-}" ] || [ "$DRY" = 1 ] || say "new dev dependencies in $path. Run: (cd $path && $pm install)"
}

# Run .agents/hooks/git-pre-commit.sh on commit. Goes into an existing husky hook (husky owns
# core.hooksPath), else into .git/hooks/pre-commit. Never replaces a hook it did not write.
ensure_git_hook() {
	local answers="$1" line='"$(git rev-parse --show-toplevel)/.agents/hooks/git-pre-commit.sh" || exit 1' path f hooks_dir
	local found=0
	while read -r path; do
		f="$REPO/$path/.husky/pre-commit"
		[ -f "$f" ] || continue
		found=1
		grep -qF 'git-pre-commit.sh' "$f" || { [ "$DRY" = 1 ] && say "would add the git hook to: $f" || printf '%s\n' "$line" >>"$f"; }
	done < <(jq -r '.areas[] | select(.stack == "node" and .lintTooling != false) | .path' "$answers")
	[ "$found" = 0 ] || return 0
	hooks_dir=$(git -C "$REPO" rev-parse --path-format=absolute --git-path hooks)
	case "$hooks_dir" in */.husky/_)
		# husky v9 owns core.hooksPath; user hooks live one level up, in .husky/
		f="${hooks_dir%/_}/pre-commit"
		if [ -f "$f" ]; then
			grep -qF 'git-pre-commit.sh' "$f" || { [ "$DRY" = 1 ] && say "would add the git hook to: $(rel_of "$f")" || printf '%s\n' "$line" >>"$f"; }
		else
			suggest "$(rel_of "${hooks_dir%/_}") is your husky folder and has no pre-commit. To check the non-JavaScript areas on commit, create $(rel_of "$f") with this line: $line"
		fi
		return 0 ;;
	esac
	f="$hooks_dir/pre-commit"
	if [ -f "$f" ] && ! grep -qF 'git-pre-commit.sh' "$f"; then
		say "warning: $f exists. Add this line to it: $line"; return 0
	fi
	printf '#!/usr/bin/env bash\n%s\n' "$line" | put "$f"
	[ "$DRY" = 1 ] || chmod +x "$f"
}

# ---------- adopt ----------

# For a repo whose .agents/ files are older than the kit, or edited: list each *.kit-new with the size
# of the difference. With file names (or --all), take the kit's version: the original is kept as
# <file>.pre-kit, never deleted. Without --yes it only prints what it would do.
cmd_adopt() {
	REPO=$(abs_repo "${1:-}"); shift || true
	local all=0 yes=0 files=() f o n
	while [ $# -gt 0 ]; do
		case "$1" in
		--all) all=1; shift ;;
		--yes) yes=1; shift ;;
		-*) die "unknown option: $1" ;;
		*) files+=("$1"); shift ;;
		esac
	done
	if [ "$all" = 0 ] && [ "${#files[@]}" = 0 ]; then
		say "Files where your version and the kit's differ (lines changed):"
		while IFS= read -r f; do
			o="${f%.kit-new}"
			n=$(diff "$o" "$f" 2>/dev/null | grep -c '^[<>]' || true)
			say "  $(rel_of "$o")  $n  (diff: diff '$(rel_of "$o")' '$(rel_of "$f")')"
		done < <(find "$REPO" -name '*.kit-new' -not -path '*/node_modules/*' -not -path '*/.git/*' | sort)
		say "Take the kit's version: install.sh adopt <repo> <file>... --yes, or --all --yes. Your version is kept as <file>.pre-kit."
		return 0
	fi
	[ "$all" = 0 ] || while IFS= read -r f; do files+=("$(rel_of "${f%.kit-new}")"); done < <(find "$REPO" -name '*.kit-new' -not -path '*/node_modules/*' -not -path '*/.git/*' | sort)
	for o in "${files[@]}"; do
		o="${o#"$REPO"/}"; o="${o%.kit-new}"
		[ -f "$REPO/$o.kit-new" ] || { say "skip $o: no $o.kit-new"; continue; }
		if [ "$yes" = 0 ]; then say "would take the kit's $o (yours kept as $o.pre-kit)"; continue; fi
		cp -p "$REPO/$o" "$REPO/$o.pre-kit"
		cat "$REPO/$o.kit-new" >"$REPO/$o"; rm -f "$REPO/$o.kit-new"
		manifest_set "$REPO/$o"
		say "took the kit's $o. Yours is in $o.pre-kit"
	done
	[ "$yes" = 1 ] || say "Nothing changed. Add --yes to do it."
}

# ---------- update / doctor ----------

cmd_update() {
	local repo
	repo=$(abs_repo "${1:-}")
	[ -f "$repo/.agents/answers.json" ] || die "no .agents/answers.json in $repo. Run apply first."
	cmd_apply "$@"
}

cmd_doctor() {
	local repo fails=0 A
	repo=$(abs_repo "${1:-}")
	A="$repo/.agents"
	check() { # name command...
		local n="$1"; shift
		if "$@" >/dev/null 2>&1; then say "PASS $n"; else say "FAIL $n"; fails=$((fails + 1)); fi
	}
	check "config.env loads" bash -c ". '$A/scripts/lib/config.sh' && [ -n \"\$AREAS\" ]"
	check "welcome.sh runs" "$A/scripts/welcome.sh"
	check "feature.sh runs" "$A/scripts/feature.sh"
	check "git-context.sh runs" "$A/scripts/git-context.sh"
	check "scripts have valid syntax" bash -c "for f in '$A'/scripts/*.sh '$A'/scripts/lib/*.sh '$A'/hooks/*.sh; do bash -n \"\$f\" || exit 1; done"
	check "verify.sh --help runs" "$A/scripts/verify.sh" --help
	local name
	for name in $(bash -c ". '$A/scripts/lib/config.sh'; area_names"); do
		check "verification set for area: $name" bash -c ". '$A/scripts/lib/config.sh'; v=\"VERIFY_$name\"; [ -n \"\${!v:-}\" ]"
	done
	local jname jpath
	if [ -f "$A/answers.json" ]; then
		while IFS=$'\t' read -r jname jpath; do
			[ -n "$jname" ] || continue
			check "$jname: prettier config" bash -c "cd '$repo/$jpath' && { compgen -G '.prettierrc*' || compgen -G 'prettier.config.*' || jq -e .prettier package.json; }"
			check "$jname: eslint config" bash -c "cd '$repo/$jpath' && { compgen -G 'eslint.config.*' || compgen -G '.eslintrc*' || jq -e .eslintConfig package.json; }"
			check "$jname: npm script verify" jq -e '.scripts.verify' "$repo/$jpath/package.json"
			pat='^npm run verify'; [ "$jpath" = . ] || pat="$jpath\"? && npm run verify"
			if find "$repo" -maxdepth 4 -path "*/.husky/pre-commit" -not -path "*/node_modules/*" 2>/dev/null | grep -q .; then
				if find "$repo" -maxdepth 4 -path "*/.husky/pre-commit" -not -path "*/node_modules/*" | xargs grep -qsE -- "$pat"; then
					say "PASS $jname: a husky pre-commit runs its verify"
				else
					say "NOTE $jname: your husky pre-commit does not run verify. It is yours and was left as it is. Add: npm run verify"
				fi
			else
				if jq -e '.areas[] | select(.name == "'"$jname"'") | .huskyOwnedByRepo == true' "$A/answers.json" >/dev/null 2>&1 || [ -d "$repo/$jpath/.husky" ]; then
					say "NOTE $jname: your husky folder has no pre-commit, so commits are not verified. Add one that runs: npm run verify"
				else
					check "$jname: a husky pre-commit exists" false
				fi
			fi
			check "$jname: husky is active (npm install ran)" bash -c "git -C '$repo' config core.hooksPath | grep -q husky"
		done < <(jq -r '.areas[] | select(.stack == "node" and .lintTooling != false) | [.name, .path] | @tsv' "$A/answers.json")
	fi
	if [ -f "$A/answers.json" ] && [ "$(jq '[.areas[] | select(.stack != "node" or .lintTooling == false) | select((.verify // "") != "")] | length > 0' "$A/answers.json")" = true ]; then
		if (cd "$repo" && grep -rqF git-pre-commit.sh "$(git rev-parse --git-path hooks)/pre-commit" */.husky/pre-commit .husky/pre-commit 2>/dev/null); then
			say "PASS git pre-commit runs the kit hook for non-husky areas"
		elif git -C "$repo" config core.hooksPath 2>/dev/null | grep -q husky; then
			say "NOTE the git hooks are yours (husky). Non-JavaScript areas are not verified on commit until your pre-commit runs .agents/hooks/git-pre-commit.sh"
		else
			check "git pre-commit runs the kit hook for non-husky areas" false
		fi
	fi
	check "context guard limit is set (CONTEXT_LIMIT in config.env)" bash -c ". '$A/scripts/lib/config.sh'; [ -n \"\${CONTEXT_LIMIT:-}\" ]"
	local pending; pending=$(find "$repo" -name '*.kit-new' -not -path '*/node_modules/*' -not -path '*/.git/*' 2>/dev/null | wc -l | tr -d ' ')
	[ "$pending" = 0 ] || say "NOTE $pending *.kit-new file(s) wait for you: the kit's version of a file you own. Compare each with its original, copy what you want, delete the .kit-new file."
	check "task-key.sh runs" "$A/scripts/task-key.sh"
	check "explain.sh detects a request" bash -c "[ -n \"\$('$A/scripts/explain.sh' 'explain how it works')\" ]"
	check "explain.sh ignores a task" bash -c "[ -z \"\$('$A/scripts/explain.sh' 'rename the button')\" ]"
	check "prompt-submit.sh claude output is JSON" bash -c "echo '{\"session_id\":\"doctor\",\"prompt\":\"explain how this works please\"}' | '$A/hooks/prompt-submit.sh' claude | jq -e . "
	local f
	for f in "$repo"/.claude/settings.json "$repo"/*/.claude/settings.json; do
		[ -f "$f" ] && check "valid JSON: ${f#"$repo"/}" jq -e . "$f"
	done
	for f in "$repo"/.kiro/agents/*.json; do
		[ -f "$f" ] && check "valid JSON: ${f#"$repo"/}" jq -e . "$f"
	done
	if command -v bun >/dev/null 2>&1; then
		for f in "$repo"/.opencode/plugins/*.js; do
			[ -f "$f" ] && check "plugin loads: ${f#"$repo"/}" bash -c "cd '$(dirname "$f")' && bun -e \"import('./$(basename "$f")').then(m => { if (!Object.keys(m).length) process.exit(1) })\""
		done
	fi
	[ "$fails" = 0 ] && say "all checks passed" || { say "$fails check(s) failed"; exit 1; }
}

# ---------- main ----------

need git
need jq
cmd="${1:-}"
[ $# -gt 0 ] && shift
case "$cmd" in
detect) cmd_detect "$@" ;;
apply) cmd_apply "$@" ;;
update) cmd_update "$@" ;;
doctor) cmd_doctor "$@" ;;
adopt) cmd_adopt "$@" ;;
-h | --help) usage 0 ;;
*) usage ;;
esac
