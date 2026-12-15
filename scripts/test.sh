#!/usr/bin/env bash
# Run all dap-ui tests (unit + integration). dap-core.nvim is expected next to
# this repo (../dap-core.nvim); adjust CORE_DIR to point elsewhere.
set -uo pipefail
cd "$(dirname "$0")/.."
mode="${1:-all}"
fail=0
CORE_DIR="${CORE_DIR:-../dap-core.nvim}"

run() {
	echo "== $*"
	"$@" || fail=1
}

if [ "$mode" = "all" ] || [ "$mode" = "unit" ]; then
	run luajit tests/run.lua
fi

if [ "$mode" != "unit" ]; then
	for f in tests/integration_*.lua; do
		[ -e "$f" ] || continue
		case "$mode" in
		all) ;;
		*) case "$f" in *"$mode"*) ;; *) continue ;; esac ;;
		esac
		rtp=".,examples/pytools,examples/embedded,$CORE_DIR,$CORE_DIR/examples/adapters"
		echo "== nvim -l $f"
		timeout 120 nvim --headless -u NONE --cmd "set rtp+=$rtp" --cmd "let g:dap_core_no_persist=1" -l "$f" || fail=1
	done
fi

if [ "$fail" -ne 0 ]; then
	echo "FAILED"
	exit 1
fi
echo "OK"
