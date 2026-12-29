#!/usr/bin/env bash
# ==============================================================================
#  USB I/O & Kernel Write-Cache Monitor
#  Monitors real-time physical USB/SD write activity & Kernel Page Cache
#
#  Author / Program Architect: George Petrakis
#  Copyright (C) 2026 George Petrakis
#
#  This program is free software: you can redistribute it and/or modify
#  it under the terms of the GNU General Public License as published by
#  the Free Software Foundation, either version 3 of the License, or
#  (at your option) any later version.
#
#  This program is distributed in the hope that it will be useful,
#  but WITHOUT ANY WARRANTY; without even the implied warranty of
#  MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
#  GNU General Public License for more details.
#
#  You should have received a copy of the GNU General Public License
#  along with this program.  If not, see <https://www.gnu.org/licenses/>.
# ==============================================================================

set -u
export LC_NUMERIC=C

# Require Bash 5.0+ ($EPOCHREALTIME) with a clean error before touching the TTY
if (( BASH_VERSINFO[0] < 5 )); then
    msg="Bash 5.0+ is required (found ${BASH_VERSION:-unknown})."
    printf 'Error: %s\n' "$msg" >&2
    if [[ ! -t 1 ]] && command -v notify-send >/dev/null 2>&1; then
        notify-send -u critical "USB I/O Monitor" "$msg"
    fi
    exit 1
fi

# ------------------------------------------------------------------------------
# 1. AUTO-TERMINAL DETECTION & LAUNCH
# ------------------------------------------------------------------------------
if [[ ! -t 0 || ! -t 1 ]]; then
    if [[ -z "${USB_MON_SPAWNED:-}" ]]; then
        SCRIPT_PATH="$(readlink -f "$0")"
        TITLE="USB I/O & Cache Monitor"
        GEOM="104x34"

        if command -v velocitty >/dev/null 2>&1; then
            exec velocitty -e env USB_MON_SPAWNED=1 "$SCRIPT_PATH" "$@"
        elif command -v gnome-terminal >/dev/null 2>&1; then
            exec gnome-terminal --title="$TITLE" --geometry="$GEOM" -- env USB_MON_SPAWNED=1 "$SCRIPT_PATH" "$@"
        elif command -v xfce4-terminal >/dev/null 2>&1; then
            exec xfce4-terminal --title="$TITLE" --geometry="$GEOM" -x env USB_MON_SPAWNED=1 "$SCRIPT_PATH" "$@"
        elif command -v mate-terminal >/dev/null 2>&1; then
            exec mate-terminal --title="$TITLE" --geometry="$GEOM" -- env USB_MON_SPAWNED=1 "$SCRIPT_PATH" "$@"
        elif command -v konsole >/dev/null 2>&1; then
            exec konsole -e env USB_MON_SPAWNED=1 "$SCRIPT_PATH" "$@"
        elif command -v kitty >/dev/null 2>&1; then
            exec kitty --title="$TITLE" env USB_MON_SPAWNED=1 "$SCRIPT_PATH" "$@"
        elif command -v alacritty >/dev/null 2>&1; then
            exec alacritty --title "$TITLE" -e env USB_MON_SPAWNED=1 "$SCRIPT_PATH" "$@"
        elif command -v x-terminal-emulator >/dev/null 2>&1; then
            exec x-terminal-emulator -e env USB_MON_SPAWNED=1 "$SCRIPT_PATH" "$@"
        elif command -v xterm >/dev/null 2>&1; then
            exec xterm -title "$TITLE" -geometry "$GEOM" -e env USB_MON_SPAWNED=1 "$SCRIPT_PATH" "$@"
        else
            command -v notify-send >/dev/null 2>&1 && \
                notify-send -u critical "USB I/O Monitor" "No compatible terminal emulator found on this system."
            exit 1
        fi
    fi
fi

# ------------------------------------------------------------------------------
# 2. COLOR PALETTE (24-bit TrueColor — Catppuccin Mocha Inspired)
# ------------------------------------------------------------------------------
readonly RST=$'\033[0m'
readonly BOLD=$'\033[1m'
readonly DIM=$'\033[2m'
readonly EL=$'\033[K'
readonly ED=$'\033[J'
readonly NL=$'\n'

readonly C_TEXT=$'\033[38;2;205;214;244m'     # #cdd6f4
readonly C_SUB=$'\033[38;2;166;173;200m'      # #a6adc8
readonly C_MUTED=$'\033[38;2;108;112;134m'    # #6c7086
readonly C_BORDER=$'\033[38;2;69;71;90m'      # #45475a
readonly C_ACCENT=$'\033[38;2;137;180;250m'   # #89b4fa (Blue)
readonly C_MAUVE=$'\033[38;2;203;166;247m'    # #cba6f7 (Mauve)
readonly C_CYAN=$'\033[38;2;137;220;235m'     # #89dceb (Sky)
readonly C_GREEN=$'\033[38;2;166;227;161m'    # #a6e3a1 (Green)
readonly C_YELLOW=$'\033[38;2;249;226;175m'   # #f9e2af (Yellow)
readonly C_PEACH=$'\033[38;2;250;179;135m'    # #fab387 (Peach)
readonly C_RED=$'\033[38;2;243;139;168m'      # #f38ba8 (Red)

readonly BG_BADGE_RED=$'\033[48;2;69;35;46m'
readonly BG_BADGE_YEL=$'\033[48;2;66;58;38m'
readonly BG_BADGE_GRN=$'\033[48;2;35;58;46m'
readonly BG_BADGE_CYN=$'\033[48;2;32;56;66m'
readonly BG_KEY=$'\033[48;2;49;50;68m'

readonly SPARK_CHARS=(▁ ▂ ▃ ▄ ▅ ▆ ▇ █)
readonly SPIN_CHARS=(⠋ ⠙ ⠹ ⠸ ⠼ ⠴ ⠦ ⠧ ⠇ ⠏)
readonly ANSI_RE=$'^([^\033]*)\033\\[[0-9;]*[a-zA-Z](.*)$'
readonly DEFAULT_STATUS="Press [S] to flush buffers or [1-9] to safely eject a drive."

# ------------------------------------------------------------------------------
# 3. STATE & VARIABLES
# ------------------------------------------------------------------------------
REFRESH_SEC="0.5"
PAUSED=0
JUST_RESUMED=0
TICK=0
NEED_CLEAR=1
TERM_W=100
DIRTY_KB=0
WRITEBACK_KB=0
TOTAL_CACHE_KB=0
PEAK_CACHE_KB=65536 # Minimum 64 MB scale for the write-cache bar

SYNC_PID=""
EJECT_PID=""
STATUS_MSG="$DEFAULT_STATUS"
STATUS_TYPE="info" # info | ok | warn | err
STATUS_EXPIRE=0

TMP_DIR="$(mktemp -d "${XDG_RUNTIME_DIR:-/tmp}/usb-io-mon.XXXXXX")"
EJECT_RES_FILE="$TMP_DIR/eject.result"

# Detect system root disk (/) so it is excluded from removable media
ROOT_DISK=""
ROOT_SRC="$(findmnt -n -o SOURCE / 2>/dev/null || true)"
if [[ -n "$ROOT_SRC" ]]; then
    ROOT_DISK="$(lsblk -s -no NAME,TYPE "$ROOT_SRC" 2>/dev/null | awk '$2=="disk"{print $1; exit}')"
fi

# Detect main OS name via freedesktop.org os-release (pure Bash, safe without sourcing)
OS_NAME=""
for _os_file in /etc/os-release /usr/lib/os-release; do
    if [[ -r "$_os_file" ]]; then
        _os_name="" _os_pretty=""
        while IFS='=' read -r _k _v; do
            _v="${_v#\"}"; _v="${_v%\"}"
            _v="${_v#\'}"; _v="${_v%\'}"
            case "$_k" in
                NAME)        _os_name="$_v" ;;
                PRETTY_NAME) _os_pretty="$_v" ;;
            esac
        done < "$_os_file"
        OS_NAME="${_os_name:-$_os_pretty}"
        break
    fi
done
OS_NAME="${OS_NAME//[[:cntrl:]]/}"
: "${OS_NAME:=Linux}"
(( ${#OS_NAME} > 24 )) && OS_NAME="${OS_NAME:0:23}…"
unset _os_file _os_name _os_pretty _k _v

# Cross-distro hostname (Arch/minimal distros may not ship `hostname`)
HOSTNAME_SHORT="${HOSTNAME%%.*}"
[[ -z "$HOSTNAME_SHORT" ]] && HOSTNAME_SHORT="$(hostname -s 2>/dev/null || echo "linux")"
HOSTNAME_SHORT="${HOSTNAME_SHORT//[[:cntrl:]]/}"

declare -A PREV_W_SEC PREV_R_SEC TOT_W_BYTES TOT_R_BYTES PEAK_W_BPS LAST_WRITE_MS SPARK_HIST
declare -a CURRENT_DEVS=()

# ------------------------------------------------------------------------------
# 4. CLEANUP & SIGNALS
# ------------------------------------------------------------------------------
ORIG_STTY="$(stty -g 2>/dev/null || true)"

cleanup() {
    tput cnorm 2>/dev/null || printf '\033[?25h'
    printf '\033[?1049l%s' "$RST"
    if [[ -n "${ORIG_STTY:-}" ]]; then
        stty "$ORIG_STTY" 2>/dev/null || true
    else
        stty echo 2>/dev/null || true
    fi
    rm -rf "$TMP_DIR" 2>/dev/null || true
}
trap cleanup EXIT INT TERM
trap 'NEED_CLEAR=1' WINCH

# Enter alternate screen buffer & hide cursor
printf '\033[?1049h\033[?25l'
stty -echo 2>/dev/null || true

# ------------------------------------------------------------------------------
# 5. HELPER FUNCTIONS (ZERO-FORK PURE BASH)
# ------------------------------------------------------------------------------
now_ms() {
    local ts="$EPOCHREALTIME"
    local sec="${ts%.*}"
    local usec="${ts#*.}"
    REPLY=$(( sec * 1000 + 10#${usec:0:3} ))
}

sanitize_str() {
    # Neutralize terminal escape sequences (CSI/OSC/BEL) and control chars
    local s="${1//$'\t'/ }"
    REPLY="${s//[[:cntrl:]]/}"
}

visible_len() {
    local s="$1" out=""
    while [[ "$s" =~ $ANSI_RE ]]; do
        out+="${BASH_REMATCH[1]}"
        s="${BASH_REMATCH[2]}"
    done
    out+="$s"
    REPLY=${#out}
}

truncate_ansi() {
    # Truncate an ANSI-styled string to strictly `max` visible columns (assumes vl > max)
    local s="$1" max="$2" out="" vis=0 chunk rest take seq_len
    local keep=$(( max - 1 ))
    if (( max <= 0 )); then
        REPLY=""
        return
    fi
    while [[ "$s" =~ $ANSI_RE ]]; do
        chunk="${BASH_REMATCH[1]}"
        rest="${BASH_REMATCH[2]}"
        if (( vis + ${#chunk} >= keep )); then
            take=$(( keep - vis ))
            (( take > 0 )) && out+="${chunk:0:$take}"
            REPLY="${out}…${RST}"
            return
        fi
        out+="$chunk"
        vis=$(( vis + ${#chunk} ))
        seq_len=$(( ${#s} - ${#chunk} - ${#rest} ))
        out+="${s:${#chunk}:$seq_len}"
        s="$rest"
    done
    take=$(( keep - vis ))
    (( take > 0 )) && out+="${s:0:$take}"
    REPLY="${out}…${RST}"
}

repeat_char() {
    local count="$1" char="$2"
    if (( count <= 0 )); then
        REPLY=""
        return
    fi
    local pad
    printf -v pad '%*s' "$count" ''
    REPLY="${pad// /$char}"
}

truncate_str() {
    local s="$1" max="$2"
    if (( max <= 1 )); then
        REPLY=""
    elif (( ${#s} > max )); then
        REPLY="${s:0:$((max - 1))}…"
    else
        REPLY="$s"
    fi
}

fmt_bytes() {
    local b="$1"
    if (( b >= 1099511627776 )); then
        local w=$(( b / 1099511627776 ))
        local d=$(( (b % 1099511627776) * 100 / 1099511627776 ))
        printf -v REPLY '%d.%02d TB' "$w" "$d"
    elif (( b >= 1073741824 )); then
        local w=$(( b / 1073741824 ))
        local d=$(( (b % 1073741824) * 100 / 1073741824 ))
        printf -v REPLY '%d.%02d GB' "$w" "$d"
    elif (( b >= 1048576 )); then
        local w=$(( b / 1048576 ))
        local d=$(( (b % 1048576) * 10 / 1048576 ))
        printf -v REPLY '%d.%d MB' "$w" "$d"
    elif (( b >= 1024 )); then
        local w=$(( b / 1024 ))
        local d=$(( (b % 1024) * 10 / 1024 ))
        printf -v REPLY '%d.%d KB' "$w" "$d"
    else
        printf -v REPLY '%d B' "$b"
    fi
}

fmt_kb() {
    fmt_bytes "$(( $1 * 1024 ))"
}

fmt_speed() {
    fmt_bytes "$1"
    REPLY="${REPLY}/s"
}

make_bar() {
    local val="$1" max_val="$2" width="$3" color="$4"
    (( width < 4 )) && width=4
    (( max_val <= 0 )) && max_val=1

    local filled=$(( val * width / max_val ))
    (( val > 0 && filled == 0 )) && filled=1
    (( filled > width )) && filled=$width
    local empty=$(( width - filled ))

    local f_str e_str
    repeat_char "$filled" "█"; f_str="$REPLY"
    repeat_char "$empty" "░"; e_str="$REPLY"
    REPLY="${color}${f_str}${C_BORDER}${e_str}${RST}"
}

make_sparkline() {
    local hist="$1" width="$2"
    local -a vals=()
    local v max_v=1048576 # Minimum 1 MB/s scale

    if [[ -n "$hist" ]]; then
        read -r -a vals <<< "$hist"
    fi

    for v in "${vals[@]}"; do
        (( v > max_v )) && max_v=$v
    done

    local count=${#vals[@]}
    local pad=$(( width - count ))
    local out="" i idx

    if (( pad > 0 )); then
        repeat_char "$pad" "▁"
        out+="${C_BORDER}${REPLY}"
    fi

    local start=0
    (( count > width )) && start=$(( count - width ))

    for (( i = start; i < count; i++ )); do
        v="${vals[i]}"
        if (( v <= 0 )); then
            out+="${C_BORDER}▁"
        else
            idx=$(( (v * 7) / max_v ))
            (( idx == 0 )) && idx=1
            (( idx > 7 )) && idx=7
            if (( idx >= 6 )); then
                out+="${C_RED}${SPARK_CHARS[idx]}"
            elif (( idx >= 3 )); then
                out+="${C_PEACH}${SPARK_CHARS[idx]}"
            else
                out+="${C_YELLOW}${SPARK_CHARS[idx]}"
            fi
        fi
    done
    REPLY="${out}${RST}"
}

# ------------------------------------------------------------------------------
# 6. BOX DRAWING HELPERS (EXACT WIDTH-SAFE ALIGNMENT)
# ------------------------------------------------------------------------------
box_top() {
    local title_left="$1" title_right="$2" width="$3" border_col="${4:-$C_BORDER}"
    local inner=$(( width - 2 ))
    local vl vr dash_len max_vl
    visible_len "$title_left"; vl=$REPLY
    visible_len "$title_right"; vr=$REPLY

    if [[ -n "$title_right" ]]; then
        # Fixed visible overhead: "╭─ " (3) + " " (1) + " " (1) + " ─╮" (3) = 8 = 2 + 6
        dash_len=$(( inner - vl - vr - 6 ))
        if (( dash_len < 1 )); then
            max_vl=$(( inner - vr - 7 ))
            if (( max_vl >= 2 )); then
                truncate_ansi "$title_left" "$max_vl"
                title_left="$REPLY"
            fi
            dash_len=1
        fi
        repeat_char "$dash_len" "─"
        REPLY="${border_col}╭─${RST} ${title_left} ${border_col}${REPLY}${RST} ${title_right} ${border_col}─╮${RST}"
    else
        # Fixed visible overhead: "╭─ " (3) + " " (1) + "╮" (1) = 5 = 2 + 3
        dash_len=$(( inner - vl - 3 ))
        if (( dash_len < 1 )); then
            max_vl=$(( inner - 4 ))
            if (( max_vl >= 2 )); then
                truncate_ansi "$title_left" "$max_vl"
                title_left="$REPLY"
            fi
            dash_len=1
        fi
        repeat_char "$dash_len" "─"
        REPLY="${border_col}╭─${RST} ${title_left} ${border_col}${REPLY}╮${RST}"
    fi
}

box_row() {
    local left="$1" right="$2" width="$3" border_col="${4:-$C_BORDER}"
    local inner=$(( width - 4 )) # 1-space padding on left & right
    local vl vr gap max_vl
    visible_len "$left"; vl=$REPLY
    visible_len "$right"; vr=$REPLY

    if [[ -n "$right" ]]; then
        gap=$(( inner - vl - vr ))
        if (( gap < 1 )); then
            max_vl=$(( inner - vr - 1 ))
            if (( max_vl >= 2 )); then
                truncate_ansi "$left" "$max_vl"
                left="$REPLY"
            fi
            gap=1
        fi
        repeat_char "$gap" " "
        REPLY="${border_col}│${RST} ${left}${REPLY}${right} ${border_col}│${RST}"
    else
        gap=$(( inner - vl ))
        if (( gap < 0 )); then
            truncate_ansi "$left" "$inner"
            left="$REPLY"
            gap=0
        fi
        repeat_char "$gap" " "
        REPLY="${border_col}│${RST} ${left}${REPLY} ${border_col}│${RST}"
    fi
}

box_bottom() {
    local width="$1" border_col="${2:-$C_BORDER}"
    repeat_char "$(( width - 2 ))" "─"
    REPLY="${border_col}╰${REPLY}╯${RST}"
}

# ------------------------------------------------------------------------------
# 7. SYSTEM & USB DATA COLLECTION
# ------------------------------------------------------------------------------
is_target_media() {
    local dev="$1"
    case "$dev" in
        loop*|ram*|zram*|dm-*|md*|sr*|fd*|nbd*) return 1 ;;
    esac
    [[ -n "$ROOT_DISK" && "$dev" == "$ROOT_DISK" ]] && return 1

    # Ignore empty card readers (size == 0)
    local sectors=0
    read -r sectors < "/sys/block/$dev/size" 2>/dev/null || true
    [[ -z "$sectors" ]] && sectors=0
    (( sectors == 0 )) && return 1

    local sys_path
    sys_path="$(readlink -f "/sys/block/$dev" 2>/dev/null)" || return 1

    if [[ "$sys_path" == *"/usb"* ]] || [[ "$dev" == mmcblk* ]]; then
        return 0
    fi

    local rem
    rem="$(< "/sys/block/$dev/removable" 2>/dev/null)" || rem="0"
    [[ "$rem" == "1" ]] && return 0
    return 1
}

prune_disconnected_devs() {
    local -A active_map=()
    local d
    for d in "${CURRENT_DEVS[@]}"; do
        active_map[$d]=1
    done
    for d in "${!PREV_W_SEC[@]}"; do
        if [[ -z "${active_map[$d]+x}" ]]; then
            unset "PREV_W_SEC[$d]" "PREV_R_SEC[$d]" "TOT_W_BYTES[$d]" \
                  "TOT_R_BYTES[$d]" "PEAK_W_BPS[$d]" "LAST_WRITE_MS[$d]" "SPARK_HIST[$d]"
        fi
    done
}

get_device_label() {
    local dev="$1" vendor="" model="" name=""
    [[ -r "/sys/block/$dev/device/vendor" ]] && vendor="$(< "/sys/block/$dev/device/vendor")"
    [[ -r "/sys/block/$dev/device/model" ]]  && model="$(< "/sys/block/$dev/device/model")"
    [[ -r "/sys/block/$dev/device/name" ]]   && name="$(< "/sys/block/$dev/device/name")"

    # Sanitize untrusted sysfs/USB descriptor strings before rendering
    sanitize_str "$vendor"; vendor="$REPLY"
    sanitize_str "$model";  model="$REPLY"
    sanitize_str "$name";   name="$REPLY"

    # Trim leading/trailing whitespace
    vendor="${vendor#"${vendor%%[![:space:]]*}"}"; vendor="${vendor%"${vendor##*[![:space:]]}"}"
    model="${model#"${model%%[![:space:]]*}"}";   model="${model%"${model##*[![:space:]]}"}"
    name="${name#"${name%%[![:space:]]*}"}";     name="${name%"${name##*[![:space:]]}"}"

    if [[ -n "$vendor" && -n "$model" ]]; then
        REPLY="$vendor $model"
    elif [[ -n "$model" ]]; then
        REPLY="$model"
    elif [[ -n "$name" ]]; then
        REPLY="SD/MMC $name"
    else
        REPLY="USB Storage"
    fi
}

get_mount_summary() {
    local dev="$1"
    local line mp fs out=""
    while IFS= read -r line; do
        # Fields from lsblk -nrpo FSTYPE,MOUNTPOINT
        fs="${line%% *}"
        mp="${line#* }"
        [[ "$mp" == "$line" || -z "$mp" ]] && continue
        mp="${mp//\\x20/ }"
        sanitize_str "$fs"; fs="$REPLY"
        sanitize_str "$mp"; mp="$REPLY"
        if [[ -n "$out" ]]; then
            out+=", $mp"
        else
            if [[ -n "$fs" ]]; then
                out="$mp ($fs)"
            else
                out="$mp"
            fi
        fi
    done < <(lsblk -nrpo FSTYPE,MOUNTPOINT "/dev/$dev" 2>/dev/null)

    if [[ -z "$out" ]]; then
        REPLY="Unmounted (connected)"
    else
        REPLY="$out"
    fi
}

read_meminfo_cache() {
    DIRTY_KB=0
    WRITEBACK_KB=0
    local key val _
    while read -r key val _; do
        case "$key" in
            Dirty:)     DIRTY_KB="$val" ;;
            Writeback:) WRITEBACK_KB="$val" ;;
        esac
    done < /proc/meminfo
}

set_status() {
    local type="$1" msg="$2" ttl="${3:-5}"
    sanitize_str "$msg"
    STATUS_TYPE="$type"
    STATUS_MSG="$REPLY"
    now_ms
    STATUS_EXPIRE=$(( REPLY + ttl * 1000 ))
}

trigger_sync() {
    if [[ -n "$SYNC_PID" ]] && kill -0 "$SYNC_PID" 2>/dev/null; then
        return
    fi
    sync &
    SYNC_PID=$!
    set_status "warn" "Running sync — flushing all kernel write buffers..." 60
}

trigger_eject() {
    local idx="$1"
    if ! command -v udisksctl >/dev/null 2>&1; then
        set_status "err" "Safe Eject requires 'udisksctl' (install udisks2)." 5
        return
    fi
    if (( idx < 1 || idx > ${#CURRENT_DEVS[@]} )); then
        set_status "warn" "No removable device in slot [$idx]." 3
        return
    fi
    if [[ -n "$EJECT_PID" ]] && kill -0 "$EJECT_PID" 2>/dev/null; then
        set_status "warn" "Another device ejection is already in progress..." 3
        return
    fi

    local dev="${CURRENT_DEVS[$((idx - 1))]}"
    rm -f "$EJECT_RES_FILE"
    set_status "warn" "Safely unmounting & powering off /dev/$dev..." 60

    (
        local err="" part mp
        while read -r part mp; do
            [[ -z "$mp" ]] && continue
            if ! err="$(udisksctl unmount -b "$part" --no-user-interaction 2>&1)"; then
                printf 'err|Failed to unmount %s: %s\n' "$part" "${err##*: }" > "$EJECT_RES_FILE"
                exit 1
            fi
        done < <(lsblk -nrpo NAME,MOUNTPOINT "/dev/$dev" 2>/dev/null)

        if ! err="$(udisksctl power-off -b "/dev/$dev" --no-user-interaction 2>&1)"; then
            printf 'err|Failed to power off /dev/%s: %s\n' "$dev" "${err##*: }" > "$EJECT_RES_FILE"
            exit 1
        fi
        printf 'ok|Safe to remove: /dev/%s powered off successfully!\n' "$dev" > "$EJECT_RES_FILE"
    ) &
    EJECT_PID=$!
}

reset_stats() {
    local d
    for d in "${!TOT_W_BYTES[@]}"; do
        TOT_W_BYTES[$d]=0
        TOT_R_BYTES[$d]=0
        PEAK_W_BPS[$d]=0
        SPARK_HIST[$d]=""
    done
    PEAK_CACHE_KB=65536
    set_status "ok" "Session counters and sparklines reset." 3
}

# ------------------------------------------------------------------------------
# 8. MAIN RENDER LOOP
# ------------------------------------------------------------------------------
now_ms
LAST_TICK_MS=$REPLY

while true; do
    TICK=$(( TICK + 1 ))
    now_ms
    NOW_MS=$REPLY
    DT_MS=$(( NOW_MS - LAST_TICK_MS ))
    (( DT_MS <= 0 )) && DT_MS=500

    # Check background sync completion
    if [[ -n "$SYNC_PID" ]] && ! kill -0 "$SYNC_PID" 2>/dev/null; then
        wait "$SYNC_PID" 2>/dev/null || true
        SYNC_PID=""
        set_status "ok" "✓ Sync complete — all cached data flushed to disk." 5
    fi

    # Check background eject completion
    if [[ -n "$EJECT_PID" ]] && ! kill -0 "$EJECT_PID" 2>/dev/null; then
        wait "$EJECT_PID" 2>/dev/null || true
        EJECT_PID=""
        if [[ -r "$EJECT_RES_FILE" ]]; then
            IFS='|' read -r r_type r_msg < "$EJECT_RES_FILE"
            set_status "$r_type" "$r_msg" 6
            rm -f "$EJECT_RES_FILE"
        fi
    fi

    # Restore default status bar text after toast expiration
    if (( STATUS_EXPIRE > 0 && NOW_MS > STATUS_EXPIRE )) && [[ -z "$SYNC_PID" && -z "$EJECT_PID" ]]; then
        STATUS_TYPE="info"
        STATUS_MSG="$DEFAULT_STATUS"
        STATUS_EXPIRE=0
    fi

    # Query terminal width only on startup and SIGWINCH resize
    if (( NEED_CLEAR == 1 )); then
        TERM_W="$(tput cols 2>/dev/null || echo 100)"
        (( TERM_W < 72 )) && TERM_W=72
        (( TERM_W > 124 )) && TERM_W=124
    fi

    # Poll devices & kernel cache
    if (( PAUSED == 0 )); then
        read_meminfo_cache
        TOTAL_CACHE_KB=$(( DIRTY_KB + WRITEBACK_KB ))
        (( TOTAL_CACHE_KB > PEAK_CACHE_KB )) && PEAK_CACHE_KB=$TOTAL_CACHE_KB

        CURRENT_DEVS=()
        for p in /sys/block/*; do
            [[ -d "$p" ]] || continue
            d="${p##*/}"
            if is_target_media "$d"; then
                CURRENT_DEVS+=("$d")
            fi
        done
        prune_disconnected_devs
    fi

    # --------------------------------------------------------------------------
    # COMPOSITE FRAME IN BUFFER (ZERO FLICKER)
    # --------------------------------------------------------------------------
    FRAME=""
    if (( NEED_CLEAR == 1 )); then
        FRAME+=$'\033[2J'
        NEED_CLEAR=0
    fi
    FRAME+=$'\033[H'

    # --- 1. HEADER CARD ---
    printf -v CLOCK_STR '%(%H:%M:%S)T' -1
    if (( PAUSED == 1 )); then
        LIVE_BADGE="${C_YELLOW}○ PAUSED${RST}"
    else
        if (( TICK % 2 == 0 )); then
            LIVE_BADGE="${C_GREEN}● LIVE${RST}  "
        else
            LIVE_BADGE="${C_GREEN}◉ LIVE${RST}  "
        fi
    fi

    box_top "${BOLD}${C_ACCENT}◆ USB I/O & CACHE MONITOR${RST}" "${C_MAUVE}${OS_NAME}${RST}" "$TERM_W" "$C_ACCENT"
    FRAME+="${REPLY}${EL}${NL}"

    H_LEFT="${LIVE_BADGE}  ${C_SUB}Time:${RST} ${C_TEXT}${CLOCK_STR}${RST}   ${C_SUB}Removable:${RST} ${BOLD}${C_CYAN}${#CURRENT_DEVS[@]}${RST}"
    visible_len "$H_LEFT"
    MAX_HOST=$(( TERM_W - 4 - REPLY - 8 )) # 6 for "Host: " + 2 min gap
    (( MAX_HOST < 4 )) && MAX_HOST=4
    truncate_str "$HOSTNAME_SHORT" "$MAX_HOST"
    H_RIGHT="${C_SUB}Host:${RST} ${C_TEXT}${REPLY}${RST}"
    box_row "$H_LEFT" "$H_RIGHT" "$TERM_W" "$C_ACCENT"
    FRAME+="${REPLY}${EL}${NL}"

    box_bottom "$TERM_W" "$C_ACCENT"
    FRAME+="${REPLY}${EL}${NL}${EL}${NL}"

    # --- 2. KERNEL WRITE CACHE CARD ---
    fmt_kb "$DIRTY_KB";       DIRTY_FMT="$REPLY"
    fmt_kb "$WRITEBACK_KB";   WB_FMT="$REPLY"
    fmt_kb "$TOTAL_CACHE_KB"; TOT_CACHE_FMT="$REPLY"

    # Trigger FLUSHING on active writeback, manual sync with backlog, or high dirty cache (>= 64 MB)
    if (( WRITEBACK_KB >= 512 || TOTAL_CACHE_KB >= 65536 )) || { [[ -n "$SYNC_PID" ]] && (( TOTAL_CACHE_KB >= 1024 )); }; then
        CACHE_BADGE="${BG_BADGE_RED}${BOLD}${C_RED} ● FLUSHING ${RST}"
        CACHE_BAR_COL="$C_PEACH"
        CACHE_BORDER="$C_PEACH"
    elif (( WRITEBACK_KB > 0 || TOTAL_CACHE_KB >= 8192 )); then
        CACHE_BADGE="${BG_BADGE_YEL}${BOLD}${C_YELLOW} ● PENDING ${RST}"
        CACHE_BAR_COL="$C_YELLOW"
        CACHE_BORDER="$C_BORDER"
    else
        CACHE_BADGE="${BG_BADGE_GRN}${BOLD}${C_GREEN} ✓ CLEAN ${RST}"
        CACHE_BAR_COL="$C_GREEN"
        CACHE_BORDER="$C_BORDER"
    fi

    box_top "${BOLD}${C_TEXT}KERNEL WRITE CACHE${RST} ${C_MUTED}(/proc/meminfo)${RST}" "$CACHE_BADGE" "$TERM_W" "$CACHE_BORDER"
    FRAME+="${REPLY}${EL}${NL}"

    C_LEFT="${C_SUB}Dirty (queued):${RST} ${BOLD}${C_PEACH}${DIRTY_FMT}${RST}   ${C_SUB}Writeback:${RST} ${BOLD}${C_YELLOW}${WB_FMT}${RST}"
    C_RIGHT="${C_SUB}RAM Total:${RST} ${BOLD}${C_TEXT}${TOT_CACHE_FMT}${RST}"
    box_row "$C_LEFT" "$C_RIGHT" "$TERM_W" "$CACHE_BORDER"
    FRAME+="${REPLY}${EL}${NL}"

    fmt_kb "$PEAK_CACHE_KB"; PEAK_C_FMT="$REPLY"
    CACHE_BAR_W=$(( TERM_W - 12 - ${#PEAK_C_FMT} ))
    (( CACHE_BAR_W < 18 )) && CACHE_BAR_W=18
    make_bar "$TOTAL_CACHE_KB" "$PEAK_CACHE_KB" "$CACHE_BAR_W" "$CACHE_BAR_COL"
    CACHE_BAR="$REPLY"
    box_row "${CACHE_BAR}" "${C_MUTED}peak: ${PEAK_C_FMT}${RST}" "$TERM_W" "$CACHE_BORDER"
    FRAME+="${REPLY}${EL}${NL}"

    box_bottom "$TERM_W" "$CACHE_BORDER"
    FRAME+="${REPLY}${EL}${NL}${EL}${NL}"

    # --- 3. USB / REMOVABLE MEDIA CARDS ---
    if (( ${#CURRENT_DEVS[@]} == 0 )); then
        box_top "${BOLD}${C_SUB}REMOVABLE MEDIA${RST}" "${C_MUTED}0 devices${RST}" "$TERM_W" "$C_BORDER"
        FRAME+="${REPLY}${EL}${NL}"
        box_row "" "" "$TERM_W" "$C_BORDER"
        FRAME+="${REPLY}${EL}${NL}"
        box_row "  ${C_MUTED}○ No USB/SD drives detected — connect a device to monitor...${RST}" "" "$TERM_W" "$C_BORDER"
        FRAME+="${REPLY}${EL}${NL}"
        box_row "" "" "$TERM_W" "$C_BORDER"
        FRAME+="${REPLY}${EL}${NL}"
        box_bottom "$TERM_W" "$C_BORDER"
        FRAME+="${REPLY}${EL}${NL}${EL}${NL}"
    else
        DEV_IDX=0
        for dev in "${CURRENT_DEVS[@]}"; do
            DEV_IDX=$(( DEV_IDX + 1 ))
            [[ -r "/sys/block/$dev/stat" ]] || continue

            read -r _ _ r_sec _ _ _ w_sec _ inflight _ _ < "/sys/block/$dev/stat"
            sectors="$(< "/sys/block/$dev/size" 2>/dev/null || echo 0)"
            size_bytes=$(( sectors * 512 ))
            fmt_bytes "$size_bytes"; SIZE_FMT="$REPLY"

            w_bps=0
            r_bps=0
            if [[ -z "${PREV_W_SEC[$dev]+x}" ]]; then
                PREV_W_SEC[$dev]=$w_sec
                PREV_R_SEC[$dev]=$r_sec
                TOT_W_BYTES[$dev]=0
                TOT_R_BYTES[$dev]=0
                PEAK_W_BPS[$dev]=0
                LAST_WRITE_MS[$dev]=0
                SPARK_HIST[$dev]=""
            elif (( PAUSED == 0 )); then
                dw_sec=$(( w_sec - PREV_W_SEC[$dev] ))
                dr_sec=$(( r_sec - PREV_R_SEC[$dev] ))
                (( dw_sec < 0 )) && dw_sec=0
                (( dr_sec < 0 )) && dr_sec=0

                dw_bytes=$(( dw_sec * 512 ))
                dr_bytes=$(( dr_sec * 512 ))

                TOT_W_BYTES[$dev]=$(( TOT_W_BYTES[$dev] + dw_bytes ))
                TOT_R_BYTES[$dev]=$(( TOT_R_BYTES[$dev] + dr_bytes ))
                PREV_W_SEC[$dev]=$w_sec
                PREV_R_SEC[$dev]=$r_sec

                # On first tick after Pause/Resume, re-baseline counters without spiking speed/peak
                if (( JUST_RESUMED == 0 )); then
                    w_bps=$(( dw_bytes * 1000 / DT_MS ))
                    r_bps=$(( dr_bytes * 1000 / DT_MS ))
                    (( w_bps > PEAK_W_BPS[$dev] )) && PEAK_W_BPS[$dev]=$w_bps

                    if (( w_bps > 0 || inflight > 0 )); then
                        LAST_WRITE_MS[$dev]=$NOW_MS
                    fi

                    # Update sparkline history (last 24 samples)
                    local_hist="${SPARK_HIST[$dev]}"
                    if [[ -z "$local_hist" ]]; then
                        local_hist="$w_bps"
                    else
                        local_hist="$local_hist $w_bps"
                        read -r -a _tmp_arr <<< "$local_hist"
                        if (( ${#_tmp_arr[@]} > 24 )); then
                            local_hist="${_tmp_arr[*]: -24}"
                        fi
                    fi
                    SPARK_HIST[$dev]="$local_hist"
                fi
            fi

            # Determine device state (with 3s cooldown hysteresis)
            since_write=$(( NOW_MS - LAST_WRITE_MS[$dev] ))
            if (( w_bps > 0 || inflight > 0 )); then
                if (( TICK % 2 == 0 )); then
                    DEV_BADGE="${BG_BADGE_RED}${BOLD}${C_RED} ● WRITING ${RST}"
                else
                    DEV_BADGE="${BG_BADGE_RED}${BOLD}${C_PEACH} ◉ WRITING ${RST}"
                fi
                DEV_BORDER="$C_RED"
            elif (( LAST_WRITE_MS[$dev] > 0 && since_write < 3000 )) || \
                 (( LAST_WRITE_MS[$dev] > 0 && since_write < 10000 && (WRITEBACK_KB >= 512 || TOTAL_CACHE_KB >= 16384) )); then
                DEV_BADGE="${BG_BADGE_YEL}${BOLD}${C_YELLOW} ● SYNCING ${RST}"
                DEV_BORDER="$C_YELLOW"
            elif (( r_bps > 0 )); then
                DEV_BADGE="${BG_BADGE_CYN}${BOLD}${C_CYAN} ● READING ${RST}"
                DEV_BORDER="$C_CYAN"
            else
                DEV_BADGE="${BG_BADGE_GRN}${BOLD}${C_GREEN} ✓ IDLE ${RST}"
                DEV_BORDER="$C_BORDER"
            fi

            visible_len "$DEV_BADGE"; badge_len=$REPLY
            max_model=$(( TERM_W - 23 - ${#DEV_IDX} - ${#dev} - ${#SIZE_FMT} - badge_len ))
            (( max_model < 6 )) && max_model=6
            get_device_label "$dev"
            truncate_str "$REPLY" "$max_model"
            DEV_MODEL="$REPLY"

            max_mount=$(( TERM_W - 29 - ${#inflight} ))
            (( max_mount < 8 )) && max_mount=8
            get_mount_summary "$dev"
            truncate_str "$REPLY" "$max_mount"
            DEV_MOUNT="$REPLY"

            # Device card header
            box_top "${BG_KEY}${BOLD}${C_ACCENT} ${DEV_IDX} ${RST} ${BOLD}${C_TEXT}/dev/${dev}${RST}  ${C_SUB}${DEV_MODEL}${RST} ${C_MUTED}(${SIZE_FMT})${RST}" "$DEV_BADGE" "$TERM_W" "$DEV_BORDER"
            FRAME+="${REPLY}${EL}${NL}"

            # Row 1: Mountpoint & In-Flight Queue
            if (( inflight > 0 )); then
                Q_COL="${BOLD}${C_RED}"
            else
                Q_COL="${C_MUTED}"
            fi
            box_row "${C_SUB}Mount:${RST}  ${C_TEXT}${DEV_MOUNT}${RST}" "${C_SUB}In-Flight:${RST} ${Q_COL}${inflight} I/O${RST}" "$TERM_W" "$DEV_BORDER"
            FRAME+="${REPLY}${EL}${NL}"

            # Row 2: Write Speed + Bar + Session Written
            fmt_speed "$w_bps"; printf -v W_SPD_PAD '%10s' "$REPLY"
            fmt_bytes "${TOT_W_BYTES[$dev]}"; printf -v TOT_W_FMT '%9s' "$REPLY"

            scale_max="${PEAK_W_BPS[$dev]}"
            (( scale_max < 20971520 )) && scale_max=20971520 # Minimum 20 MB/s scale
            BAR_W=$(( TERM_W - 49 ))
            (( BAR_W < 10 )) && BAR_W=10

            make_bar "$w_bps" "$scale_max" "$BAR_W" "$C_PEACH"
            W_BAR="$REPLY"
            W_COL="$C_MUTED"; (( w_bps > 0 )) && W_COL="${BOLD}${C_PEACH}"

            box_row "${C_SUB}Write:${RST}  ${W_COL}▲ ${W_SPD_PAD}${RST}  ${W_BAR}" "${C_SUB}Total W:${RST} ${C_TEXT}${TOT_W_FMT}${RST}" "$TERM_W" "$DEV_BORDER"
            FRAME+="${REPLY}${EL}${NL}"

            # Row 3: Read Speed + Bar + Session Read
            fmt_speed "$r_bps"; printf -v R_SPD_PAD '%10s' "$REPLY"
            fmt_bytes "${TOT_R_BYTES[$dev]}"; printf -v TOT_R_FMT '%9s' "$REPLY"

            make_bar "$r_bps" "$scale_max" "$BAR_W" "$C_CYAN"
            R_BAR="$REPLY"
            R_COL="$C_MUTED"; (( r_bps > 0 )) && R_COL="${BOLD}${C_CYAN}"

            box_row "${C_SUB}Read:${RST}   ${R_COL}▼ ${R_SPD_PAD}${RST}  ${R_BAR}" "${C_SUB}Total R:${RST} ${C_TEXT}${TOT_R_FMT}${RST}" "$TERM_W" "$DEV_BORDER"
            FRAME+="${REPLY}${EL}${NL}"

            # Row 4: Write trend sparkline & Peak speed
            make_sparkline "${SPARK_HIST[$dev]}" 24
            SPARK_STR="$REPLY"
            fmt_speed "${PEAK_W_BPS[$dev]}"; PEAK_W_FMT="$REPLY"

            box_row "${C_SUB}Trend:${RST}  ${SPARK_STR}  ${C_MUTED}(peak: ${PEAK_W_FMT})${RST}" "" "$TERM_W" "$DEV_BORDER"
            FRAME+="${REPLY}${EL}${NL}"

            box_bottom "$TERM_W" "$DEV_BORDER"
            FRAME+="${REPLY}${EL}${NL}${EL}${NL}"
        done
    fi

    (( PAUSED == 0 && JUST_RESUMED == 1 )) && JUST_RESUMED=0

    # --- 4. FOOTER & STATUS BAR ---
    KEYS_LINE=" ${BG_KEY}${BOLD}${C_ACCENT} S ${RST}${C_SUB} Sync All   "
    KEYS_LINE+="${BG_KEY}${BOLD}${C_ACCENT} 1-9 ${RST}${C_SUB} Safe Eject   "
    KEYS_LINE+="${BG_KEY}${BOLD}${C_ACCENT} P ${RST}${C_SUB} Pause   "
    KEYS_LINE+="${BG_KEY}${BOLD}${C_ACCENT} R ${RST}${C_SUB} Reset   "
    KEYS_LINE+="${BG_KEY}${BOLD}${C_RED} Q ${RST}${C_SUB} Quit${RST}"
    FRAME+="${KEYS_LINE}${EL}${NL}"

    SPIN_PREFIX="▸"
    if [[ -n "$SYNC_PID" || -n "$EJECT_PID" ]]; then
        SPIN_PREFIX="${SPIN_CHARS[$(( TICK % 10 ))]}"
    fi

    case "$STATUS_TYPE" in
        ok)   S_COL="$C_GREEN" ;;
        warn) S_COL="$C_YELLOW" ;;
        err)  S_COL="$C_RED" ;;
        *)    S_COL="$C_MUTED" ;;
    esac

    truncate_str "$STATUS_MSG" $(( TERM_W - 6 ))
    FRAME+=" ${S_COL}${SPIN_PREFIX} ${REPLY}${RST}${EL}${NL}${ED}"

    # Render entire frame atomically (safe against backslashes in paths/errors)
    printf '%s' "$FRAME"
    LAST_TICK_MS=$NOW_MS

    # --------------------------------------------------------------------------
    # 9. NON-BLOCKING KEYBOARD INPUT
    # --------------------------------------------------------------------------
    key=""
    if IFS= read -rsn1 -t "$REFRESH_SEC" key; then
        # Consume escape sequences (e.g., arrow keys)
        if [[ "$key" == $'\033' ]]; then
            read -rsn2 -t 0.01 _ || true
            continue
        fi
        case "$key" in
            q|Q) break ;;
            s|S) trigger_sync ;;
            p|P)
                PAUSED=$(( 1 - PAUSED ))
                if (( PAUSED == 1 )); then
                    set_status "warn" "Monitoring paused — press [P] to resume." 60
                else
                    JUST_RESUMED=1
                    set_status "ok" "Live monitoring resumed." 2
                fi
                ;;
            r|R) reset_stats ;;
            [1-9]) trigger_eject "$key" ;;
        esac
    fi
done
