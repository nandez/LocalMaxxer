#!/usr/bin/env bash
# Review upstream changes, merge them into this fork, then build and install it.
#
#   scripts/update-fork.sh           review, merge, build, push (asks at each step)
#   scripts/update-fork.sh --check   only show what is new
#   scripts/update-fork.sh --build   only build and install the current source
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
UPSTREAM_URL="https://github.com/LocalMaxxer/LocalMaxxer.git"
# Changes to these can run code on this computer or weaken the agent's limits.
SENSITIVE='^(\.github/|\.cargo/|\.gitattributes|\.gitmodules|install|uninstall|scripts/|engine/(build\.rs|Cargo\.|\.cargo/)|engine/src/(tools|fetch|main|runtime|ipc|posix|desktop[a-z_]*)\.rs|app/package|app/\.npmrc|app/src/main/)'

say() { printf '%s\n' "$*"; }
head1() { printf '\n\033[1m%s\033[0m\n' "$*"; }
die() { printf '\033[31m%s\033[0m\n' "$*" >&2; exit 1; }
g() { git -C "$ROOT" -c core.hooksPath=/dev/null -c core.fsmonitor=false "$@"; }
# Drop control characters, so text from upstream cannot rewrite the terminal.
clean() { LC_ALL=C tr -d '\000-\010\013-\037\177'; }
confirm() {
  local a
  read -r -p "$1 Type '$2' to continue: " a || return 1
  [ "$a" = "$2" ]
}

# The two local protections must survive every merge.
check_guards() {
  grep -qF "('permMode', 'ask')" "$ROOT/app/src/renderer/chat.ts" \
    || die "The agent no longer defaults to 'Ask first' (app/src/renderer/chat.ts). Not building."
  grep -qF "const repo: string = '';" "$ROOT/app/src/main/update.ts" \
    || die "The in-app updater is switched on again (app/src/main/update.ts). Not building."
}

build() {
  check_guards
  head1 "Building and installing from $ROOT"
  LMX_FROM_SOURCE=1 LMX_SRC="$ROOT" LMX_NO_LAUNCH=1 sh "$ROOT/install.sh"
}

review() {
  local base="$1" new="$2" list
  head1 "New commits"
  g log --no-color --format='%h %ad %an: %s' --date=short "HEAD..$new" | clean
  head1 "Changed files"
  g diff --no-color --no-ext-diff --no-textconv --stat=100 "$base" "$new" | clean
  head1 "Sensitive files changed: read these closely"
  list="$(g diff --no-renames --name-only "$base" "$new" | grep -E "$SENSITIVE" || true)"
  say "${list:-none}" | clean
  head1 "Binary files changed: a diff cannot show their content"
  list="$(g diff --no-renames --numstat "$base" "$new" | awk -F'\t' '$1 == "-" { print $3 }')"
  say "${list:-none}" | clean
  head1 "Web addresses on added lines"
  list="$(g diff --no-color --no-ext-diff --no-textconv "$base" "$new" | grep -aE '^\+' | grep -aoE '(https?|wss?)://[^/"'"'"'` )>]+' | sort -u || true)"
  say "${list:-none}" | clean
}

main() {
  local mode="${1:-}" new base before
  case "$mode" in
    ''|--check|--build) ;;
    *) die "Usage: scripts/update-fork.sh [--check | --build]" ;;
  esac
  if [ "$mode" = --build ]; then build; return; fi

  [ "$(g config --get remote.upstream.url || true)" = "$UPSTREAM_URL" ] \
    || die "The 'upstream' remote must be $UPSTREAM_URL"
  say "Fetching upstream..."
  g fetch --quiet --no-tags upstream main
  # Pin the commit, so what gets merged is exactly what was reviewed.
  new="$(g rev-parse --verify FETCH_HEAD)"
  if g merge-base --is-ancestor "$new" HEAD; then
    say "Already up to date with upstream. To build it, run: scripts/update-fork.sh --build"
    return
  fi
  base="$(g merge-base HEAD "$new")" || die "Upstream rewrote its history and shares no commit with this fork. Check it by hand."
  review "$base" "$new"
  if [ "$mode" = --check ]; then return; fi

  [ -t 0 ] || die "Merging needs a terminal to confirm in. Use --check to only look."
  [ "$(g symbolic-ref --short HEAD 2>/dev/null || true)" = main ] || die "Switch to the main branch first."
  [ -z "$(g status --porcelain)" ] || die "Commit or stash your local changes first."

  echo
  read -r -p "Press Enter to read the full diff (q closes it). " _
  g --paginate diff --no-ext-diff --no-textconv "$base" "$new"
  confirm "Merge ${new:0:12} into your main?" merge || { say "Nothing was changed."; return; }

  before="$(g rev-parse HEAD)"
  if ! g merge --no-edit "$new"; then
    die "The merge has conflicts. Fix and commit them, then run --build. To undo it: git merge --abort"
  fi
  say "To undo this merge: git reset --hard $before"
  check_guards

  if confirm "Build and install it now?" build; then build; fi
  if confirm "Push main to your fork?" push; then g push origin main; fi
}

# Bash has read the whole file by this point, so a merge may replace it safely.
main "$@"; exit
