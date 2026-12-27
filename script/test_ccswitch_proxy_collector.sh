#!/usr/bin/env bash
set -euo pipefail

# Source-directory overrides on a developer machine must not leak into fixtures.
unset CODEX_HOME CLAUDE_CONFIG_DIR PASEO_HOME T3CODE_HOME GEMINI_CLI_HOME KIMI_SHARE_DIR KIMI_CODE_HOME
unset CLINE_DATA_DIR CLINE_DIR COPILOT_HOME COPILOT_OTEL_FILE_EXPORTER_PATH DSH_HOME PI_CODING_AGENT_SESSION_DIR
unset PI_CODING_AGENT_DIR OPENCLAW_HOME OPENCLAW_STATE_DIR TOKENTRACKER_GROK_HOME GROK_HOME QWEN_RUNTIME_DIR QWEN_HOME OPENCODE_DATA_DIR

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SWIFT_DIR="$ROOT_DIR/TokenStepSwift"
TEST_ARCHITECTURE="${TOKENFLEET_SWIFT_TEST_ARCHITECTURE:-$(uname -m)}"
if [[ "$TEST_ARCHITECTURE" != "arm64" && "$TEST_ARCHITECTURE" != "x86_64" ]]; then
  echo "Unsupported collector fixture architecture: $TEST_ARCHITECTURE" >&2
  exit 1
fi
BUILD_DIR="$(mktemp -d "${TMPDIR:-/tmp}/tokenfleet-ccswitch-fixture.XXXXXX")"
OVERLAY_DIR="$BUILD_DIR/vfs-overlay"
OVERLAY_FILE="$OVERLAY_DIR/overlay.yaml"
EMPTY_MODULEMAP="$OVERLAY_DIR/empty.modulemap"
EXECUTABLE="$BUILD_DIR/ccswitch-proxy-fixture-check"

cleanup() {
  rm -rf "$BUILD_DIR"
}
trap cleanup EXIT

mkdir -p "$BUILD_DIR" "$OVERLAY_DIR"
cat > "$EMPTY_MODULEMAP" <<'EOF'
// Intentionally empty.
EOF
cat > "$OVERLAY_FILE" <<EOF
{
  "version": 0,
  "roots": [
    {
      "type": "directory",
      "name": "/Library/Developer/CommandLineTools/usr/include/swift",
      "contents": [
        {
          "type": "file",
          "name": "module.modulemap",
          "external-contents": "$EMPTY_MODULEMAP"
        }
      ]
    }
  ]
}
EOF

swiftc -D TOKENSTEP_TESTING \
  -target "$TEST_ARCHITECTURE-apple-macos14.0" \
  -vfsoverlay "$OVERLAY_FILE" \
  -Xcc -ivfsoverlay \
  -Xcc "$OVERLAY_FILE" \
  -parse-as-library \
  "$SWIFT_DIR/Sources/TokenStepSwift/Support/AppPaths.swift" \
  "$SWIFT_DIR/Sources/TokenStepSwift/Support/Localization.swift" \
  "$SWIFT_DIR/Sources/TokenStepSwift/Support/Theme.swift" \
  "$SWIFT_DIR/Sources/TokenStepSwift/Support/TokenPricing.swift" \
  "$SWIFT_DIR/Sources/TokenStepSwift/Models/UsageModels.swift" \
  "$SWIFT_DIR/Sources/TokenStepSwift/Services/BoundedNetworkLoader.swift" \
  "$SWIFT_DIR/Sources/TokenStepSwift/Services/CursorUsageCSVParser.swift" \
  "$SWIFT_DIR/Sources/TokenStepSwift/Services/UsageCollector.swift" \
  "$SWIFT_DIR/Tests/Fixtures/CCSwitchProxyFixtureCheck.swift" \
  -o "$EXECUTABLE"

TOKENFLEET_TEST_APP_SUPPORT_ROOT="$BUILD_DIR/app-support" "$EXECUTABLE"
