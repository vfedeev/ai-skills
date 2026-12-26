#!/bin/bash
# Groq Whisper transcription pipeline
# Downloads audio, splits into chunks, transcribes via Groq API, merges result
#
# Usage:
#   bash groq_transcribe.sh <youtube_url> [output_file] [language] [max_chunk_seconds]
#
# Examples:
#   bash groq_transcribe.sh "https://youtube.com/watch?v=XXX"
#   bash groq_transcribe.sh "https://youtube.com/watch?v=XXX" ~/work/ef/transcript.txt ru 1200
#
# Output: [MM:SS] text per line written to OUTPUT (never printed to stdout).
# Side output: `status` file next to OUTPUT — RUNNING | DONE | FAIL_AUDIO | FAIL_TRANSCRIBE_<n>.
# Requires: yt-dlp (>=2026 for post_live; see SKILL.md stub pitfall), ffmpeg, curl,
#           GROQ_API_KEY in ~/.hermes/.env. deno (optional) enables ended-live streams.
# Set YTD to override the binary, e.g. YTD="python3 ~/.local/bin/yt-dlp.pyz"

set -uo pipefail

URL="${1:?Usage: groq_transcribe.sh <youtube_url> [output_file] [language] [max_chunk_sec]}"
OUTPUT="${2:-/tmp/groq_transcript.txt}"
LANGUAGE="${3:-ru}"
CHUNK_SEC="${4:-1200}"  # 20 min (Groq ~25MB cap; mp3 q5 keeps chunks ~10MB)
YTD="${YTD:-yt-dlp}"
OUTDIR=$(dirname "$OUTPUT")
mkdir -p "$OUTDIR"
STATUS="$OUTDIR/status"
echo "RUNNING" > "$STATUS"

WORKDIR=$(mktemp -d "${TMPDIR:-/tmp}/groq_yt.XXXXXX")
trap 'rm -rf "$WORKDIR"' EXIT

bearer=$(grep -m1 GROQ_API_KEY ~/.hermes/.env | head -1 | cut -d= -f2- | cut -d'#' -f1 | tr -d ' "')
if [ -z "$bearer" ]; then
    echo "ERROR: GROQ_API_KEY not found in ~/.hermes/.env" >&2
    echo "FAIL_KEY" > "$STATUS"; exit 1
fi

# --- Download audio ---
# ended-live (post_live) streams fail on android/web/ios clients; they need a JS
# runtime instead. Prefer deno if present, else fall back to the android client.
DENO=$(command -v deno || ls /home/*/.deno/bin/deno 2>/dev/null | head -1 || true)
echo "[1/4] Downloading audio..." >&2
if [ -n "$DENO" ]; then
    $YTD --js-runtimes "deno:$DENO" -f "140/bestaudio[ext=m4a]/bestaudio" \
        --extract-audio --audio-format mp3 --audio-quality 5 \
        --no-progress --quiet -o "$WORKDIR/audio.%(ext)s" "$URL" 2>/dev/null
fi
if ! ls "$WORKDIR"/audio.* >/dev/null 2>&1; then
    $YTD --extractor-args "youtube:player_client=android" \
        -f "bestaudio[ext=m4a]/bestaudio" \
        --extract-audio --audio-format mp3 --audio-quality 5 \
        --no-progress --quiet -o "$WORKDIR/audio.%(ext)s" "$URL" 2>/dev/null
fi
AUDIO=$(ls "$WORKDIR"/audio.* 2>/dev/null | head -1)
if [ -z "$AUDIO" ]; then
    echo "ERROR: Download failed" >&2
    echo "FAIL_AUDIO" > "$STATUS"; exit 1
fi

DURATION=$(ffprobe -v error -show_entries format=duration -of default=noprint_wrappers=1:nokey=1 "$AUDIO" 2>/dev/null)
DUR=${DURATION%.*}
echo "   Duration: $(printf '%02d:%02d:%02d' $((DUR/3600)) $((DUR%3600/60)) $((DUR%60)))" >&2

# --- Split into chunks ---
echo "[2/4] Splitting into chunks (${CHUNK_SEC}s each)..." >&2
CHUNKS=0
OFFSET=0
while [ $OFFSET -lt $DUR ]; do
    ffmpeg -y -ss "$OFFSET" -t "$CHUNK_SEC" -i "$AUDIO" -c copy "$WORKDIR/chunk_${CHUNKS}.mp3" 2>/dev/null
    OFFSET=$((OFFSET + CHUNK_SEC)); CHUNKS=$((CHUNKS + 1))
done
rm -f "$AUDIO"
echo "   $CHUNKS chunks created" >&2

# --- Transcribe each chunk (retry per chunk: one transient failure must not
#     silently punch a hole in the final transcript) ---
echo "[3/4] Transcribing via Groq Whisper..." >&2
> "$WORKDIR/all_segments.jsonl"
FAILED=0
for i in $(seq 0 $((CHUNKS - 1))); do
    CHUNK_FILE="$WORKDIR/chunk_${i}.mp3"
    OFFSET_SEC=$((i * CHUNK_SEC))
    OK=0
    for attempt in 1 2 3; do
        RESPONSE=$(curl -s --max-time 600 -X POST "https://api.groq.com/openai/v1/audio/transcriptions" \
            -H "Authorization: Bearer $bearer" \
            -F "file=@$CHUNK_FILE" \
            -F "model=whisper-large-v3-turbo" \
            -F "language=$LANGUAGE" \
            -F "response_format=verbose_json")
        nseg=$(echo "$RESPONSE" | python3 -c "import json,sys; d=json.load(sys.stdin); print(len(d.get('segments') or []))" 2>/dev/null || echo 0)
        if [ "${nseg:-0}" -gt 0 ]; then
            echo "$RESPONSE" | python3 -c "
import json, sys
data = json.load(sys.stdin)
offset = $OFFSET_SEC
for seg in data.get('segments', []):
    seg['start'] += offset
    seg['end'] += offset
    print(json.dumps(seg, ensure_ascii=False))
" >> "$WORKDIR/all_segments.jsonl"
            OK=1
            echo "   chunk $i/$CHUNKS ok ($nseg segs)" >&2
            break
        fi
        echo "   chunk $i attempt $attempt failed: $(echo "$RESPONSE" | head -c 200)" >&2
        sleep 30
    done
    [ $OK -eq 0 ] && FAILED=$((FAILED + 1))
    rm -f "$CHUNK_FILE"
    sleep 2
done

# --- Merge and format ---
echo "[4/4] Merging transcript..." >&2
python3 - "$WORKDIR/all_segments.jsonl" "$OUTPUT" <<'PYEOF'
import json, sys
segs = []
with open(sys.argv[1]) as f:
    for line in f:
        line = line.strip()
        if line: segs.append(json.loads(line))
segs.sort(key=lambda s: s['start'])
with open(sys.argv[2], 'w') as out:
    for s in segs:
        t = s['text'].strip()
        if t:
            out.write(f"[{int(s['start']//60):02d}:{int(s['start']%60):02d}] {t}\n")
print("lines:", len(segs))
PYEOF

LINES=$(wc -l < "$OUTPUT"); CHARS=$(wc -c < "$OUTPUT")
echo "   Done: $LINES lines, $CHARS chars -> $OUTPUT" >&2
if [ "$FAILED" -gt 0 ]; then
    echo "FAIL_TRANSCRIBE_${FAILED}_of_${CHUNKS}" > "$STATUS"
    exit 2
fi
echo "DONE" > "$STATUS"
