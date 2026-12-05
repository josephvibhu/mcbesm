#!/usr/bin/env bash
# tests/test_mcbesm.sh — Self-contained integration test suite for MCBESM

set -euo pipefail

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CLI="$REPO_DIR/bin/mcbesm"

TMP_WORK="$(mktemp -d)"
trap 'rm -rf "$TMP_WORK"' EXIT

export MCBESM_ROOT="$TMP_WORK/mcbesm_root"
MOCK_BIN="$TMP_WORK/mock_bin"
MOCK_SCREENS="$TMP_WORK/screens"
FIXTURES="$TMP_WORK/fixtures"

mkdir -p "$MCBESM_ROOT/templates" "$MOCK_BIN" "$MOCK_SCREENS" "$FIXTURES"
cp -r "$REPO_DIR/templates/." "$MCBESM_ROOT/templates/"

export MOCK_SCREENS FIXTURES
export PATH="$MOCK_BIN:$PATH"

PASS_COUNT=0
FAIL_COUNT=0

# --- Cross-platform zip helper (Linux zip / Python / Windows .NET) ---
make_zip() {
    local src_dir="$1"
    local dest_zip="$2"
    rm -f "$dest_zip"

    if command -v zip >/dev/null 2>&1; then
        (cd "$src_dir" && zip -rq "$dest_zip" .)
    elif command -v python3 >/dev/null 2>&1 && python3 -c "import zipfile" >/dev/null 2>&1; then
        python3 - "$src_dir" "$dest_zip" <<'PY'
import os, sys, zipfile
src, dst = sys.argv[1], sys.argv[2]
with zipfile.ZipFile(dst, "w", zipfile.ZIP_DEFLATED) as zf:
    for root, _, files in os.walk(src):
        for f in files:
            full = os.path.join(root, f)
            zf.write(full, os.path.relpath(full, src))
PY
    elif command -v powershell.exe >/dev/null 2>&1; then
        local win_src win_dst
        win_src="$(cygpath -w "$src_dir")"
        win_dst="$(cygpath -w "$dest_zip")"
        powershell.exe -NoProfile -Command "
            Add-Type -AssemblyName System.IO.Compression
            Add-Type -AssemblyName System.IO.Compression.FileSystem
            \$src = (Resolve-Path '$win_src').Path
            \$zip = [System.IO.Compression.ZipFile]::Open('$win_dst', 'Create')
            try {
                Get-ChildItem -Path \$src -Recurse -File | ForEach-Object {
                    \$rel = \$_.FullName.Substring(\$src.Length).TrimStart('\', '/').Replace('\', '/')
                    [System.IO.Compression.ZipFileExtensions]::CreateEntryFromFile(\$zip, \$_.FullName, \$rel) | Out-Null
                }
            } finally {
                \$zip.Dispose()
            }
        "
    else
        echo "No zip creation tool found (need zip, python3, or powershell.exe)" >&2
        exit 1
    fi
}

# --- Build mock Bedrock server zip fixtures ---
build_server_fixture() {
    local ver="$1"
    local out_zip="$FIXTURES/bedrock-server-${ver}.zip"
    local stage="$TMP_WORK/stage_${ver}"
    mkdir -p "$stage"
    cp "$REPO_DIR/templates/server.properties" "$stage/server.properties"
    printf '\nserver-udp-ports=19132\n' >> "$stage/server.properties"
    printf '#!/usr/bin/env bash\necho "Bedrock %s"\n' "$ver" > "$stage/bedrock_server"
    printf '[]\n' > "$stage/permissions.json"
    printf '[]\n' > "$stage/allowlist.json"
    make_zip "$stage" "$out_zip"
    rm -rf "$stage"
}

build_server_fixture "1.26.66.1"
build_server_fixture "1.26.67.2"
build_server_fixture "1.25.0.1"

# --- Build mock binaries (screen, curl, ss, hostname) ---
cat > "$MOCK_BIN/screen" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
mkdir -p "$MOCK_SCREENS"

case "${1:-}" in
    -wipe)
        exit 0
        ;;
    -ls|-list)
        shopt -s nullglob
        files=("$MOCK_SCREENS"/*.sess)
        if [ ${#files[@]} -eq 0 ]; then
            echo "No Sockets found in $MOCK_SCREENS."
            exit 1
        fi
        echo "There are screens on:"
        for f in "${files[@]}"; do
            sess="$(basename "$f" .sess)"
            pid="$(cat "$f")"
            printf '\t%s.%s\t(Detached)\n' "$pid" "$sess"
        done
        exit 0
        ;;
    -dmS)
        sess="$2"
        echo "4242" > "$MOCK_SCREENS/${sess}.sess"
        exit 0
        ;;
    -S)
        sess="$2"
        action="${3:-}"
        sub="${4:-}"
        payload="${5:-}"
        [ -f "$MOCK_SCREENS/${sess}.sess" ] || exit 1
        if [ "$action" = "-X" ] && [ "$sub" = "quit" ]; then
            rm -f "$MOCK_SCREENS/${sess}.sess"
            exit 0
        elif [ "$action" = "-X" ] && [ "$sub" = "stuff" ]; then
            printf '%s\n' "$payload" >> "$MOCK_SCREENS/${sess}.stuff"
            if [[ "$payload" == stop* ]]; then
                rm -f "$MOCK_SCREENS/${sess}.sess"
            fi
            exit 0
        fi
        exit 1
        ;;
    -r)
        sess="$2"
        if [ -f "$MOCK_SCREENS/${sess}.sess" ]; then
            echo "ATTACHED:$sess"
            exit 0
        fi
        echo "There is no screen to be resumed matching $sess." >&2
        exit 1
        ;;
esac
exit 0
EOF

cat > "$MOCK_BIN/curl" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
out=""
url=""
while [ $# -gt 0 ]; do
    case "$1" in
        -o) out="$2"; shift 2 ;;
        -H|-A) shift 2 ;;
        -*) shift ;;
        *) url="$1"; shift ;;
    esac
done

case "$url" in
    *"download/links"*)
        cat > "$out" <<'JSON'
{"result":{"links":[{"downloadType":"serverBedrockLinux","downloadUrl":"https://www.minecraft.net/bedrockdedicatedserver/bin-linux/bedrock-server-1.26.66.1.zip"}]}}
JSON
        ;;
    *"bedrock-server-99.0.0.1.zip")
        printf 'corrupt-not-a-zip' > "$out"
        ;;
    *.zip)
        fname="${url##*/}"
        if [ -f "$FIXTURES/$fname" ]; then
            cp "$FIXTURES/$fname" "$out"
        else
            echo "Mock 404: $fname" >&2
            exit 22
        fi
        ;;
    *)
        exit 1
        ;;
esac
EOF

cat > "$MOCK_BIN/ss" <<'EOF'
#!/usr/bin/env bash
printf 'State  Recv-Q Send-Q Local Address:Port Peer Address:Port\n'
printf 'UNCONN 0      0      0.0.0.0:19132     0.0.0.0:*\n'
EOF

cat > "$MOCK_BIN/hostname" <<'EOF'
#!/usr/bin/env bash
echo "192.168.1.50"
EOF

cat > "$MOCK_BIN/tmux" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
mkdir -p "$MOCK_SCREENS"

# Strip optional -S <socket>
if [ "${1:-}" = "-S" ]; then
    shift 2
fi

sub="${1:-}"
shift || true
case "$sub" in
    new-session)
        # -d -s <sess> <cmd>
        sess=""
        while [ $# -gt 0 ]; do
            case "$1" in
                -s) sess="$2"; shift 2 ;;
                -d) shift ;;
                *) shift ;;
            esac
        done
        echo "5252" > "$MOCK_SCREENS/${sess}.tmux"
        exit 0
        ;;
    has-session)
        sess="${2#=}"
        [ -f "$MOCK_SCREENS/${sess}.tmux" ] && exit 0
        exit 1
        ;;
    send-keys)
        sess="${2#=}"
        sess="${sess%:}"
        payload="${3:-}"
        [ -f "$MOCK_SCREENS/${sess}.tmux" ] || exit 1
        printf '%s\n' "$payload" >> "$MOCK_SCREENS/${sess}.tmux.keys"
        if [[ "$payload" == stop* ]]; then
            rm -f "$MOCK_SCREENS/${sess}.tmux"
        fi
        exit 0
        ;;
    kill-session)
        sess="${2#=}"
        rm -f "$MOCK_SCREENS/${sess}.tmux"
        exit 0
        ;;
    attach-session)
        sess="${2#=}"
        if [ -f "$MOCK_SCREENS/${sess}.tmux" ]; then
            echo "TMUX_ATTACHED:$sess"
            exit 0
        fi
        exit 1
        ;;
esac
exit 1
EOF

chmod +x "$MOCK_BIN/screen" "$MOCK_BIN/tmux" "$MOCK_BIN/curl" "$MOCK_BIN/ss" "$MOCK_BIN/hostname"

# --- Test Assertion Helpers ---
pass() {
    PASS_COUNT=$((PASS_COUNT + 1))
    printf '[PASS] %s\n' "$1"
}

fail() {
    FAIL_COUNT=$((FAIL_COUNT + 1))
    printf '[FAIL] %s\n' "$1" >&2
}

assert_eq() {
    local actual="$1" expected="$2" label="$3"
    if [ "$actual" = "$expected" ]; then
        pass "$label"
    else
        fail "$label (expected='$expected', actual='$actual')"
    fi
}

assert_contains() {
    local haystack="$1" needle="$2" label="$3"
    if [[ "$haystack" == *"$needle"* ]]; then
        pass "$label"
    else
        fail "$label (missing '$needle')"
    fi
}

# --- Test Cases ---

# 1. Syntax check across all repository scripts
if bash -n "$REPO_DIR/bin/mcbesm" "$REPO_DIR/lib/ui.sh" "$REPO_DIR/lib/core.sh" \
    "$REPO_DIR/config/mcbesm.conf" "$REPO_DIR/install.sh" "$REPO_DIR/tests/test_mcbesm.sh"; then
    pass "bash -n syntax check on all scripts"
else
    fail "bash -n syntax check failed"
fi

# 2. Help, doctor, empty status, empty versions
help_out="$("$CLI" help)"
assert_contains "$help_out" "backup" "help displays new commands"

if "$CLI" doctor >/dev/null; then
    pass "doctor passes with required tools"
else
    fail "doctor unexpectedly failed"
fi

empty_status="$("$CLI" status)"
assert_contains "$empty_status" "No instances found" "status handles empty instances dir"

# 3. Create instances (default port 41675, second port 41677 + LAN visibility disabled)
"$CLI" create alpha >/dev/null
assert_eq "$(grep '^server-port=' "$MCBESM_ROOT/instances/alpha/server.properties" | cut -d= -f2)" "41675" "alpha gets default port 41675"
assert_eq "$(grep '^server-portv6=' "$MCBESM_ROOT/instances/alpha/server.properties" | cut -d= -f2)" "41676" "alpha gets IPv6 port 41676"
assert_eq "$(grep '^server-udp-ports=' "$MCBESM_ROOT/instances/alpha/server.properties" | cut -d= -f2)" "41675" "alpha sets server-udp-ports to 41675 (NetherNet)"
assert_eq "$(grep '^enable-lan-visibility=' "$MCBESM_ROOT/instances/alpha/server.properties" | cut -d= -f2)" "false" "alpha disables LAN visibility on non-default port"
assert_eq "$(cat "$MCBESM_ROOT/instances/alpha/version.txt")" "bedrock-server-1.26.66.1.zip" "alpha records version.txt"

"$CLI" create beta >/dev/null
assert_eq "$(grep '^server-port=' "$MCBESM_ROOT/instances/beta/server.properties" | cut -d= -f2)" "41677" "beta increments port by +2 (41677)"

# Create with explicit version argument
"$CLI" create gamma "" "1.25.0.1" >/dev/null
assert_eq "$(cat "$MCBESM_ROOT/instances/gamma/version.txt")" "bedrock-server-1.25.0.1.zip" "create honors explicit version argument"

# Corrupt download should fail cleanly and leave no leftover instance dir
if "$CLI" create badver 42000 99.0.0.1 >/dev/null 2>&1; then
    fail "corrupt zip should fail create"
else
    if [ ! -d "$MCBESM_ROOT/instances/badver" ]; then
        pass "corrupt zip cleans up and fails create"
    else
        fail "corrupt zip left partial instance directory"
    fi
fi

# 4. Start fresh instance with NO worlds/ subdirectories yet (fixes create/start deadlock)
"$CLI" start alpha >/dev/null
pass "fresh instance starts without existing worlds/"

# Duplicate start must be rejected
if "$CLI" start alpha >/dev/null 2>&1; then
    fail "duplicate start should be rejected"
else
    pass "duplicate start rejected while running"
fi

# Console works when running and fails when stopped
console_out="$("$CLI" console alpha)"
assert_contains "$console_out" "ATTACHED:mc_alpha" "console attaches to running session"

if "$CLI" console beta >/dev/null 2>&1; then
    fail "console on offline instance should fail"
else
    pass "console rejects offline instance"
fi

# Graceful stop
"$CLI" stop alpha >/dev/null
if "$CLI" console alpha >/dev/null 2>&1; then
    fail "alpha should be offline after stop"
else
    pass "graceful stop terminates session"
fi

# Restart and --force stop
"$CLI" restart alpha >/dev/null
assert_contains "$("$CLI" console alpha)" "ATTACHED:mc_alpha" "restart brings server back online"
"$CLI" stop alpha --force >/dev/null
if "$CLI" console alpha >/dev/null 2>&1; then
    fail "alpha should be offline after --force stop"
else
    pass "--force stop terminates session"
fi

# 5. Config with special characters (/, &, spaces) & invalid key rejection
"$CLI" config alpha server-name "A/B & C Server" >/dev/null
assert_eq "$("$CLI" config alpha server-name | sed 's/\x1b\[[0-9;]*m//g')" "Current server-name: A/B & C Server" "config handles /, &, and spaces safely"

if "$CLI" config alpha nonexistent-key foo >/dev/null 2>&1; then
    fail "invalid config key should fail"
else
    pass "config rejects nonexistent key"
fi

# 6. Import directory, .mcworld zip, nested-folder level.dat zip, and missing source error
src_dir="$TMP_WORK/world_dir_src"
mkdir -p "$src_dir"
printf 'leveldat' > "$src_dir/level.dat"
"$CLI" import alpha "$src_dir" "Bedrock level" >/dev/null
if [ -f "$MCBESM_ROOT/instances/alpha/worlds/Bedrock level/level.dat" ]; then
    pass "import directory world with spaces"
else
    fail "import directory failed"
fi

# Nested archive (wrapped inside outer_folder/level.dat)
nested_stage="$TMP_WORK/nested_stage"
mkdir -p "$nested_stage/outer_folder"
printf 'nested-level' > "$nested_stage/outer_folder/level.dat"
make_zip "$nested_stage" "$TMP_WORK/My_World.mcworld"
"$CLI" import alpha "$TMP_WORK/My_World.mcworld" "My World" >/dev/null
if [ -f "$MCBESM_ROOT/instances/alpha/worlds/My World/level.dat" ]; then
    pass "import .mcworld unwraps nested level.dat"
else
    fail "import nested .mcworld failed"
fi

if "$CLI" import alpha "$TMP_WORK/does_not_exist.mcworld" "Nope" >/dev/null 2>&1; then
    fail "import missing source should fail"
else
    pass "import rejects missing source path"
fi

# 7. Interactive start with world names containing spaces (fixes word-splitting bug)
# Sorted order in alpha/worlds: [0] Bedrock level, [1] My World
printf '1\n' | "$CLI" start alpha >/dev/null
assert_eq "$("$CLI" config alpha level-name | sed 's/\x1b\[[0-9;]*m//g')" "Current level-name: My World" "interactive start handles world names with spaces"

"$CLI" stop alpha >/dev/null

# Invalid index must fail without corrupting level-name
if printf '99\n' | "$CLI" start alpha >/dev/null 2>&1; then
    fail "out-of-range world index should fail"
else
    assert_eq "$("$CLI" config alpha level-name | sed 's/\x1b\[[0-9;]*m//g')" "Current level-name: My World" "invalid world index preserves level-name"
fi

# 8. Worlds listing & status truncation with long instance name
worlds_out="$("$CLI" worlds alpha)"
assert_contains "$worlds_out" "My World" "worlds lists imported world"
assert_contains "$worlds_out" "(active)" "worlds marks active world"

"$CLI" create "very_long_instance_name_12345" >/dev/null
status_out="$("$CLI" status)"
assert_contains "$status_out" "very_long_in.." "status truncates long instance names cleanly"

# 9. Versions & pin CLI
"$CLI" pin 1.25.0.1 >/dev/null
assert_eq "$(cat "$MCBESM_ROOT/version_pin.txt")" "bedrock-server-1.25.0.1.zip" "pin writes normalized zip name"
"$CLI" create pinned_srv >/dev/null
assert_eq "$(cat "$MCBESM_ROOT/instances/pinned_srv/version.txt")" "bedrock-server-1.25.0.1.zip" "create honors version_pin.txt"
"$CLI" pin clear >/dev/null
if [ ! -f "$MCBESM_ROOT/version_pin.txt" ]; then
    pass "pin clear removes version_pin.txt"
else
    fail "pin clear failed"
fi

versions_out="$("$CLI" versions)"
assert_contains "$versions_out" "bedrock-server-1.26.66.1.zip" "versions command lists cached binaries"

# 10. Update preserves server.properties and worlds/ while updating version.txt
"$CLI" start alpha "My World" >/dev/null
"$CLI" update alpha 1.26.67.2 >/dev/null
assert_eq "$(cat "$MCBESM_ROOT/instances/alpha/version.txt")" "bedrock-server-1.26.67.2.zip" "update advances version.txt"
assert_eq "$("$CLI" config alpha server-name | sed 's/\x1b\[[0-9;]*m//g')" "Current server-name: A/B & C Server" "update preserves server.properties"
if [ -f "$MCBESM_ROOT/instances/alpha/worlds/My World/level.dat" ]; then
    pass "update preserves worlds/"
else
    fail "update wiped worlds/"
fi
assert_contains "$("$CLI" console alpha)" "ATTACHED:mc_alpha" "update restarts instance if it was running"

# 11. Backup (while running -> save hold/resume) & Restore round-trip
"$CLI" backup alpha >/dev/null
backup_file="$(find "$MCBESM_ROOT/backups/alpha" -name '*.tar.gz' | head -n 1)"
if [ -f "$backup_file" ]; then
    pass "backup creates tar.gz archive"
else
    fail "backup archive missing"
fi
assert_contains "$(cat "$MOCK_SCREENS/mc_alpha.stuff")" "save hold" "backup sends save hold when running"
assert_contains "$(cat "$MOCK_SCREENS/mc_alpha.stuff")" "save resume" "backup sends save resume when running"

"$CLI" stop alpha >/dev/null
rm -rf "$MCBESM_ROOT/instances/alpha/worlds/My World"
"$CLI" restore alpha "$backup_file" -y >/dev/null
if [ -f "$MCBESM_ROOT/instances/alpha/worlds/My World/level.dat" ]; then
    pass "restore recovers deleted world"
else
    fail "restore failed"
fi

# 12. Delete guards & success
"$CLI" start alpha "My World" >/dev/null
if "$CLI" delete alpha -y >/dev/null 2>&1; then
    fail "delete should refuse running instance"
else
    pass "delete refuses running instance"
fi

"$CLI" stop alpha >/dev/null
"$CLI" delete alpha -y >/dev/null
if [ ! -d "$MCBESM_ROOT/instances/alpha" ]; then
    pass "delete removes stopped instance"
else
    fail "delete failed"
fi

if "$CLI" delete nonexistent -y >/dev/null 2>&1; then
    fail "delete nonexistent should fail"
else
    pass "delete rejects nonexistent instance"
fi

# 13. Snap environment simulation (SNAP_USER_COMMON + tmux backend isolation)
snap_common="$TMP_WORK/snap_common"
mkdir -p "$snap_common"
snap_doctor="$(env -u MCBESM_ROOT -u MCBESM_DATA_DIR -u SCREENDIR -u MCBESM_SESSION_BACKEND SNAP_USER_COMMON="$snap_common" "$CLI" doctor)"
assert_contains "$snap_doctor" "Data dir: $snap_common" "Snap mode resolves DATA_DIR to SNAP_USER_COMMON"
assert_contains "$snap_doctor" "Session backend: tmux" "Snap mode auto-selects tmux session backend"
assert_contains "$snap_doctor" "Tmux socket: $snap_common/.tmux.sock" "Snap mode stores tmux socket inside SNAP_USER_COMMON"
env -u MCBESM_ROOT -u MCBESM_DATA_DIR -u SCREENDIR -u MCBESM_SESSION_BACKEND SNAP_USER_COMMON="$snap_common" "$CLI" pin 1.26.66.1 >/dev/null
if [ -f "$snap_common/version_pin.txt" ] && [ ! -f "$REPO_DIR/version_pin.txt" ]; then
    pass "Snap mode writes state to SNAP_USER_COMMON without touching app dir"
else
    fail "Snap mode state isolation failed"
fi

# 14. Tmux backend full lifecycle test (start, console, backup, stop)
MCBESM_SESSION_BACKEND=tmux "$CLI" start beta >/dev/null
assert_contains "$(MCBESM_SESSION_BACKEND=tmux "$CLI" console beta)" "TMUX_ATTACHED:mc_beta" "tmux backend attaches console"
MCBESM_SESSION_BACKEND=tmux "$CLI" backup beta >/dev/null
assert_contains "$(cat "$MOCK_SCREENS/mc_beta.tmux.keys")" "save hold" "tmux backend sends save hold"
MCBESM_SESSION_BACKEND=tmux "$CLI" stop beta >/dev/null
if MCBESM_SESSION_BACKEND=tmux "$CLI" console beta >/dev/null 2>&1; then
    fail "tmux backend stop should terminate session"
else
    pass "tmux backend stop terminates session"
fi

printf '\n=== Summary: %d passed, %d failed ===\n' "$PASS_COUNT" "$FAIL_COUNT"
[ "$FAIL_COUNT" -eq 0 ]
