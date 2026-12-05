#!/usr/bin/env bash
# lib/ui.sh — Terminal UI components, colors, tables, and prompts

# Guard against duplicate sourcing (also satisfies ShellCheck unused-var checks when sourced alone)
if [ -n "${_MCBESM_UI_LOADED:-}" ]; then
    return 0
fi
_MCBESM_UI_LOADED=1

# --- Color & Style Definitions ---
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[0;33m'
BLUE='\033[0;34m'
CYAN='\033[0;36m'
WHITE='\033[1;37m'
BOLD='\033[1m'
NC='\033[0m'

# --- Icons ---
CHECKMARK="✔"
CROSS="✘"
INFO="ℹ"
WARN="⚠"

# --- Advanced UI Elements ---

# Generates a horizontal line that adapts to terminal width (non-TTY safe)
draw_hr() {
    local cols=85
    if [ -t 1 ] && command -v tput >/dev/null 2>&1; then
        local detected
        detected="$(tput cols 2>/dev/null || true)"
        if [[ "$detected" =~ ^[0-9]+$ ]] && [ "$detected" -ge 40 ]; then
            cols="$detected"
        fi
    fi
    [ "$cols" -gt 100 ] && cols=100

    local line
    line="$(printf '%*s' "$cols" '' | tr ' ' '-')"
    printf '%b%s%b\n' "$BLUE" "$line" "$NC"
}

# --- Messaging Functions ---

success_msg() { printf '%b%b%s SUCCESS:%b %s\n' "$GREEN" "$BOLD" "$CHECKMARK" "$NC" "$1"; }
error_msg()   { printf '%b%b%s ERROR:%b %s\n' "$RED" "$BOLD" "$CROSS" "$NC" "$1" >&2; }
info_msg()    { printf '%b%b%s INFO:%b %s\n' "$CYAN" "$BOLD" "$INFO" "$NC" "$1"; }
warn_msg()    { printf '%b%b%s WARNING:%b %s\n' "$YELLOW" "$BOLD" "$WARN" "$NC" "$1"; }

# --- Dashboard & Table UI ---
print_header() {
    local title="MCBESM: Bedrock Server Management Suite"
    local border
    border="$(printf '═%.0s' {1..84})"

    printf '%b%b╔%s╗%b\n' "$BLUE" "$BOLD" "$border" "$NC"
    printf '%b║%b %b%b%-82s%b %b║%b\n' "$BLUE" "$NC" "$WHITE" "$BOLD" "  $title" "$NC" "$BLUE" "$NC"
    printf '%b%b╚%s╝%b\n' "$BLUE" "$BOLD" "$border" "$NC"
}

print_table_header() {
    draw_hr
    printf '%b%-14s | %-16s | %-10s | %-10s | %-16s | %-6s%b\n' \
        "$BOLD" "INSTANCE" "ACTIVE WORLD" "STATUS" "VERSION" "IP ADDRESS" "PORT" "$NC"
    draw_hr
}

print_usage() {
    print_header
    printf '%bUsage:%b mcbesm <command> [args...]\n\n' "$BOLD" "$NC"

    printf '%bInstance & Lifecycle Management:%b\n' "$BOLD" "$NC"
    printf '  %bcreate%b   <name> [port] [version]  Deploy a new server instance\n' "$CYAN" "$NC"
    printf '  %bstart%b    <name> [world]           Start server (interactive or direct world)\n' "$CYAN" "$NC"
    printf '  %bstop%b     <name> [--force]         Graceful shutdown (or --force kill)\n' "$CYAN" "$NC"
    printf '  %brestart%b  <name>                   Restart server with active world\n' "$CYAN" "$NC"
    printf '  %bconsole%b  <name>                   Attach to the live server terminal\n' "$CYAN" "$NC"
    printf '  %bdelete%b   <name> [-y|--yes]        Permanently remove instance and all worlds\n\n' "$CYAN" "$NC"

    printf '%bWorlds, Config & Backups:%b\n' "$BOLD" "$NC"
    printf '  %bstatus%b                            View dashboard (Instances vs. Active Worlds)\n' "$CYAN" "$NC"
    printf '  %bworlds%b   <name>                   List all worlds stored inside an instance\n' "$CYAN" "$NC"
    printf '  %bimport%b   <name> <path> <world>    Import .mcworld, .zip, .rar, or folder\n' "$CYAN" "$NC"
    printf '  %bconfig%b   <name> [key] [value...]  View or edit server.properties\n' "$CYAN" "$NC"
    printf '  %bbackup%b   <name>                   Archive worlds and configs to backups/\n' "$CYAN" "$NC"
    printf '  %brestore%b  <name> <archive> [-y]    Restore worlds and configs from backup\n\n' "$CYAN" "$NC"

    printf '%bVersions & Diagnostics:%b\n' "$BOLD" "$NC"
    printf '  %bversions%b                          List cached server binaries and active pin\n' "$CYAN" "$NC"
    printf '  %bpin%b      [version|clear]          Show, set, or clear global version pin\n' "$CYAN" "$NC"
    printf '  %bupdate%b   <name|all> [version]     Upgrade server binaries safely\n' "$CYAN" "$NC"
    printf '  %bdoctor%b                            Check Ubuntu runtime dependencies\n\n' "$CYAN" "$NC"

    draw_hr
    printf '%bTip:%b Drag and drop world files into the terminal to paste their path!\n' "$YELLOW" "$NC"
}

# --- User Interaction ---

confirm_action() {
    local prompt="$1"
    printf '%b%b%s CONFIRM:%b %s [y/N]: ' "$YELLOW" "$BOLD" "$WARN" "$NC" "$prompt"
    local response=""
    read -r response
    case "$response" in
        [yY][eE][sS]|[yY]) return 0 ;;
        *) return 1 ;;
    esac
}
