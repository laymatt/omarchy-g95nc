#!/bin/bash
# Run unit tests, plugin validation, and QML syntax checks.
set -uo pipefail
cd "$(dirname "$0")/.."
status=0

echo "== g95nc-ctl unit tests (mocked ddcutil)"
python3 tests/test_g95nc_ctl.py || status=1

echo
echo "== plugin manifest + QML structure"
python3 tests/validate_plugin.py || status=1

echo
echo "== python / shell syntax"
python3 -m py_compile bin/g95nc-ctl tests/mock_ddcutil tests/test_g95nc_ctl.py tests/validate_plugin.py || status=1
bash -n scripts/check.sh || status=1

echo
echo "== manifest jq schema"
jq -e '.schemaVersion == 1 and .id == "laymatt.g95nc" and (.kinds | index("bar-widget")) and (.kinds | index("service")) and .entryPoints.barWidget == "Panel.qml" and .entryPoints.service == "Service.qml"' manifest.json >/dev/null || status=1

if command -v omarchy >/dev/null 2>&1; then
  echo
  echo "== omarchy plugin validate"
  omarchy plugin validate . || status=1
fi

QMLLINT=""
if [[ -x /usr/lib/qt6/bin/qmllint ]]; then
  QMLLINT=/usr/lib/qt6/bin/qmllint
elif command -v qmllint >/dev/null 2>&1; then
  QMLLINT=$(command -v qmllint)
fi

if [[ -n $QMLLINT ]]; then
  echo
  echo "== qmllint (syntax errors only)"
  for f in *.qml ui/*.qml; do
    [[ -f $f ]] || continue
    if "$QMLLINT" "$f" 2>&1 | grep -qE "SyntaxError|Expected token|Unexpected token"; then
      echo "lint: $f"
      "$QMLLINT" "$f" 2>&1 | grep -E "SyntaxError|Expected token|Unexpected token"
      status=1
    fi
  done
else
  echo
  echo "== qmllint not installed; structural QML checks already ran"
fi

echo
if (( status == 0 )); then
  echo "all checks passed"
else
  echo "CHECKS FAILED"
fi
exit $status
