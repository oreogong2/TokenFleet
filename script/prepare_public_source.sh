#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"

usage() {
  cat <<'USAGE'
Prepare a clean TokenFleet public-source snapshot without Git history.

Usage:
  TOKENFLEET_PRIVATE_MARKERS_FILE=/absolute/private/markers.txt \
    ./script/prepare_public_source.sh --output /absolute/path/TokenFleet

The output path must not already exist. The script never deletes or overwrites
an existing directory. The private markers file must be mode 0600 (or stricter)
and contain exactly three literal UTF-8 lines supplied outside this repository.
USAGE
}

fail() {
  echo "TokenFleet public-source export failed: $*" >&2
  exit 2
}

OUTPUT=""
EXPORT_COMPLETE=false
while [[ $# -gt 0 ]]; do
  case "$1" in
    --output)
      [[ $# -ge 2 ]] || fail "--output requires an absolute path"
      OUTPUT="$2"
      shift 2
      ;;
    --help|-h)
      usage
      exit 0
      ;;
    *)
      fail "unknown argument; use --help"
      ;;
  esac
done

[[ -n "$OUTPUT" ]] || fail "--output is required"
[[ "$OUTPUT" == /* ]] || fail "--output must be an absolute path"
OUTPUT_PARENT="$(dirname "$OUTPUT")"
OUTPUT_NAME="$(basename "$OUTPUT")"
[[ -d "$OUTPUT_PARENT" ]] || fail "output parent directory must already exist"
[[ -n "$OUTPUT_NAME" && "$OUTPUT_NAME" != "." && "$OUTPUT_NAME" != ".." ]] \
  || fail "invalid output directory name"
OUTPUT_PARENT="$(cd "$OUTPUT_PARENT" && pwd -P)"
OUTPUT="$OUTPUT_PARENT/$OUTPUT_NAME"
[[ ! -e "$OUTPUT" && ! -L "$OUTPUT" ]] || fail "output already exists"
command -v git >/dev/null 2>&1 || fail "git is required"
command -v rg >/dev/null 2>&1 || fail "ripgrep (rg) is required"
command -v python3 >/dev/null 2>&1 || fail "python3 is required"
PRIVATE_MARKERS_FILE="${TOKENFLEET_PRIVATE_MARKERS_FILE:-}"
[[ -n "$PRIVATE_MARKERS_FILE" ]] \
  || fail "TOKENFLEET_PRIVATE_MARKERS_FILE is required"
[[ "$PRIVATE_MARKERS_FILE" == /* ]] \
  || fail "TOKENFLEET_PRIVATE_MARKERS_FILE must be an absolute path"

cleanup() {
  local status=$?
  trap - EXIT
  if [[ "$EXPORT_COMPLETE" != true && -d "$OUTPUT" ]]; then
    rm -rf -- "$OUTPUT"
  fi
  exit "$status"
}
# Export only the immutable reviewed tree. Local operator notes, ignored
# files, other branches, remotes and Git identity metadata must never follow.
[[ "$(git -C "$ROOT_DIR" rev-parse --show-toplevel)" == "$ROOT_DIR" ]] || fail "not the project root"
REVISION="$(git -C "$ROOT_DIR" rev-parse --verify 'HEAD^{commit}')"
git -C "$ROOT_DIR" diff --quiet "$REVISION" -- || fail "commit or review tracked changes before export"
TREE_MODES="$(git -C "$ROOT_DIR" ls-tree -r "$REVISION" | cut -f1 -d' ' | sort -u)"
if [[ "$TREE_MODES" == *120000* || "$TREE_MODES" == *160000* ]]; then
  fail "review symlinks and submodules before export"
fi
mkdir -m 700 "$OUTPUT" || fail "cannot create a new snapshot directory"
trap cleanup EXIT
git -C "$ROOT_DIR" archive --format=tar "$REVISION" -- . \
  ':(exclude)AGENTS.md' ':(exclude)CLAUDE.md' ':(exclude).codex' ':(exclude).agents' \
  ':(exclude).github/workflows/release.yml' ':(exclude)artifacts' ':(exclude)output' \
  ':(exclude)release' ':(exclude)brand/logo-concepts' ':(exclude)docs/review' \
  ':(exclude)docs/references' ':(exclude)docs/PROJECT_HANDOFF.md' \
  ':(exclude)docs/TOKENFLEET_BETA8_ACCEPTANCE_REPORT.md' \
  ':(exclude)docs/TOKENFLEET_BETA8_CLAUDE_REVIEW_REPORT_*.md' \
  ':(exclude)docs/TOKENFLEET_BETA8_WINDOWS_AUDIT.md' \
  ':(exclude)docs/deliverables/TokenFleet-蓝白总览.png' \
  ':(exclude)deploy/ALIYUN_HANDOFF.md' | tar -xf - -C "$OUTPUT"
[[ "$(git -C "$ROOT_DIR" rev-parse HEAD)" == "$REVISION" ]] || fail "source changed during export"

for forbidden_path in \
  "$OUTPUT/.git" \
  "$OUTPUT/AGENTS.md" "$OUTPUT/CLAUDE.md" "$OUTPUT/artifacts" "$OUTPUT/output" \
  "$OUTPUT/docs/review" \
  "$OUTPUT/docs/references" \
  "$OUTPUT/docs/PROJECT_HANDOFF.md" \
  "$OUTPUT/deploy/ALIYUN_HANDOFF.md"; do
  [[ ! -e "$forbidden_path" && ! -L "$forbidden_path" ]] \
    || fail "private path entered export: ${forbidden_path#"$OUTPUT/"}"
done

if find "$OUTPUT" -type f \( \
    -name '.env' -o -name '.env.*' \
    -o -name '*.p8' -o -name '*.p12' -o -name '*.pem' \
    -o -name '*.key' -o -name '*.mobileprovision' \
    -o -name '*.sqlite' -o -name '*.sqlite3' -o -name '*.db' \
  \) ! -name '.env.example' -print -quit | rg -q .; then
  fail "credential, database, or private signing filename entered export"
fi

python3 "$ROOT_DIR/script/private_markers.py" \
  --markers-file "$PRIVATE_MARKERS_FILE" \
  --scan-root "$OUTPUT" \
  || fail "maintainer-private marker or private key entered export"

[[ -f "$OUTPUT/server/.env.example" ]] \
  || fail "safe server/.env.example placeholder was not exported"
rg -q "<UNSET>" "$OUTPUT/server/.env.example" \
  || fail "server/.env.example does not contain fail-closed placeholders"

EXPORT_COMPLETE=true
echo "TokenFleet public-source snapshot prepared: $OUTPUT"
echo "Next: inspect the snapshot, run its verification gates, then initialize a new Git repository."
