# self-driving-app

Shows Tesla's **Self-Driving** app in the app launcher on cars outside the US, Canada, Mexico and
Puerto Rico. The app is a local web app (`/usr/tesla/UI/assets/web-apps/tesla.fsd`, new in
2026.38.6) with FSD (Supervised) lessons, the tutorial video, the FSD quiz, usage stats and
Tesla's FSD subscription offer. It shows information only; nothing about driving changes.

> **Status: ✅ verified on the car 2026-12-01 (1.0.0 on 2026.38.6).** With the flag set back to
> false, the launcher hid the app. After installing 1.0.0 and CoilShift's UI restart,
> `GUI_fsdAppAllowed` was true, the app was in the launcher and opened, the running UI mapped
> the patched bytes at `0x39374ef`, and the bottom bar was unchanged. Durable form only: CoilShift package
> `io.github.ivan-prodanov.self-driving-app` (byte rules, role `browser-ui`, `live: restart`).
> 2026.8.6 has no Self-Driving app, so the rule set refuses there.

## Why it is hidden

The launcher shows the app when `GUI_fsdAppAllowed` is true (`webapp.json`:
`appIconIsVisibleExpression` / `appIsAllowedExpression`). Its only writer is
`FsdAppManager::allowFsdAppDependencyChanged` (libQtCarGUI), which copies
`VehicleUtils::hasFsdApp()`:

- car type Model 3 or Model Y, **and**
- `VAPI_driverAssist` = TeslaAP4 (HW4), **and**
- `VAPI_countryCode` in US, CA, MX, PR (`isCarGatewayCountryCodeFsdApproved`, a list compiled
  into the binary, not a server flag).

The override keys `vapi/force_has_fsd_app` / `vapi/force_does_not_have_fsd_app` are env-0
settings, which a production car never reads. The function runs at UI start and again on a
profile switch, a car-type change or an Autopilot override-state change, so a hand-set flag is
lost at the next one of those.

## The patch (one site, 7 bytes)

In `FsdAppManager::allowFsdAppDependencyChanged` (2026.38.6: file offset `0x39374ef`):

| Bytes | Stock | Patched | Effect |
|---|---|---|---|
| 5 | `call hasFsdApp` (`e8 cc57b9fe`) | `mov eax,1` (`b8 01000000`) | `GUI_fsdAppAllowed` is written **true** every time |
| 2 | `jne +0x30` (`75 30`) | `nop` (`66 90`) | skips Tesla's one-time pin of the app to the bottom bar, so the owner's bar stays as it is |

`hasFsdApp` itself is **not** patched. Its other callers stay stock: the FSD trial hint card
(`FsdTrialHintCard::shouldShow`), the default card set (`PrimaryCardContainer::setupDefaultCards`),
Settings breadcrumbs and `fsdQuizRequired`. QtCarServer is not touched either, so the
`fsd_app_supported` value the car reports in its vehicle state stays as it was.

The call goes through a `.plt.got` stub (`jmp *GOT`), which csdk's `{rel:plt:}` token does not
cover, so its rel32 is a wildcard. The match is pinned by the function scope, the
`GUI_fsdAppAllowed` GOT slot, the `setValue` PLT call and the exact instructions around them.

`live: restart`: the result is stored in a DataValue at UI start, so the UI is restarted once.

## Notes

- **Network:** unchanged. The app page runs in the no-internet sandbox. The car's own upgrade
  check for the app (`/vehicles/<VIN>/payment_url`, `source: selfdrivingapp`) runs at every UI
  start on every car with driver-assist features, with or without this package.
- **Purchase:** the app can only request a subscription. Outside North America Tesla's server
  will probably offer nothing.
- **Quiz:** passing it stores the quiz version in the driver profile. On these builds the quiz is
  mandatory only in DCAS (EU FSD) mode together with the app gate, which stays stock.
