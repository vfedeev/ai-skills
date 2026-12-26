# Tips for bypassing YouTube 403 Forbidden with yt-dlp

## 1. Keep yt-dlp updated
```bash
pip install -U yt-dlp          # or via uv: uv pip install -U yt-dlp
```

## 2. Use browser cookies
Export cookies once from a logged‑in browser (Chrome example):
```bash
yt-dlp --cookies-from-browser chrome --cookies cookies.txt
```
Then reuse:
```bash
yt-dlp --cookies cookies.txt <URL>
```

## 3. Force a mobile/embedded player client
Web client triggers stricter checks; Android/iOS often work:
```bash
yt-dlp --extractor-args "youtube:player_client=android" <URL>
# alternatives: ios, web, tv_embedded
```

## 4. Throttle requests
Avoid triggering anti‑abuse limits:
```bash
yt-dlp --sleep-interval 5 <URL>
```

## 5. Choose a simple, progressive format
Adaptive formats (DASH/HLS) cause extra requests; a single MP4 is more reliable:
```bash
# Best overall quality
yt-dlp -f "bestvideo+bestaudio/best" <URL>
# Known safe fallback (360p mp4)
yt-dlp -f 18 <URL>
```

## 6. Combined robust command
```bash
yt-dlp \
    --cookies cookies.txt \
    --extractor-args "youtube:player_client=android" \
    --sleep-interval 5 \
    --no-part \
    -f "bestvideo+bestaudio/best" \
    -o "%(title)s.%(ext)s" \
    "<URL>"
```

## 7. If still 403
- Switch client (`ios`, `web`).
- Try via an invidious instance: `yt-dlp "https://yewtu.be/watch?v=VIDEO_ID"`.
- Refresh cookies (export again after login).

## 8. After download: generate subtitles
If you need subtitles and the video lacks them, run a local transcription tool (e.g., Whisper) on the downloaded file.

## 9. Stale yt-dlp → HTTP 400 "Precondition check failed"
An old build (e.g. apt 2024.x) fails on EVERY player client with `HTTP Error 400 / Precondition check failed` — it's an outdated extractor, not IP/cookies/client. Fix without pip: pull the standalone zipapp from GitHub releases and run it with the system python:
```bash
curl -sL -o ~/.local/bin/yt-dlp.pyz https://github.com/yt-dlp/yt-dlp/releases/latest/download/yt-dlp
chmod +x ~/.local/bin/yt-dlp.pyz
/usr/bin/python3 ~/.local/bin/yt-dlp.pyz --version   # must be recent
```
On this server PATH `python3` is the Hermes venv WITHOUT pip, so `pip install -U/--user -U yt-dlp` fails — invoke the zipapp via `/usr/bin/python3` explicitly. (Native asset `yt-dlp_Linux_x86_64` was 404 in the tested release; the generic `yt-dlp` asset is the reliable one.)

## 10. Best-quality audio ("саундтрек") extraction
When the ask is audio-only at maximum quality — never transcode, deliver the original stream:

1. ALWAYS `--no-playlist` on `watch?v=` URLs carrying `list=RD…`/radio params, else the whole radio mix downloads.
2. Inspect: `… -J --no-playlist URL`, keep formats with `vcodec == 'none'`, sort by `abr` desc. YouTube best is usually **251 (Opus 48 kHz, ~130–140 kbps)** > 140 (AAC 128 kbps).
3. Download the single stream: `-f 251 -o name.%(ext)s` — the file is pure audio, so there is no video to delete afterwards.
4. Friendly container via lossless remux: `ffmpeg -i name.webm -c copy name.opus` (packet copy, zero loss). Verify with ffprobe: duration and `48000 Hz` unchanged.
5. **Telegram bot per-file upload limit is 50 MB.** Larger files → split losslessly with stream copy; set `segment_time` ≈ duration/2 so parts are near-equal (a plain half-length split on an odd duration leaves a tiny useless tail chunk):
   `ffmpeg -i full.opus -c copy -f segment -segment_time 2712 name-%02d.opus`
   Send parts as multiple `MEDIA:` lines; keep the merged file on the server.
6. Persistent copies live OUTSIDE the caches (`~/.hermes/cache` and its scratch entries get pruned after 24 h idle) — use `~/Media/` for delivered audio (video downloads still go to `~/work/` per SKILL.md).

## 11. Finding videos by topic/person (user gives no URL)
The zipapp searches YouTube natively — no browser, no API key:
```bash
# 1) Global topical search (titles, durations, channels in one table):
python3 ~/.local/bin/yt-dlp.pyz "ytsearch15:<ЗАПРОС>" --flat-playlist \
  --print "%(id)s | %(duration)s | %(title)s | %(channel)s"
# 2) Resolve the channel handle of a promising hit:
python3 ~/.local/bin/yt-dlp.pyz --no-download --print "%(uploader_id)s" "https://www.youtube.com/watch?v=ID"
# 3) Search WITHIN that channel (URL-encode the query) — finds all same-topic videos to disambiguate:
python3 ~/.local/bin/yt-dlp.pyz "https://www.youtube.com/@handle/search?query=%D1%81%D0%BE%D0%BB%D1%8F%D0%BD%D0%BA%D0%B0" \
  --flat-playlist --print "%(id)s | %(title)s"
```
When several same-topic videos match (e.g. meat vs fish variants), fetch metadata for each candidate (`--print "%(title)s :: %(duration_string)s :: %(upload_date)s"` plus `%(description).1500s`) and pick the canonical one; report alternatives to the user.

Pitfalls:
- **Never leave an empty/invalid field in a `--print` template** (`%()s`, typo'd key): yt-dlp then dumps the ENTIRE info dict as Python-repr JSON — multi-megabyte output that floods the context window. Validate every field name; truncate long ones with a precision spec: `%(description).1500s`.
- Descriptions rarely carry the full content payload (e.g. recipe ingredient lists) — they link the author's own site. Cross-search `site:<author-domain> <topic>` and extract the written version there.
- If `fetch_transcript.py` fails with "YouTube is blocking requests from your IP" (routine on datacenter IPs), the zipapp still works from the SAME IP for both search and subs: `--skip-download --write-auto-subs --write-subs --sub-langs "ru,ru-orig" --sub-format json3 -o video URL` — go there before considering Groq STT.
- **Flat-playlist titles come back auto-translated**: `ytsearchN:` and channel `/videos` / `/shorts` dumps return English-translated titles even with an `Accept-Language: ru` header, so grepping the dump for native-language (e.g. Cyrillic) keywords silently misses hits. Grep dumps in BOTH languages (or for English cognates), and confirm a candidate's real title with a per-video NON-flat `--print "%(title)s"` — with the Accept-Language header that returns the original-language title.
- **"Sign in to confirm you're not a bot" on subs/metadata fetch** (distinct from the IP-block message above): cycle `--extractor-args "youtube:player_client=android"` (then `ios`, `tv_embedded`, `mweb`) — `--write-auto-subs` often goes through on one of them without cookies. If every client bot-walls, don't loop and don't record a data gap — subtitles usually still exist: switch to the browser transcript panel (`references/browser-transcript.md`); its caption baseUrl fetch comes back empty from blocked IPs, so scrape the open Transcript panel instead.

## 12. Bot-wall на всех клиентах: cookies + свежий zipapp (рабочая связка)

Датацентровый IP ловит `LOGIN_REQUIRED` / «Sign in to confirm you're not a bot» на всех `player_client` (web/web_safari/mweb/tv/ios/android_vr/visionos/web_creator/web_music/tv_simply — проверено). Порядок:

1. **Скачать свежий zipapp.** Старый zipapp (2026.08.19) с cookies уже проходит бот-стену, но падает на n-challenge: `Error solving n challenge request using "node" provider ... TypeError: a.addOnDisposeCallback is not a function` (то же в bun) → `ERROR: The page needs to be reloaded.` Лечится обновлением yt-dlp, не вознёй с рантаймом:
   ```bash
   curl -sL -o /tmp/yt-dlp-latest.pyz https://github.com/yt-dlp/yt-dlp/releases/latest/download/yt-dlp
   python3 /tmp/yt-dlp-latest.pyz --version
   ```
   Запуск: `--js-runtimes node --remote-components ejs:github` (node v22 на сервере есть; deno не установлен).
2. **cookies залогиненного youtube.com** (пользователь экспортирует расширением Get cookies.txt LOCALLY с Android-браузера с расширениями типа Kiwi/Lemur — кидает файл в чат). С ними:
   ```bash
   cp ~/.hermes/cookies_youtube.txt ck_use.txt
   python3 /tmp/yt-dlp-latest.pyz --js-runtimes node --remote-components ejs:github \
     --cookies ck_use.txt --list-subs "URL"
   python3 /tmp/yt-dlp-latest.pyz --js-runtimes node --remote-components ejs:github \
     --cookies ck_use.txt --skip-download --write-auto-subs --sub-langs "ru-orig,ru" \
     --sub-format json3 -o "sub" "URL"
   ```
   В `--list-subs` авто-субтитры идут отдельной секцией «Available automatic captions» — список в конце «Available subtitles» может содержать только `live_chat`, это НЕ значит, что субтитров нет.
3. **Cookies из чата приходят через ПРОБЕЛЫ, а Netscape требует TAB.** Признак нераспарсенного файла: `WARNING: skipping cookie file entry due to invalid length 1` и всё та же бот-стена. Конвертация (7 полей, префикс `#HttpOnly_` остаётся у домена):
   ```python
   raw = open('cookies_raw.txt', encoding='utf-8').read().splitlines()
   out = ['# Netscape HTTP Cookie File']
   for s in raw:
       h = ''
       if s.startswith('#HttpOnly_'):
           h = '#HttpOnly_'; s = s[len('#HttpOnly_'):]
       p = s.split()
       assert len(p) == 7, p
       out.append(h + '\t'.join(p))
   open('/home/vvv/.hermes/cookies_youtube.txt', 'w', encoding='utf-8').write('\n'.join(out) + '\n')
   ```
   Оригинал — `~/.hermes/cookies_youtube.txt`: **лежит на сервере постоянно** (23 cookies, табы, chmod 600; пользователь разрешил хранить). При бот-стене сначала пробовать с его копией; новые просить только если протухли.
4. **yt-dlp ПЕРЕЗАПИСЫВАЕТ файл, переданный в `--cookies`, при выходе** — даже если не смог его распарсить (затрёт оригинал пустым/своим). Никогда не давать `--cookies` на оригинал: каждый запуск — `cp <оригинал> ck_use.txt` и `--cookies ck_use.txt`.
5. **PO-token провайдер (bgutil-ytdlp-pot-provider, Docker+плагин) не помогает** на таком блоке: `LOGIN_REQUIRED` приходит до генерации токена; не ставить и не тратить на него время.
6. Прочие провайдеры/зеркала на этом IP мертвы: Invidious/Piped отдают 403/410/502, сторонние транскрипт-сервисы — Cloudflare или логин; `r.jina.ai` отдаёт страницу watch (название, описание, главы), но не субтитры; `youtubetranscript.com` отвечает «Transcript unavailable».