#!/usr/bin/env bash
# lib/core.sh — Core server orchestration, lifecycle, config, backup, and update logic
# shellcheck source-path=SCRIPTDIR

if [ -z "${INSTANCES_DIR:-}" ] || [ -z "${API_URL:-}" ]; then
    _CORE_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
    # shellcheck source=../config/mcbesm.conf
    source "$_CORE_DIR/../config/mcbesm.conf"
fi

if [ -z "${_MCBESM_UI_LOADED:-}" ]; then
    _CORE_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
    # shellcheck source=ui.sh
    source "$_CORE_DIR/ui.sh"
fi

# --- Internal Helpers ---

_apt_pkg_for_cmd() {
    case "$1" in
        column) printf 'bsdextrautils' ;;
        awk)    printf 'gawk' ;;
        ss)     printf 'iproute2' ;;
        *)      printf '%s' "$1" ;;
    esac
}

check_dependencies() {
    local cmds=("$@")
    if [ ${#cmds[@]} -eq 0 ]; then
        cmds=("$(_session_tool)" curl unzip file tar awk sed grep column)
    fi

    local missing=()
    local pkgs=()
    local cmd pkg
    for cmd in "${cmds[@]}"; do
        if ! command -v "$cmd" >/dev/null 2>&1; then
            missing+=("$cmd")
            pkg="$(_apt_pkg_for_cmd "$cmd")"
            case " ${pkgs[*]} " in
                *" $pkg "*) ;;
                *) pkgs+=("$pkg") ;;
            esac
        fi
    done

    if [ ${#missing[@]} -gt 0 ]; then
        error_msg "Missing required dependencies: ${missing[*]}"
        info_msg "Install on Ubuntu with: sudo apt update && sudo apt install -y ${pkgs[*]}"
        return 1
    fi
    return 0
}

is_valid_instance_name() {
    local name="$1"
    [[ -n "$name" && "$name" != "." && "$name" != ".." && "$name" =~ ^[a-zA-Z0-9._-]+$ ]]
}

is_valid_world_name() {
    local name="$1"
    [[ -n "$name" && "$name" != "." && "$name" != ".." && "$name" != *"/"* ]]
}

_resolve_session_backend() {
    case "${SESSION_BACKEND:-auto}" in
        tmux)   printf 'tmux' ;;
        screen) printf 'screen' ;;
        *)
            if [ -n "${SNAP_USER_COMMON:-}" ]; then
                printf 'tmux'
            elif command -v screen >/dev/null 2>&1; then
                printf 'screen'
            elif command -v tmux >/dev/null 2>&1; then
                printf 'tmux'
            else
                printf 'screen'
            fi
            ;;
    esac
}

_session_tool() {
    _resolve_session_backend
}

is_running() {
    local name="$1"
    if [ "$(_resolve_session_backend)" = "tmux" ]; then
        tmux -S "$TMUX_SOCKET" has-session -t "=mc_${name}" 2>/dev/null
    else
        screen -ls 2>/dev/null | awk -v target="mc_${name}" '
            $0 !~ /\(Dead/ && $1 ~ /^[0-9]+\./ {
                sess = $1
                sub(/^[0-9]+\./, "", sess)
                if (sess == target) { found = 1; exit }
            }
            END { exit(found ? 0 : 1) }
        '
    fi
}

_sess_start() {
    local name="$1"
    local inst_dir="$2"
    if [ "$(_resolve_session_backend)" = "tmux" ]; then
        (
            cd "$inst_dir" || exit 1
            tmux -S "$TMUX_SOCKET" new-session -d -s "mc_$name" \
                "export LD_LIBRARY_PATH=. && exec ./bedrock_server"
        )
    else
        (
            cd "$inst_dir" || exit 1
            screen -dmS "mc_$name" bash -c 'export LD_LIBRARY_PATH=. && exec ./bedrock_server'
        )
    fi
}

_sess_send() {
    local name="$1"
    local cmd="$2"
    if [ "$(_resolve_session_backend)" = "tmux" ]; then
        tmux -S "$TMUX_SOCKET" send-keys -t "=mc_${name}:" "$cmd" Enter
    else
        screen -S "mc_$name" -X stuff "${cmd}$(printf '\r')"
    fi
}

_sess_kill() {
    local name="$1"
    if [ "$(_resolve_session_backend)" = "tmux" ]; then
        tmux -S "$TMUX_SOCKET" kill-session -t "=mc_$name"
    else
        screen -S "mc_$name" -X quit
    fi
}

_sess_attach() {
    local name="$1"
    if [ "$(_resolve_session_backend)" = "tmux" ]; then
        printf '%b%bIMPORTANT:%b Press %bCtrl+B%b then %bD%b to detach.\n' "$YELLOW" "$BOLD" "$NC" "$CYAN" "$NC" "$CYAN" "$NC"
        printf 'Do %bNOT%b press Ctrl+C or you will terminate the server!\n' "$RED" "$NC"
        [ -t 0 ] && sleep 1
        tmux -S "$TMUX_SOCKET" attach-session -t "=mc_$name"
    else
        printf '%b%bIMPORTANT:%b Press %bCtrl+A%b then %bD%b to detach.\n' "$YELLOW" "$BOLD" "$NC" "$CYAN" "$NC" "$CYAN" "$NC"
        printf 'Do %bNOT%b press Ctrl+C or you will terminate the server!\n' "$RED" "$NC"
        [ -t 0 ] && sleep 1
        screen -r "mc_$name"
    fi
}

_sess_cleanup() {
    if [ "$(_resolve_session_backend)" = "screen" ]; then
        screen -wipe >/dev/null 2>&1 || true
    fi
}

get_property() {
    local file="$1"
    local key="$2"
    [ -f "$file" ] || return 1
    awk -v key="$key" '
        index($0, key "=") == 1 {
            val = substr($0, length(key) + 2)
            gsub(/\r/, "", val)
            print val
            found = 1
            exit
        }
        END { if (!found) exit 1 }
    ' "$file"
}

set_property() {
    local file="$1"
    local key="$2"
    local value="$3"
    [ -f "$file" ] || return 1

    local tmp
    tmp="$(mktemp "${file}.tmp.XXXXXX")" || return 1

    if MCBESM_PROP_VAL="$value" awk -v key="$key" '
        BEGIN { found = 0; val = ENVIRON["MCBESM_PROP_VAL"] }
        {
            gsub(/\r/, "", $0)
            if (!found && index($0, key "=") == 1) {
                print key "=" val
                found = 1
            } else {
                print $0
            }
        }
        END { if (!found) exit 1 }
    ' "$file" > "$tmp"; then
        mv "$tmp" "$file"
    else
        rm -f "$tmp"
        return 1
    fi
}

normalize_version_filename() {
    local ver="$1"
    ver="${ver#"${ver%%[![:space:]]*}"}"
    ver="${ver%"${ver##*[![:space:]]}"}"
    if [[ "$ver" == *.zip ]]; then
        basename "$ver"
    else
        printf 'bedrock-server-%s.zip' "$ver"
    fi
}

fetch_latest_version_url() {
    mkdir -p "$DOWNLOAD_CACHE"
    local version_json="$DOWNLOAD_CACHE/version.json"

    if ! curl -fsSL -H "Accept-Encoding: identity" -H "Accept-Language: en" \
        -A "$USER_AGENT" -o "$version_json" "$API_URL"; then
        error_msg "Failed to reach Mojang Bedrock download API."
        return 1
    fi

    local latest_url
    latest_url="$(grep -oE 'https://www\.minecraft\.net/bedrockdedicatedserver/bin-linux/[^"[:space:]]+\.zip' "$version_json" | head -n 1)"
    if [ -z "$latest_url" ]; then
        error_msg "API retrieval succeeded, but no Linux Bedrock Server URL was found."
        return 1
    fi

    printf '%s' "$latest_url"
}

download_bedrock_zip() {
    local target_file="$1"
    local target_url="$2"
    local dest_zip="$DOWNLOAD_CACHE/$target_file"
    local part_zip="$dest_zip.part"

    mkdir -p "$DOWNLOAD_CACHE"

    if [ -f "$dest_zip" ]; then
        if unzip -tq "$dest_zip" >/dev/null 2>&1; then
            info_msg "Using cached binary: $target_file"
            return 0
        fi
        warn_msg "Cached archive '$target_file' is corrupt; re-downloading..."
        rm -f "$dest_zip"
    fi

    info_msg "Downloading: $target_file"
    if ! curl -fsSL -A "$USER_AGENT" -o "$part_zip" "$target_url"; then
        rm -f "$part_zip"
        error_msg "Download failed for '$target_url'."
        return 1
    fi

    if ! unzip -tq "$part_zip" >/dev/null 2>&1; then
        rm -f "$part_zip"
        error_msg "Downloaded file '$target_file' is not a valid zip archive."
        return 1
    fi

    mv "$part_zip" "$dest_zip"
    return 0
}

_resolve_target_version() {
    local requested_version="${1:-}"
    local target_file=""
    local target_url=""

    if [ -n "$requested_version" ]; then
        target_file="$(normalize_version_filename "$requested_version")"
        target_url="$BEDROCK_DOWNLOAD_BASE/$target_file"
        info_msg "Using requested version: $target_file" >&2
    elif [ -f "$PIN_FILE" ] && [ -s "$PIN_FILE" ]; then
        local pinned
        pinned="$(tr -d '\r\n' < "$PIN_FILE")"
        target_file="$(normalize_version_filename "$pinned")"
        target_url="$BEDROCK_DOWNLOAD_BASE/$target_file"
        warn_msg "Version pin active: $target_file" >&2
    else
        info_msg "Checking API for latest version..." >&2
        target_url="$(fetch_latest_version_url)" || return 1
        target_file="${target_url##*/}"
    fi

    printf '%s\t%s\n' "$target_file" "$target_url"
}

port_in_use() {
    local port="$1"
    local prop p4 p6
    for prop in "$INSTANCES_DIR"/*/server.properties; do
        [ -f "$prop" ] || continue
        p4="$(get_property "$prop" "server-port" 2>/dev/null || true)"
        p6="$(get_property "$prop" "server-portv6" 2>/dev/null || true)"
        if [ "$p4" = "$port" ] || [ "$p6" = "$port" ]; then
            return 0
        fi
    done

    if command -v ss >/dev/null 2>&1; then
        if ss -tuln 2>/dev/null | awk -v p="$port" '
            {
                for (i = 1; i <= NF; i++) {
                    if ($i ~ (":" p "$")) { found = 1; exit }
                }
            }
            END { exit(found ? 0 : 1) }
        '; then
            return 0
        fi
    fi

    return 1
}

find_next_available_port() {
    local max_port=""
    local prop p
    for prop in "$INSTANCES_DIR"/*/server.properties; do
        [ -f "$prop" ] || continue
        p="$(get_property "$prop" "server-port" 2>/dev/null || true)"
        if [[ "$p" =~ ^[0-9]+$ ]]; then
            if [ -z "$max_port" ] || [ "$p" -gt "$max_port" ]; then
                max_port="$p"
            fi
        fi
    done

    local candidate
    if [ -z "$max_port" ]; then
        candidate="$DEFAULT_BASE_PORT"
    else
        candidate=$((max_port + 2))
    fi

    while port_in_use "$candidate" || port_in_use "$((candidate + 1))"; do
        candidate=$((candidate + 2))
    done

    printf '%s' "$candidate"
}

_mc_launch_screen() {
    local instance_name="$1"
    local selected_world="$2"
    local inst_dir="$INSTANCES_DIR/$instance_name"
    local prop_file="$inst_dir/server.properties"

    if [ -f "$prop_file" ] && get_property "$prop_file" "level-name" >/dev/null 2>&1; then
        set_property "$prop_file" "level-name" "$selected_world" || return 1
    fi

    info_msg "Launching '$instance_name' with world '$selected_world'..."
    if ! _sess_start "$instance_name" "$inst_dir"; then
        error_msg "Failed to launch session for '$instance_name'."
        return 1
    fi

    success_msg "Server is live! Use 'mcbesm console $instance_name' to view."
}

# --- Function: Create a New Instance ---
mc_create() {
    local world_name="$1"
    local requested_port="${2:-}"
    local requested_version="${3:-}"

    if [ -z "$world_name" ]; then
        error_msg "Usage: mcbesm create <instance_name> [port] [version]"
        return 1
    fi

    if ! is_valid_instance_name "$world_name"; then
        error_msg "Invalid instance name '$world_name'. Use only letters, numbers, '.', '_', '-'."
        return 1
    fi

    check_dependencies curl unzip awk || return 1

    local inst_dir="$INSTANCES_DIR/$world_name"
    if [ -d "$inst_dir" ]; then
        error_msg "Instance '$world_name' already exists."
        return 1
    fi

    local final_port
    if [ -n "$requested_port" ]; then
        if ! [[ "$requested_port" =~ ^[0-9]+$ ]] || [ "$requested_port" -lt 1024 ] || [ "$requested_port" -gt 65534 ]; then
            error_msg "Invalid port '$requested_port'. Choose an integer between 1024 and 65534."
            return 1
        fi
        if port_in_use "$requested_port" || port_in_use "$((requested_port + 1))"; then
            error_msg "Port $requested_port (or IPv6 port $((requested_port + 1))) is already in use."
            return 1
        fi
        final_port="$requested_port"
    else
        info_msg "Scanning for available port pair..."
        final_port="$(find_next_available_port)"
    fi

    local resolved
    resolved="$(_resolve_target_version "$requested_version")" || return 1
    local target_file target_url
    IFS=$'\t' read -r target_file target_url <<< "$resolved"

    download_bedrock_zip "$target_file" "$target_url" || return 1

    info_msg "Extracting to instances/$world_name..."
    mkdir -p "$inst_dir" "$inst_dir/worlds"
    if ! unzip -o -q "$DOWNLOAD_CACHE/$target_file" -d "$inst_dir"; then
        rm -rf "$inst_dir"
        error_msg "Extraction failed for '$target_file'; cleaned up '$inst_dir'."
        return 1
    fi

    local prop_file="$inst_dir/server.properties"
    if [ ! -f "$prop_file" ] && [ -f "$TEMPLATES_DIR/server.properties" ]; then
        cp "$TEMPLATES_DIR/server.properties" "$prop_file"
    fi

    if [ -f "$prop_file" ]; then
        set_property "$prop_file" "server-port" "$final_port" || true
        set_property "$prop_file" "server-portv6" "$((final_port + 1))" || true
        set_property "$prop_file" "server-udp-ports" "$final_port" || true
        set_property "$prop_file" "view-distance" "$DEFAULT_VIEW_DISTANCE" || true
        if [ "$final_port" -ne 19132 ]; then
            set_property "$prop_file" "enable-lan-visibility" "false" || true
        fi
    fi

    if [ -f "$inst_dir/bedrock_server" ]; then
        chmod +x "$inst_dir/bedrock_server"
    fi

    printf '%s\n' "$target_file" > "$inst_dir/version.txt"
    success_msg "Instance '$world_name' ready on port $final_port (IPv6: $((final_port + 1)))!"
}

# --- Function: Start a Server ---
mc_start() {
    local instance_name="$1"
    local requested_world="${2:-}"

    if [ -z "$instance_name" ]; then
        error_msg "Usage: mcbesm start <instance_name> [world_name]"
        return 1
    fi

    if ! is_valid_instance_name "$instance_name"; then
        error_msg "Invalid instance name '$instance_name'."
        return 1
    fi

    check_dependencies "$(_session_tool)" awk || return 1

    local inst_dir="$INSTANCES_DIR/$instance_name"
    local worlds_dir="$inst_dir/worlds"
    local prop_file="$inst_dir/server.properties"

    if [ ! -d "$inst_dir" ]; then
        error_msg "Instance '$instance_name' not found."
        return 1
    fi

    if is_running "$instance_name"; then
        error_msg "Instance '$instance_name' is already running."
        return 1
    fi

    local worlds=()
    if [ -d "$worlds_dir" ]; then
        local dir
        while IFS= read -r -d '' dir; do
            worlds+=("$(basename "$dir")")
        done < <(find "$worlds_dir" -mindepth 1 -maxdepth 1 -type d -print0 | LC_ALL=C sort -z)
    fi

    local selected_world=""
    if [ -n "$requested_world" ]; then
        if ! is_valid_world_name "$requested_world" || [ ! -d "$worlds_dir/$requested_world" ]; then
            error_msg "World '$requested_world' not found in '$instance_name'."
            return 1
        fi
        selected_world="$requested_world"
    elif [ ${#worlds[@]} -eq 0 ]; then
        selected_world="$(get_property "$prop_file" "level-name" 2>/dev/null || true)"
        selected_world="${selected_world:-Bedrock level}"
        info_msg "No existing worlds found; Bedrock will generate '$selected_world' on first boot."
    else
        info_msg "Available worlds in '$instance_name':"
        local i
        for i in "${!worlds[@]}"; do
            printf '  [%d] %s\n' "$i" "${worlds[$i]}"
        done
        printf '%b%bSelect world index [Default 0]: %b' "$YELLOW" "$BOLD" "$NC"
        local choice=""
        read -r choice
        choice="${choice:-0}"
        if ! [[ "$choice" =~ ^[0-9]+$ ]] || [ "$choice" -lt 0 ] || [ "$choice" -ge "${#worlds[@]}" ]; then
            error_msg "Invalid world index '$choice'."
            return 1
        fi
        selected_world="${worlds[$choice]}"
    fi

    _mc_launch_screen "$instance_name" "$selected_world"
}

# --- Function: Stop a Server ---
mc_stop() {
    local name="$1"
    local flag="${2:-}"

    if [ -z "$name" ]; then
        error_msg "Usage: mcbesm stop <instance_name> [--force]"
        return 1
    fi

    if ! is_valid_instance_name "$name"; then
        error_msg "Invalid instance name '$name'."
        return 1
    fi

    check_dependencies "$(_session_tool)" awk || return 1

    if ! is_running "$name"; then
        error_msg "Server '$name' is not running."
        return 1
    fi

    if [ "$flag" = "--force" ]; then
        warn_msg "Force-stopping '$name'..."
        _sess_kill "$name"
        success_msg "Server '$name' force-stopped."
        return 0
    fi

    info_msg "Stopping '$name'..."
    _sess_send "$name" "stop"

    local elapsed=0
    local timeout="${STOP_TIMEOUT:-30}"
    while is_running "$name" && [ "$elapsed" -lt "$timeout" ]; do
        sleep 1
        elapsed=$((elapsed + 1))
    done

    if is_running "$name"; then
        warn_msg "Server '$name' did not exit within ${timeout}s. Use 'mcbesm stop $name --force' if stuck."
        return 1
    fi

    success_msg "Server '$name' stopped."
}

# --- Function: Restart a Server ---
mc_restart() {
    local name="$1"

    if [ -z "$name" ]; then
        error_msg "Usage: mcbesm restart <instance_name>"
        return 1
    fi

    if ! is_valid_instance_name "$name"; then
        error_msg "Invalid instance name '$name'."
        return 1
    fi

    local inst_dir="$INSTANCES_DIR/$name"
    if [ ! -d "$inst_dir" ]; then
        error_msg "Instance '$name' not found."
        return 1
    fi

    local active_world
    active_world="$(get_property "$inst_dir/server.properties" "level-name" 2>/dev/null || true)"
    active_world="${active_world:-Bedrock level}"

    if is_running "$name"; then
        mc_stop "$name" || return 1
    fi

    _mc_launch_screen "$name" "$active_world"
}

# --- Function: Attach to Server Console ---
mc_console() {
    local name="$1"

    if [ -z "$name" ]; then
        error_msg "Usage: mcbesm console <instance_name>"
        return 1
    fi

    if ! is_valid_instance_name "$name"; then
        error_msg "Invalid instance name '$name'."
        return 1
    fi

    check_dependencies "$(_session_tool)" awk || return 1

    if ! is_running "$name"; then
        error_msg "Server '$name' is not currently running."
        return 1
    fi

    info_msg "Attaching to '$name' console..."
    _sess_attach "$name"
}

# --- Function: Advanced Status Dashboard ---
mc_status() {
    check_dependencies "$(_session_tool)" awk || return 1
    _sess_cleanup

    local local_ip="127.0.0.1"
    if command -v hostname >/dev/null 2>&1; then
        local detected_ip
        detected_ip="$(hostname -I 2>/dev/null | awk '{print $1}' || true)"
        [ -n "$detected_ip" ] && local_ip="$detected_ip"
    fi

    print_header
    print_table_header

    local count=0
    local world_path
    for world_path in "$INSTANCES_DIR"/*; do
        [ -d "$world_path" ] || continue
        count=$((count + 1))

        local name prop_file s_col s_txt port active_world ver disp_name disp_world
        name="$(basename "$world_path")"
        prop_file="$world_path/server.properties"

        if is_running "$name"; then
            s_col="$GREEN"
            s_txt="Running"
        else
            s_col="$RED"
            s_txt="Offline"
        fi

        port="$(get_property "$prop_file" "server-port" 2>/dev/null || true)"
        active_world="$(get_property "$prop_file" "level-name" 2>/dev/null || true)"
        active_world="${active_world:-Bedrock level}"

        if [ -f "$world_path/version.txt" ]; then
            ver="$(grep -oE '[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+' "$world_path/version.txt" | head -n 1 || true)"
        else
            ver="Unknown"
        fi

        disp_name="$name"
        [ ${#disp_name} -gt 14 ] && disp_name="${disp_name:0:12}.."
        disp_world="$active_world"
        [ ${#disp_world} -gt 16 ] && disp_world="${disp_world:0:14}.."

        printf '%-14s | ' "$disp_name"
        printf '%-16s | ' "$disp_world"
        printf '%b%-10s%b | ' "$s_col" "$s_txt" "$NC"
        printf '%-10s | ' "${ver:-Unknown}"
        printf '%-16s | ' "$local_ip"
        printf '%-6s\n' "${port:-19132}"
    done

    if [ "$count" -eq 0 ]; then
        info_msg "No instances found. Run 'mcbesm create <name>' to deploy one."
    fi
    draw_hr
}

# --- Function: Advanced Property Editor ---
mc_config() {
    local world_name="$1"
    local key="${2:-}"

    if [ -z "$world_name" ]; then
        error_msg "Usage: mcbesm config <instance_name> [key] [value...]"
        return 1
    fi

    if ! is_valid_instance_name "$world_name"; then
        error_msg "Invalid instance name '$world_name'."
        return 1
    fi

    local prop_file="$INSTANCES_DIR/$world_name/server.properties"
    if [ ! -f "$prop_file" ]; then
        error_msg "Instance '$world_name' or its server.properties was not found."
        return 1
    fi

    if [ -z "$key" ]; then
        print_header
        info_msg "Config for '$world_name':"
        draw_hr
        awk '
            /^[^#]/ && index($0, "=") {
                gsub(/\r/, "")
                eq = index($0, "=")
                k = substr($0, 1, eq - 1)
                v = substr($0, eq + 1)
                printf "%-45s %s\n", k, v
            }
        ' "$prop_file"
        draw_hr
        return 0
    fi

    if [ $# -lt 3 ]; then
        local cur
        if ! cur="$(get_property "$prop_file" "$key")"; then
            error_msg "Key '$key' not found in '$prop_file'."
            return 1
        fi
        printf 'Current %s: %b%s%b\n' "$key" "$YELLOW" "$cur" "$NC"
        return 0
    fi

    shift 2
    local value="$*"
    if ! set_property "$prop_file" "$key" "$value"; then
        error_msg "Key '$key' not found in '$prop_file'."
        return 1
    fi

    success_msg "Set $key to '$value'."
    if is_running "$world_name"; then
        warn_msg "Instance '$world_name' is running; restart required for changes to take effect."
    fi
}

# --- Function: Import Custom World ---
mc_import() {
    local instance="$1"
    local path="$2"
    local name="$3"

    if [ -z "$instance" ] || [ -z "$path" ] || [ -z "$name" ]; then
        error_msg "Usage: mcbesm import <instance_name> <path> <world_name>"
        return 1
    fi

    if ! is_valid_instance_name "$instance"; then
        error_msg "Invalid instance name '$instance'."
        return 1
    fi

    if ! is_valid_world_name "$name"; then
        error_msg "Invalid world name '$name'."
        return 1
    fi

    if [ ! -d "$INSTANCES_DIR/$instance" ]; then
        error_msg "Instance '$instance' not found."
        return 1
    fi

    if [ ! -e "$path" ]; then
        error_msg "Import source '$path' does not exist."
        return 1
    fi

    local dest="$INSTANCES_DIR/$instance/worlds/$name"
    if [ -d "$dest" ]; then
        confirm_action "World '$name' already exists in '$instance'. Overwrite?" || return 1
    fi

    local staging
    staging="$(mktemp -d)" || { error_msg "Failed to create staging directory."; return 1; }

    if [ -d "$path" ]; then
        if ! cp -r "$path/." "$staging/"; then
            rm -rf "$staging"
            error_msg "Failed to copy world directory '$path'."
            return 1
        fi
    else
        local mime=""
        if command -v file >/dev/null 2>&1; then
            mime="$(file --mime-type -b "$path" 2>/dev/null || true)"
        fi

        if [[ "$mime" == *"zip"* ]] || [[ "$path" == *.mcworld ]] || [[ "$path" == *.zip ]]; then
            check_dependencies unzip || { rm -rf "$staging"; return 1; }
            if ! unzip -o -q "$path" -d "$staging"; then
                rm -rf "$staging"
                error_msg "Failed to extract zip/mcworld archive '$path'."
                return 1
            fi
        elif [[ "$mime" == *"rar"* ]] || [[ "$path" == *.rar ]]; then
            if ! command -v unrar >/dev/null 2>&1; then
                rm -rf "$staging"
                error_msg "Missing 'unrar' to extract '$path'. Install with: sudo apt install -y unrar"
                return 1
            fi
            if ! unrar x -idq "$path" "$staging/"; then
                rm -rf "$staging"
                error_msg "Failed to extract RAR archive '$path'."
                return 1
            fi
        else
            rm -rf "$staging"
            error_msg "Unsupported archive format (${mime:-unknown}) for '$path'."
            return 1
        fi
    fi

    local source_root="$staging"
    if [ ! -f "$staging/level.dat" ]; then
        local level_dat
        level_dat="$(find "$staging" -maxdepth 4 -type f -name "level.dat" | head -n 1 || true)"
        if [ -n "$level_dat" ]; then
            source_root="$(dirname "$level_dat")"
        fi
    fi

    rm -rf "$dest"
    mkdir -p "$dest"
    if ! cp -r "$source_root/." "$dest/"; then
        rm -rf "$staging" "$dest"
        error_msg "Failed to finalize imported world '$name'."
        return 1
    fi

    rm -rf "$staging"
    chmod -R 755 "$dest"
    success_msg "Imported '$name' to '$instance'."
}

# --- Function: Delete Instance ---
mc_delete() {
    local name="$1"
    local auto_yes="${2:-}"

    if [ -z "$name" ]; then
        error_msg "Usage: mcbesm delete <instance_name> [-y|--yes]"
        return 1
    fi

    if ! is_valid_instance_name "$name"; then
        error_msg "Invalid instance name '$name'."
        return 1
    fi

    local inst_dir="$INSTANCES_DIR/$name"
    if [ ! -d "$inst_dir" ]; then
        error_msg "Instance '$name' not found."
        return 1
    fi

    if is_running "$name"; then
        error_msg "Server '$name' is running. Stop it first."
        return 1
    fi

    if [ "$auto_yes" = "-y" ] || [ "$auto_yes" = "--yes" ] || confirm_action "Delete ALL data for '$name'?"; then
        rm -rf "$inst_dir"
        success_msg "Instance '$name' deleted."
    else
        info_msg "Deletion cancelled."
    fi
}

# --- Function: List Worlds ---
mc_list_worlds() {
    local name="$1"

    if [ -z "$name" ]; then
        error_msg "Usage: mcbesm worlds <instance_name>"
        return 1
    fi

    if ! is_valid_instance_name "$name"; then
        error_msg "Invalid instance name '$name'."
        return 1
    fi

    local inst_dir="$INSTANCES_DIR/$name"
    local dir="$inst_dir/worlds"
    if [ ! -d "$inst_dir" ]; then
        error_msg "Instance '$name' not found."
        return 1
    fi

    local active_world
    active_world="$(get_property "$inst_dir/server.properties" "level-name" 2>/dev/null || true)"

    print_header
    info_msg "Worlds in '$name':"
    draw_hr

    local found=0
    if [ -d "$dir" ]; then
        local wpath wname
        while IFS= read -r -d '' wpath; do
            found=1
            wname="$(basename "$wpath")"
            if [ "$wname" = "$active_world" ]; then
                printf '  - %s %b(active)%b\n' "$wname" "$GREEN" "$NC"
            else
                printf '  - %s\n' "$wname"
            fi
        done < <(find "$dir" -mindepth 1 -maxdepth 1 -type d -print0 | LC_ALL=C sort -z)
    fi

    if [ "$found" -eq 0 ]; then
        info_msg "No worlds stored yet in '$name'."
    fi
    draw_hr
}

# --- Function: List Cached Versions ---
mc_versions() {
    print_header
    info_msg "Cached binaries (.cache/):"
    draw_hr

    local count=0
    local z
    for z in "$DOWNLOAD_CACHE"/*.zip; do
        [ -f "$z" ] || continue
        count=$((count + 1))
        printf '  - %s\n' "$(basename "$z")"
    done

    if [ "$count" -eq 0 ]; then
        info_msg "No cached server binaries found."
    fi

    draw_hr
    if [ -f "$PIN_FILE" ] && [ -s "$PIN_FILE" ]; then
        warn_msg "Active version pin: $(tr -d '\r\n' < "$PIN_FILE")"
    else
        info_msg "Active version pin: none (tracking latest)"
    fi
}

# --- Function: Pin Server Version ---
mc_pin() {
    local arg="${1:-}"

    if [ -z "$arg" ]; then
        if [ -f "$PIN_FILE" ] && [ -s "$PIN_FILE" ]; then
            info_msg "Current version pin: $(tr -d '\r\n' < "$PIN_FILE")"
        else
            info_msg "No version pin set (tracking latest)."
        fi
        return 0
    fi

    case "$arg" in
        clear|none|off)
            rm -f "$PIN_FILE"
            success_msg "Version pin cleared; new creates/updates will track latest."
            ;;
        *)
            local normalized
            normalized="$(normalize_version_filename "$arg")"
            printf '%s\n' "$normalized" > "$PIN_FILE"
            success_msg "Pinned Bedrock version to: $normalized"
            ;;
    esac
}

# --- Function: Update Instance(s) ---
_mc_update_one() {
    local inst="$1"
    local target_file="$2"
    local inst_dir="$INSTANCES_DIR/$inst"

    if [ ! -d "$inst_dir" ]; then
        error_msg "Instance '$inst' not found."
        return 1
    fi

    local current_ver=""
    if [ -f "$inst_dir/version.txt" ]; then
        current_ver="$(tr -d '\r\n' < "$inst_dir/version.txt")"
    fi

    if [ "$current_ver" = "$target_file" ]; then
        info_msg "Instance '$inst' is already on $target_file. Skipping."
        return 0
    fi

    local was_running=0
    if is_running "$inst"; then
        was_running=1
        info_msg "Stopping '$inst' before upgrade..."
        mc_stop "$inst" || return 1
    fi

    local tmp_dir
    tmp_dir="$(mktemp -d)" || { error_msg "Failed to create temp directory."; return 1; }

    if ! unzip -o -q "$DOWNLOAD_CACHE/$target_file" -d "$tmp_dir"; then
        rm -rf "$tmp_dir"
        error_msg "Failed to extract '$target_file' during update."
        return 1
    fi

    # Preserve instance configuration files if they already exist
    local cfg
    for cfg in server.properties permissions.json allowlist.json; do
        if [ -f "$inst_dir/$cfg" ]; then
            rm -f "$tmp_dir/$cfg"
        fi
    done

    if ! cp -rf "$tmp_dir/." "$inst_dir/"; then
        rm -rf "$tmp_dir"
        error_msg "Failed to apply updated files to '$inst'."
        return 1
    fi
    rm -rf "$tmp_dir"

    if [ -f "$inst_dir/bedrock_server" ]; then
        chmod +x "$inst_dir/bedrock_server"
    fi

    printf '%s\n' "$target_file" > "$inst_dir/version.txt"
    success_msg "Updated '$inst' to $target_file."

    if [ "$was_running" -eq 1 ]; then
        local active_world
        active_world="$(get_property "$inst_dir/server.properties" "level-name" 2>/dev/null || true)"
        _mc_launch_screen "$inst" "${active_world:-Bedrock level}"
    fi
}

mc_update() {
    local target="${1:-}"
    local requested_version="${2:-}"

    if [ -z "$target" ]; then
        error_msg "Usage: mcbesm update <instance_name|all> [version]"
        return 1
    fi

    check_dependencies curl unzip awk || return 1

    if [ "$target" != "all" ]; then
        if ! is_valid_instance_name "$target"; then
            error_msg "Invalid instance name '$target'."
            return 1
        fi
        if [ ! -d "$INSTANCES_DIR/$target" ]; then
            error_msg "Instance '$target' not found."
            return 1
        fi
    fi

    local resolved
    resolved="$(_resolve_target_version "$requested_version")" || return 1
    local target_file target_url
    IFS=$'\t' read -r target_file target_url <<< "$resolved"

    download_bedrock_zip "$target_file" "$target_url" || return 1

    if [ "$target" = "all" ]; then
        local count=0
        local inst_path
        for inst_path in "$INSTANCES_DIR"/*; do
            [ -d "$inst_path" ] || continue
            count=$((count + 1))
            _mc_update_one "$(basename "$inst_path")" "$target_file" || return 1
        done
        if [ "$count" -eq 0 ]; then
            info_msg "No instances found to update."
        fi
    else
        _mc_update_one "$target" "$target_file"
    fi
}

# --- Function: Backup Instance ---
mc_backup() {
    local instance="$1"

    if [ -z "$instance" ]; then
        error_msg "Usage: mcbesm backup <instance_name>"
        return 1
    fi

    if ! is_valid_instance_name "$instance"; then
        error_msg "Invalid instance name '$instance'."
        return 1
    fi

    check_dependencies tar || return 1

    local inst_dir="$INSTANCES_DIR/$instance"
    if [ ! -d "$inst_dir" ]; then
        error_msg "Instance '$instance' not found."
        return 1
    fi

    local items=()
    local candidate
    for candidate in worlds server.properties permissions.json allowlist.json; do
        if [ -e "$inst_dir/$candidate" ]; then
            items+=("$candidate")
        fi
    done

    if [ ${#items[@]} -eq 0 ]; then
        error_msg "Nothing to back up in '$instance'."
        return 1
    fi

    mkdir -p "$BACKUPS_DIR/$instance"
    local ts archive
    ts="$(date +%Y%m%d_%H%M%S)"
    archive="$BACKUPS_DIR/$instance/${instance}_${ts}.tar.gz"

    local was_running=0
    if is_running "$instance"; then
        was_running=1
        info_msg "Pausing world saves on '$instance' for consistent backup..."
        _sess_send "$instance" "save hold"
        sleep 1
    fi

    info_msg "Creating backup: $archive"
    local rc=0
    tar -czf "$archive" -C "$inst_dir" "${items[@]}" || rc=$?

    if [ "$was_running" -eq 1 ]; then
        _sess_send "$instance" "save resume"
    fi

    if [ "$rc" -ne 0 ]; then
        rm -f "$archive"
        error_msg "Backup failed for '$instance'."
        return 1
    fi

    success_msg "Backup created: $archive"
}

# --- Function: Restore Instance Backup ---
mc_restore() {
    local instance="$1"
    local backup_file="$2"
    local auto_yes="${3:-}"

    if [ -z "$instance" ] || [ -z "$backup_file" ]; then
        error_msg "Usage: mcbesm restore <instance_name> <backup_file> [-y|--yes]"
        return 1
    fi

    if ! is_valid_instance_name "$instance"; then
        error_msg "Invalid instance name '$instance'."
        return 1
    fi

    check_dependencies tar || return 1

    local inst_dir="$INSTANCES_DIR/$instance"
    if [ ! -d "$inst_dir" ]; then
        error_msg "Instance '$instance' not found."
        return 1
    fi

    if [ ! -f "$backup_file" ]; then
        error_msg "Backup file '$backup_file' not found."
        return 1
    fi

    if ! tar -tzf "$backup_file" >/dev/null 2>&1; then
        error_msg "Backup archive '$backup_file' is corrupt or unreadable."
        return 1
    fi

    if is_running "$instance"; then
        error_msg "Instance '$instance' is running. Stop it before restoring."
        return 1
    fi

    if [ "$auto_yes" != "-y" ] && [ "$auto_yes" != "--yes" ]; then
        confirm_action "Restore '$backup_file' into '$instance' (replaces worlds/)?" || return 1
    fi

    rm -rf "$inst_dir/worlds"
    if ! tar -xzf "$backup_file" -C "$inst_dir"; then
        error_msg "Failed to extract backup '$backup_file'."
        return 1
    fi

    success_msg "Restored '$instance' from '$backup_file'."
}

# --- Function: Environment Doctor ---
mc_doctor() {
    print_header
    info_msg "Checking MCBESM runtime environment..."
    draw_hr

    local backend
    backend="$(_session_tool)"
    local required=("$backend" curl unzip file tar awk sed grep column)
    local optional=(unrar ss hostname)
    local missing_pkgs=()
    local cmd pkg

    printf '%bRequired Tools:%b\n' "$BOLD" "$NC"
    for cmd in "${required[@]}"; do
        if command -v "$cmd" >/dev/null 2>&1; then
            printf '  %b%s%b %-10s (%s)\n' "$GREEN" "$CHECKMARK" "$NC" "$cmd" "$(command -v "$cmd")"
        else
            pkg="$(_apt_pkg_for_cmd "$cmd")"
            printf '  %b%s%b %-10s (missing - apt: %s)\n' "$RED" "$CROSS" "$NC" "$cmd" "$pkg"
            case " ${missing_pkgs[*]} " in
                *" $pkg "*) ;;
                *) missing_pkgs+=("$pkg") ;;
            esac
        fi
    done

    printf '\n%bOptional Tools:%b\n' "$BOLD" "$NC"
    for cmd in "${optional[@]}"; do
        if command -v "$cmd" >/dev/null 2>&1; then
            printf '  %b%s%b %-10s (%s)\n' "$GREEN" "$CHECKMARK" "$NC" "$cmd" "$(command -v "$cmd")"
        else
            pkg="$(_apt_pkg_for_cmd "$cmd")"
            printf '  %b%s%b %-10s (optional - apt: %s)\n' "$YELLOW" "$WARN" "$NC" "$cmd" "$pkg"
        fi
    done

    draw_hr
    info_msg "App root: $APP_ROOT"
    info_msg "Data dir: $DATA_DIR"
    info_msg "Session backend: $backend"
    if [ "$backend" = "tmux" ]; then
        info_msg "Tmux socket: $TMUX_SOCKET"
    elif [ -n "${SCREENDIR:-}" ]; then
        info_msg "Screen dir: $SCREENDIR"
    fi
    if [ ${#missing_pkgs[@]} -gt 0 ]; then
        warn_msg "Install missing required packages on Ubuntu:"
        printf '  sudo apt update && sudo apt install -y %s\n' "${missing_pkgs[*]}"
        return 1
    fi

    success_msg "All required dependencies are installed!"
}
