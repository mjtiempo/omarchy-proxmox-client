// Pure-JS helpers for the Omarchy Proxmox Client plugin.
// No Qt imports on purpose: this file is loaded from QML via `import "Model.js" as Proxmox`.

function normalizeHost(input) {
  var s = String(input || "").trim();
  if (!s) return "";
  var hasScheme = /^https?:\/\//i.test(s);
  if (!hasScheme) {
    // Append the default Proxmox API port only when the user gave host[:path]
    // without any port. "https://" is assumed for scheme-less input.
    var first = s.split("/")[0];
    if (first.indexOf(":") === -1) s = s + ":8006";
    s = "https://" + s;
  }
  // strip trailing slash
  s = s.replace(/\/+$/, "");
  return s;
}

// Active (running) VMs first, then by name, then by vmid.
function sortVms(a, b) {
  var ra = a.status === "running" ? 0 : 1;
  var rb = b.status === "running" ? 0 : 1;
  if (ra !== rb) return ra - rb;
  var an = String(a.name || "").toLowerCase();
  var bn = String(b.name || "").toLowerCase();
  if (an < bn) return -1;
  if (an > bn) return 1;
  return (a.vmid || 0) - (b.vmid || 0);
}

// Trim + truncate remote strings before they reach the UI/model.
function safeText(v, max) {
  var s = String(v == null ? "" : v);
  s = s.replace(/[\r\n\t]+/g, " ").trim();
  if (s.length > max) s = s.slice(0, max);
  return s;
}

function statusLabel(status) {
  if (status === "running") return "Running";
  if (status === "stopped") return "Stopped";
  if (status === "starting") return "Starting";
  if (status === "stopping") return "Stopping";
  if (status === "paused") return "Paused";
  if (status === "suspended") return "Suspended";
  return status ? String(status) : "Unknown";
}

// --- base64 encode (ASCII-safe: .vv files, spice URLs). JS strings are
// UTF-16, but server-generated .vv content is ASCII, so charCodeAt & 0xff
// is sufficient.
var B64 = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";

function base64Encode(str) {
  var out = [];
  for (var i = 0; i < str.length; i += 3) {
    var c1 = str.charCodeAt(i) & 0xff;
    var has2 = i + 1 < str.length;
    var has3 = i + 2 < str.length;
    var c2 = has2 ? str.charCodeAt(i + 1) & 0xff : 0;
    var c3 = has3 ? str.charCodeAt(i + 2) & 0xff : 0;
    var e1 = c1 >> 2;
    var e2 = ((c1 & 3) << 4) | (c2 >> 4);
    var e3 = has2 ? ((c2 & 15) << 2) | (c3 >> 6) : 64;
    var e4 = has3 ? (c3 & 63) : 64;
    out.push(
      B64.charAt(e1) + B64.charAt(e2) +
      (e3 === 64 ? "=" : B64.charAt(e3)) +
      (e4 === 64 ? "=" : B64.charAt(e4))
    );
  }
  return out.join("");
}

var __instCounter = 0;
function nextInstanceId() { return ++__instCounter }

function parseApi(out) {
  if (!out) return null;
  try {
    return JSON.parse(out);
  } catch (e) {
    return null;
  }
}

// curl runs with `-w "\n%{http_code}"`, so collected stdout ends with the
// HTTP status on its own line. Split it off. (curl exits 0 for a 401, so
// without this an API error looks like a success.)
function splitHttpStatus(out) {
  var s = String(out == null ? "" : out);
  var m = s.match(/\n(\d{3})\s*$/);
  if (!m) return { body: s, status: 0 };
  return { body: s.slice(0, m.index), status: parseInt(m[1], 10) };
}

// Build a virt-viewer .vv file from a PVE >= 8.0 `spiceproxy` response.
// The response IS the complete console descriptor, and the format matches
// what the PVE web UI writes: one [virt-viewer] section, values verbatim,
// and the ca certificate kept on a single line with its literal backslash-n
// sequences (virt-viewer decodes them).
function vvFromSpiceResponse(d) {
  var lines = ["[virt-viewer]"];
  var keys = [
    "release-cursor", "password", "toggle-fullscreen", "tls-port",
    "host-subject", "proxy", "ca", "secure-attention", "title",
    "delete-this-file", "type", "host"
  ];
  for (var i = 0; i < keys.length; i++) {
    var k = keys[i];
    var v = d[k];
    if (v !== undefined && v !== null && String(v) !== "") {
      // KeyFile directive injection: a real newline inside a value would
      // start a new key=value line. Flatten real line breaks to the literal
      // backslash-n form virt-viewer already decodes (the ca keeps its own
      // literal backslash-n sequences untouched).
      lines.push(k + "=" + String(v).replace(/[\r\n]+/g, "\\n").trim());
    }
  }
  return lines.join("\n") + "\n";
}

// Extract the host from an http(s) URL (proxy= value or the API base).
function hostFromUrl(url) {
  var m = String(url || "").match(/^https?:\/\/([^:/?#]+)/i);
  return m ? m[1] : "";
}

// Optional override: swap the hostname of the proxy= line in a .vv payload.
// Some setups have a cluster `spice_proxy` name that does not resolve from
// the client's network (e.g. pve.cluster.example vs pve.example.com).
function overrideProxyHost(vvText, host) {
  var h = String(host || "").trim();
  if (!h) return vvText;
  if (!/^[A-Za-z0-9._-]{1,253}$/.test(h)) return vvText;
  var out = String(vvText).replace(
    /^(proxy=http:\/\/)[^:/]+((?::\d+)?)/m,
    (match, prefix, port) => prefix + h + port
  );
  return out;
}
