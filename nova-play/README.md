# nova-play

**Nova Play** ([play.nova.bg](https://play.nova.bg/), Nova's Bulgarian streaming service) as a
launcher tile. Tapping it opens the site in its own app window on the front screen, the way
CoilShift's YouTube tile does. Package: `io.github.ivan-prodanov.nova-play`.

Not a `libQtCarGUI` byte patch. It is a web-app tile installed through the CoilShift car API.

## How it works

- `hooks/apply.sh` renders `tile/` (`config`, `webapp.json`, `webappLocData_en.json`,
  `icon_nova-play.png`) with the tile's ID in place of `@ID@`. It then calls
  `PUT /v1/tiles/nova-play`. This is the same route CoilShift's own Streaming apps package
  (`dev.coilshift.theater-webapps`) uses for its YouTube tile.
  - The manifest's own `tile` field can't be used: it only takes a local folder or a
    package web port, not an outside website.
- The daemon stages the definition at
  `/usr/tesla/UI/assets/web-apps/io-github-ivan-prodanov-nova-play.nova-play/` and refreshes the
  launcher.
  - If the launcher can't be refreshed live, the tile appears after a UI restart, which waits
    for Park.
  - Uninstalling removes the tile through the daemon's ledger, so the package has no remove hook.
- The window is `WebApp.io-github-ivan-prodanov-nova-play.nova-play`.
  - The car's sandbox (`/etc/sandbox/sandbox.bash`) starts a web app only for a window named
    `^WebApp\.[a-z\-]+\.[a-z\-]+$`, so the package and tile IDs must never contain a digit.
- It runs in the `chromium` service under the `chromium-entertainment` profile and network
  namespace, with the Tesla Chromium (Chrome 148) and its user agent prefix `TESLA_`.
  - The site only checks the user agent for phones and smart TVs. It served identical pages
    with and without the prefix.

## What you get (2026.38.6, read from the firmware, not yet seen on the car)

| | Behaviour |
|---|---|
| Park | Full video, and the window can be maximized. |
| Drive, Neutral | The window stays open, not maximized. **Video becomes audio only**, with Tesla's banner "Video limited to audio only. Park to resume watching." The sound keeps playing. |
| Window closed | The sound keeps playing from the media card (`allowBackgroundAudioWhenDismissed`). |
| Reverse, Valet | The window closes, as for every web app. |

**One difference from CoilShift's YouTube tile, made on purpose:** its `config` sets
`CHROMIUM_CONFIG_FORCE_DISABLE_VIDEO_BLOCKING="true"`. That makes Chromium ignore QtCar's
`VideoEnabled=false`, so YouTube's picture keeps playing while driving. This tile leaves it out,
so Tesla's own rule applies: video while parked, sound only while driving. `test/run.sh` checks
the flag stays out.

Two other changes from the YouTube template:
- `audioLatencyMs` is dropped. On 38.6 a flat number is not parsed (QtCar logs an ERROR and
  uses 1 ms), and no web-app code reads it.
- The loading background is Nova Play's own `#151824`.

## Limits

- **URL fence.** `allowedUrls` lists `nova.bg` and `fite.tv` (Nova Play's backend).
  - QtCar checks only the page's own address (Chromium's `ActiveURL`), after the page has
    loaded. Images, video segments (`*.cdn.bg`), DRM licences (`*.ezdrm.com`), ads and the
    sign-in reCAPTCHA are not affected.
  - A top-level jump to any other site closes the tile and opens that address in the Browser.
    That includes the footer links, an ad click, and the ePay/Stripe/bank pages of a purchase.
    The Browser doesn't share the tile's sign-in.
  - **Buy a subscription or rental on your phone or computer.** The same account then works in
    the tile.
- **Connection.**
  - **Wi-Fi:** Tesla's connection gates are open.
    - The tile's network namespace looks names up through Google DNS (`8.8.8.8`) directly,
      not through the car's resolver as Tesla's Browser does. A Wi-Fi network that drops DNS
      to outside servers (some offices and hotels) stops the tile, while the Browser still works.
    - This holds for every CoilShift streaming tile.
  - **LTE:** two of Tesla's gates apply.
    - Browsing needs Premium Connectivity, the same as for the YouTube tile.
    - Video needs Tesla's cellular-video feature (`FEATURE_cellVideoEnabled`), as Tesla's own
      video apps do. Without it the tile is audio-only on LTE even in Park. **Unlike** the
      YouTube tile, whose video-blocking override also skips this gate.
- **Country.** Nova Play restricts some content to Bulgaria by IP address. Tesla's SIM may not
  appear to be in Bulgaria.
  - If something plays on Wi-Fi but refuses on LTE while the LTE gates above are open, that can
    be the reason.
- **DRM.** Free videos (news, catch-up) have no DRM. Paid titles use Widevine (licences from
  EZDRM).
  - 38.6's Chromium ships the software Widevine CDM 4.10.3050.0, the one Netflix accepts.
  - Paid playback is not tested yet. HD may be capped, as on any desktop Linux Chrome.
- **Sign-in** is per Tesla driver profile. It is kept in
  `/opt/games/var/WebApp.io-github-ivan-prodanov-nova-play.nova-play/` and stays there after
  uninstalling.
- **Updates.** Bump the version whenever the archive changes (see the root README).
  - Only a change under `tile/` costs a UI restart, which CoilShift does once the car is in Park.
  - A hook or manifest change does not.

The icon is play.nova.bg's own site icon (`favicon-512x512.png`), drawn on CoilShift's tile
shape: 160x160, a `#101114` rounded square from 18 to 142 with radius 31, like its YouTube and
Netflix tiles.

## Test

```bash
nova-play/test/run.sh
```

The car API's `PUT /v1/tiles` only checks that `def/` exists, so a broken definition would
still install and never open. The test runs `hooks/apply.sh` against a fake car API, twice. It
checks:
- the call;
- that the window name passes the sandbox rule;
- the tile ID in `config`, `webapp.json` and the locale file;
- that the icon is there;
- that the video-blocking flag stays out;
- that the URL fence keeps `play.nova.bg` and `*.fite.tv` pages in the tile and sends look-alike
  hosts out.

`tools/build.sh` adds `csdk lint --strict` and `csdk test` (`apply,apply` and `apply,remove`).

## Status

🧪 Built and offline-tested (2026-12-04). Not yet published or installed on the car.

First check on the car:
- the tile shows in the launcher and opens play.nova.bg;
- a free news video plays in Park;
- the sound keeps playing when you close the window.
