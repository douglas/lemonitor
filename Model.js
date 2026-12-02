// Pure helpers for Lemonitor. No QML here, so node can test them:
// node test/model.test.js
//
// Every response comes from a server the user typed in, so it is untrusted:
// keep only well-formed fields, bounded in size and count.

var DEFAULT_SERVER = "http://127.0.0.1:13305"
var MAX_TEXT = 120
var MAX_MODELS = 24
var MAX_GPUS = 8
var MAX_BIG = 1e15

// Turn what the user typed (or pasted from the browser, like
// "127.0.0.1:13305/#/monitor/performance") into "scheme://host[:port]".
// Only http and https; "" when it does not look like a server address.
function normalizeServer(raw) {
  var s = String(raw === undefined || raw === null ? "" : raw).trim()
  if (s === "") return ""
  if (!/^[a-z][a-z0-9+.-]*:\/\//i.test(s)) s = "http://" + s
  var m = /^(https?):\/\/([A-Za-z0-9.-]+|\[[0-9A-Fa-f:.]+\])(?::(\d{1,5}))?(?:[/?#].*)?$/i.exec(s)
  if (!m) return ""
  var host = m[2].toLowerCase()
  if (host.length > 253 || /^[.-]|[.-]$/.test(host)) return ""
  var port = m[3] ? Number(m[3]) : 0
  if (m[3] && (port < 1 || port > 65535)) return ""
  return m[1].toLowerCase() + "://" + host + (m[3] ? ":" + port : "")
}

function text(value, max) {
  return typeof value === "string" ? value.slice(0, max || MAX_TEXT) : ""
}

function num(value, max) {
  var n = Number(value)
  if (typeof value !== "number" || !isFinite(n) || n < 0) return 0
  return Math.min(n, max === undefined ? MAX_BIG : max)
}

function percent(value) {
  return num(value, 100)
}

// GET /api/v1/system-stats
function cleanSystemStats(raw) {
  if (!raw || typeof raw !== "object") return null
  var gpus = Array.isArray(raw.gpus) ? raw.gpus.slice(0, MAX_GPUS) : []
  return {
    cpu: percent(raw.cpu_percent),
    gpu: percent(raw.gpu_percent),
    npu: percent(raw.npu_percent),
    ramGb: num(raw.memory_gb, 1e6),
    vramGb: num(raw.vram_gb, 1e6),
    gpus: gpus.filter(function(g) { return g && typeof g === "object" }).map(function(g) {
      return {
        name: text(g.name, 80),
        load: percent(g.gpu_percent),
        usedGb: num(g.memory_used_gb, 1e6),
        totalGb: num(g.memory_total_gb, 1e6),
        shared: g.memory_type === "shared"
      }
    })
  }
}

// GET /api/v1/stats: the last request's numbers plus running totals.
function cleanStats(raw) {
  if (!raw || typeof raw !== "object") return null
  var live = raw.live && typeof raw.live === "object" ? raw.live : {}
  return {
    tps: num(raw.tokens_per_second, 1e6),
    ttft: num(raw.time_to_first_token, 1e6),
    inputTokens: num(raw.input_tokens),
    outputTokens: num(raw.output_tokens),
    requests: num(raw.request_count_total),
    inputTotal: num(raw.input_tokens_total),
    outputTotal: num(raw.output_tokens_total),
    promptTotal: num(raw.prompt_tokens_total),
    cacheTotal: num(raw.cache_tokens_total),
    active: Math.floor(num(live.active_requests, 1e6)),
    liveTps: num(live.estimated_tokens_per_second, 1e6)
  }
}

// GET /api/v1/health: server version and the loaded models.
function cleanHealth(raw) {
  if (!raw || typeof raw !== "object") return null
  var list = Array.isArray(raw.all_models_loaded) ? raw.all_models_loaded.slice(0, MAX_MODELS) : []
  return {
    ok: raw.status === "ok",
    version: text(raw.version, 40),
    models: list.filter(function(m) { return m && isModelId(m.model_name) }).map(function(m) {
      return {
        name: text(m.model_name),
        type: text(m.type, 24),
        device: text(m.device, 24),
        recipe: text(m.recipe, 24),
        ready: m.status === "ready" || (m.status === undefined && m.loaded === true),
        busy: m.is_busy === true || m.is_streaming === true,
        pinned: m.pinned === true,
        context: Math.floor(num(m.max_context_window, 1e9))
      }
    })
  }
}

// GET /api/v1/system-info, read once per server: what the machine is.
function cleanSystemInfo(raw) {
  if (!raw || typeof raw !== "object") return null
  var mem = /^([\d.]+)\s*GB$/i.exec(text(raw["Physical Memory"], 40))
  var devices = raw.devices && typeof raw.devices === "object" ? raw.devices : {}
  var npu = devices.amd_npu && typeof devices.amd_npu === "object" ? devices.amd_npu : {}
  return {
    processor: text(raw.Processor),
    os: text(raw["OS Version"]),
    ramTotalGb: mem ? num(Number(mem[1]), 1e6) : 0,
    hasNpu: npu.available === true
  }
}

var MAX_CATALOG = 500

// Model names are sent back to the server in load/unload requests, so only
// names shaped like Lemonade's ids are kept: no spaces, quotes or markup.
function isModelId(value) {
  return typeof value === "string" && value.length <= MAX_TEXT && /^[\w.:\/@+-]+$/.test(value)
}

// GET /api/v1/models: the downloaded models that can be loaded.
function cleanModelList(raw) {
  var list = raw && Array.isArray(raw.data) ? raw.data.slice(0, MAX_CATALOG) : []
  return list.filter(function(m) {
    return m && m.downloaded !== false && isModelId(m.id)
  }).map(function(m) {
    var labels = Array.isArray(m.labels) ? m.labels : []
    return {
      id: text(m.id),
      recipe: text(m.recipe, 24),
      labels: labels.filter(function(l) { return typeof l === "string" }).slice(0, 8).map(function(l) { return l.slice(0, 24) }),
      sizeGb: num(m.size, 1e5)
    }
  })
}

// Picker options: models not loaded yet, sorted by name.
// formatNumber follows the shell language.
function loadOptions(catalog, loaded, formatNumber) {
  var fmt = formatNumber || function(v, d) { return v.toFixed(d) }
  var have = Object.create(null)
  ;(loaded || []).forEach(function(m) { have[m.name] = true })
  return (catalog || []).filter(function(m) { return !have[m.id] }).sort(function(a, b) {
    return a.id.toLowerCase() < b.id.toLowerCase() ? -1 : 1
  }).map(function(m) {
    var bits = []
    if (m.sizeGb > 0) bits.push(fmt(m.sizeGb, m.sizeGb >= 10 ? 0 : 1) + " GB")
    var tags = m.labels.filter(function(l) { return l !== "custom" && l !== "hot" })
    if (tags.length > 0) bits.push(tags.slice(0, 3).join(", "))
    else if (m.recipe !== "") bits.push(m.recipe)
    return { value: m.id, label: m.id, description: bits.join(" · ") }
  })
}

// Lemonade errors come as {"error": "text"} or {"error": {"message": "text"}}.
// "" when there is none; the panel then says so in the shell's language.
function errorMessage(raw) {
  var e = raw && raw.error
  var msg = typeof e === "string" ? e : (e && typeof e.message === "string" ? e.message : "")
  return msg.replace(/\s+/g, " ").trim().slice(0, 200)
}

// A load/unload request still running after this long is given up on: a
// large model can take minutes to load, but not a quarter of an hour.
var MODEL_OP_TIMEOUT_MS = 15 * 60 * 1000
var MODEL_OP_MAX_BYTES = 65536

// Build the curl argv for POST /api/v1/load or /api/v1/unload. Uses curl
// instead of QML XMLHttpRequest so redirects are never followed to another
// server; -q ignores any user .curlrc that might enable --location.
function modelOpCommand(server, op, name) {
  var target = normalizeServer(server)
  if (target === "" || (op !== "loading" && op !== "unloading") || !isModelId(name)) return null
  var path = op === "loading" ? "/api/v1/load" : "/api/v1/unload"
  return [
    "curl", "-q", "-sS", "-g",
    "--proto", "=http,https",
    "--max-redirs", "0",
    "--max-filesize", String(MODEL_OP_MAX_BYTES),
    "--connect-timeout", "10",
    "--max-time", String(Math.ceil(MODEL_OP_TIMEOUT_MS / 1000)),
    "-X", "POST",
    "-H", "Content-Type: application/json",
    "--data-raw", JSON.stringify({ model_name: name }),
    "-w", "\n%{http_code}",
    "--",
    target + path
  ]
}

// Parse curl stdout produced with -w "\n%{http_code}". Only 4xx/5xx bodies
// are parsed for an error message; 3xx redirects are reported by status alone.
function parseCurlResponse(stdout, exitCode) {
  if (exitCode !== 0) return { status: 0, data: null }
  var raw = typeof stdout === "string" ? stdout : ""
  var m = /\n(\d{3})$/.exec(raw)
  if (!m) return { status: 0, data: null }
  var status = Number(m[1])
  if (status < 100 || status > 599) return { status: 0, data: null }
  var body = raw.slice(0, m.index)
  var data = null
  if (status >= 400 && body.length <= MODEL_OP_MAX_BYTES) {
    try { data = JSON.parse(body) } catch (e) {}
  }
  return { status: status, data: data }
}

// Append a sample and keep the newest `cap`.
function push(list, value, cap) {
  var out = (Array.isArray(list) ? list : []).concat([Number(value) || 0])
  return out.length > cap ? out.slice(out.length - cap) : out
}

// What the bar shows: live speed while generating, else the last request's.
function barSpeed(stats) {
  if (!stats) return 0
  return stats.active > 0 && stats.liveTps > 0 ? stats.liveTps : stats.tps
}

// How busy the server is, 0-100: the busier of its GPU and NPU.
function load(sys) {
  return sys ? Math.max(sys.gpu, sys.npu) : 0
}

// The lemon ripens with load: -1 idle (bar colour), then green, yellow,
// orange, red. A running request always shows at least green.
function loadGrade(value, generating) {
  var n = Math.round(Math.max(0, Math.min(100, Number(value) || 0)))
  if (n < 5) return generating ? 0 : -1
  return n < 25 ? 0 : (n < 60 ? 1 : (n < 85 ? 2 : 3))
}

var LOAD_DARK = ["#72ca9b", "#e8c95a", "#da9c6c", "#d67471"]
var LOAD_LIGHT = ["#277944", "#8a6d00", "#9c6019", "#af4444"]

// "" means "use the bar's own colour".
function loadColor(grade, lightTheme) {
  if (grade < 0 || grade > 3) return ""
  return (lightTheme ? LOAD_LIGHT : LOAD_DARK)[grade]
}

// 1234 -> "1.2K", for token totals. formatNumber follows the shell language.
function compact(value, formatNumber) {
  var fmt = formatNumber || function(v, d) { return v.toFixed(d) }
  var n = Number(value) || 0
  var units = [[1e12, "T"], [1e9, "B"], [1e6, "M"], [1e3, "K"]]
  for (var i = 0; i < units.length; i++) {
    if (n >= units[i][0]) return fmt(n / units[i][0], n / units[i][0] >= 100 ? 0 : 1) + units[i][1]
  }
  return fmt(Math.round(n), 0)
}

// Same as Omastats: snap graph bars to the window's device pixels.
function deviceScale(window) {
  var ratio = window ? Number(window.devicePixelRatio) : 0
  return ratio > 0 ? ratio : 1
}

if (typeof module !== "undefined") {
  module.exports = {
    DEFAULT_SERVER: DEFAULT_SERVER,
    normalizeServer: normalizeServer,
    cleanSystemStats: cleanSystemStats,
    cleanStats: cleanStats,
    cleanHealth: cleanHealth,
    cleanSystemInfo: cleanSystemInfo,
    cleanModelList: cleanModelList,
    loadOptions: loadOptions,
    errorMessage: errorMessage,
    isModelId: isModelId,
    MODEL_OP_TIMEOUT_MS: MODEL_OP_TIMEOUT_MS,
    MODEL_OP_MAX_BYTES: MODEL_OP_MAX_BYTES,
    modelOpCommand: modelOpCommand,
    parseCurlResponse: parseCurlResponse,
    push: push,
    barSpeed: barSpeed,
    load: load,
    loadGrade: loadGrade,
    loadColor: loadColor,
    compact: compact
  }
}
