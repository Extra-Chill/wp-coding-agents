#!/bin/bash
# Runs every test in tests/ one after another and lists all failures at the end.
#
#   .github/run-tests.sh                     every test
#   .github/run-tests.sh roadie-provision    only tests whose name contains an argument
#
# Tests are found by glob, so a new file in tests/ runs without being listed
# anywhere. Each one gets a fresh HOME and TMPDIR, a time limit, and no leftover
# processes from the test before it.
#
# Optional environment: TEST_TIMEOUT (default 20m), NODE_22_BIN (directory of the
# Node 22 used for setup-profile-compiler.mjs; otherwise the node on PATH).
set -uo pipefail
cd "$(dirname "$0")/.." || exit 1

# Files in tests/ that a shell test runs itself. Anything not listed here runs.
HELPERS="
onboarding-intro.php
roadie-ability-tools.mjs
roadie-fork-workspace.mjs
roadie-recorder-migration.php
roadie-wordpress-context.mjs
roadie-wordpress-context.py
roadie-wordpress-platform.mjs
roadie-wordpress-recorder.mjs
roadie-wordpress-runtime-entry.mjs
site-agent-setup.php
"

FILTERS=("$@")
FAILED=()
COUNT=0

# The caller's Homeboy settings and XDG directories would point tests at shared state.
unset "${!HOMEBOY_@}" XDG_CONFIG_HOME XDG_DATA_HOME XDG_STATE_HOME XDG_CACHE_HOME

selected() {
  local filter
  [ "${#FILTERS[@]}" -gt 0 ] || return 0
  for filter in "${FILTERS[@]}"; do
    case "$1" in *"$filter"*) return 0 ;; esac
  done
  return 1
}

# run <name> <command...>
run() {
  local name="$1" work pid rc start=$SECONDS
  shift
  selected "$name" || return 0
  COUNT=$((COUNT + 1))
  # Directly under /tmp: short enough for Unix sockets, reachable by other users.
  work="$(mktemp -d /tmp/wca-test.XXXXXX)" || exit 1
  chmod 755 "$work"
  mkdir "$work/home" "$work/tmp"

  echo "::group::$name"
  HOME="$work/home" TMPDIR="$work/tmp" \
    timeout -k 30 "${TEST_TIMEOUT:-20m}" "$@" < /dev/null 2>&1 &
  pid=$!
  wait "$pid"
  rc=$?
  # Stop what the test left running: its process group (led by timeout), then
  # daemons that left the group but were started from this test's directories.
  kill -KILL -- "-$pid" 2>/dev/null
  pkill -KILL -f -- "$work/"
  echo "::endgroup::"

  chmod -R u+rwX "$work" 2>/dev/null
  rm -rf "$work" || echo "warning: $name left files in $work"

  case "$rc" in
    0) echo "ok   $name ($((SECONDS - start))s)"; return ;;
    124 | 137) name="$name (timed out or killed)" ;;
    *) name="$name (exit $rc)" ;;
  esac
  echo "FAIL $name"
  FAILED+=("$name")
}

for file in tests/*.sh tests/*.mjs tests/*.php tests/*.py; do
  name="${file#tests/}"
  case "$HELPERS" in *$'\n'"$name"$'\n'*) continue ;; esac

  # Tests that need more than their interpreter. Installs go into the test's own
  # HOME, so no other test sees them. $0 is the test file.
  # shellcheck disable=SC2016 # expanded by the inner shell
  case "$name" in
    roadie-fork-workspace.sh)
      # Any current Homeboy release provides the worktree surface it drives.
      run "$name" bash -euo pipefail -c '
        export HOMEBOY_INSTALL_PATH="$HOME/.local/bin/homeboy"
        curl -fsSL https://github.com/Extra-Chill/homeboy/releases/latest/download/homeboy-installer.sh | sh
        PATH="$HOME/.local/bin:$PATH" bash "$0"' "$file"
      ;;
    roadie-prompt-config.py)
      run "$name" bash -euo pipefail -c '
        python3 -m pip install --quiet --target "$HOME/python" PyYAML
        PYTHONPATH="$HOME/python" python3 "$0"' "$file"
      ;;
    setup-profile-compiler.mjs)
      run "$name" env PATH="${NODE_22_BIN:+$NODE_22_BIN:}$PATH" node "$file"
      ;;
    wordpress-integration-package.php)
      run "$name" php -d zend.assertions=1 -d assert.exception=1 "$file"
      ;;
    wp-control-batch.sh | wp-control-worker.sh)
      run "$name" bash "$file"
      # The WP-CLI version on WordPress.com Atomic.
      run "$name with WP-CLI 2.12" bash -euo pipefail -c '
        export WP_CLI_PHAR="$HOME/wp-cli-2.12.0.phar"
        curl -fsSL -o "$WP_CLI_PHAR" https://github.com/wp-cli/wp-cli/releases/download/v2.12.0/wp-cli-2.12.0.phar
        bash "$0"' "$file"
      ;;
    *.sh) run "$name" bash "$file" ;;
    *.mjs) run "$name" node "$file" ;;
    *.php) run "$name" php "$file" ;;
    *.py) run "$name" python3 "$file" ;;
  esac
done

{
  echo
  if [ "$COUNT" -eq 0 ]; then
    echo "No tests matched."
  elif [ "${#FAILED[@]}" -eq 0 ]; then
    echo "All $COUNT tests passed."
  else
    echo "${#FAILED[@]} of $COUNT tests failed:"
    echo
    printf -- '- %s\n' "${FAILED[@]}"
  fi
} | tee -a "${GITHUB_STEP_SUMMARY:-/dev/null}"

[ "$COUNT" -gt 0 ] && [ "${#FAILED[@]}" -eq 0 ]
