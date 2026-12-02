// Unit tests for Model.js. Run: node test/model.test.js
const assert = require("node:assert/strict")
const test = require("node:test")
const M = require("../Model.js")

test("normalizeServer keeps scheme, host and port", () => {
  assert.equal(M.normalizeServer("http://127.0.0.1:13305/#/monitor/performance"), "http://127.0.0.1:13305")
  assert.equal(M.normalizeServer("  box.lan:8000 "), "http://box.lan:8000")
  assert.equal(M.normalizeServer("HTTPS://AI.Example.com/api/v1"), "https://ai.example.com")
  assert.equal(M.normalizeServer("http://[::1]:13305"), "http://[::1]:13305")
  assert.equal(M.normalizeServer("localhost"), "http://localhost")
})

test("normalizeServer refuses what is not an http server", () => {
  for (const bad of ["", null, undefined, "file:///etc/passwd", "javascript:alert(1)", "ftp://x",
    "http://user:pw@host", "http://host:99999", "http://-bad", "http://a b", "http://host:0"]) {
    assert.equal(M.normalizeServer(bad), "", String(bad))
  }
})

test("cleanStats bounds numbers and reads the live block", () => {
  const s = M.cleanStats({ tokens_per_second: 34.9, time_to_first_token: 0.19, request_count_total: 4,
    output_tokens_total: 66, live: { active_requests: 2, estimated_tokens_per_second: 41 } })
  assert.equal(s.tps, 34.9)
  assert.equal(s.active, 2)
  assert.equal(M.barSpeed(s), 41)
  assert.equal(M.barSpeed({ ...s, active: 0 }), 34.9)
  const bad = M.cleanStats({ tokens_per_second: "9", time_to_first_token: -1, live: "x", request_count_total: Infinity })
  assert.equal(bad.tps, 0)
  assert.equal(bad.ttft, 0)
  assert.equal(bad.active, 0)
  assert.equal(bad.requests, 0)
  assert.equal(M.cleanStats(null), null)
})

test("cleanSystemStats clamps percents and bounds the gpu list", () => {
  const gpus = Array.from({ length: 20 }, () => ({ name: "x".repeat(500), gpu_percent: 150, memory_used_gb: 3,
    memory_total_gb: 8, memory_type: "shared" }))
  const s = M.cleanSystemStats({ cpu_percent: 0.6, gpu_percent: 250, npu_percent: -3, memory_gb: 54.2, gpus })
  assert.equal(s.cpu, 0.6)
  assert.equal(s.gpu, 100)
  assert.equal(s.npu, 0)
  assert.equal(s.gpus.length, 8)
  assert.equal(s.gpus[0].name.length, 80)
  assert.equal(s.gpus[0].load, 100)
  assert.equal(s.gpus[0].shared, true)
})

test("cleanHealth keeps id-shaped models and passes other markup through as plain data", () => {
  const h = M.cleanHealth({ status: "ok", version: "<i>2026</i>", all_models_loaded: [
    { model_name: "llm-1", type: "<img src=https://example.invalid/t>", device: "gpu", status: "ready", is_streaming: true },
    { model_name: "", type: "llm" },
    { model_name: "qwen", pinned: true, loaded: true },
    "junk"
  ] })
  assert.equal(h.ok, true)
  assert.equal(h.version, "<i>2026</i>")
  assert.equal(h.models.length, 2)
  assert.equal(h.models[0].type, "<img src=https://example")
  assert.equal(h.models[0].busy, true)
  assert.equal(h.models[1].ready, true)
  assert.equal(h.models[1].pinned, true)
  assert.equal(M.cleanHealth({ all_models_loaded: Array(100).fill({ model_name: "m" }) }).models.length, 24)
})

test("cleanSystemInfo parses total memory and the NPU", () => {
  const i = M.cleanSystemInfo({ "Physical Memory": "125.07 GB", Processor: "Ryzen", devices: { amd_npu: { available: true } } })
  assert.equal(i.ramTotalGb, 125.07)
  assert.equal(i.hasNpu, true)
  assert.equal(M.cleanSystemInfo({ "Physical Memory": "lots" }).ramTotalGb, 0)
})

test("the lemon ripens with load", () => {
  assert.equal(M.load({ gpu: 12, npu: 40 }), 40)
  assert.equal(M.load(null), 0)
  assert.deepEqual([0, 4, 5, 24, 25, 59, 60, 84, 85, 100, 150].map(v => M.loadGrade(v, false)),
    [-1, -1, 0, 0, 1, 1, 2, 2, 3, 3, 3])
  assert.equal(M.loadGrade(0, true), 0)
  assert.equal(M.loadColor(-1, false), "")
  assert.equal(M.loadColor(1, false), "#e8c95a")
  assert.equal(M.loadColor(3, true), "#af4444")
})

test("cleanModelList keeps downloaded models with sane ids", () => {
  const list = M.cleanModelList({ data: [
    { id: "Qwen3.6-35B-A3B-GGUF", downloaded: true, recipe: "llamacpp", labels: ["custom", "chat", "vision", 7], size: 20.6 },
    { id: "not-here", downloaded: false },
    { id: "bad id; rm -rf", downloaded: true },
    { id: "kokoro-v1", downloaded: true, recipe: "kokoro", labels: ["tts"] },
    null
  ] })
  assert.deepEqual(list.map(m => m.id), ["Qwen3.6-35B-A3B-GGUF", "kokoro-v1"])
  assert.deepEqual(list[0].labels, ["custom", "chat", "vision"])
  assert.equal(M.cleanModelList({ data: Array(900).fill({ id: "m" }) }).length, 500)
  assert.deepEqual(M.cleanModelList("junk"), [])
})

test("loadOptions hides loaded models and describes the rest", () => {
  const catalog = M.cleanModelList({ data: [
    { id: "zeta", labels: ["custom", "chat", "vision"], size: 20.6 },
    { id: "Alpha", recipe: "kokoro", labels: [] },
    { id: "loaded-one", labels: ["chat"] }
  ] })
  const opts = M.loadOptions(catalog, [{ name: "loaded-one" }])
  assert.deepEqual(opts.map(o => o.value), ["Alpha", "zeta"])
  assert.equal(opts[0].description, "kokoro")
  assert.equal(opts[1].description, "21 GB · chat, vision")
})

test("errorMessage reads both Lemonade error shapes and never invents English", () => {
  assert.equal(M.errorMessage({ error: "Model not loaded: x" }), "Model not loaded: x")
  assert.equal(M.errorMessage({ error: { message: "nope\n  really" } }), "nope really")
  assert.equal(M.errorMessage(null), "")
  assert.equal(M.errorMessage({ error: 42 }), "")
  assert.equal(M.errorMessage({ error: "x".repeat(999) }).length, 200)
})

test("model names must look like ids before they are listed or sent back", () => {
  assert.ok(M.isModelId("Qwen3.6-35B-A3B-GGUF"))
  assert.ok(M.isModelId("halogen.halogen-qwen3.8-flash-next"))
  for (const bad of ["", "a b", "<img src=x>", "x\"y", "a".repeat(121), 7, null]) assert.ok(!M.isModelId(bad), String(bad))
  const h = M.cleanHealth({ all_models_loaded: [{ model_name: "<b>x</b>" }, { model_name: "ok-1" }] })
  assert.deepEqual(h.models.map(m => m.name), ["ok-1"])
})

test("modelOpCommand builds a non-redirecting curl POST for load and unload", () => {
  const load = M.modelOpCommand("http://127.0.0.1:13305/extra", "loading", "qwen-3")
  assert.equal(load[0], "curl")
  assert.equal(load[1], "-q")
  assert.ok(!load.includes("-L") && !load.includes("--location") && !load.includes("--location-trusted"))
  assert.equal(load[load.indexOf("--max-redirs") + 1], "0")
  assert.equal(load[load.indexOf("--proto") + 1], "=http,https")
  assert.equal(load[load.indexOf("--data-raw") + 1], '{"model_name":"qwen-3"}')
  assert.equal(load[load.length - 2], "--")
  assert.equal(load[load.length - 1], "http://127.0.0.1:13305/api/v1/load")

  const unload = M.modelOpCommand("http://[::1]:13305", "unloading", "qwen-3")
  assert.ok(unload.includes("-g"))
  assert.equal(unload[unload.length - 1], "http://[::1]:13305/api/v1/unload")

  assert.equal(M.modelOpCommand("file:///etc/passwd", "loading", "qwen-3"), null)
  assert.equal(M.modelOpCommand("http://127.0.0.1:13305", "delete", "qwen-3"), null)
  assert.equal(M.modelOpCommand("http://127.0.0.1:13305", "loading", "bad id"), null)
})

test("parseCurlResponse extracts status, parses 4xx/5xx JSON and ignores redirect bodies", () => {
  assert.deepEqual(M.parseCurlResponse('{"status":"ok"}\n200', 0), { status: 200, data: null })
  assert.deepEqual(M.parseCurlResponse('{"error":"redirected"}\n307', 0), { status: 307, data: null })
  assert.deepEqual(M.parseCurlResponse('{"error":"not found"}\n404', 0), { status: 404, data: { error: "not found" } })
  assert.deepEqual(M.parseCurlResponse("not json\n500", 0), { status: 500, data: null })
  assert.deepEqual(M.parseCurlResponse("anything\n200", 28), { status: 0, data: null })
  assert.deepEqual(M.parseCurlResponse("no-status", 0), { status: 0, data: null })
})

test("push keeps the newest samples", () => {
  assert.deepEqual(M.push([1, 2, 3], 4, 3), [2, 3, 4])
  assert.deepEqual(M.push(null, "x", 3), [0])
})

test("compact shortens big counts", () => {
  assert.equal(M.compact(823), "823")
  assert.equal(M.compact(1234), "1.2K")
  assert.equal(M.compact(250000), "250K")
  assert.equal(M.compact(3.2e9), "3.2B")
})
