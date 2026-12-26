# Browser transcript extraction (IP-block fallback)

Use when youtube-transcript-api AND yt-dlp both return 403 / "Sign in to confirm you're not a bot" from the server IP. The transcript is still fetched through the browser tool (browser_exec); this route also yields metadata yt-dlp can't get (title, duration, publish date, channel, description). Works for ended live streams and regular videos with manual or ASR subs.

## Steps

1. **Open the video.** `new_tab("https://www.youtube.com/watch?v=<ID>")` (live URLs redirect fine). If the tab lands on consent.youtube.com (page title "Before you continue to YouTube"), click the button whose innerText matches /Reject all|Accept all/ and wait for the redirect — same-origin fetches throw "Failed to fetch" while on the consent origin.
   - **Login-wall guard:** if `document.body.innerText` contains "Sign in to confirm you're not a bot" / "Войдите в аккаунт, чтобы подтвердить, что вы не бот", the player never loads and the Transcript button never renders — stop at once instead of polling for it. This block hits from server IPs AND from residential IPs (headless or headed) without a signed-in session; IPv6 and other player clients are blocked too.
   - **The only fix is a signed-in Chrome profile**, and copied profiles do not work: Chrome App-Bound Encryption binds the cookie key to the original user-data-dir path, so a copy returns 0 cookies (fresh anonymous ones only), and `--remote-debugging-port` is ignored on the default data dir. Route: operate the user's real logged-in Chrome, or ask the user to open the video → «…ещё» → «Показать транскрипт» and paste it. Do not loop over third-party transcript sites (youtubetotranscript/downsub — Cloudflare wall even in browser; tactiq needs App Check; kome Vercel checkpoint; savesubs BLOCKED; notegpt login) — they burn time and produce nothing.
2. **Metadata + caption tracks.** In page context fetch the watch URL and regex out the player response:
   ```js
   const t = await (await fetch('https://www.youtube.com/watch?v=<ID>', {credentials:'include'})).text();
   const m = t.match(/ytInitialPlayerResponse\s*=\s*(\{.+?\})\s*;<\/script>/s);
   ```
   From parsed JSON: `videoDetails` (title, lengthSeconds, author, shortDescription), `microformat.playerMicroformatRenderer.publishDate` (air date — take it, don't guess), `captions.playerCaptionsTracklistRenderer.captionTracks[]` → languageCode / kind / baseUrl.
3. **Do NOT rely on baseUrl.** Fetching a caption track's baseUrl (plain or `&fmt=json3`) returns HTTP 200 with an EMPTY body from blocked IPs. Skip straight to the UI panel.
4. **Open the Transcript panel.** Click a `button`/`[role=button]` whose ariaLabel/innerText matches /^(transcript|транскрипт|show transcript)/i (several candidates; panel = `ytd-engagement-panel-section-list-renderer[target-id="engagement-panel-searchable-transcript"]`, its visibility attr flips from HIDDEN). Content loads lazily — poll every ~2 s. A screenshot confirms rows are rendering before scraping.
5. **Scrape segments.** Current UI renders `transcript-segment-view-model` custom elements; the classic `ytd-transcript-segment-renderer` selector returns 0 — never conclude "no transcript" from it. The whole transcript loads without scrolling (~540 elements for 70 min). Collect `innerText` of each.
6. **Parse to [MM:SS] lines.** Each element's innerText = `TIMESTAMP <english a11y duration phrase> <text>`, e.g. `0:10 10 seconds Всё, я себя вижу...` or `1:10:00 1 hour, 10 minutes вебинаре`. Strip the English duration phrase right after the timestamp: regex `^(?:\d+\s*(?:hours?|minutes?|seconds?),?\s*)+` (the phrase stays English even on RU pages; Russian text follows it). Drop consecutive duplicate texts.

Verify: first and last timestamps bracket the video's lengthSeconds; element count matches the expected ~8 s/segment density.
