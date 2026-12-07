import Quickshell
import Quickshell.Io
import QtQuick
import QtQuick.Controls as QQC
import qs.Commons
import qs.Ui
import "Model.js" as Proxmox

Panel {
  id: root

  moduleName: "io.github.mjtiempo.proxmox-client"
  ipcTarget: "io.github.mjtiempo.proxmox-client"
  manageIpc: false

  property var anchorItem: null
  property var hostWidget: null
  readonly property var barIdentity: hostWidget || root

  // ---- surface tokens (popup surface, per PopupCard conventions) ----
  property color background: Color.popups.background
  // bar.foreground (the theme's bar text), not bar.barForeground: the latter
  // is the wallpaper-contrast color picked for text painted *on* a clear bar.
  // Over a light wallpaper it lands near-background, and this panel — a dark
  // card — draws its text in it, invisibly.
  property color foreground: bar ? bar.foreground : Color.popups.text
  property color border: Color.popups.border
  property var borderSpec: Border.localOrSurfaceSpec("popups", "border", border, Color.popups.border, Math.max(1, Style.space(2)))
  property string fontFamily: bar ? bar.fontFamily : Style.font.menuFamily
  readonly property int cornerRadius: Style.cornerRadius

  // ---- auth state ----
  property bool connected: false
  property bool busy: false
  property string statusText: "No saved credentials — connect to list VMs."
  property string apiBase: ""
  property string authMode: "token" // "token" | "password"
  property string ticket: ""
  property string csrf: ""
  property string caFile: ""
  property bool insecure: false

  // ---- vm state ----
  property var vmsCache: []
  property int vmCount: 0
  property string filterText: ""
  property var pendingNodes: []
  property var pendingResults: []
  property int pendingNodeIndex: 0
  property string busyVmId: ""
  property string busyOp: ""
  property bool stopDialog: false
  property var pendingStopVm: null
  property string spiceProxyNote: ""

  Timer {
    id: refreshTimer
    interval: 30000
    running: root.opened
    repeat: true
    onTriggered: function() {
      if (root.connected && !root.busy) root.refresh()
    }
  }

  // ---- metrics ----
  readonly property int rowHeight: Math.max(Style.space(44), Style.font.body + Style.space(18))
  readonly property int listMaxHeight: Style.space(430)
  readonly property int listHeight: Math.min(root.listMaxHeight,
    Math.max(Style.space(220), vmModel.count * (root.rowHeight + 2)))

  function open() {
    // Refresh on every open so the list is current when the panel shows.
    if (root.connected) root.refresh()
    root.controller.show()
  }



  // close()/toggle()/closeForPopoutSwitch() come from the Panel base.

  // ---------------------------------------------------------------- config

  readonly property string configPath: Quickshell.env("HOME") + "/.config/omarchy/proxmox-client.json"

  function saveConfig() {
    var cfg = {
      server: serverField.text,
      authMode: root.authMode,
      token: root.authMode === "token" ? tokenField.text.trim() : "",
      username: userField.text.trim(),
      password: passField.text,
      proxyHost: proxyHostField.text.trim(),
      caFile: caFileField.text.trim(),
      insecure: root.insecure
    }
    var json = JSON.stringify(cfg, null, 2)
    configProc.command = ["bash", "-c",
      "printf %s \"$1\" > \"$2\" && chmod 600 \"$2\"",
      "bash", json, root.configPath]
    configProc.running = true
  }

  function logout() {
    configProc.command = ["rm", "-f", root.configPath]
    configProc.running = true
    root.disconnect()
    root.statusText = "Logged out — saved credentials removed."
  }

  Process {
    id: configProc
    onExited: function(code) {
      if (code !== 0) console.warn("proxmox-client: config write failed with exit " + code)
    }
  }

  FileView {
    id: configView
    path: root.configPath
    onLoaded: function() {
      var raw = (configView.text() || "").trim()
      if (!raw) return
      var cfg = null
      try { cfg = JSON.parse(raw) } catch (e) {}
      if (!cfg) return
      serverField.text = cfg.server || ""
      root.authMode = cfg.authMode === "password" ? "password" : "token"
      tokenField.text = cfg.token || ""
      userField.text = cfg.username || ""
      passField.text = cfg.password || ""
      proxyHostField.text = cfg.proxyHost || ""
      caFileField.text = cfg.caFile || ""
      root.insecure = cfg.insecure === true
      if (serverField.text) Qt.callLater(root.connect)
    }
  }

  // ---------------------------------------------------------------- http

  property var apiQueue: []
  property bool apiBusy: false
  property var apiCurrent: null

  function apiRequest(method, path, formData, cb, opts) {
    root.apiQueue.push({ method: method, path: path, formData: formData, cb: cb, opts: opts || {} })
    root.pumpApi()
  }

  function pumpApi() {
    if (root.apiBusy || root.apiQueue.length === 0) return
    var job = root.apiQueue.shift()
    root.apiCurrent = job
    var auth = job.opts.auth || (root.connected ? (root.authMode === "token" ? "token" : "cookie") : "none")
    root.apiBusy = true
    // -w: append the HTTP status as a trailing line. curl exits 0 for a 401,
    // so without it an API error is indistinguishable from a success.
    // -S: keep curl's own error text (host/port/TLS failures) on stderr.
    // ponytail: -k is always on — the CA field / Insecure toggle are not wired in yet.
    var args = ["curl", "-sSk", "--max-time", "25", "-H", "Accept: application/json", "-w", "\n%{http_code}"]
    if (auth === "token" && tokenField.text.trim()) {
      args.push("-H", "Authorization: PVEAPIToken=" + tokenField.text.trim())
    } else if (auth === "cookie" && root.ticket) {
      // pveproxy only accepts user tickets as a Cookie header — the
      // Authorization header form (PVEAPVEAuthCookie=) returns 401.
      args.push("-H", "Cookie: PVEAuthCookie=" + root.ticket)
    }
    if (job.method !== "GET") {
      if (job.formData) args.push("--data", job.formData)
      if (auth === "cookie" && root.csrf) args.push("-H", "CSRFPreventionToken: " + root.csrf)
    }
    args.push("-X", job.method)
    args.push(root.apiBase + job.path)
    apiProc.command = args
    apiProc.running = true
  }

  function failFrom(resp, code, errOut) {
    var apiMsg = resp && resp.message ? String(resp.message).trim() : ""
    if (apiMsg) return apiMsg
    if (code === 401 || code === 403) return "Authentication failed (HTTP " + code + ") — check the token/credentials."
    if (code !== 0) return "request failed (" + code + "): " + (errOut || "").trim()
    if (!resp) return "server did not return valid JSON"
    if (resp.data === undefined) {
      var errors = resp.errors || {}
      var msg = ""
      for (var k in errors) msg += k + ": " + errors[k] + "  "
      if (!msg && resp.message) msg = resp.message
      return msg || ("API error: " + JSON.stringify(resp).slice(0, 240))
    }
    return ""
  }

  Process {
    id: apiProc
    stdout: StdioCollector { id: apiOut; waitForEnd: true }
    stderr: StdioCollector { id: apiErr; waitForEnd: true }
    onExited: function(code) {
      var job = root.apiCurrent
      root.apiCurrent = null
      root.apiBusy = false
      if (job && job.cb) {
        var out = apiOut.text || ""
        // Split curl's trailing status line off; keep the body for parseApi.
        var split = Proxmox.splitHttpStatus(out)
        out = split.body
        if (code === 0 && split.status >= 400) code = split.status
        if (out.length > 4000000) job.cb(1, "", "response too large")
        else job.cb(code, out, apiErr.text || "")
      }
      root.pumpApi()
    }
  }

  // ---------------------------------------------------------------- connect

  function connect() {
    if (root.busy) return
    root.apiBase = Proxmox.normalizeHost(serverField.text)
    if (!root.apiBase) {
      root.statusText = "Enter the Proxmox server URL (e.g. pve.local:8006)."
      return
    }
    if (root.apiBase.indexOf("http://") === 0 && !root.insecure) {
      root.statusText = "Plain HTTP is disabled. Enable \"Insecure (skip TLS verification)\" or use https."
      return
    }
    root.busy = true
    root.connected = false
    root.statusText = "Contacting " + root.apiBase + "…"

    if (root.authMode === "token") {
      if (!tokenField.text.trim()) {
        root.busy = false
        root.statusText = "Enter an API token, or choose User + Password."
        return
      }
      apiRequest("GET", "/api2/json/version", null, function(code, out, errOut) {
        var resp = Proxmox.parseApi(out)
        var err = root.failFrom(resp, code, errOut)
        root.busy = false
        if (err) { root.statusText = err; return }
        root.connected = true
        root.statusText = "PVE " + resp.data.version + " · " + root.vmCount + " VMs"
        root.saveConfig()
        root.refresh()
      }, { auth: "token" })
    } else {
      var u = userField.text.trim()
      var p = passField.text
      if (!u || !p) {
        root.busy = false
        root.statusText = "Enter the Proxmox username (e.g. root@pam) and password."
        return
      }
      var body = "username=" + encodeURIComponent(u) + "&password=" + encodeURIComponent(p)
      apiRequest("POST", "/api2/json/access/ticket", body, function(code, out, errOut) {
        var resp = Proxmox.parseApi(out)
        var err = root.failFrom(resp, code, errOut)
        root.busy = false
        if (err) { root.statusText = err; return }
        root.ticket = resp.data.ticket || ""
        root.csrf = resp.data.CSRFPreventionToken || ""
        root.connected = true
        root.statusText = "Authenticated as " + resp.data.username + " — loading VMs…"
        root.saveConfig()
        root.refresh()
      }, { auth: "none" })
    }
  }

  function disconnect() {
    root.connected = false
    root.ticket = ""
    root.csrf = ""
    root.vmsCache = []
    root.vmCount = 0
    vmModel.clear()
    root.statusText = "Disconnected."
  }

  // ---------------------------------------------------------------- vm list

  function refresh() {
    if (!root.connected) return
    // A refresh event is authoritative: clear the optimistic operation
    // state so the pill shows whatever the API reports.
    root.busyVmId = ""
    root.busyOp = ""
    root.busy = true
    root.statusText = "Loading VMs…"
    apiRequest("GET", "/api2/json/cluster/resources?type=vm", null, function(code, out, errOut) {
      var resp = Proxmox.parseApi(out)
      if (code === 0 && resp && Array.isArray(resp.data)) {
        root.applyVms(resp.data)
        root.busy = false
        root.statusText = root.vmCount + " VM" + (root.vmCount === 1 ? "" : "s") + " · " + root.apiBase
        return
      }
      root.fetchNodesFallback()
    })
  }

  function fetchNodesFallback() {
    apiRequest("GET", "/api2/json/nodes", null, function(code, out, errOut) {
      var resp = Proxmox.parseApi(out)
      if (code !== 0 || !resp || !Array.isArray(resp.data)) {
        root.busy = false
        root.statusText = "Could not list VMs. Check the token's permissions (needs PVEAuditor; use PVEVMUser for console access)."
        return
      }
      root.pendingNodes = []
      for (var i = 0; i < resp.data.length; i++) {
        if (resp.data[i].node) root.pendingNodes.push(resp.data[i].node)
      }
      root.pendingResults = []
      root.pendingNodeIndex = 0
      root.fetchNextNode()
    })
  }

  function fetchNextNode() {
    if (root.pendingNodeIndex >= root.pendingNodes.length) {
      root.busy = false
      root.applyVms(root.pendingResults)
      root.statusText = root.vmCount + " VM" + (root.vmCount === 1 ? "" : "s") + " · " + root.apiBase
      return
    }
    var node = root.pendingNodes[root.pendingNodeIndex++]
    apiRequest("GET", "/api2/json/nodes/" + encodeURIComponent(node) + "/qemu", null, function(code, out, errOut) {
      var resp = Proxmox.parseApi(out)
      if (code === 0 && resp && Array.isArray(resp.data)) {
        for (var i = 0; i < resp.data.length; i++) {
          var r = resp.data[i]
          root.pendingResults.push({
            vmId: String(r.vmid), vmid: r.vmid, name: r.name || ("VM " + r.vmid),
            node: node, status: r.status || "unknown", type: "qemu",
            template: !!r.template, spice: false
          })
        }
      }
      root.fetchNextNode()
    })
  }

  function applyVms(raw) {
    var rows = []
    for (var i = 0; i < raw.length; i++) {
      var r = raw[i]
      var type = r.type === "lxc" ? "lxc" : "qemu"
      rows.push({
        vmId: String(r.vmid), vmid: r.vmid,
        name: Proxmox.safeText(r.name || ("VM " + r.vmid), 128),
        node: Proxmox.safeText(r.node || "", 64),
        status: Proxmox.safeText(r.status || "unknown", 32),
        type: type, template: !!r.template, spice: false
      })
    }
    // Active (running) VMs first, then by name.
    if (rows.length > 500) rows = rows.slice(0, 500)
    rows.sort(Proxmox.sortVms)
    root.vmsCache = rows
    root.vmCount = rows.length
    root.rebuildModel()
    root.fetchSpiceCaps()
  }

  // SPICE is only usable when the VM's display is SPICE (qxl / virtio).
  // The cluster listing does not carry the display, so fetch the config of
  // each running QEMU VM once per refresh and mark the capable ones. The
  // button stays hidden until proven — and stays hidden for VNC/terminal
  // VMs (e.g. LXC heads or qemu with vga: std/cirrus).
  property var spiceCapQueue: []
  property int spiceCapIndex: 0

  function fetchSpiceCaps() {
    root.spiceCapQueue = []
    for (var i = 0; i < root.vmsCache.length; i++) {
      var v = root.vmsCache[i]
      v.spice = false
      if (v.type === "qemu" && v.status === "running") root.spiceCapQueue.push(v)
    }
    root.spiceCapIndex = 0
    root.fetchNextSpiceCap()
  }

  function fetchNextSpiceCap() {
    if (root.spiceCapIndex >= root.spiceCapQueue.length) return
    var v = root.spiceCapQueue[root.spiceCapIndex++]
    apiRequest("GET", "/api2/json/nodes/" + encodeURIComponent(v.node) + "/qemu/" + v.vmid + "/config",
      null, function(code, out, errOut) {
        var resp = Proxmox.parseApi(out)
        var vga = code === 0 && resp && resp.data ? String(resp.data.vga || "") : ""
        if (vga.indexOf("qxl") !== -1 || vga.indexOf("virtio") !== -1) {
          v.spice = true
          root.rebuildModel()
        }
        root.fetchNextSpiceCap()
      })
  }

  function rebuildModel() {
    vmModel.clear()
    var f = root.filterText.trim().toLowerCase()
    for (var i = 0; i < root.vmsCache.length; i++) {
      var v = root.vmsCache[i]
      if (!f || String(v.name).toLowerCase().indexOf(f) !== -1
          || String(v.vmid).indexOf(f) !== -1
          || String(v.node).toLowerCase().indexOf(f) !== -1)
        vmModel.append(v)
    }
  }

  // ---------------------------------------------------------------- actions

  function vmEndpoint(vm) {
    return "/api2/json/nodes/" + encodeURIComponent(vm.node) + "/" + vm.type + "/" + vm.vmid
  }

  function requestSpice(vm) {
    if (!vm || vm.type !== "qemu") {
      root.statusText = "SPICE consoles are available for QEMU VMs only."
      return
    }
    if (vm.status !== "running") {
      root.statusText = vm.name + " is not running — start it first."
      return
    }
    root.launchSpice(vm)
  }

  // PVE >= 8: spiceproxy returns the full .vv descriptor directly.
  function launchSpice(vm) {
    root.spiceProxyNote = ""
    root.busy = true
    root.busyVmId = vm.vmId
    root.statusText = "Requesting SPICE for " + vm.name + "…"
    apiRequest("POST", root.vmEndpoint(vm) + "/spiceproxy", null, function(code, out, errOut) {
      var resp = Proxmox.parseApi(out)
      var err = root.failFrom(resp, code, errOut)
      if (err) {
        root.busy = false
        root.busyVmId = ""
        root.statusText = err.indexOf("no spice port") !== -1
          ? vm.name + ": no SPICE display. Set VM > Options > Display to SPICE (QXL), then reboot it."
          : "SPICE: " + err
        return
      }
      var d = resp.data
      if (d && typeof d === "object" && (d.type === "spice" || d.host)) {
        root.writeSpiceVv(d)
        return
      }
      if (typeof d === "string" && (d.indexOf("spice://") !== -1
          || d.indexOf("[virt-viewer]") !== -1)) {
        // Legacy PVE flow: /spiceconfig returned the .vv text directly.
        root.writeVv(d)
        return
      }
      root.busy = false
      root.busyVmId = ""
      root.statusText = "SPICE: unexpected response from " + root.apiBase
    })
  }

  // Build the .vv and decide the proxy host:
  //  1. explicit override field wins;
  //  2. otherwise use the host the server advertised, but only if it
  //     resolves — a split-horizon DNS setup (e.g. the cluster advertises
  //     pve.cluster.example while clients know pve.example.com) would
  //     otherwise make remote-viewer fail with a DNS error.
  function writeSpiceVv(d) {
    var vvText = Proxmox.vvFromSpiceResponse(d)
    var override = proxyHostField.text.trim()
    if (override) {
      root.writeVv(Proxmox.overrideProxyHost(vvText, override))
      return
    }
    var serverHost = Proxmox.hostFromUrl(d.proxy)
    if (!serverHost) {
      root.writeVv(vvText)
      return
    }
    dnsProc.targetHost = serverHost
    dnsProc.pendingVv = vvText
    dnsProc.command = ["bash", "-c", "getent hosts \"$1\" >/dev/null 2>&1", "bash", serverHost]
    dnsProc.running = true
  }

  Process {
    id: dnsProc
    property string targetHost: ""
    property string pendingVv: ""
    onExited: function(code) {
      var vv = dnsProc.pendingVv
      if (code !== 0) {
        var fallback = Proxmox.hostFromUrl(root.apiBase)
        if (fallback) {
          vv = Proxmox.overrideProxyHost(vv, fallback)
          root.spiceProxyNote = "SPICE proxy \"" + dnsProc.targetHost + "\" does not resolve — using \"" + fallback + "\" from your server URL."
          console.warn("proxmox-client: spice proxy " + dnsProc.targetHost + " not resolvable, falling back to " + fallback)
        }
      }
      root.writeVv(vv)
    }
  }

  function writeVv(vvText) {
    root.statusText = "Opening SPICE console…"
    spawnProc.environment = ({ "PVE_VV": Proxmox.base64Encode(vvText) })
    spawnProc.command = ["bash", "-c",
      "umask 077; d=$(mktemp -d \"${XDG_RUNTIME_DIR:-/tmp}/.pve-spice.XXXXXX\") || exit 1; " +
      "printf '%s' \"$PVE_VV\" | base64 -d > \"$d/console.vv\" || { rm -rf \"$d\"; exit 1; }; " +
      "chmod 600 \"$d/console.vv\"; " +
      "rv=$(command -v remote-viewer 2>/dev/null) || rv=''; " +
      "if [ -z \"$rv\" ]; then for p in /usr/bin/remote-viewer /usr/local/bin/remote-viewer /bin/remote-viewer; do [ -x \"$p\" ] && { rv=$p; break; }; done; fi; " +
      "if [ -z \"$rv\" ]; then echo \"missing; PATH=$PATH\" >&2; rm -rf \"$d\"; exit 2; fi; " +
      "setsid \"$rv\" \"$d/console.vv\" >/dev/null 2>&1 & " +
      "find \"${XDG_RUNTIME_DIR:-/tmp}\" -maxdepth 1 -name '.pve-spice.*' -mmin +60 -exec rm -rf {} + 2>/dev/null; true",
      "bash"]
    spawnProc.running = true
  }

  Process {
    id: spawnProc
    stdout: StdioCollector { id: spawnOut; waitForEnd: true }
    onExited: function(code) {
      root.busy = false
      root.busyVmId = ""
      if (code === 0) root.statusText = root.spiceProxyNote
        ? root.spiceProxyNote
        : "SPICE console opened with remote-viewer."
      else if (code === 2) root.statusText = "remote-viewer is not installed. Install virt-viewer to open SPICE consoles."
      else root.statusText = "Failed to launch remote-viewer (exit " + code + ")."
    }
  }



  // Optimistic UI: the pill shows Starting/Stopping immediately after the
  // click and keeps it until the next refresh event (panel open, 30s
  // interval, manual refresh) reports the real API status.
  function startVm(vm) {
    if (root.busy) return
    root.busy = true
    root.busyVmId = vm.vmId
    root.busyOp = "starting"
    root.statusText = "Starting " + vm.name + "…"
    apiRequest("POST", root.vmEndpoint(vm) + "/status/start", "", function(code, out, errOut) {
      var resp = Proxmox.parseApi(out)
      var err = root.failFrom(resp, code, errOut)
      root.busy = false
      if (err) {
        root.busyVmId = ""
        root.busyOp = ""
        root.statusText = "Start " + vm.name + " failed: " + err
        return
      }
      // keep "Starting" until the next refresh event
    })
  }

  function stopVm(vm) {
    if (root.busy) return
    root.busy = true
    root.busyVmId = vm.vmId
    root.busyOp = "stopping"
    root.statusText = "Stopping " + vm.name + "…"
    apiRequest("POST", root.vmEndpoint(vm) + "/status/stop", "", function(code, out, errOut) {
      var resp = Proxmox.parseApi(out)
      var err = root.failFrom(resp, code, errOut)
      root.busy = false
      if (err) {
        root.busyVmId = ""
        root.busyOp = ""
        root.statusText = "Stop " + vm.name + " failed: " + err
        return
      }
      // keep "Stopping" until the next refresh event
    })
  }

  // ---------------------------------------------------------------- ui

  ListModel { id: vmModel }

  KeyboardPanel {
    id: panel
    anchorItem: root.anchorItem
    owner: root.hostWidget || root
    bar: root.bar
    open: root.opened
    focusTarget: keyCatcher
    contentWidth: panel.fittedContentWidth(Style.space(500))
    contentHeight: panel.fittedContentHeight(content.implicitHeight)

    PanelKeyCatcher {
      id: keyCatcher
      anchors.fill: parent
      onCloseRequested: root.close()
      onTabRequested: function(direction) { root.switchPanel(direction) }
    }

    Column {
      id: content
      width: parent.width
      spacing: Style.spacing.md

      // ---- header ----
      Row {
        width: parent.width
        spacing: Style.spacing.controlGap

        Column {
          width: parent.width - headerButtons.implicitWidth - Style.spacing.controlGap
          spacing: 1

          Text {
            width: parent.width
            text: "Proxmox"
            color: root.foreground
            font.family: root.fontFamily
            font.pixelSize: Style.font.title
            font.bold: true

            // Click the title to refresh the list and VM statuses.
            MouseArea {
              anchors.fill: parent
              cursorShape: Qt.PointingHandCursor
              onClicked: { if (root.connected && !root.busy) root.refresh() }
            }
          }

          Text {
            width: parent.width
            text: root.connected
              ? root.vmCount + " VMs · " + root.apiBase
              : "Not connected"
            color: Qt.darker(root.foreground, 1.35)
            font.family: root.fontFamily
            font.pixelSize: Style.font.caption
            elide: Text.ElideRight
          }
        }

        Row {
          id: headerButtons
          anchors.verticalCenter: parent.verticalCenter
          spacing: Style.spacing.controlGap

          Button {
            text: "\u21bb"
            bordered: true
            foreground: root.foreground
            fontFamily: root.fontFamily
            visible: root.connected
            enabled: !root.busy
            tooltipText: "Refresh VM list"
            onClicked: root.refresh()
          }

          Button {
            text: "Logout"
            bordered: true
            foreground: root.foreground
            fontFamily: root.fontFamily
            visible: root.connected
            enabled: !root.busy
            tooltipText: "Disconnect and remove saved credentials"
            onClicked: root.logout()
          }
        }
      }

      PanelSeparator { width: parent.width }

      // ---- body: login or VM list ----
      Column {
        id: loginCol
        width: parent.width
        spacing: Style.spacing.md
        visible: !root.connected

        TextField {
          id: serverField
          width: parent.width
          foreground: root.foreground
          font.family: root.fontFamily
          placeholderText: "Server (pve.local:8006)"
        }

        Row {
          width: parent.width
          spacing: Style.spacing.controlGap

          Button {
            text: "API Token"
            selected: root.authMode === "token"
            bordered: true
            foreground: root.foreground
            fontFamily: root.fontFamily
            onClicked: root.authMode = "token"
          }

          Button {
            text: "User + Password"
            selected: root.authMode === "password"
            bordered: true
            foreground: root.foreground
            fontFamily: root.fontFamily
            onClicked: root.authMode = "password"
          }
        }

        TextField {
          id: tokenField
          visible: root.authMode === "token"
          width: parent.width
          foreground: root.foreground
          font.family: root.fontFamily
          placeholderText: "API token: user@pve!tokenid=secret"
        }

        TextField {
          id: userField
          visible: root.authMode === "password"
          width: parent.width
          foreground: root.foreground
          font.family: root.fontFamily
          placeholderText: "Username (root@pam)"
        }

        TextField {
          id: passField
          visible: root.authMode === "password"
          width: parent.width
          foreground: root.foreground
          font.family: root.fontFamily
          password: true
          placeholderText: "Password"
        }

        TextField {
          id: caFileField
          width: parent.width
          foreground: root.foreground
          font.family: root.fontFamily
          placeholderText: "CA certificate path (PEM, optional)"
        }

        Row {
          width: parent.width
          spacing: Style.spacing.controlGap

          ToggleSwitch {
            id: insecureSwitch
            checked: root.insecure
            onToggled: root.insecure = checked
          }

          Text {
            text: "Insecure (skip TLS verification)"
            color: root.foreground
            font.family: root.fontFamily
            font.pixelSize: Style.font.caption
            anchors.verticalCenter: parent.verticalCenter
          }
        }

        Text {
          visible: root.insecure
          width: parent.width
          text: "Warning: TLS verification disabled — credentials and VM actions can be intercepted."
          color: "#fbbf24"
          font.family: root.fontFamily
          font.pixelSize: Style.font.caption
          wrapMode: Text.WordWrap
        }

        TextField {
          id: proxyHostField
          width: parent.width
          foreground: root.foreground
          font.family: root.fontFamily
          placeholderText: "SPICE proxy host override (e.g. pve.example.com)"
        }

        Button {
          text: "Connect"
          bordered: true
          foreground: root.foreground
          fontFamily: root.fontFamily
          enabled: !root.busy
          onClicked: root.connect()
        }
      }

      Column {
        id: listCol
        width: parent.width
        spacing: Style.spacing.md
        visible: root.connected

        TextField {
          id: filterField
          width: parent.width
          foreground: root.foreground
          font.family: root.fontFamily
          placeholderText: "Filter by name, VMID or node…"
          onTextEdited: { root.filterText = text; root.rebuildModel() }
        }

        ListView {
          id: vmList
          width: parent.width
          height: root.listHeight
          clip: true
          model: vmModel
          spacing: 2
          QQC.ScrollBar.vertical: QQC.ScrollBar {}

          delegate: Rectangle {
            id: rowRect

            required property int index
            required property string name
            required property string vmId
            required property int vmid
            required property string node
            required property string status
            required property string type
            required property bool template
            required property bool spice

            readonly property bool rowBusy: root.busyVmId === vmId
            readonly property bool running: status === "running"

            width: vmList.width
            height: root.rowHeight
            color: index % 2 === 0
              ? Qt.rgba(root.foreground.r, root.foreground.g, root.foreground.b, 0.05)
              : "transparent"
            radius: Style.space(4)

            Text {
              id: nameLabel
              anchors {
                left: parent.left
                verticalCenter: parent.verticalCenter
                leftMargin: Style.spacing.controlPaddingX
              }
              width: vmList.width * 0.42
              text: template ? name + "  (template)" : name
              color: template ? Qt.darker(root.foreground, 1.5) : root.foreground
              font.family: root.fontFamily
              font.pixelSize: Style.font.body
              elide: Text.ElideRight
            }

            Text {
              id: vmidLabel
              anchors {
                left: nameLabel.right
                verticalCenter: parent.verticalCenter
              }
              width: vmList.width * 0.10
              text: vmid
              textFormat: Text.PlainText
              color: Qt.darker(root.foreground, 1.35)
              font.family: root.fontFamily
              font.pixelSize: Style.font.bodySmall
            }

            Rectangle {
              anchors {
                left: vmidLabel.right
                verticalCenter: parent.verticalCenter
              }
              width: 78
              height: 20
              radius: 10
              color: rowRect.rowBusy ? "#f59e0b33"
                   : running ? "#22c55e33"
                   : status === "stopped" ? "#94a3b833"
                   : "#f59e0b33"

              Text {
                anchors.centerIn: parent
                text: rowRect.rowBusy
                  ? (root.busyOp === "starting" ? "Starting" : "Stopping")
                  : Proxmox.statusLabel(rowRect.status)
                textFormat: Text.PlainText
                color: rowRect.rowBusy ? "#fbbf24"
                     : running ? "#4ade80"
                     : status === "stopped" ? "#cbd5e1"
                     : "#fbbf24"
                font.family: root.fontFamily
                font.pixelSize: Style.font.caption
              }
            }

            Row {
              id: actionRow
              anchors {
                right: parent.right
                verticalCenter: parent.verticalCenter
                rightMargin: Style.spacing.controlPaddingX
              }
              spacing: Style.spacing.controlGap

              Button {
                text: "SPICE"
                bordered: true
                foreground: root.foreground
                fontFamily: root.fontFamily
                visible: rowRect.type === "qemu" && rowRect.running && rowRect.spice
                enabled: !root.busy && !rowRect.rowBusy
                tooltipText: "Open console with remote-viewer"
                onClicked: root.requestSpice(rowRect)
              }

              Button {
                text: "Stop"
                bordered: true
                foreground: root.foreground
                fontFamily: root.fontFamily
                visible: rowRect.running
                enabled: !root.busy && !rowRect.rowBusy
                onClicked: { root.pendingStopVm = rowRect; root.stopDialog = true }
              }

              Button {
                text: "Start"
                bordered: true
                foreground: root.foreground
                fontFamily: root.fontFamily
                visible: !rowRect.running
                enabled: !root.busy && !rowRect.rowBusy
                onClicked: root.startVm(rowRect)
              }
            }



          }
        }
      }

      // ---- footer ----
      Text {
        width: parent.width
        text: root.statusText
        color: Qt.darker(root.foreground, 1.35)
        font.family: root.fontFamily
        font.pixelSize: Style.font.caption
        elide: Text.ElideRight
      }
    }

    ConfirmDialog {
      id: stopDialogBox
      anchors.fill: parent
      z: 10
      opened: root.stopDialog
      message: root.pendingStopVm
        ? "Stop '" + root.pendingStopVm.name + "'? Running work may be interrupted."
        : ""
      confirmText: "Stop VM"
      cancelText: "Cancel"
      background: root.background
      foreground: root.foreground
      scrim: Util.alpha(Color.background, 0.7)
      onConfirmed: { root.stopDialog = false; root.stopVm(root.pendingStopVm) }
      onCanceled: { root.stopDialog = false }
    }
  }
}
