# bulgarian-tv

**Bulgarian TV**: Bulgaria's free national TV channels, live, in a launcher tile that works like
a TV. Package: `io.github.ivan-prodanov.bulgarian-tv`.

- It opens straight into the last channel you watched, already playing. The first time, that's
  BNT 1.
- Swipe up or down to change channel, like the buttons on a remote. A banner shows the number,
  the name and, for BNT, what's on now.
- Tap the picture for the row of channels; tap one to jump to it.
- The picture keeps playing while driving, as CoilShift's YouTube tile does. Closing the window
  turns it off, like a TV.
- A dead spot or a tunnel doesn't end it: the player rides out about 30 s of dropout on its
  buffer and retries, and a channel that does stop tries again by itself behind its card.

| # | Channel | Source (the broadcaster's own free stream) |
|---|---|---|
| 1 | БНТ 1 | tv.bnt.bg, relayed (see below) |
| 2 | bTV | btvplus.bg's live chain (bTV's ads are stitched into the stream) |
| 3 | NOVA | Nova Play's live page (play.nova.bg), nova.bg's player as fallback |
| 4 | БНТ 2 | tv.bnt.bg/bnt2, relayed |
| 5 | БНТ 3 | tv.bnt.bg/bnt3, relayed |
| 6 | Bulgaria ON AIR | bgonair.bg/tvonline |
| 7 | NOVA NEWS | Nova Play's live page, nova.bg's player as fallback |
| 8 | Euronews България | euronews.bg/euronews-na-zhivo |
| 9 | БНТ 4 | tv.bnt.bg/bnt4 |

These are the channels on Bulgaria's free national antenna network (BNT 1-3, bTV, NOVA,
Bulgaria ON AIR), the two free in Sofia only (NOVA NEWS, Euronews Bulgaria) and BNT 4, which is
free by satellite. Every one streams free on its own website: no sign-in, no DRM, plain HLS.

## How it works

Not a byte patch. Three pieces, all through the CoilShift car API:

- **The service** (`bin/tv`) serves the TV page and a small API on the package's web port. The
  daemon allocates that port in the `chromium-entertainment` network namespace, where the tile's
  Chromium runs, and starts the service inside that namespace.
  - A `socat` in that namespace listens on `127.0.0.1:<port>` and hands each connection to a
    Unix socket.
  - A second `socat` in the car's main namespace (PID 1's) runs one `bin/handler` per connection.
  - Each `socat` enters its namespace by path, so the service works wherever it's started.
  - The handler fetches from the main namespace because the tile's namespace has no working DNS
    for anything but Chromium (on the car, curl gets nowhere inside it). Both namespaces leave the
    car through the same uplink and NAT, so the public IP is the same. Checked on the car
    2026-12-05: both showed the same address on LTE.
- **The namespace bind.** The daemon starts the service with
  `nsenter --net=/run/netns/chromium-entertainment`. Tesla keeps its namespaces in
  `/var/run/netns`, and on this firmware `/var/run` is a folder of its own, not a link to `/run`.
  - So that path doesn't exist, the service can't start, and the tile says "127.0.0.1 refused to
    connect". That's what 1.0.0 did on the car.
  - The apply hook asks the car API to bind Tesla's namespace file at the daemon's path
    (`PUT /v1/binds/netns-chromium-entertainment`), as CoilShift's own claude extension does. The
    ledger takes the bind out on removal, and the hook makes it again every boot.
  - If the namespace isn't there yet, the hook waits up to 40 s for Tesla's browser to create it.
    On the car it appeared within seconds of boot.
- **The handler** (`bin/handler`, bash + curl + jq) answers:
  - `/` and `web/`'s files;
  - `/api/channels`;
  - `/api/stream?ch=<id>`: a fresh stream link, `{"error":"geo"}` or `{"error":"unavailable"}`,
    within 24 s (the upstream calls of one answer share that budget);
  - `/api/now?ch=<id>`: what's on, published by BNT only;
  - `/hls/…`: the relay.

  It answers only `GET`, and only for `Host: 127.0.0.1:<port>` or `localhost:<port>`.
- **The tile** comes from `hooks/apply.sh`, which renders `tile/` with the tile ID and the port
  and calls `PUT /v1/tiles/tv`.
  - The manifest's own `tile` field would be simpler. But it can't set
    `CHROMIUM_CONFIG_FORCE_DISABLE_VIDEO_BLOCKING`, which keeps the picture in Drive.
  - The window is `WebApp.io-github-ivan-prodanov-bulgarian-tv.tv`.
  - The URL fence is that one origin; the streams are subresources, which aren't fenced.

**Why a helper fetches the links.** Every link except Nova Play's carries the client's public IP
in its token, so the car itself has to fetch it.
- BNT's and Nova's players (`i.cdn.bg/live/<id>`) give a link only to a request with their own
  site as the Referer, and a page can't set a Referer.
- bTV's chain needs three calls: a token, a Google DAI stream, then a Video Stitcher session.

**The relay.** BNT 1-3's CDN wants BNT's Referer on every playlist and segment too. Without it,
it answers HTTP 200 with a stand-in slate (`/nbg/ad/`), so a player would show the wrong
picture without any error.
- So for those three, `/api/stream` returns a same-origin `/hls/bnt/<edge>/…` link, and the
  handler fetches each playlist and segment with BNT's Referer.
- Segments pass through as they arrive, with the upstream Content-Length. The player sees the
  real speed, a segment cut off upstream fails in the browser and is fetched again, and a
  channel change stops the download.
- Only `*-ts.cdn.bg` edges are relayed, and no redirect is followed.
- An upstream error, a cut-off playlist or the slate becomes a 502, so the player retries and
  then fetches a fresh link.
- BNT 4, Bulgaria ON AIR, Euronews, NOVA and bTV play directly from their CDNs.

**The page** (`web/`) plays the link with hls.js (vendored, `web/LICENSE-hls.js.txt`).

## Limits

- **Country.** BNT 1-3 are limited to Bulgarian IP addresses. Checked from the car on Tesla's LTE
  on 2026-12-06: BNT 1-3 said "geo-restricted" and BNT 4 played.
  - Tesla's SIM leaves the internet in Germany, so on LTE those channels show "Only in
    Bulgaria". Use the phone's hotspot (a Bulgarian SIM) or Wi-Fi. The card checks again every
    30 s, so the channel comes up by itself once the car is on it.
  - bTV and NOVA may be limited too; that isn't verified.
- **Hotspots.** A phone hotspot behind carrier NAT can change its public IP between two
  requests. An IP-bound link then fails ("client network mismatch"), and the page fetches a
  fresh link before it gives up.
- **Sites change.** The links come from the broadcasters' own pages. If a broadcaster changes
  its player, that channel shows "isn't playing" until the package is updated. The handler logs
  why to the service log.
- **Ads.** The page doesn't run the broadcasters' web players, so their pre-roll ads don't play.
  bTV's ads are part of its stream and do play. The broadcasters' terms forbid reproducing their
  content; this is personal viewing of their own free streams.
- **LTE data.** About 1-3 Mbit/s per channel. Browsing on LTE needs Premium Connectivity, the same
  as for the YouTube tile.

## Test

```bash
bulgarian-tv/test/run.sh
```

There is no network: a fake curl stands in for the car API and the broadcasters. It checks:
- the apply hook: the port, idempotency, the sandbox window rule, the Drive flag and the URL
  fence;
- every route of the handler: the Host check, static files and their path tricks, each
  channel's way to its link, geo, the relay with its Referer, rewrite, 502s and edge-only rule,
  and what's on.

`tools/build.sh` adds `csdk lint --strict` and `csdk test`.

## Status

📦 Published 2026-12-06 (1.0.0); 1.0.1 fixes the start on the car (the namespace bind above).
Offline-tested; all nine links and the BNT relay were checked live from a Mac in Bulgaria, and
the page in a browser: playing, zapping, the channel row, the geo card clearing by itself, and
a 20 s dropout ridden out. On the car, 1.0.0 installed but its service couldn't start. The hop
from the tile's namespace to the main one was checked by hand there. Touch and autoplay on the
car's screen are untested.
