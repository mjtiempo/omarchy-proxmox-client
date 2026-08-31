# Proxmox Client

A Proxmox VM client as an Omarchy **bar panel widget**: click the **PVE**
bar button and a panel opens that either shows the **login form** (no saved
credentials) or the **VM list** (authenticated). Active (running) VMs are
sorted first; SPICE consoles open with `remote-viewer`.

- **Auth**: API token (`user@pve!tokenid=secret`) or username + password
  (`root@pam`). Saved in `~/.config/omarchy/proxmox-client.json` (mode 600);
  auto-connect on shell start.
- **VM list**: scrollable, filterable, sorted with running VMs first; SPICE
  (QEMU + running), Start/Stop per row.
- **Logout** (panel header) disconnects and removes saved credentials.

## Install

```sh
omarchy plugin add https://github.com/<you>/proxmox-client.git --enable
```

Or copy this folder to `~/.config/omarchy/plugins/<id>/` (no symlinks), then:

```sh
omarchy-shell shell rescanPlugins
omarchy plugin enable io.github.mjtiempo.proxmox-client
```

## Requirements

- Omarchy Quattro (the plugin is a Quickshell/omarchy-shell bar widget)
- `virt-viewer` for SPICE consoles (`omarchy pkg add virt-viewer`)
- A Proxmox user or API token with at least `PVEAuditor` + `VM.Console` +
  `VM.PowerMgmt` (or `PVEVMUser` on `/`)

The plugin writes only its own state file
(`~/.config/omarchy/proxmox-client.json`, mode 600) and never modifies
Omarchy settings, shell.json, or Hyprland configuration.

## Use

1. Click the **Proxmox** button (server icon glyph) in the bar
   (right section by default) — hover shows "Proxmox Client".
2. First run: enter the server (`pve.example.com` or `https://host:8006`),
   choose **API Token** or **User + Password**, press **Connect** — the
   panel switches to the VM list.
3. Subsequent opens use the saved session and show the VM list directly.
4. Click **SPICE** on a running QEMU VM → `remote-viewer` opens the console.
   Start/Stop are one click away (Stop asks for confirmation).

### SPICE notes

- PVE 8+ requires no account password; the `.vv` is written to
  `$XDG_RUNTIME_DIR/omarchy-proxmox-last.vv` and launched with
  `remote-viewer`. The VM needs **Display: SPICE (QXL)**.
- **Proxy override**: if the cluster's `spice_proxy` hostname doesn't
  resolve from your network (e.g. the cluster says `pve.cluster.example`),
  set the resolvable host (`pve.example.com`) in the login form — it is
  rewritten into the `.vv`.

### Permissions

Create an API token with `PVEVMUser` on `/` (or `PVEAuditor` + `VM.Console`
+ `VM.PowerMgmt`). User/password auth (`root@pam`) also works.

## Remove

```sh
omarchy plugin remove io.github.mjtiempo.proxmox-client
```

## Security model

The plugin talks to the Proxmox API over HTTPS and skips certificate
verification (`curl -k`) — self-signed certificates are the norm for PVE
installations. Credentials are stored unencrypted (mode 600) in
`~/.config/omarchy/proxmox-client.json`; **Logout** in the panel wipes them.
Plugins run unsandboxed inside `omarchy-shell` — review the code before you
trust it.

## Files

| File | Purpose |
|------|---------|
| `manifest.json` | Plugin contract: bar-widget, default right section |
| `BarWidget.qml` | PVE bar button + panel lifecycle forwarding + IPC target |
| `Panel.qml` | The panel: auth gate (login ↔ VM list), API client, SPICE/start/stop |
| `Model.js` | Pure-JS helpers (normalizeHost, active-first sort, .vv builder, base64) |

## Publishing

Before publishing, rename the id to a globally unique namespaced id
(e.g. `io.github.<you>.proxmox-client`) in `manifest.json`, `BarWidget.qml`
(`moduleName`), and `Panel.qml` (`moduleName`, `ipcTarget`), then validate:

```sh
omarchy plugin validate ./proxmox-client
qmllint -I "$OMARCHY_PATH/shell" BarWidget.qml Panel.qml Model.js
```

Then push to a public GitHub repo with a `manifest.json` at the root and
submit at https://plugins.omarchy.org.
