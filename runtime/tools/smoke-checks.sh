#!/bin/sh
# smoke-checks.sh [REV]: every smoke check (chk "...") of tests/smoke at REV (default: the work tree), sorted: two lists alike, no check lost by joining parts
# diff <(tools/smoke-checks.sh main) <(tools/smoke-checks.sh)
cd "$(dirname "$0")/.." && git grep -h -o -E '\bchk "[^"]*"' ${1:-} -- tests/smoke | sed 's/^chk //' | sort
