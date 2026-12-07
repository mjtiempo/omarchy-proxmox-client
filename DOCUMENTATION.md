# Proxmox Client — Documentation

**Date:** 2026-09-03 · **Version:** 0.4.1 · **Plugin ID:** `io.github.mjtiempo.proxmox-client`

---

## 1. Current state

| Item | Status |
|------|--------|
| Location (live) | `~/.config/omarchy/plugins/io.github.mjtiempo.proxmox-client/` |
| Source (publish-ready) | `~/Documents/pidev/proxmox-client/` |
| State | **Installed, enabled, working** — bar shows a `PVE` button; click opens the panel |
| Kinds | `bar-widget` (panel is internal, same pattern as the built-in clock) |
| Validated | `omarchy plugin validate` ✅ · `qmllint -I $OMARCHY_PATH/shell` ✅ (exit 0, all files) |
| Verified live | Auth-gate ✅ (login form with no creds) · VM list ✅ (27 VMs, active-first) · SPICE → `remote-viewer` ✅ (earlier v0.2.x; same code path in v0.3.0) · Start/Stop ✅ (POST verified against live server) |
| Not yet verified | API-token auth end-to-end in the UI (token header verified against live API by curl) · marketplace submission |
| Known env quirk | Cluster advertises spice proxy `pve.cluster.example:3128`, which does **not** resolve from this machine — compensated via the SPICE proxy host override (`pve.example.com`) |

### 0.4.1 — SPICE cleanup race fix

- The `.vv` file was removed by the plugin 2 s after launch, racing
  remote-viewer's startup read (slow GTK/DBus init under load → "Unable to
  connect to the graphic server"). The viewer already deletes the `.vv`
  itself (`delete-this-file=1`); the plugin no longer deletes anything.
  Stale private dirs are swept on the next launch (`find -mmin +60`).

### 0.4.0 — security hardening (maintainer review feedback)

- **Verified TLS by default**: `curl -k` removed from the default path.
  New **CA certificate path** field pins a PEM (e.g. the cluster CA) via
  `--cacert`; system-trusted certs (and system CA stores) verify out of the
  box. Plain `http://` and unverified TLS require the explicit **Insecure**
  toggle, which shows a persistent warning. `curl -q` ignores any user
  curlrc.
- **Secrets off the command line**: tokens, cookies, CSRF values, and form
  bodies are written to a 0600 curl `--config` file inside a `mktemp -d`
  private dir, handed over via the process **environment** (never argv);
  the config is removed after every request. The `.vv` payload travels the
  same way (no base64 secrets in argv).
- **Atomic private config writes**: `umask 077` + `mktemp` + `mv` replaces
  the write-then-chmod pattern.
- **Bounds**: `--max-filesize` (8 MiB), a 4 MB response guard, 500-row
  cap, and truncated/whitespace-flattened remote strings (`safeText`).
- **SPICE `.vv` hardening**: real newlines inside server values are
  flattened to the literal `\n` form (blocks KeyFile directive injection);
  proxy host overrides accept only plain hostnames; the `.vv` is written
  to a 0700 `mktemp -d` runtime dir (no /tmp predictability) and cleaned
  up.
- **Plain-text rendering** (`textFormat: Text.PlainText`) on every control
  that renders remote data.

### 0.3.6 — SPICE button only on display-capable VMs

- SPICE is only usable when the VM's display is **SPICE (qxl / virtio)**.
  The cluster listing does not carry the display, so once per refresh the
  plugin fetches `config` of each **running QEMU VM** and marks capable
  ones; the SPICE button is hidden otherwise (terminal-only VMs, LXC, VNC
  displays). The API's "no spice port" error remains the backstop.
- Verified against the live cluster: of 5 running QEMU VMs only
  VM-Ubuntu-Testrail (101, `vga=virtio`) shows the button; 1001/1003/1004/
  103 (no `vga` key → VNC default) show Stop only.

### 0.3.5 — optimistic pill, no polling (per user feedback)

- **Removed the 2s poll loop entirely** (also the `afterRefresh` hook,
  deadline, and completion detection). Refresh happens only at refresh
  events: panel open (bar click), every 30 s while open, or manual refresh
  (title/header click) — plus the initial connect.
- **Optimistic labels**: clicking Start/Stop flips the row's status pill to
  amber `Starting`/`Stopping` immediately and **keeps it** until the next
  refresh event replaces it with the API's real status. The transient
  4th-column label stays removed.
- Verified live on apache-guacamole (206): pill persisted ~16 s through a
  slow LXC stop with no revert, then updated to `Stopped` at the 30 s
  refresh; start restored it to running.

### 0.3.4 — status pill carries the operation state

- The **status pill (3rd column)** now shows `Starting` / `Stopping` (amber)
  while a start/stop operation is in flight for that VM, then settles to
  `Running` / `Stopped`. The transient 4th-column label was removed.
- `statusLabel` renders the API's own `starting` / `stopping` states
  capitalized (LXC containers report these during slow transitions).
- Timeout path logs to `qs log` as well as the footer.

### 0.3.3 — interactivity (start/stop states, auto-refresh)

- **Row operation states**: Start/Stop show a `Starting…` / `Stopping…`
  label on the target row and a matching footer message; the row's buttons
  are disabled until the transition settles.
- **Poll-until-settled**: after the start/stop API call, the plugin polls
  (`refresh` every 2 s, via a one-shot `afterRefresh` hook) until the VM's
  status reaches the target (`running`/`stopped`), with a 60 s deadline and a
  "still <status> — check it in the Proxmox UI" fallback message. Logged on
  completion.
- **30 s auto-refresh** while the panel is open (`refreshTimer`, skipped
  while a request or operation is in flight).
- **Click-to-refresh**: clicking the panel title refreshes the list and VM
  statuses; opening the panel via the bar button refreshes too.
- Verified live: full start→poll→stop→poll cycle on a real VM (status
  transitions detected, VM restored to its original state).

### 0.3.1 — bugfixes (found by user testing)

1. **Row actions broken (`nodes/undefined/...`)** — the list delegate no longer
   declared `required property string node` after the pivot (the node column was
   dropped), and row actions pass the delegate object as the `vm`; `vmEndpoint`
   then built `/nodes/undefined/<vmid>/...` for SPICE, Start, and Stop.
   Fixed by restoring the `node` property.
2. **API request race** — `pumpApi` never set `apiBusy = true`, so a request
   could be launched while the previous `curl` was still in flight (first
   triggered by the panel's refresh-on-open racing a SPICE request in the same
   tick), mixing process outputs and mispairing responses. Fixed with the
   proper in-flight guard.
3. **`.vv` filename collision** — the fixed
   `omarchy-proxmox-last.vv` named file is shared by all bar-widget instances
   (one per monitor); competing launches overwrite each other's file.
   Filenames are now unique per launch (`omarchy-proxmox-$$.vv`), and
   virt-viewer deletes its own after reading (`delete-this-file=1`).

### What's new in 0.3.0 (the pivot)

- **Overlay + fullscreen client removed** → one **bar panel** (bar-widget +
  internal `Panel.qml`), the same structure as the built-in clock: the PVE
  button opens a `KeyboardPanel` anchored to the button.
- **Auth gate**: the panel checks saved credentials — none → **login form**;
  found → auto-connect → **VM list**.
- **Active-first sorting**: running VMs first, then by name.
- **Simplified**: legacy PVE-password dialog removed (PVE 8+ needs no
  password; older PVE gets a clear error), overlay dialogs/surface gone,
  Logout = disconnect + wipe saved credentials.

---

## 2. Components

| File | Lines | Role |
|------|-------|------|
| `manifest.json` | 23 | Contract: `kinds: [bar-widget]`, `barWidget` block (System, right section) |
| `BarWidget.qml` | 90 | PVE `WidgetButton`; panel lifecycle forwarding (`open/close/toggle/opened/popoutSwitchClosing`), panel injection (`bar/settings/anchorItem/hostWidget`), `IpcHandler` target |
| `Panel.qml` | ~700 | The panel: auth gate UI (login form ↔ VM list), curl API client (FIFO + one `Process`), config load/save, SPICE/start/stop |
| `Model.js` | 102 | Pure-JS helpers: `normalizeHost`, `sortVms` (active-first), `statusLabel`, `base64Encode`, `parseApi`, `vvFromSpiceResponse`, `overrideProxyHost` |
| `README.md` | — | Install/use/publish guide |
| `LICENSE` | — | MIT |

### Runtime config file — `~/.config/omarchy/proxmox-client.json`

```json
{
  "server": "https://pve.example.com:8006",
  "authMode": "password",          // "password" | "token"
  "token": "",                     // only for token mode
  "username": "root@pam",          // only for password mode
  "password": "…",                 // stored plaintext, mode 600
  "proxyHost": "pve.example.com"     // optional .vv proxy host override
}
```

---

## 3. Architecture

### Host contract (bar-widget + internal panel)

Same as the built-in clock: `BarWidget.qml` is the manifest entry point and
hosts a `Loader` for `Panel.qml` created at load time (`visible: false`).
The bar widget forwards the shell panel lifecycle — `opened`,
`open()/close()/toggle()/closeForPopoutSwitch()`,
`popoutSwitchClosing` — and injects `bar`, `settings`, `anchorItem` (the
button), and `hostWidget` into the panel after load. The panel is a
`Panel` base (owns `controller` + IPC state) whose child is a
`KeyboardPanel` (layer-shell window anchored to the bar button) with a
`PanelKeyCatcher` (Escape closes, Tab cycles panels).

There is **no registry-level summon** for this plugin: it is a bar widget
whose panel belongs to the bar, matching the clock/audio/weather pattern.

### Auth gate

- On load, `FileView` reads the config; if a server + credentials exist,
  `connect()` runs automatically. `connected` flips to true on success and
  the panel body switches from the **login column** to the **VM list**.
- No config (or failed connect) → login form with the error in the status
  line; credentials stay in the fields for correction.
- **Logout** deletes the config, clears the session, and returns to login.

### HTTP layer — why curl, not XHR

Same rationale as before: Qt Quick's `XMLHttpRequest` cannot bypass TLS
verification per request, and PVE uses self-signed certs. The plugin spawns
`curl -sk` per request through one reusable `Process` behind a FIFO queue
(`apiQueue`/`apiBusy`) — sequential, no races, buttons disabled in flight.

### Auth modes

- **Token**: `Authorization: PVEAPIToken=<token>`; verified via `/version`.
- **User+password**: `POST /access/ticket` → `ticket` + `CSRFPreventionToken`;
  sub-requests use `Cookie: PVEAuthCookie=<ticket>` (pveproxy returns 401 for
  the `Authorization: PVEAPVEAuthCookie=` form — tested both against the live
  server) plus the CSRF header on POSTs.

### VM list

`GET /cluster/resources?type=vm` with a per-node fallback
(`/nodes` → `/nodes/<node>/qemu`). Rows are normalized, sorted with
`sortVms` (**running first**, then name, then vmid), filtered client-side,
and fed to a `ListModel` bound to a scrollable `ListView`
(max height `Style.space(430)`, `QQC.ScrollBar`).

### SPICE pipeline (PVE 8)

```
click SPICE ──► POST /nodes/<node>/qemu/<vmid>/spiceproxy
        ◄── {type, host, tls-port, password, proxy, ca, title, ...}
      serialize → Model.vvFromSpiceResponse()   # one [virt-viewer] section,
                                                # ca kept literal \n (exact
                                                # reference-file format)
      override proxy host if configured
      write $XDG_RUNTIME_DIR/omarchy-proxmox-last.vv   # base64 via argv
      setsid remote-viewer <file> &
```

The `.vv` format was reverse-engineered against a working export from the
PVE web UI. A legacy branch still accepts a string `.vv` body
(pre-8 `/spiceconfig` style). The old password-prompt path was removed:
PVE 8+ rejects the `password=` parameter and issues consoles without one.

### Theme integration

All colors/spacing come from `qs.Commons` (`Color.popups.*`,
`Border.localOrSurfaceSpec`, `Style.space/spacing/font`, `bar.foreground`),
so the panel restyles itself with the active Omarchy theme.

Text color comes from `bar.foreground` — the theme's bar text — not
`bar.barForeground`. The latter is the wallpaper-contrast color the bar picks
for text painted on a clear bar, so on a light wallpaper it is near-background
(dark) and panel text bound to it disappears into the dark popup card.

---

## 4. How to use it

### Install / enable

```sh
# already done on this machine:
omarchy-shell shell rescanPlugins
omarchy plugin enable io.github.mjtiempo.proxmox-client
# from a fresh source:
omarchy plugin add https://github.com/<you>/proxmox-client.git --enable
```

### Open the panel

Click the **PVE** button in the bar. (Bar-widget panels are not
registry-summonable; there is no `summon`/`call` CLI route for them — the
bar host owns the target.)

### Connect (first run)

1. **Server**: `https://10.0.0.10:8006`, `https://pve.example.com`, or bare
   `host:8006` (https assumed; bare hostnames without a port get `:8006`).
2. **API Token** (`user@pve!tokenid=secret`) or **User + Password**
   (`root@pam`).
3. **Connect** → saves credentials → VM list. Set **SPICE proxy host
   override** to `pve.example.com` if the cluster's spice_proxy name doesn't
   resolve from your network.

### VM list

- **Active-first**: running VMs at the top, then by name. Filter by name,
  VMID or node. Scroll with the wheel/scrollbar; status pill: green =
  running, gray = stopped, amber = paused/unknown; templates are marked.
- **SPICE** (running QEMU only) → `remote-viewer`. **Start/Stop** (Stop asks
  for confirmation). **Logout** (header) forgets credentials.

### Requirements

- Proxmox user with `PVEAuditor` + `VM.Console` + `VM.PowerMgmt`, or one
  token with `PVEVMUser` on `/`.
- `virt-viewer` (`omarchy pkg add virt-viewer`); VM Display: SPICE (QXL).

### Troubleshooting

| Symptom | Fix |
|---------|-----|
| "request failed (…) couldn't connect" | wrong IP/port/TLS; try `curl -k https://host:8006/api2/json/version` |
| Auth error | use `root@pam` (not `root`); check token privileges |
| Panel shows login again | session expired (ticket TTL) or server changed — reconnect |
| "no SPICE display" | VM Display → SPICE (QXL), reboot the VM |
| Spice proxy fails to resolve | set the proxy host override |
| remote-viewer missing | `omarchy pkg add virt-viewer` |
| Changes don't apply | save a file in the plugin dir (auto-reload) or `rescanPlugins` |

---

## 5. Known limitations / next steps

1. **No automated tests** — the flows were validated against the live
   server + an ad-hoc mock; promote `test/` (mock PVE + `Model.js` table
   tests + validate/qmllint runner) before publishing.
2. **No CLI/API to open the panel** — bar-widget panels are mouse-only by
   design (the bar host owns the IPC target; `call` returns `unknown` for
   widget targets on this build). A keybind would need the bar's pointer
   simulation or a host enhancement.
3. **Keyboard navigation inside the panel is Escape/Tab only** — row action
   buttons aren't focusable; a cursor model (like the emoji picker) is the
   follow-up.
4. **Install-renamed id** — the published id
   `io.github.mjtiempo.proxmox-client` differs from the name the plugin was
   developed under; if you publish a different id, keep all four
   occurrences in sync (`manifest.json`, `BarWidget.qml`, `Panel.qml`,
   commands in the README).
5. **Panel placement** follows the bar (per-monitor bars → one panel per
   monitor, anchored to the PVE button) — standard bar-widget behavior.
6. Stale spice tickets: `.vv` valid only ~90 s; the flow always fetches a
   fresh ticket.
