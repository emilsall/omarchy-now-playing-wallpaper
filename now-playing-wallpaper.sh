#!/bin/bash
# now-playing-wallpaper.sh — Render the album art of whatever is playing (any
# MPRIS player: Spotify, YouTube Music, Apple Music, Tidal, Deezer, browsers...)
# onto the selected monitor layer, optionally fetching the highest-resolution cover.
# Reads settings from ~/.config/omarchy/shell.json (the source of truth).
# Settings: enabled, cropMode, artworkSize, showTrackInfo, resetOnClose,
#           blurEffect, targetMonitor, sources, artworkSource
set -euo pipefail

# The plugin ID is the name of the folder this script lives in, so renames of
# the plugin ID stay in sync automatically.
PLUGIN_ID="$(basename "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)")"

# The service runs this script for days, and bash keeps the copy it parsed at
# startup — so a plugin update (git pull) would otherwise only take effect after
# a manual service restart. The main loop re-execs when the file changes.
SELF="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/$(basename "${BASH_SOURCE[0]}")"
SELF_MTIME="$(stat -c %Y "$SELF" 2>/dev/null || echo 0)"

# Bound what ImageMagick may allocate or spend on any one image. Covers are
# also checked before decoding (valid_art_file); these catch the rest.
export MAGICK_WIDTH_LIMIT=16384 MAGICK_HEIGHT_LIMIT=16384 MAGICK_AREA_LIMIT=256MP \
       MAGICK_MEMORY_LIMIT=1GiB MAGICK_MAP_LIMIT=2GiB MAGICK_DISK_LIMIT=2GiB MAGICK_TIME_LIMIT=60

STATE_DIR="$HOME/.local/state/omarchy/now-playing-wallpaper"
CACHE_DIR="$HOME/.cache/omarchy/now-playing-wallpaper"
SHELL_JSON="$HOME/.config/omarchy/shell.json"
THEME_COLORS="$HOME/.local/state/omarchy/current/theme/colors.toml"
THEME_WALLPAPER_FILE="$STATE_DIR/theme-wallpaper"
ORIGINAL_FILE="$STATE_DIR/original-wallpaper"
LAST_ART_FILE="$STATE_DIR/last-art-url"
LAST_SETTINGS_FILE="$STATE_DIR/last-settings"
LAST_TRACK_FILE="$STATE_DIR/last-track-key"
ACTIVE_WALLPAPER_FILE="$STATE_DIR/active-wallpaper.json"
THEME_MTIME_FILE="$STATE_DIR/theme-mtime"
BACKGROUND_LINK="$HOME/.local/state/omarchy/current/background"
POLL_INTERVAL=2
STOP_GRACE=1

mkdir -p "$STATE_DIR" "$CACHE_DIR"

log() {
    printf '[now-playing-wallpaper] %s\n' "$*" >&2
}

ACTIVE_PLAYER=""

# Dedicated music players, matched against the MPRIS bus name and Identity.
# Their tracks count as music even without an album: YouTube Music sends none
# for singles and music videos. Browsers are not listed, so a browser tab
# still needs an album to count (that is what keeps videos out).
MUSIC_APPS='spotify|youtube-music|youtube music|tidal|cider|apple music|deezer|qobuz|amberol|rhythmbox|strawberry|clementine|elisa|lollypop|audacious|mpd|ncspot|spotube|psst|quod ?libet|cmus|deadbeef|feishin|supersonic|sonixd|tauon|harmonoid|g4music|gapless|euphonica|plexamp|musicpod|nuclear'

# MPRIS Identity of a player ("Spotify", "com.github.th-ch.youtube-music",
# "Chromium", ...) in PLAYER_ID. Cached per bus name: it never changes.
declare -A PLAYER_IDENTITIES=()
PLAYER_ID=""
player_identity() {
    local p="$1" id
    if [[ -z "${PLAYER_IDENTITIES[$p]+set}" ]]; then
        id=$(busctl --user get-property "org.mpris.MediaPlayer2.$p" /org/mpris/MediaPlayer2 \
            org.mpris.MediaPlayer2 Identity 2>/dev/null || true)
        id=${id#s \"}
        PLAYER_IDENTITIES[$p]=${id%\"}
    fi
    PLAYER_ID=${PLAYER_IDENTITIES[$p]}
}

is_music_app() {
    local p="$1"
    player_identity "$p"
    [[ "${p,,} ${PLAYER_ID,,}" =~ ($MUSIC_APPS) ]]
}

detect_playing_player() {
    # Any MPRIS player can drive the wallpaper: desktop clients (Spotify,
    # tidal-hifi, Cider, Pear Desktop, ...) and browsers/web apps alike.
    # sources=music accepts a track that reports an album, or any track from
    # a dedicated music app; that tells music apart from a browser tab
    # playing a video. sources=any accepts every playing player.
    local sources="${1:-music}" players p status album chosen=""
    players=$(playerctl -l 2>/dev/null || true)
    while IFS= read -r p; do
        # playerctld is a proxy that mirrors another player; skip duplicates.
        [[ -z "$p" || "$p" == playerctld ]] && continue
        status=$(playerctl -p "$p" status 2>/dev/null || true)
        [[ "$status" == "Playing" ]] || continue
        if [[ "$sources" != "any" ]]; then
            album=$(playerctl -p "$p" metadata xesam:album 2>/dev/null || true)
            if [[ -z "$album" ]]; then
                is_music_app "$p" || continue
                # A titled track, and not an ad (Spotify: spotify:ad:...).
                [[ -n "$(playerctl -p "$p" metadata xesam:title 2>/dev/null || true)" ]] || continue
                [[ "$(playerctl -p "$p" metadata mpris:trackid 2>/dev/null || true)" =~ [:/]ad[:/] ]] && continue
            fi
        fi
        # Stay on the player already shown while it keeps playing, so two
        # players playing at once don't flip the wallpaper back and forth.
        if [[ "$p" == "$ACTIVE_PLAYER" ]]; then
            chosen="$p"
            break
        fi
        [[ -z "$chosen" ]] && chosen="$p"
    done <<< "$players"
    ACTIVE_PLAYER="$chosen"
}

META_ART="" META_ARTIST="" META_ALBUM="" META_TITLE=""
read_track_metadata() {
    # One atomic playerctl snapshot. Four separate `playerctl metadata` calls
    # can straddle a track change and mix the previous track's artUrl with the
    # new track's title, rendering the previous art for the new song. The
    # separator (ASCII unit separator) cannot appear in metadata values.
    local sep=$'\x1f' line
    line=$(playerctl -p "$ACTIVE_PLAYER" metadata \
        --format "{{mpris:artUrl}}${sep}{{xesam:artist}}${sep}{{xesam:album}}${sep}{{xesam:title}}" \
        2>/dev/null || true)
    META_ART=${line%%"$sep"*}
    local rest=${line#*"$sep"}
    META_ARTIST=${rest%%"$sep"*}
    rest=${rest#*"$sep"}
    META_ALBUM=${rest%%"$sep"*}
    META_TITLE=${rest#*"$sep"}
}

theme_changed() {
    local current_mtime
    current_mtime=$(stat -c %Y "$THEME_COLORS" 2>/dev/null || echo 0)
    local saved_mtime=0
    if [[ -f "$THEME_MTIME_FILE" ]]; then
        saved_mtime=$(cat "$THEME_MTIME_FILE" 2>/dev/null || echo 0)
    fi
    if [[ "$current_mtime" != "$saved_mtime" ]]; then
        printf '%s' "$current_mtime" > "$THEME_MTIME_FILE"
        if [[ "$saved_mtime" != "0" ]]; then
            return 0
        fi
    fi
    return 1
}

read_config() {
    # A plugin whose widget is not in the bar layout is disabled: this covers
    # `omarchy plugin disable`, which removes the entry from the layout.
    local enabled="false"
    local crop_mode="fullscreen"
    local show_track_info="true"
    local reset_on_close="true"
    local blur_effect="false"
    local target_monitor="auto"
    local artwork_size=75
    local sources="music"
    local artwork_source="player"
    if [[ -f "$SHELL_JSON" ]]; then
        local line
        line=$(jq -r --arg id "$PLUGIN_ID" '
            # Every layout section: a "center" placement lands in centerEnd.
            ([.bar.layout[]?] | flatten | map(objects | select(.id == $id)) | .[0]) // empty
            | [(.enabled // "On"), (.cropMode // "fullscreen"),
               (.showTrackInfo // "On"), (.resetOnClose // "On"), (.blurEffect // "Off"),
               (.targetMonitor // "auto"),
               ((.artworkSize // 75) | tonumber? // 75 | round | if . < 10 then 10 elif . > 100 then 100 else . end),
               (.sources // "music"), (.artworkSource // "player")] | @tsv
        ' "$SHELL_JSON" 2>/dev/null || true)
        if [[ -n "$line" ]]; then
            IFS=$'\t' read -r enabled crop_mode show_track_info reset_on_close blur_effect target_monitor artwork_size sources artwork_source <<< "$line"
        fi
    fi
    [[ "$enabled" == "On" || "$enabled" == "true" ]] && enabled="true" || enabled="false"
    [[ "$show_track_info" == "On" || "$show_track_info" == "true" ]] && show_track_info="true" || show_track_info="false"
    [[ "$reset_on_close" == "On" || "$reset_on_close" == "true" ]] && reset_on_close="true" || reset_on_close="false"
    [[ "$blur_effect" == "On" || "$blur_effect" == "true" ]] && blur_effect="true" || blur_effect="false"
    [[ "$sources" == "any" ]] || sources="music"
    case "$crop_mode" in fullscreen|centered-75|centered-native) ;; *) crop_mode="fullscreen" ;; esac
    # Catalogue lookups send artist and album to Apple and Deezer: opt-in only.
    [[ "$artwork_source" == "best" ]] || artwork_source="player"
    printf '%s\n%s\n%s\n%s\n%s\n%s\n%s\n%s\n%s\n' "$enabled" "$crop_mode" "$show_track_info" "$reset_on_close" "$blur_effect" "$target_monitor" "$artwork_size" "$sources" "$artwork_source"
}

resolve_target_monitor() {
    local requested="$1"
    local monitors
    monitors=$(hyprctl monitors -j 2>/dev/null || printf '[]')

    if [[ "$requested" == "all" ]]; then
        printf 'all'
    elif [[ "$requested" != "auto" ]] && jq -e --arg name "$requested" 'any(.name == $name)' >/dev/null 2>&1 <<< "$monitors"; then
        printf '%s' "$requested"
    else
        # Auto is resolved once per update, rather than following focus and
        # moving an already displayed wallpaper between monitors.
        jq -r '([.[] | select(.focused)][0] // .[0] // {}).name // empty' <<< "$monitors"
    fi
}

get_theme_color() {
    local key="$1"
    local fallback="$2"
    local color
    color=$(grep "^${key} = " "$THEME_COLORS" 2>/dev/null | head -1 | sed 's/.*= *"//' | sed 's/"//' || true)
    color="${color:-$fallback}"
    printf '%s' "$color"
}

get_screen_dimensions() {
    local target_monitor="$1"
    local dims=""
    if [[ "$target_monitor" == "all" || -z "$target_monitor" ]]; then
        dims=$(hyprctl monitors -j 2>/dev/null | jq -r 'sort_by(.width * .height) | last | "\(.width)x\(.height)"' 2>/dev/null || true)
    else
        dims=$(hyprctl monitors -j 2>/dev/null | jq -r --arg name "$target_monitor" '.[] | select(.name == $name) | "\(.width)x\(.height)"' 2>/dev/null || true)
    fi
    if [[ -z "$dims" ]]; then
        dims="1920x1080"
        log "Warning: could not detect screen resolution, defaulting to $dims"
    fi
    printf '%s' "$dims"
}

resolve_font() {
    # Resolve the current Omarchy font to a font file path ImageMagick can use.
    local family file
    family=$(omarchy font current 2>/dev/null || true)
    if [[ -n "$family" ]]; then
        file=$(fc-match -f '%{file}' "$family" 2>/dev/null || true)
        if [[ -n "$file" && -f "$file" ]]; then
            printf '%s' "$file"
            return
        fi
    fi
    file=$(fc-match -f '%{file}' "monospace" 2>/dev/null || true)
    printf '%s' "$file"
}

short_hash() {
    printf '%s' "$1" | md5sum | cut -c1-10
}

sanitize_text() {
    # ImageMagick treats a leading @ as a file reference on some versions.
    local text="$1"
    if [[ "$text" == @* ]]; then
        text=" $text"
    fi
    printf '%s' "$text"
}

is_cached_art() {
    local path="$1"
    [[ "$path" == "$CACHE_DIR"/* ]]
}

point_background_link() {
    # Repoint Omarchy's background symlink. The transparent bar samples this
    # file (omarchy-bar-text-color) to pick dark or light text, so it must
    # track whatever is visible on the wallpaper layer.
    local target="$1"
    [[ -n "$target" ]] && [[ -f "$target" ]] || return 0
    [[ "$(readlink "$BACKGROUND_LINK" 2>/dev/null)" == "$target" ]] && return 0
    ln -nsf "$target" "$BACKGROUND_LINK"
}

theme_wallpaper_path() {
    if [[ -f "$THEME_WALLPAPER_FILE" ]]; then
        cat "$THEME_WALLPAPER_FILE"
    elif [[ -f "$ORIGINAL_FILE" ]]; then
        cat "$ORIGINAL_FILE"
    fi
}

ensure_art_link() {
    # While album art is displayed, keep the symlink on the art even after an
    # external `omarchy theme bg set` or a theme switch repoints it.
    [[ -f "$ACTIVE_WALLPAPER_FILE" ]] || return 0
    local art
    art=$(jq -r '.path // empty' "$ACTIVE_WALLPAPER_FILE" 2>/dev/null) || return 0
    [[ -n "$art" ]] && [[ -f "$art" ]] || return 0
    point_background_link "$art"
}

capture_theme_wallpaper() {
    local current
    current=$(readlink -f "$BACKGROUND_LINK" 2>/dev/null || true)
    if [[ -n "$current" ]] && [[ -f "$current" ]] && ! is_cached_art "$current"; then
        printf '%s' "$current" > "$THEME_WALLPAPER_FILE"
    elif [[ ! -f "$THEME_WALLPAPER_FILE" ]]; then
        local theme_name
        theme_name=$(cat "$HOME/.local/state/omarchy/current/theme.name" 2>/dev/null || true)
        if [[ -n "$theme_name" ]]; then
            local found
            found=$(find -L "$HOME/.local/state/omarchy/current/theme/backgrounds" \
                "$HOME/.config/omarchy/backgrounds/$theme_name" \
                -maxdepth 1 -type f \( -iname '*.jpg' -o -iname '*.jpeg' -o -iname '*.png' -o -iname '*.webp' \) \
                2>/dev/null | sort | head -1 || true)
            if [[ -n "$found" ]]; then
                printf '%s' "$found" > "$THEME_WALLPAPER_FILE"
                log "Found theme wallpaper from theme directory: $found"
            fi
        fi
    fi
}

process_image() {
    local input="$1"
    local crop_mode="$2"
    local url_hash="$3"
    local show_info="$4"
    local artist="$5"
    local album="$6"
    local title="$7"
    local blur_effect="$8"
    local target_monitor="$9"
    local artwork_size="${10:-75}"

    local bg_color
    bg_color=$(get_theme_color "background" "#1e1e2e")
    local fg_color
    fg_color=$(get_theme_color "foreground" "#cdd6f4")
    local dim_fg_color
    dim_fg_color=$(get_theme_color "dark_foreground" "#9aa1b7")

    local screen_dims
    screen_dims=$(get_screen_dimensions "$target_monitor")
    local screen_w="${screen_dims%x*}"
    local screen_h="${screen_dims#*x}"

    local blur_radius=$(( screen_h * 40 / 1080 ))
    [[ $blur_radius -lt 12 ]] && blur_radius=12

    # Rendering is cached in two stages. The base (crop, blur, theme
    # background) depends only on the cover and the settings, so every track
    # of an album shares it; the track text is then drawn on a copy of it,
    # which is cheap. Theme colours are part of the keys, so a theme switch
    # renders afresh without invalidating anything.
    # v4: fix pill alpha order (was drawn fully opaque, not 50% black).
    # v7: Native shrinks covers larger than the screen instead of cropping.
    # v8: two-stage cache; blur computed at reduced resolution.
    local base_key="${crop_mode}_${blur_effect}_${screen_dims}_${artwork_size}_$(short_hash "$bg_color")_v8"
    local base="$CACHE_DIR/${url_hash}_${base_key}.jpg"

    # Blurred, screen-filling backdrop. Blurring at a quarter of the screen
    # size and scaling up looks the same and is about four times faster.
    blurred_backdrop() {   # sigma at full resolution
        local sigma="$1" factor=4
        while (( factor > 1 && sigma / factor < 3 )); do factor=$(( factor / 2 )); done
        local small_w=$(( screen_w / factor )) small_h=$(( screen_h / factor ))
        magick_args+=("$input" -resize "${small_w}x${small_h}^" -gravity center -extent "${small_w}x${small_h}"
            -blur "0x$(( sigma / factor ))" -resize "${screen_w}x${screen_h}!")
    }

    local magick_args=()

    local image_size=0

    case "$crop_mode" in
        fullscreen)
            if [[ "$blur_effect" == "true" ]]; then
                blurred_backdrop $(( blur_radius / 2 ))
            else
                magick_args+=("$input" -resize "${screen_w}x${screen_h}^" -gravity center -extent "${screen_w}x${screen_h}")
            fi
            ;;
        centered-75)
            local target_size
            target_size=$(( screen_w < screen_h ? screen_w : screen_h ))
            target_size=$(( target_size * artwork_size / 100 ))
            image_size=$target_size
            if [[ "$blur_effect" == "true" ]]; then
                # Blurred, screen-filling copy of the art as the backdrop,
                # dimmed with 50% black; the sharp art is composited centered
                # on top of it.
                magick_args+=("(")
                blurred_backdrop "$blur_radius"
                magick_args+=(-fill "#000000" -colorize 30 ")"
                    "(" "$input" -resize "${target_size}x${target_size}" ")"
                    -background "$bg_color" -gravity center -composite
                )
            else
                magick_args+=("$input" -resize "${target_size}x${target_size}" -background "$bg_color" -gravity center -extent "${screen_w}x${screen_h}")
            fi
            ;;
        centered-native)
            local img_w=0 img_h=0
            read -r img_w img_h < <(magick identify -ping -format '%w %h\n' "$input" 2>/dev/null) || true
            # Original pixel size, but never larger than the screen: catalogue
            # covers run to 3000-4000 px and would otherwise be cropped to a
            # slice. Shrink-only (">"), so small covers stay pixel-exact.
            local native_size screen_min
            native_size=$(( img_w < img_h ? img_w : img_h ))
            screen_min=$(( screen_w < screen_h ? screen_w : screen_h ))
            image_size=$(( native_size < screen_min ? native_size : screen_min ))
            if [[ "$blur_effect" == "true" ]]; then
                magick_args+=("(")
                blurred_backdrop "$blur_radius"
                magick_args+=(-fill "#000000" -colorize 30 ")"
                    "(" "$input" -resize "${image_size}x${image_size}>" ")"
                    -background "$bg_color" -gravity center -composite
                )
            else
                magick_args+=("$input" -resize "${image_size}x${image_size}>" -background "$bg_color" -gravity center -extent "${screen_w}x${screen_h}")
            fi
            ;;
        *)
            magick_args+=("$input")
            ;;
    esac

    if [[ -f "$base" ]]; then
        touch "$base"
    elif ! magick "${magick_args[@]}" -quality 92 "$base" 2>/dev/null; then
        # Only images rendered here go to the shell, never the raw cover.
        rm -f "$base"
        log "Warning: could not render the album art"
        return 0
    fi
    local output="$base"

    if [[ "$show_info" == "true" && -n "$title" ]]; then
        local font_name text_hash
        font_name=$(resolve_font)
        text_hash=$(short_hash "${artist}|${album}|${title}|${fg_color}|${dim_fg_color}|${font_name}")
        output="${base%.jpg}_${text_hash}.jpg"
        if [[ -f "$output" ]]; then
            touch "$output"
            printf '%s' "$output"
            return
        fi
        magick_args=("$base")
        local esc_artist esc_album esc_title
        esc_artist=$(sanitize_text "$artist")
        esc_album=$(sanitize_text "$album")
        esc_title=$(sanitize_text "$title")

        if [[ -z "$font_name" ]]; then
            log "Warning: could not resolve a font file; skipping track info"
            output="$base"
        else
        local title_size=$(( screen_h * 20 / 1080 ))
        [[ $title_size -lt 13 ]] && title_size=13
        local sub_size=$(( screen_h * 15 / 1080 ))
        [[ $sub_size -lt 10 ]] && sub_size=10
        local line_gap=$(( screen_h * 12 / 1080 ))
        [[ $line_gap -lt 6 ]] && line_gap=6
        local bottom_margin=$(( screen_h * 50 / 1080 ))
        [[ $bottom_margin -lt 30 ]] && bottom_margin=30

        if [[ "$crop_mode" == "fullscreen" ]]; then
            local info_text="$esc_artist"
            [[ -n "$esc_album" ]] && info_text="${esc_artist}  -  ${esc_album}"
            local pill_pad_x=$(( screen_h * 40 / 1080 ))
            [[ $pill_pad_x -lt 20 ]] && pill_pad_x=20
            local pill_pad_y=$(( screen_h * 16 / 1080 ))
            [[ $pill_pad_y -lt 8 ]] && pill_pad_y=8
            local pill_gap=$(( screen_h * 10 / 1080 ))
            [[ $pill_gap -lt 5 ]] && pill_gap=5
            local pill_radius=$(( screen_h * 16 / 1080 ))
            [[ $pill_radius -lt 8 ]] && pill_radius=8

            local title_w sub_w pill_w pill_h title_pill_y sub_pill_y
            title_w=$(magick -font "$font_name" -pointsize "$title_size" label:"$esc_title" -format '%w' info: 2>/dev/null || echo 200)
            sub_w=$(magick -font "$font_name" -pointsize "$sub_size" label:"$info_text" -format '%w' info: 2>/dev/null || echo 200)
            pill_w=$(( title_w > sub_w ? title_w : sub_w ))
            pill_w=$(( pill_w + pill_pad_x * 2 ))
            pill_h=$(( title_size + line_gap + sub_size + pill_pad_y * 2 ))
            local pill_x=$(( (screen_w - pill_w) / 2 ))
            local pill_y=$(( screen_h - pill_h - bottom_margin ))
            title_pill_y=$(( pill_y + pill_pad_y ))
            sub_pill_y=$(( pill_y + pill_pad_y + title_size + line_gap ))

            magick_args+=(
                "(" -size "${pill_w}x${pill_h}" xc:none -fill "#000000"
                -draw "roundRectangle 0,0 $((pill_w-1)),$((pill_h-1)) $pill_radius,$pill_radius"
                -alpha set -channel A -evaluate multiply 0.5 +channel ")"
                -gravity northwest -geometry "+${pill_x}+${pill_y}" -composite
                -font "$font_name" -fill "$fg_color" -pointsize "$title_size" -gravity north
                -annotate "+0+$title_pill_y" "$esc_title"
                -fill "$dim_fg_color" -pointsize "$sub_size" -gravity north
                -annotate "+0+$sub_pill_y" "$info_text"
            )
        else
            local info_text="$esc_artist"
            [[ -n "$esc_album" ]] && info_text="${esc_artist}  -  ${esc_album}"
            local image_top image_bottom
            if [[ $image_size -gt 0 ]]; then
                image_top=$(( (screen_h - image_size) / 2 ))
                image_bottom=$(( image_top + image_size ))
            else
                image_top=0
                image_bottom=0
            fi

            local text_block_h=$(( title_size + line_gap + sub_size ))
            local text_top=$(( image_bottom + bottom_margin ))

            if [[ $(( text_top + text_block_h )) -gt $screen_h ]]; then
                text_top=$(( screen_h - text_block_h - bottom_margin ))
            fi

            magick_args+=(
                -font "$font_name" -fill "$fg_color" -pointsize "$title_size" -gravity north
                -annotate "+0+$text_top" "$esc_title"
                -fill "$dim_fg_color" -pointsize "$sub_size" -gravity north
                -annotate "+0+$(( text_top + title_size + line_gap ))" "$info_text"
            )
        fi
        fi
    fi

    if [[ "$output" != "$base" ]] && ! magick "${magick_args[@]}" -quality 90 "$output" 2>/dev/null; then
        rm -f "$output"
        log "Warning: could not draw track info"
        output="$base"
    fi
    printf '%s' "$output"
}

save_original() {
    if [[ ! -f "$ORIGINAL_FILE" ]]; then
        local current
        current=$(readlink -f "$BACKGROUND_LINK" 2>/dev/null || true)
        if [[ -n "$current" ]] && [[ -f "$current" ]] && ! is_cached_art "$current"; then
            printf '%s' "$current" > "$ORIGINAL_FILE"
            printf '%s' "$current" > "$THEME_WALLPAPER_FILE"
            log "Saved original wallpaper: $current"
        elif [[ -f "$THEME_WALLPAPER_FILE" ]]; then
            local theme_wp
            theme_wp=$(cat "$THEME_WALLPAPER_FILE")
            if [[ -n "$theme_wp" ]] && [[ -f "$theme_wp" ]]; then
                printf '%s' "$theme_wp" > "$ORIGINAL_FILE"
                log "Using persistent theme wallpaper: $theme_wp"
            else
                log "Warning: persistent theme wallpaper file is invalid"
            fi
        else
            log "Warning: no original wallpaper reference available"
        fi
    fi
}

restore_wallpaper() {
    local restore_path=""
    if [[ -f "$ORIGINAL_FILE" ]]; then
        restore_path=$(cat "$ORIGINAL_FILE")
    elif [[ -f "$THEME_WALLPAPER_FILE" ]]; then
        restore_path=$(cat "$THEME_WALLPAPER_FILE")
        log "Using persistent theme wallpaper as fallback"
    fi
    rm -f "$ACTIVE_WALLPAPER_FILE"
    if [[ -n "$restore_path" ]] && [[ -f "$restore_path" ]]; then
        log "Removed album-art layer; restoring Omarchy wallpaper: $restore_path"
        # Go through Omarchy's background setter so the restore plays the
        # shell's reveal animation, updates the background symlink, and lets
        # the transparent bar re-pick its text color for the wallpaper.
        omarchy theme bg set "$restore_path" >/dev/null 2>&1 || \
            point_background_link "$restore_path"
    else
        log "Removed album-art layer; no saved theme wallpaper reference found"
    fi
    rm -f "$ORIGINAL_FILE" "$LAST_ART_FILE" "$LAST_SETTINGS_FILE" "$LAST_TRACK_FILE"
    # The cache is kept for the next time these albums play (prune_art_cache).
}

# --- Highest-resolution artwork ----------------------------------------------
#
# Players hand out small covers: Spotify 640 px, browsers (YouTube Music,
# Apple Music, Tidal or Deezer on the web) a 96-150 px thumbnail. With
# artworkSource=best the album is looked up by artist + album on Apple Music's
# public catalogue (original masters, typically 3000-4000 px) and then Deezer
# (1900 px), whatever service is actually playing. Lookups are cached per
# album. If nothing matches, the player's own cover is used, upgraded to the
# largest size its image server offers (in both modes). artworkSource=player
# skips the catalogue lookups.

LOOKUP_DIR="$CACHE_DIR/lookup"
LOOKUP_MISS_TTL_DAYS=7
LOOKUP_GOOD_SIZE=1400   # px; smaller catalogue hits are compared with Deezer

# jq helpers: match catalogue results to the playing track. Titles are compared
# without bracketed qualifiers ("(Deluxe Edition)", "[Remastered]"), " - Single"
# / " - EP" suffixes, case or punctuation. Non-Latin titles that normalize to
# nothing fall back to a case-insensitive exact comparison.
JQ_MATCH='
def norm: ascii_downcase
  | gsub("\\s*[\\(\\[][^\\)\\]]*[\\)\\]]"; "")
  | gsub("\\s+-\\s+(single|ep)$"; "")
  | gsub("&"; "and")
  | gsub("[^a-z0-9]+"; "");
def close_enough($a; $b; $ratio):
  ($a | norm) as $x | ($b | norm) as $y
  | if $x == "" or $y == "" then ($a | ascii_downcase) == ($b | ascii_downcase)
    elif $x == $y then true
    else ([$x, $y] | map(length)) as $l
      | ($l | min) >= 3 and ($l | min) >= ($l | max) * $ratio
        and (($x | contains($y)) or ($y | contains($x)))
    end;
# Players list several artists as "A, B"; catalogues as "A & B" or "A feat. B".
def primary: ascii_downcase | split(", ")[0] | split(" & ")[0] | split(" and ")[0]
  | split(" feat")[0] | split(" ft.")[0] | split(" x ")[0];
def artist_matches($a; $b):
  close_enough($a; $b; 0.3)
  or (($a | primary | norm) as $x | ($b | primary | norm) as $y | $x != "" and $x == $y);
def track_matches($artist; $album; $a; $b):
  artist_matches($a; $artist) and close_enough($b; $album; 0.75);
'

# Strip bracketed qualifiers from a search term; the catalogues match better
# without "(Remastered 2011)" and the result is verified by JQ_MATCH anyway.
search_term() {
    printf '%s %s' "$1" "$2" | sed -E 's/ *[([][^])]*[])]//g; s/ +/ /g'
}

store_country() {
    # Apple's catalogue is per storefront; search the user's own first.
    local cc="${LC_ALL:-${LC_MESSAGES:-${LANG:-}}}"
    cc="${cc%%.*}"; cc="${cc#*_}"
    [[ "$cc" =~ ^[A-Za-z]{2}$ ]] && printf '%s' "${cc,,}" || printf 'us'
}

# Prints the original-size cover URL, or nothing. Returns 2 on network failure.
# $3 is "album" (match $2 against album names) or "song" (match it against
# track names, for tracks the player reports without an album).
lookup_apple() {
    local artist="$1" name="$2" kind="${3:-album}" country json url field=collectionName
    [[ "$kind" == song ]] && field=trackName
    for country in $(store_country) us; do
        json=$(curl -s --fail --proto '=https' --max-filesize 2000000 --max-time 6 -G 'https://itunes.apple.com/search' \
            --data-urlencode "term=$(search_term "$artist" "$name")" \
            --data-urlencode "entity=$kind" --data-urlencode limit=25 \
            --data-urlencode "country=$country" 2>/dev/null) || return 2
        url=$(jq -r --arg artist "$artist" --arg name "$name" --arg field "$field" "$JQ_MATCH"'
            [.results[]? | select(.artworkUrl100 != null)
             | select(track_matches($artist; $name; .artistName // ""; .[$field] // ""))]
            | .[0].artworkUrl100 // empty' <<< "$json" 2>/dev/null || true)
        if [[ -n "$url" ]]; then
            # 10000x10000 makes Apple serve the original master (it clamps to
            # the real size); 3000x3000 is the documented maximum fallback.
            sed -E 's#/[0-9]+x[0-9]+bb\.(jpg|png|webp)$#/10000x10000bb.jpg#' <<< "$url"
            return 0
        fi
        [[ "$country" == us ]] && break
    done
    return 0
}

lookup_deezer() {
    local artist="$1" name="$2" kind="${3:-album}" json url endpoint=album
    [[ "$kind" == song ]] && endpoint=track
    json=$(curl -s --fail --proto '=https' --max-filesize 2000000 --max-time 6 -G "https://api.deezer.com/search/$endpoint" \
        --data-urlencode "q=$(search_term "$artist" "$name")" \
        --data-urlencode limit=25 2>/dev/null) || return 2
    # Albums carry cover_xl themselves, tracks under .album.
    url=$(jq -r --arg artist "$artist" --arg name "$name" "$JQ_MATCH"'
        [.data[]? | (.cover_xl // .album.cover_xl) as $cover | select($cover != null)
         | select(track_matches($artist; $name; .artist.name // ""; .title // "")) | $cover]
        | .[0] // empty' <<< "$json" 2>/dev/null || true)
    [[ -n "$url" ]] && sed -E 's#/[0-9]+x[0-9]+-#/1900x1900-#' <<< "$url"
    return 0
}

# Cached catalogue lookup for one album. Prints a URL or nothing. Only runs on
# a track change: set_album_art returns early while nothing has changed.
lookup_cover() {
    local artist="$1" album="$2" title="${3:-}" key cache url status=0 name="$2" kind=album
    # No album (YouTube Music singles and music videos): look the track up.
    [[ -z "$album" ]] && name="$title" kind=song
    [[ -n "$artist" && -n "$name" ]] || return 0
    # v2: small Apple hits are now compared with Deezer; re-resolve old entries.
    if [[ "$kind" == album ]]; then
        key=$(printf 'v2|%s|%s' "${artist,,}" "${album,,}" | md5sum | cut -d' ' -f1)
    else
        key=$(printf 'v2|song|%s|%s' "${artist,,}" "${title,,}" | md5sum | cut -d' ' -f1)
    fi
    cache="$LOOKUP_DIR/$key"
    if [[ -f "$cache" ]]; then
        url=$(<"$cache")
        if [[ "$url" != "-" ]]; then
            printf '%s' "$url"
            return 0
        fi
        # Remembered miss; retry after a while in case the album was added.
        [[ -n "$(find "$cache" -mtime +"$LOOKUP_MISS_TTL_DAYS" 2>/dev/null)" ]] || return 0
    fi
    mkdir -p "$LOOKUP_DIR"
    url=$(lookup_apple "$artist" "$name" "$kind") || status=$?
    # Apple's "original" is occasionally an old 600 px upload; when it is
    # small (or missing), ask Deezer too and keep the larger cover. Both are
    # downloaded into the art cache, so the winner is not fetched twice.
    if [[ -z "$url" ]] || (( $(art_min_side "$url") < LOOKUP_GOOD_SIZE )); then
        local deezer
        deezer=$(lookup_deezer "$artist" "$name" "$kind") || status=$?
        if [[ -n "$deezer" ]] && (( $(art_min_side "$deezer") > $(art_min_side "$url") )); then
            url="$deezer"
        fi
    fi
    if [[ -n "$url" ]]; then
        printf '%s' "$url" > "$cache"
        printf '%s' "$url"
    elif (( status != 2 )); then
        # Only a definite "not in either catalogue" is remembered; a network
        # failure is retried the next time this album starts playing.
        printf '%s' "-" > "$cache"
    fi
}

# The player's own cover at the largest size its image server offers. Unknown
# hosts and local files are returned unchanged.
upgrade_art_url() {
    local url="$1" id
    case "$url" in
        https://i.scdn.co/image/ab67616d*)
            # Spotify: 640 px (b273) -> 1000 px (82c1)
            id="${url##*/}"
            printf 'https://i.scdn.co/image/ab67616d000082c1%s' "${id:16}" ;;
        https://*.mzstatic.com/image/thumb/*)
            sed -E 's#/[0-9]+x[0-9]+[a-z]*(-[0-9]+)?\.(jpg|png|webp)$#/10000x10000bb.jpg#' <<< "$url" ;;
        https://*.dzcdn.net/images/cover/*)
            sed -E 's#/[0-9]+x[0-9]+-#/1900x1900-#' <<< "$url" ;;
        https://resources.tidal.com/images/*)
            sed -E 's#/[0-9]+x[0-9]+\.jpg$#/1280x1280.jpg#' <<< "$url" ;;
        https://lh3.googleusercontent.com/*|https://yt3.ggpht.com/*)
            sed -E 's#=w[0-9]+-h[0-9]+#=w2000-h2000#' <<< "$url" ;;
        *) printf '%s' "$url" ;;
    esac
}

# Download an image into the cache (keyed by URL) and print its path.
# Partial or non-image responses are discarded.
# Covers are accepted only as JPEG, PNG or WebP of at most ART_MAX_BYTES and
# ART_MAX_SIDE px a side, and are decoded with the decoder for that format
# only, never one ImageMagick guesses from the content.
ART_MAX_BYTES=$(( 25 * 1024 * 1024 ))
ART_MAX_SIDE=10000

# Prints JPEG, PNG or WEBP when the file starts with that format's signature.
image_format() {
    local sig
    sig=$(head -c 12 -- "$1" 2>/dev/null | od -An -tx1 | tr -d ' \n')
    case "$sig" in
        ffd8ff*) echo JPEG ;;
        89504e470d0a1a0a*) echo PNG ;;
        52494646????????57454250) echo WEBP ;;
        *) return 1 ;;
    esac
}

# "FORMAT:path", which makes ImageMagick use exactly that decoder.
image_ref() {
    local fmt
    fmt=$(image_format "$1") || return 1
    printf '%s:%s' "$fmt" "$1"
}

# Width and height from the image header (no full decode), or "0 0".
image_dims() {
    local ref w=0 h=0
    if ref=$(image_ref "$1"); then
        read -r w h < <(magick identify -ping -format '%w %h\n' "$ref" 2>/dev/null) || true
    fi
    printf '%d %d' "${w:-0}" "${h:-0}"
}

valid_art_file() {
    local file="$1" size w h
    [[ -f "$file" ]] || return 1
    size=$(stat -c %s -- "$file" 2>/dev/null) || return 1
    (( size > 0 && size <= ART_MAX_BYTES )) || return 1
    read -r w h <<< "$(image_dims "$file")"
    (( w > 0 && h > 0 && w <= ART_MAX_SIDE && h <= ART_MAX_SIDE ))
}

# Copy a cover into the cache and print its path there, or print nothing.
# Remote covers: http or https from the player, redirects to https only, at
# most ART_MAX_BYTES. Local covers (browsers write their thumbnail to /tmp)
# are copied first, so the decoders only ever read a checked copy that
# cannot change underneath them. Only complete, successful transfers that
# pass valid_art_file are kept, and cache hits are checked the same way.
fetch_art() {
    local url="$1" key="$1" src="" dest
    case "$url" in
        file://*)
            src="${url#file://}"
            [[ -f "$src" ]] || return 0
            # The same path may be rewritten with new art: key on the file too.
            key="$url|$(stat -c '%Y %s' -- "$src" 2>/dev/null)"
            ;;
        https://*|http://*) ;;
        *) return 0 ;;
    esac
    dest="$CACHE_DIR/$(printf '%s' "$key" | md5sum | cut -d' ' -f1).jpg"
    if [[ -f "$dest" ]]; then
        if valid_art_file "$dest"; then
            touch "$dest"   # recently used: kept by prune_art_cache
            printf '%s' "$dest"
            return 0
        fi
        rm -f "$dest"   # cached before these checks existed, or damaged
    fi
    local transferred=false
    if [[ -n "$src" ]]; then
        # At most one byte past the cap (which valid_art_file then rejects)
        # and at most 10 s, so a file that grows or stalls while being read
        # is not accepted.
        timeout 10 head -c $(( ART_MAX_BYTES + 1 )) -- "$src" > "$dest.part" 2>/dev/null \
            && transferred=true
    else
        # --max-filesize also stops transfers without a declared size (curl
        # 8.4+) and, like --max-time and HTTP errors, makes curl fail.
        curl -s --fail --location --max-redirs 3 --proto '=http,https' --proto-redir '=https' \
            --max-time 20 --max-filesize "$ART_MAX_BYTES" -o "$dest.part" "$url" 2>/dev/null \
            && transferred=true
    fi
    if $transferred && valid_art_file "$dest.part"; then
        mv "$dest.part" "$dest"
        printf '%s' "$dest"
    fi
    rm -f "$dest.part"
    return 0
}

# Shorter side in px of the image at a URL (downloading it into the cache), or 0.
art_min_side() {
    local path="" w=0 h=0
    [[ -n "$1" ]] && path=$(fetch_art "$1")
    [[ -n "$path" ]] && read -r w h <<< "$(image_dims "$path")"
    echo $(( w < h ? w : h ))
}

# Downloaded covers and rendered wallpapers are kept so that coming back to
# an album shows it at once. Every use touches the file, so mtime is the
# last-used time: files unused for ART_CACHE_DAYS are dropped, and beyond
# ART_CACHE_MB the least recently used go first.
ART_CACHE_DAYS=30
ART_CACHE_MB=500
prune_art_cache() {
    find "$CACHE_DIR" -maxdepth 1 -type f \( -name '*.jpg' -mtime +"$ART_CACHE_DAYS" -o -name '*.part' -mmin +60 \) \
        -delete 2>/dev/null || true
    local budget=$(( ART_CACHE_MB * 1024 * 1024 )) total=0 _ size path
    while read -r _ size path; do
        total=$(( total + size ))
        if (( total > budget )); then rm -f -- "$path"; fi
    done < <(find "$CACHE_DIR" -maxdepth 1 -type f -name '*.jpg' -printf '%T@ %s %p\n' 2>/dev/null | sort -rn)
    return 0
}

# Resolve the best available cover. Sets ART_PATH and ART_SOURCE_URL.
ART_PATH="" ART_SOURCE_URL=""
resolve_art() {
    local player_url="$1" artist="$2" album="$3" artwork_source="$4" title="${5:-}" candidate path
    local candidates=()
    if [[ "$artwork_source" == "best" ]]; then
        candidate=$(lookup_cover "$artist" "$album" "$title")
        [[ -n "$candidate" ]] && candidates+=("$candidate")
    fi
    # A larger copy from the player's own image server: no third party involved.
    candidate=$(upgrade_art_url "$player_url")
    [[ "$candidate" != "$player_url" ]] && candidates+=("$candidate")
    candidates+=("$player_url")
    ART_PATH="" ART_SOURCE_URL=""
    for candidate in "${candidates[@]}"; do
        path=$(fetch_art "$candidate")
        if [[ -n "$path" ]]; then
            ART_PATH="$path" ART_SOURCE_URL="$candidate"
            return 0
        fi
    done
    return 1
}

set_album_art() {
    local art_url="$1"
    local crop_mode="$2"
    local show_info="$3"
    local blur_effect="$4"
    local artist="$5"
    local album="$6"
    local title="$7"
    local target_monitor="$8"
    local artwork_size="${9:-75}"
    local artwork_source="${10:-player}"

    local track_key="${art_url}|${artist}|${album}|${title}"
    local settings_key="${crop_mode}_${blur_effect}_${show_info}_${target_monitor}_${artwork_size}_${artwork_source}"

    if [[ -f "$LAST_ART_FILE" ]] && [[ "$(cat "$LAST_ART_FILE")" == "$art_url" ]] && \
       [[ -f "$LAST_SETTINGS_FILE" ]] && [[ "$(cat "$LAST_SETTINGS_FILE")" == "$settings_key" ]] && \
       [[ -f "$LAST_TRACK_FILE" ]] && [[ "$(cat "$LAST_TRACK_FILE")" == "$track_key" ]]; then
        return
    fi

    # With track details off, the rendered wallpaper depends only on the art —
    # a same-album track change must not trigger an update at all.
    if [[ "$show_info" != "true" ]] && [[ -f "$LAST_ART_FILE" ]] && \
       [[ "$(cat "$LAST_ART_FILE")" == "$art_url" ]] && \
       [[ -f "$LAST_SETTINGS_FILE" ]] && [[ "$(cat "$LAST_SETTINGS_FILE")" == "$settings_key" ]]; then
        printf '%s' "$track_key" > "$LAST_TRACK_FILE"
        return
    fi

    local started="$EPOCHREALTIME"
    if ! resolve_art "$art_url" "$artist" "$album" "$artwork_source" "$title"; then
        log "Warning: no usable album art for $title - $artist ($art_url)"
        return
    fi
    local raw_dest="$ART_PATH" raw_ref
    if ! raw_ref=$(image_ref "$raw_dest"); then
        log "Warning: unsupported album art for $title - $artist"
        return
    fi

    if [[ -n "$raw_dest" ]] && [[ -f "$raw_dest" ]]; then
        local url_hash
        url_hash=$(printf '%s' "$ART_SOURCE_URL" | md5sum | cut -d' ' -f1)
        local final_dest
        final_dest=$(process_image "$raw_ref" "$crop_mode" "$url_hash" "$show_info" "$artist" "$album" "$title" "$blur_effect" "$target_monitor" "$artwork_size")
        if [[ -n "$final_dest" ]] && [[ -f "$final_dest" ]]; then
            jq -n --arg path "$final_dest" --arg monitor "$target_monitor" \
                '{path: $path, monitor: $monitor}' > "$ACTIVE_WALLPAPER_FILE.tmp"
            mv "$ACTIVE_WALLPAPER_FILE.tmp" "$ACTIVE_WALLPAPER_FILE"
            printf '%s' "$art_url" > "$LAST_ART_FILE"
            printf '%s' "$settings_key" > "$LAST_SETTINGS_FILE"
            printf '%s' "$track_key" > "$LAST_TRACK_FILE"
            log "Set album art as wallpaper on $target_monitor: $title - $artist ($(image_dims "$raw_dest" | tr ' ' x) from ${ART_SOURCE_URL%%\?*}; crop: $crop_mode, info: $show_info, blur: $blur_effect; $(( (${EPOCHREALTIME//[.,]/} - ${started//[.,]/}) / 1000 )) ms)"
            # Keep the global background layer on the theme wallpaper: after
            # a shell restart mid-playback the background service picks up the
            # art symlink at startup and would paint the art on every monitor.
            # Album art lives on this plugin's own per-monitor layer, so the
            # global layer must stay on the theme wallpaper. No-op when it
            # already is. The bar text update comes from the symlink below.
            local theme_bg
            theme_bg=$(theme_wallpaper_path || true)
            if [[ -n "$theme_bg" ]] && [[ -f "$theme_bg" ]]; then
                omarchy-shell -q background set-instant "$theme_bg" 2>/dev/null || true
            fi
            # The transparent bar samples the background symlink for its text
            # color; point it at the art so contrast tracks the album art.
            point_background_link "$final_dest"
        fi
    fi
    prune_art_cache
}

if [[ "${1:-}" == "--reset" ]]; then
    log "Manual reset requested"
    restore_wallpaper
    exit 0
fi

capture_theme_wallpaper

music_playing=false
was_enabled=true
prev_settings_key=""

# After a shell restart mid-playback the background service picks up the art
# symlink at startup and paints the art on every monitor. Push the global
# layer back to the theme wallpaper; the per-monitor layer shows the art.
if [[ -f "$ACTIVE_WALLPAPER_FILE" ]]; then
    theme_bg=$(theme_wallpaper_path || true)
    if [[ -n "$theme_bg" ]] && [[ -f "$theme_bg" ]]; then
        omarchy-shell -q background set-instant "$theme_bg" 2>/dev/null || true
    fi
fi

reload_if_updated() {
    local mtime
    mtime=$(stat -c %Y "$SELF" 2>/dev/null || echo "$SELF_MTIME")
    [[ "$mtime" == "$SELF_MTIME" ]] && return 0
    # Only switch to a complete, parseable script (an update may be mid-write).
    if bash -n "$SELF" 2>/dev/null; then
        log "Script updated on disk — reloading"
        exec "$SELF"
    fi
}

while true; do
    reload_if_updated
    config_output=$(read_config)
    config_enabled=$(echo "$config_output" | sed -n '1p')
    config_crop=$(echo "$config_output" | sed -n '2p')
    config_show_info=$(echo "$config_output" | sed -n '3p')
    config_reset_on_close=$(echo "$config_output" | sed -n '4p')
    config_blur=$(echo "$config_output" | sed -n '5p')
    config_target=$(echo "$config_output" | sed -n '6p')
    config_artwork_size=$(echo "$config_output" | sed -n '7p')
    config_sources=$(echo "$config_output" | sed -n '8p')
    config_artwork_source=$(echo "$config_output" | sed -n '9p')
    resolved_target=$(resolve_target_monitor "$config_target")
    ensure_art_link

    current_settings_key="${config_crop}_${config_blur}_${config_show_info}_${resolved_target}_${config_artwork_size}_${config_artwork_source}"

    if [[ "$config_enabled" != "true" ]]; then
        if $was_enabled; then
            was_enabled=false
            log "Plugin disabled — removing album-art layer"
            restore_wallpaper
            music_playing=false
        fi
        sleep "$POLL_INTERVAL"
        continue
    fi

    if ! $was_enabled; then
        was_enabled=true
        log "Plugin re-enabled"
    fi

    if [[ "$current_settings_key" != "$prev_settings_key" ]] && $music_playing; then
        log "Settings changed ($prev_settings_key -> $current_settings_key) — forcing wallpaper update"
        rm -f "$LAST_ART_FILE" "$LAST_SETTINGS_FILE" "$LAST_TRACK_FILE"
    fi
    prev_settings_key="$current_settings_key"

    if theme_changed && $music_playing; then
        log "Theme changed — forcing wallpaper update"
        # Renders are keyed by theme colours, so this re-renders (or reuses a
        # render from the last time this theme was active) without deleting.
        rm -f "$LAST_ART_FILE" "$LAST_SETTINGS_FILE" "$LAST_TRACK_FILE"
        capture_theme_wallpaper
    fi

    detect_playing_player "$config_sources"

    if [[ -n "$ACTIVE_PLAYER" ]]; then
        if ! $music_playing; then
            music_playing=true
            save_original
            capture_theme_wallpaper
            theme_changed >/dev/null || true
            log "Playing on $ACTIVE_PLAYER — switching to album art wallpaper (crop: $config_crop, info: $config_show_info, blur: $config_blur)"
        fi

        read_track_metadata
        art_url=$META_ART artist=$META_ARTIST album=$META_ALBUM title=$META_TITLE
        track_key="${art_url}|${artist}|${album}|${title}"
        if [[ -n "$title" ]] && [[ -f "$LAST_TRACK_FILE" ]] \
           && [[ "$(cat "$LAST_TRACK_FILE")" != "$track_key" ]]; then
            # Track boundary: players (Spotify in particular) can serve the previous track's artUrl
            # for a moment after the title changes. Re-read once after a
            # short settle so the art always matches the title that is about
            # to be rendered onto the wallpaper.
            sleep "$STOP_GRACE"
            read_track_metadata
            art_url=$META_ART artist=$META_ARTIST album=$META_ALBUM title=$META_TITLE
        fi

        if [[ -n "$art_url" ]]; then
            set_album_art "$art_url" "$config_crop" "$config_show_info" "$config_blur" "$artist" "$album" "$title" "$resolved_target" "$config_artwork_size" "$config_artwork_source"
        fi
    else
        if $music_playing; then
            # Track changes can briefly drop the MPRIS playing status; wait a
            # moment and re-check before tearing the wallpaper down, so a
            # normal song transition never flashes the theme wallpaper.
            sleep "$STOP_GRACE"
            detect_playing_player "$config_sources"
            if [[ -n "$ACTIVE_PLAYER" ]]; then
                : # playback blip resolved — keep the album art up
            elif [[ "$config_reset_on_close" == "true" ]]; then
                music_playing=false
                log "Playback stopped — removing album-art layer"
                restore_wallpaper
            else
                music_playing=false
                log "Playback stopped — keeping current wallpaper (resetOnClose disabled)"
                rm -f "$LAST_ART_FILE" "$LAST_SETTINGS_FILE" "$LAST_TRACK_FILE"
            fi
        fi
    fi

    sleep "$POLL_INTERVAL"
done
