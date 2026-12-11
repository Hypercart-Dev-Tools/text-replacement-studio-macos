#!/usr/bin/env bash
set -euo pipefail

# Canonical CI / local verification suite for Text Replacement Studio.
# Both GitHub Actions (.github/workflows/ci.yml) and local git hooks (.githooks/)
# invoke this script so remote and local checks stay identical.
#
# Usage:
#   ./scripts/run_ci.sh              # Python checks + full Swift test suite (including E2E)
#   ./scripts/run_ci.sh --release    # Also verify release build of macOS targets
#   ./scripts/run_ci.sh --pdda       # Also run PDDA doc hygiene checks (cached GH state)

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
RUN_RELEASE=0
RUN_PDDA=0

for arg in "$@"; do
  case "$arg" in
    --release) RUN_RELEASE=1 ;;
    --pdda)    RUN_PDDA=1 ;;
    -h|--help)
      sed -n '3,11p' "$0" | sed 's/^# \{0,1\}//'
      exit 0
      ;;
    *)
      echo "error: unknown option '$arg'" >&2
      exit 2
      ;;
  esac
done

TMP_DIR="$(mktemp -d "${TMPDIR:-/tmp}/trstudio-ci.XXXXXX")"
trap 'rm -rf "$TMP_DIR"' EXIT

TMP_DB="$TMP_DIR/TextReplacements.db"
TMP_JSON="$TMP_DIR/replacements.json"

echo "==> Python unit & SQLite checks"
python3 "$ROOT/scripts/replacements_common.py"
python3 "$ROOT/scripts/target_save_check.py"

echo "==> Synthetic SQLite fixture -> export -> round-trip -> lint"
python3 - "$ROOT/scripts" "$TMP_DB" <<'PY'
import pathlib
import sys

scripts_dir = pathlib.Path(sys.argv[1])
db_path = pathlib.Path(sys.argv[2])
sys.path.insert(0, str(scripts_dir))

import target_save_check as tsc

tsc.make_mock_db(
    db_path,
    [
        ("omw", "On my way!", 700_000_000.0, tsc.make_cloudkit_blob(650_000_000.0, 690_000_000.0)),
        ("addr", "123 Example Ave", 710_000_000.0, tsc.make_cloudkit_blob(660_000_000.0, 705_000_000.0)),
        ("sig", "Best regards,\nExample User", 720_000_000.0, None),
    ],
)
PY

python3 "$ROOT/scripts/native_to_json.py" --db "$TMP_DB" --output "$TMP_JSON"
python3 "$ROOT/scripts/roundtrip_check.py" "$TMP_JSON"
python3 "$ROOT/scripts/lint_replacements.py" "$TMP_JSON"

echo "==> Swift test suite (including AppleDatabaseBridgeE2ETests on synthetic DB)"
(
  cd "$ROOT/macOS"
  FKR_TEST_DB="$TMP_DB" FKR_SCRIPTS_DIR="$ROOT/scripts" swift test
)

if [ "$RUN_RELEASE" -eq 1 ]; then
  echo "==> Swift release build"
  (
    cd "$ROOT/macOS"
    swift build -c release
  )
fi

if [ "$RUN_PDDA" -eq 1 ]; then
  echo "==> PDDA doc hygiene checks"
  (
    cd "$ROOT"
    PDDA_GH_SOURCE=cache bash "$ROOT/utils/pdda/pdda.sh" run
  )
fi

echo "==> All checks passed."
