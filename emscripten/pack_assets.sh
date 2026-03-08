#!/bin/bash
set -e
set -o pipefail
set -x

# ── Pack STK assets for web delivery ──
#
# Creates two zstd-compressed tar archives (core + tracks), each split
# into 20MB chunks with a manifest file for progressive download.
#
# Usage: pack_assets.sh <stk-assets-dir> <stk-code-dir> <output_base> <texture_size>
#
# Output:
#   <output_base>_core.tar.zst.00, .01, ..., .manifest   (shared assets)
#   <output_base>_tracks.tar.zst.00, .01, ..., .manifest  (track data)

ASSETS_DIR="${1:?Usage: pack_assets.sh <stk-assets> <stk-code> <output_base> <texture_size>}"
STK_CODE_DIR="${2:?Missing stk-code directory}"
OUT_BASE="${3:?Missing output base path}"
TEXTURE_SIZE="${4:?Missing texture size (256, 512, or 1024)}"

WORK_DIR="$(mktemp -d /tmp/pack-assets-XXXXXX)"
DATA_DIR="$WORK_DIR/data"

echo "=== Packing assets (texture size: ${TEXTURE_SIZE}px) ==="

# -------------------------------------------------
# 1. USE STK's ANDROID ASSET GENERATOR
# -------------------------------------------------
# STK's generate_assets.sh resizes textures, converts audio, and
# creates a minimal data/ directory suitable for mobile/web.
GENERATE_SCRIPT="$STK_CODE_DIR/android/generate_assets.sh"

if [ -f "$GENERATE_SCRIPT" ]; then
    echo "  -> Running generate_assets.sh..."
    export ASSETS_PATHS="$ASSETS_DIR"
    # Use absolute path for OUTPUT_PATH.  generate_assets.sh does
    # cd to its own directory, which breaks relative paths.  The
    # only side effect of an absolute path is that the sed commands
    # in generate_assets.sh for files.txt will fail — but files.txt
    # is only used by the Android build and we don't need it.
    # generate_assets.sh has no set -e, so the sed errors are harmless.
    export OUTPUT_PATH="$WORK_DIR"
    export TEXTURE_SIZE="$TEXTURE_SIZE"
    # PNG-to-JPG conversion requires hexdump (bsdmainutils) in the
    # Docker image.  generate_assets.sh uses hexdump to parse SPM
    # binary files and patch texture references after converting
    # PNGs to JPGs.  Without hexdump, the SPM patching silently
    # fails and model textures (powerups, items, nitro) are missing
    # at runtime.
    chmod +x "$GENERATE_SCRIPT"
    "$GENERATE_SCRIPT" || {
        echo "  -> generate_assets.sh failed, falling back to direct copy..."
        mkdir -p "$DATA_DIR"
        rsync -a --quiet "$ASSETS_DIR/" "$DATA_DIR/"
        rsync -a --quiet "$STK_CODE_DIR/data/" "$DATA_DIR/"
    }
else
    echo "  -> No generate_assets.sh found, copying assets directly..."
    mkdir -p "$DATA_DIR"
    rsync -a --quiet "$ASSETS_DIR/" "$DATA_DIR/"
    rsync -a --quiet "$STK_CODE_DIR/data/" "$DATA_DIR/"
fi

# Verify the data directory has content
if [ ! -d "$DATA_DIR" ] || [ -z "$(ls -A "$DATA_DIR" 2>/dev/null)" ]; then
    echo "ERROR: $DATA_DIR is empty or missing after asset generation"
    exit 1
fi

# Run optimize_data.sh if present
if [ -f "$DATA_DIR/optimize_data.sh" ]; then
    echo "  -> Optimizing assets..."
    chmod +x "$DATA_DIR/optimize_data.sh"
    (cd "$DATA_DIR" && ./optimize_data.sh) || echo "  -> optimize_data.sh had warnings (continuing)"
fi

# -------------------------------------------------
# 2. RE-ENCODE AUDIO TO OPUS
# -------------------------------------------------
# generate_assets.sh produces Vorbis .ogg files (oggenc at 42kbps).
# Re-encode to Opus at 24kbps for better quality at lower bitrate.
# Opus at 24kbps matches or exceeds Vorbis at 42kbps for game audio.
OGG_COUNT=$(find "$DATA_DIR" -name "*.ogg" | wc -l)
if [ "$OGG_COUNT" -gt 0 ]; then
    echo "  -> Re-encoding $OGG_COUNT audio files to Opus (24kbps)..."
    find "$DATA_DIR" -name "*.ogg" | while read f; do
        opus_out="${f%.ogg}.opus"
        # oggdec decodes Vorbis .ogg to WAV on stdout; opusenc encodes to Opus
        if oggdec --quiet -o - "$f" 2>/dev/null | opusenc --quiet --bitrate 24 - "$opus_out" 2>/dev/null; then
            rm "$f"
        else
            echo "  -> WARNING: Failed to re-encode $(basename "$f"), keeping original"
            rm -f "$opus_out"
        fi
    done
    OPUS_COUNT=$(find "$DATA_DIR" -name "*.opus" | wc -l)
    echo "  -> Re-encoded $OPUS_COUNT files to Opus"

    # Only update XML/music references if we actually produced Opus files
    if [ "$OPUS_COUNT" -gt 0 ]; then
        echo "  -> Updating audio references (.ogg -> .opus)..."
        find "$DATA_DIR" \( -name "*.xml" -o -name "*.music" \) | while read f; do
            if grep -q '\.ogg' "$f" 2>/dev/null; then
                sed -i 's/\.ogg/\.opus/g' "$f"
            fi
        done
    fi
else
    echo "  -> No .ogg files found to re-encode"
fi

# -------------------------------------------------
# 3. COMPRESS AND SPLIT (core + tracks)
# -------------------------------------------------
# Split assets into two archives:
#   core   = everything except tracks/ (textures, music, sfx, models, library, karts, etc.)
#   tracks = just the tracks/ directory tree
#
# This enables two-phase download in the browser: core first (fast),
# then tracks (larger, can overlap with game init in the future).

CORE_PATH="${OUT_BASE}_core.tar.zst"
TRACKS_PATH="${OUT_BASE}_tracks.tar.zst"

# Remove stale chunks from previous runs
rm -f "${CORE_PATH}"* "${TRACKS_PATH}"*

echo "  -> Creating core archive (zstd)..."
tar -cf - -C "$DATA_DIR" --exclude='./tracks' . | zstd -19 -o "$CORE_PATH"

echo "  -> Creating tracks archive (zstd)..."
tar -cf - -C "$DATA_DIR" ./tracks | zstd -19 -o "$TRACKS_PATH"

echo "  -> Splitting into 20MB chunks..."
split -b 20m --numeric-suffixes "$CORE_PATH" "$CORE_PATH."
split -b 20m --numeric-suffixes "$TRACKS_PATH" "$TRACKS_PATH."

# -------------------------------------------------
# 5. CREATE MANIFESTS
# -------------------------------------------------
create_manifest() {
    local path="$1"
    local file_name="$(basename "$path")"
    local data_dir="$(dirname "$path")"
    local size
    size="$(stat --printf='%s' "$path" 2>/dev/null || stat -f '%z' "$path")"
    local chunks
    chunks="$(find "$data_dir" -name "${file_name}.[0-9]*" | sort)"

    echo "$size"
    for chunk in $chunks; do
        echo "$(basename "$chunk")"
    done
}

create_manifest "$CORE_PATH" > "$CORE_PATH.manifest"
create_manifest "$TRACKS_PATH" > "$TRACKS_PATH.manifest"

# Remove the unsplit originals (chunks replace them)
rm -f "$CORE_PATH" "$TRACKS_PATH"

CORE_SIZE=$(head -1 "$CORE_PATH.manifest")
TRACKS_SIZE=$(head -1 "$TRACKS_PATH.manifest")
echo "  -> Core:   $(echo "$CORE_SIZE" | awk '{printf "%.1f MiB", $1/1048576}') ($(wc -l < "$CORE_PATH.manifest") chunks)"
echo "  -> Tracks: $(echo "$TRACKS_SIZE" | awk '{printf "%.1f MiB", $1/1048576}') ($(wc -l < "$TRACKS_PATH.manifest") chunks)"
echo "  -> Done"

# Clean up
rm -rf "$WORK_DIR"
