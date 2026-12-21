#!/usr/bin/env bash
# Run the verification steps of an area, or of every area with changed files.
#
# Usage: verify.sh <area> [--check] [--profile local|ci]
#        verify.sh --changed [--check] [--profile local|ci]
#   Steps come from VERIFY_<area> in .agents/config.env ("name=command;name=command").
#   Each step runs in the area folder. Stops at the first failure, prints the tail
#   of its log, and exits 1. --check uses VERIFY_<area>_CHECK when it is set, so
#   no file changes. --changed prints nothing and exits 0 when no area changed.
#
#   Environments. A step label can say where the step runs and what it needs:
#     name@ci=cmd              runs only in the ci profile (name@local: only locally)
#     name?docker+DB_URL=cmd   runs only when `docker` is on the PATH and DB_URL is set
#     name?docker|podman=cmd   `|` means any of them. docker and podman count only when
#                              `<tool> info` answers (the daemon or machine is running)
#     name@ci?DB_URL=cmd       both
#   A step that cannot run here is reported as SKIP with the reason. It is not a
#   failure, and the final line then says the verification was not complete.
#   The profile is --profile, else $VERIFY_PROFILE, else ci when $CI is set, else local.
set -euo pipefail

here="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=lib/config.sh
. "$here/lib/config.sh"
cd "$ROOT"

check=0
target=""
profile="${VERIFY_PROFILE:-}"
[ -n "$profile" ] || { [ -n "${CI:-}" ] && profile=ci || profile=local; }
skipped=0
expect_profile=0
for arg in "$@"; do
	if [ "$expect_profile" = 1 ]; then profile="$arg"; expect_profile=0; continue; fi
	case "$arg" in
	--profile) expect_profile=1 ;;
	--check) check=1 ;;
	--changed) target="--changed" ;;
	-h | --help) sed -n '2,/^set -euo/p' "$0" | sed '$d; s/^# \{0,1\}//'; exit 0 ;;
	-*) echo "error: unknown option: $arg" >&2; exit 2 ;;
	*) target="$arg" ;;
	esac
done
[ -n "$target" ] || { echo "usage: verify.sh <area>|--changed [--check]" >&2; exit 2; }

run_area() {
	local name="$1" path var cv steps step cmd label log
	path=$(area_path "$name")
	[ -n "$path" ] || { echo "error: unknown area: $name" >&2; exit 2; }
	var="VERIFY_${name}"
	if [ "$check" = 1 ]; then
		cv="VERIFY_${name}_CHECK"
		[ -z "${!cv:-}" ] || var="$cv"
	fi
	steps="${!var:-}"
	[ -n "$steps" ] || { echo "no verification set for $name (VERIFY_$name in .agents/config.env)"; return 0; }
	IFS=';' read -ra list <<<"$steps"
	for step in "${list[@]}"; do
		label="${step%%=*}"
		cmd="${step#*=}"
		local full="$label" prof="" needs="" n missing=""
		label="${full%%[@?]*}"
		case "$full" in *@*) prof="${full#*@}"; prof="${prof%%\?*}" ;; esac
		case "$full" in *\?*) needs="${full#*\?}" ;; esac
		if [ -n "$prof" ] && [ "$prof" != "$profile" ]; then
			echo "SKIP $name:$label (runs only in the $prof profile; this run is $profile. Run: verify.sh $name --profile $prof)"
			skipped=$((skipped + 1)); continue
		fi
		if [ -n "$needs" ]; then
			IFS='+' read -ra need_list <<<"$needs"
			for n in "${need_list[@]}"; do
				local alt ok=0
				IFS='|' read -ra alts <<<"$n"
				for alt in "${alts[@]}"; do
					if [[ "$alt" =~ ^[A-Z][A-Z0-9_]*$ ]]; then [ -n "${!alt:-}" ] && ok=1
					elif [ "$alt" = docker ] || [ "$alt" = podman ]; then
						# a container runtime counts only when it answers, not when it is merely installed
						command -v "$alt" >/dev/null 2>&1 && "$alt" info >/dev/null 2>&1 && ok=1
					else command -v "$alt" >/dev/null 2>&1 && ok=1; fi
				done
				if [ "$ok" = 0 ]; then
					if [[ "$n" =~ ^[A-Z][A-Z0-9_|]*$ ]]; then missing="$missing $n (environment variable not set)"; else missing="$missing $n (not found, or not running)"; fi
				fi
			done
			if [ -n "$missing" ]; then
				echo "SKIP $name:$label (needs:$missing. Set it up, or run this step where it exists)"
				skipped=$((skipped + 1)); continue
			fi
		fi
		log=$(mktemp)
		if (cd "$ROOT/$path" && bash -c "$cmd") >"$log" 2>&1; then
			echo "PASS $name:$label"
			rm -f "$log"
		else
			echo "FAIL $name:$label"
			grep -v '(unchanged)' "$log" | tail -n 60
			rm -f "$log"
			exit 1
		fi
	done
}

if [ "$target" = "--changed" ]; then
	ran=0
	for name in $(area_names); do
		path=$(area_path "$name")
		# agent tooling files (.claude, .kiro, .opencode, .agents) are not code: they do not trigger verification
		[ -n "$(git status --porcelain -- "$path" ":(exclude)$path/.claude" ":(exclude)$path/.kiro" ":(exclude)$path/.opencode" ":(exclude)$path/.agents" ":(exclude).claude" ":(exclude).kiro" ":(exclude).opencode" ":(exclude).agents" 2>/dev/null)" ] || continue
		run_area "$name"
		ran=1
	done
	[ "$ran" = 0 ] || echo "OK all changed areas passed$([ "$skipped" = 0 ] || echo " ($skipped step(s) skipped: the verification is NOT complete)")"
else
	run_area "$target"
	echo "OK $target passed$([ "$skipped" = 0 ] || echo " ($skipped step(s) skipped: the verification is NOT complete)")"
fi
