#!/usr/bin/env bash
# install.sh — Install MCBESM globally (/usr/local/bin/mcbesm) or per-user (--user)

set -euo pipefail

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# shellcheck source=config/mcbesm.conf
source "$REPO_DIR/config/mcbesm.conf"
# shellcheck source=lib/ui.sh
source "$REPO_DIR/lib/ui.sh"
# shellcheck source=lib/core.sh
source "$REPO_DIR/lib/core.sh"

USER_INSTALL=0
if [ "${1:-}" = "--user" ]; then
    USER_INSTALL=1
fi

print_header
info_msg "Checking Ubuntu runtime dependencies..."
if ! check_dependencies screen curl unzip file tar awk sed grep column; then
    warn_msg "Install the missing packages above, then re-run ./install.sh."
    exit 1
fi

chmod +x "$REPO_DIR/bin/mcbesm"

if [ "$USER_INSTALL" -eq 1 ]; then
    TARGET_DIR="$HOME/.local/bin"
    mkdir -p "$TARGET_DIR"
    ln -sf "$REPO_DIR/bin/mcbesm" "$TARGET_DIR/mcbesm"
    success_msg "Installed symlink: $TARGET_DIR/mcbesm -> $REPO_DIR/bin/mcbesm"
    case ":$PATH:" in
        *":$TARGET_DIR:"*) ;;
        *) warn_msg "$TARGET_DIR is not in your PATH. Add: export PATH=\"\$HOME/.local/bin:\$PATH\"" ;;
    esac
else
    TARGET_LINK="/usr/local/bin/mcbesm"
    if [ -w "/usr/local/bin" ]; then
        ln -sf "$REPO_DIR/bin/mcbesm" "$TARGET_LINK"
    elif command -v sudo >/dev/null 2>&1; then
        info_msg "Requesting sudo to symlink $TARGET_LINK..."
        sudo ln -sf "$REPO_DIR/bin/mcbesm" "$TARGET_LINK"
    else
        error_msg "Cannot write to /usr/local/bin and sudo is unavailable. Try: ./install.sh --user"
        exit 1
    fi
    success_msg "Installed symlink: $TARGET_LINK -> $REPO_DIR/bin/mcbesm"
fi

info_msg "Run 'mcbesm doctor' or 'mcbesm help' from any directory to get started."
