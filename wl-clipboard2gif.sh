#!/usr/bin/env bash
# wl-clipboard2gif - convert an image or video from the wayland clipboard into a gif
# License: MIT
set -euo pipefail

VERSION="1.0.0"
AUTO_PASTE=0

usage() {
    cat <<EOF
usage: wl-clipboard2gif [-p] [-h] [--version]

  -p          auto-paste the resulting GIF into the active window
  -h          show this help
  --version   show version
EOF
}

while getopts "ph-:" opt; do
    case "$opt" in
        p) AUTO_PASTE=1 ;;
        h) usage; exit 0 ;;
        -)
            case "$OPTARG" in
                version) echo "wl-clipboard2gif $VERSION"; exit 0 ;;
                help) usage; exit 0 ;;
                *) echo "unknown option: --$OPTARG" >&2; usage >&2; exit 1 ;;
            esac
            ;;
        *) usage >&2; exit 1 ;;
    esac
done
shift $((OPTIND - 1))

for cmd in wl-paste wl-copy ffmpeg file; do
    command -v "$cmd" >/dev/null 2>&1 || {
        echo "error: missing required command: $cmd" >&2
        exit 1
    }
done

OUT="$(mktemp --suffix=.gif /tmp/wl-clipboard2gif-XXXXXX.gif)"
TMPDIR="$(mktemp -d)"
trap 'rm -rf "$TMPDIR"' EXIT

notify() {
    local urgency="${2:-normal}"
    local title="${3:-wl-clipboard2gif}"
    if command -v notify-send >/dev/null 2>&1; then
        notify-send -u "$urgency" -a "wl-clipboard2gif" "$title" "$1"
    fi
}

die() {
    echo "$1" >&2
    notify "$1" critical "wl-clipboard2gif error"
    exit 1
}

TYPES="$(wl-paste --list-types 2>/dev/null || true)"

SRC=""

if printf '%s\n' "$TYPES" | grep -qx 'text/uri-list'; then
    uris=$(wl-paste --no-newline -t text/uri-list || true)
    cand=$(printf '%s\n' "$uris" \
        | tr -d '\r' \
        | grep -av '^#' \
        | grep -av '^[[:space:]]*$' \
        | head -n1 \
        | sed 's|^file://||')
    if [[ "$cand" == *%* ]]; then
        cand=$(printf '%b' "${cand//%/\\x}")
    fi
    [[ -n "$cand" && -f "$cand" ]] && SRC="$cand"
fi

if [[ -z "$SRC" ]]; then
    for t in image/png image/jpeg image/gif image/webp image/avif; do
        if printf '%s\n' "$TYPES" | grep -qx "$t"; then
            ext="${t#image/}"
            [[ "$ext" == "jpeg" ]] && ext="jpg"
            wl-paste -t "$t" > "$TMPDIR/clip.$ext"
            SRC="$TMPDIR/clip.$ext"
            echo "taken from clipboard as $t" >&2
            break
        fi
    done
fi

if [[ -z "$SRC" ]] && printf '%s\n' "$TYPES" | grep -qx 'text/plain'; then
    txt=$(wl-paste --no-newline -t text/plain || true)
    txt_trim=$(printf '%s' "$txt" | tr -d '\r' \
        | sed -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//')

    if [[ "$txt_trim" == /* && -f "$txt_trim" ]]; then
        SRC="$txt_trim"
    elif [[ "$txt_trim" == file://* ]]; then
        cand="${txt_trim#file://}"
        [[ "$cand" == *%* ]] && cand=$(printf '%b' "${cand//%/\\x}")
        [[ -f "$cand" ]] && SRC="$cand"
    else
        url=$(printf '%s' "$txt_trim" \
            | grep -aoE 'https?://[^"'"'"'[:space:]<>]+' \
            | head -n1 || true)
        if [[ -n "$url" ]]; then
            echo "downloading: $url" >&2
            urlpath="${url%%\?*}"
            fname="$(basename "$urlpath" | tr -cd 'A-Za-z0-9._-')"
            [[ -z "$fname" ]] && fname="download"
            curl -fsSL --max-time 60 --retry 2 -o "$TMPDIR/$fname" "$url" \
                || die "download failed: $url"
            SRC="$TMPDIR/$fname"
        fi
    fi
fi

if [[ -z "$SRC" || ! -f "$SRC" ]]; then
    echo "could not obtain a file from the clipboard" >&2
    echo "types in clipboard:" >&2
    printf '%s\n' "$TYPES" >&2 || true
    die "could not obtain a file from the clipboard"
fi

mime=$(file --mime-type -b "$SRC")

case "$mime" in
    video/*)
        echo "video: $SRC ($mime)" >&2
        notify "converting video > gif…" low
        ffmpeg -nostdin -y -i "$SRC" \
            -filter_complex "[0:v]fps=20,scale=480:-1:flags=lanczos,split[v1][v2];[v1]palettegen=max_colors=256:stats_mode=diff[p];[v2][p]paletteuse=dither=sierra2_4a:diff_mode=rectangle" \
            "$OUT" || die "ffmpeg failed to convert the video"
        ;;
    image/*)
        echo "image: $SRC ($mime)" >&2
        notify "converting image > gif…" low
        ffmpeg -nostdin -y -i "$SRC" \
            -filter_complex "[0:v]split[v1][v2];[v1]palettegen=max_colors=256[p];[v2][p]paletteuse=dither=sierra2_4a" \
            "$OUT" || die "ffmpeg failed to convert the image"
        ;;
    *)
        die "unsupported type: $mime ($SRC)"
        ;;
esac

URI="file://$(printf '%s' "$OUT" | sed 's/ /%20/g')"
printf '%s\n' "$URI" | wl-copy -t text/uri-list
echo "done: $OUT" >&2
notify "gif ready: $OUT" normal

if [[ "$AUTO_PASTE" -eq 1 ]]; then
    printf '%s\n' "$URI" | wl-copy -t text/uri-list
    sleep 0.15
    if command -v wtype >/dev/null 2>&1; then
        wtype -M ctrl -k v -m ctrl
    elif command -v ydotool >/dev/null 2>&1; then
        ydotool key 29:1 47:1 47:0 29:0
    elif command -v xdotool >/dev/null 2>&1; then
        xdotool key --clearmodifiers ctrl+v
    else
        echo "no paste tool found (wtype/ydotool/xdotool), copy it manually" >&2
        notify "gif ready, but no paste tool found" normal
        exit 0
    fi
    echo "pasted gif into the active window" >&2
fi
