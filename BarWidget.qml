pragma ComponentBehavior: Bound

import QtQuick
import Quickshell
import Quickshell.Io
import qs.Ui
import qs.Commons
import qs.Commons as Commons
import "Model.js" as Model
import "ui" as UI

// Lemonitor: a bar lemon and panel for one Lemonade server, like the
// server's own Monitor > Performance page. It polls three read-only JSON
// endpoints (/api/v1/stats, /api/v1/system-stats, /api/v1/health), reads
// /api/v1/system-info once per server and /api/v1/models when the panel
// opens. The only writes are /api/v1/load and /api/v1/unload, sent when the
// user picks a model or presses its unload button. The server address is a
// per-widget setting, so add the widget twice to watch two servers.
// With backgroundPolling off it polls only while the panel is open.
Panel {
  id: root
  moduleName: "io.github.douglas.lemonitor"
  // No IPC target of its own: several copies would share one name. Open and
  // close it like any widget: omarchy-shell shell summon|hide <id>.
  ipcTarget: ""

  Commons.Translations { id: strings; directory: Qt.resolvedUrl("i18n") }

  readonly property int maxBytes: 4 * 1024 * 1024
  readonly property int historyCap: 300
  readonly property string server: Model.normalizeServer(setting("serverUrl", Model.DEFAULT_SERVER))
  readonly property real refreshSeconds: Math.max(0.5, Math.min(60, Number(setting("refreshSeconds", 2)) || 2))
  readonly property bool backgroundPolling: setting("backgroundPolling", true) !== false
  // Polling is off while the panel is closed: the bar shows a plain lemon.
  readonly property bool paused: !backgroundPolling && !opened
  readonly property color foreground: Commons.Color.popups.text
  // strings.tn() reads every catalog layer and throws until all have loaded.
  readonly property bool i18nReady: !!(strings.englishStrings && strings.baseStrings && strings.languageStrings)
  readonly property string fontFamily: bar ? bar.fontFamily : Style.font.family

  property var stats: null
  property var sys: null
  property var health: null
  property var info: null
  property bool online: false
  property bool everConnected: false
  property var tpsHistory: []
  property var gpuHistory: []
  property var pending: ({})
  property bool editing: false
  // Downloaded models, read when the panel opens and after a load or unload.
  property var catalog: []
  // Model name -> { op: "loading" | "unloading", started, proc } while a request runs.
  property var modelOps: ({})
  // The last failed request, { op, name, message }; worded in a binding so
  // it follows a language switch.
  property var modelFailure: null

  readonly property real speed: Model.barSpeed(stats)
  readonly property bool generating: online && !!stats && stats.active > 0
  readonly property var models: health ? health.models : []
  readonly property real load: online ? Model.load(sys) : 0
  readonly property bool lightTheme: Commons.Color.bar.background.hslLightness > 0.5
  readonly property string loadHex: online && !paused ? Model.loadColor(Model.loadGrade(load, generating), lightTheme) : ""
  readonly property color barColor: loadHex !== "" ? loadHex : (bar ? bar.barForeground : Commons.Color.foreground)
  readonly property color heroColor: loadHex !== "" ? loadHex : foreground

  function fmt(value, decimals) { return Commons.I18n.formatNumber(value, decimals) }
  function gb(value) { return fmt(value, value >= 100 ? 0 : 1) }

  // ------------------------------------------------------------ polling

  // GET server + path; onData(parsed or null). Bounded by size and by
  // `refreshSeconds * 3`, and dropped if the server changed meanwhile.
  function fetchJson(path, onData) {
    let target = root.server
    if (target === "") return
    let old = pending[path]
    if (old) {
      if (Date.now() - old.started < Math.max(5000, refreshSeconds * 3000)) return
      old.xhr.abort()
    }
    let xhr = new XMLHttpRequest()
    let entry = { xhr: xhr, started: Date.now() }
    let done = false
    let finish = function(data) {
      if (done) return
      done = true
      if (pending[path] === entry) delete pending[path]
      if (target === root.server) onData(data)
    }
    xhr.onreadystatechange = function() {
      if (xhr.readyState === XMLHttpRequest.LOADING && xhr.responseText.length > root.maxBytes) {
        xhr.abort()
        finish(null)
        return
      }
      if (xhr.readyState !== XMLHttpRequest.DONE) return
      let data = null
      if (xhr.status === 200 && xhr.responseText.length <= root.maxBytes) {
        try { data = JSON.parse(xhr.responseText) } catch (e) {}
      }
      finish(data)
    }
    pending[path] = entry
    xhr.open("GET", target + path)
    xhr.send()
  }

  function poll() {
    fetchJson("/api/v1/health", function(data) {
      let next = Model.cleanHealth(data)
      if (next) root.health = next
      root.online = next !== null
      if (next) {
        root.everConnected = true
        if (!root.info) fetchJson("/api/v1/system-info", function(d) { root.info = Model.cleanSystemInfo(d) })
      }
    })
    fetchJson("/api/v1/stats", function(data) {
      let next = Model.cleanStats(data)
      if (!next) return
      root.stats = next
      root.tpsHistory = Model.push(root.tpsHistory, next.active > 0 ? next.liveTps : 0, root.historyCap)
    })
    fetchJson("/api/v1/system-stats", function(data) {
      let next = Model.cleanSystemStats(data)
      if (!next) return
      root.sys = next
      root.gpuHistory = Model.push(root.gpuHistory, next.gpu, root.historyCap)
    })
  }

  // ------------------------------------------------------------ models

  function fetchCatalog() {
    fetchJson("/api/v1/models", function(data) {
      if (data) root.catalog = Model.cleanModelList(data)
    })
  }

  function setOp(name, entry) {
    let next = {}
    for (let k in modelOps) if (k !== name) next[k] = modelOps[k]
    if (entry) next[name] = entry
    modelOps = next
  }

  function hasOp(name) {
    return Object.prototype.hasOwnProperty.call(modelOps, name)
  }

  function opFor(name) {
    return hasOp(name) ? modelOps[name].op : ""
  }

  Component {
    id: modelOpProcess
    Process {
      id: proc
      property string op: ""
      property string modelName: ""
      property string target: ""
      property bool cancelled: false
      property bool streamDone: false
      property bool exited: false
      property int exitCode: -1
      property string body: ""
      function maybeFinish() {
        if (!exited || !streamDone) return
        if (!cancelled && target === root.server) {
          root.finishModelRequest(op, modelName, body, exitCode)
        }
        destroy()
      }
      stdout: StdioCollector {
        waitForEnd: true
        onStreamFinished: {
          proc.body = text
          proc.streamDone = true
          proc.maybeFinish()
        }
      }
      onExited: function(code) {
        proc.exitCode = code
        proc.exited = true
        proc.maybeFinish()
      }
    }
  }

  function finishModelRequest(op, name, stdout, exitCode) {
    root.setOp(name, null)
    let res = Model.parseCurlResponse(stdout, exitCode)
    if (res.status < 200 || res.status >= 300) {
      root.modelFailure = { op: op, name: name, message: Model.errorMessage(res.data), status: res.status }
    }
    root.poll()
    root.fetchCatalog()
  }

  // POST {"model_name": name} to /api/v1/load or /api/v1/unload via curl with
  // redirects disabled, so a 3xx from the configured server can never forward
  // the action to another host. Loading a big model takes minutes, so it gets
  // MODEL_OP_TIMEOUT_MS (see expireModelOps) rather than the polling timeout.
  function modelRequest(op, name) {
    let target = root.server
    if (target === "" || hasOp(name)) return
    let cmd = Model.modelOpCommand(target, op, name)
    if (!cmd) return
    modelFailure = null
    let proc = modelOpProcess.createObject(root, {
      op: op,
      modelName: name,
      target: target,
      command: cmd
    })
    if (!proc) return
    setOp(name, { op: op, started: Date.now(), proc: proc })
    proc.running = true
  }

  // Give up on a load or unload that has run too long; stopping the process
  // reports it as failed through its exit handler.
  function expireModelOps() {
    for (let name in modelOps) {
      if (Date.now() - modelOps[name].started > Model.MODEL_OP_TIMEOUT_MS) modelOps[name].proc.running = false
    }
  }

  readonly property string modelFailureText: {
    let f = modelFailure
    if (!f) return ""
    let reason = f.message !== "" ? f.message
      : f.status > 0 ? strings.t("models.httpError").arg(f.status)
      : strings.t("models.noAnswer")
    let template = f.op === "loading" ? strings.t("models.loadFailed") : strings.t("models.unloadFailed")
    return template.arg(f.name).arg(reason)
  }

  function loadModel(name) { modelRequest("loading", name) }
  function unloadModel(name) { modelRequest("unloading", name) }

  // Models being loaded that the server does not list yet.
  readonly property var loadingRows: {
    let out = []
    for (let name in modelOps) {
      if (modelOps[name].op !== "loading") continue
      let listed = models.some(function(m) { return m.name === name })
      if (!listed) out.push(name)
    }
    return out
  }

  function resetData() {
    for (let p in pending) pending[p].xhr.abort()
    pending = ({})
    stats = null
    sys = null
    health = null
    info = null
    catalog = []
    for (let name in modelOps) {
      modelOps[name].proc.cancelled = true
      modelOps[name].proc.running = false
    }
    modelOps = ({})
    modelFailure = null
    online = false
    everConnected = false
    tpsHistory = []
    gpuHistory = []
  }

  onServerChanged: {
    resetData()
    if (!paused) poll()
  }

  Timer {
    interval: Math.round(root.refreshSeconds * 1000)
    running: root.server !== "" && !root.paused
    repeat: true
    triggeredOnStart: true
    onTriggered: {
      root.poll()
      root.expireModelOps()
    }
  }

  // ------------------------------------------------------------ settings

  // Save one setting on this copy of the widget in shell.json.
  function persist(key, value) {
    let next = {}
    for (let k in settings) next[k] = settings[k]
    next[key] = value
    settings = next
    if (!bar || !bar.shell) return
    let registry = bar.shell.pluginRegistry
    let where = locateSelf()
    if (registry && where && typeof registry.setBarWidget === "function") {
      let error = registry.setBarWidget(moduleName, key, value, where)
      if (!error) return
      console.warn("lemonitor: per-widget setting failed, falling back:", error)
    }
    if (typeof bar.shell.updateEntryInline === "function") {
      let entry = { id: moduleName }
      for (let e in next) if (e !== "id") entry[e] = next[e]
      bar.shell.updateEntryInline(moduleName, entry)
    }
  }

  function locateSelf() {
    if (!bar || typeof bar.layoutEntries !== "function" || !Array.isArray(bar.moduleSlots)) return null
    for (let i = 0; i < bar.moduleSlots.length; i++) {
      let slot = bar.moduleSlots[i]
      if (!slot || slot.activeItem !== root) continue
      let region = String(slot.region || "")
      let index = bar.layoutEntries(region).indexOf(slot.entry)
      return index === -1 ? null : { section: region, index: index }
    }
    return null
  }

  function saveServer(typed) {
    let value = Model.normalizeServer(typed)
    if (value === "") return false
    editing = false
    if (value !== server) persist("serverUrl", value)
    return true
  }

  // The server field fills itself and takes focus when this turns on.
  function startEditing() {
    editing = false
    editing = true
  }

  function openWebMonitor() {
    if (server === "") return
    Quickshell.execDetached(["omarchy-launch-browser", server + "/#/monitor/performance"])
    close()
  }

  onOpenedChanged: {
    if (opened) fetchCatalog()
    else editing = false
  }

  // ------------------------------------------------------------ bar

  implicitWidth: button.implicitWidth
  implicitHeight: button.implicitHeight

  WidgetButton {
    id: button
    anchors.fill: parent
    bar: root.bar
    // A lemon (fa-lemon) that ripens from the bar colour to red with load.
    text: ""
    foreground: root.barColor
    dimmed: !root.online && !root.paused
    tooltipText: root.paused ? strings.t("tooltip.paused").arg(root.server)
      : !root.online ? strings.t("tooltip.offline").arg(root.server)
      : root.generating && root.i18nReady ? strings.tn("tooltip.generating", root.stats.active).arg(root.server)
        .arg(Commons.I18n.formatNumber(root.stats.active)).arg(root.fmt(root.load, 0))
      : strings.t("tooltip.idle").arg(root.server).arg(root.fmt(root.load, 0))
    onPressed: function(b) {
      if (b === Qt.RightButton) root.openWebMonitor()
      else if (b === Qt.MiddleButton) root.poll()
      else root.toggle()
    }
  }

  // ------------------------------------------------------------ panel

  KeyboardPanel {
    id: panel
    anchorItem: button
    owner: root
    bar: root.bar
    open: root.opened
    focusTarget: panel.loadedContent
    contentWidth: panel.fittedContentWidth(Style.space(420))
    contentHeight: panel.fittedContentHeight(panel.loadedContentHeight)

    // Built when the panel opens, so a closed panel costs nothing.
    content: PanelKeyCatcher {
      id: keys
      implicitHeight: column.implicitHeight
      anchors.fill: parent
      blocked: serverField.activeFocus || loadPicker.popupOpen
      onCloseRequested: root.close()
      onTabRequested: function(direction) { root.switchPanel(direction) }
      onTextKey: function(t) {
        if (t === "r") root.poll()
        else if (t === "e") root.startEditing()
        else if (t === "o") root.openWebMonitor()
        else if (t === "l" && root.online) loadPicker.open()
      }

      Column {
        id: column
        width: parent.width
        spacing: Style.space(10)

        PanelHero {
          width: parent.width
          foreground: root.foreground
          fontFamily: root.fontFamily
          iconComponent: Text {
            textFormat: Text.PlainText
            text: ""
            color: root.heroColor
            opacity: root.online ? 1 : 0.5
            font.family: root.fontFamily
            font.pixelSize: Style.font.display
          }
          title: root.server !== "" ? root.server : strings.t("hero.noServer")
          meta: !root.online
            ? (root.everConnected ? strings.t("hero.lost") : strings.t("hero.offline"))
            : !root.i18nReady ? ""
            : root.health && root.health.version !== ""
              ? strings.tn("hero.onlineVersion", root.models.length).arg(root.health.version)
                .arg(Commons.I18n.formatNumber(root.models.length))
              : strings.tn("hero.online", root.models.length).arg(Commons.I18n.formatNumber(root.models.length))
          trailingControl: Row {
            spacing: Style.space(2)
            PanelActionButton {
              iconText: "󰏫"
              tooltipText: strings.t("hero.edit")
              foreground: root.foreground
              fontFamily: root.fontFamily
              onClicked: root.editing ? (root.editing = false) : root.startEditing()
            }
            PanelActionButton {
              iconText: "󰖟"
              tooltipText: strings.t("hero.openWeb")
              foreground: root.foreground
              fontFamily: root.fontFamily
              enabled: root.server !== ""
              onClicked: root.openWebMonitor()
            }
          }
        }

        // Server address. Accepts what the browser shows, including a
        // "#/monitor/performance" tail, and keeps only scheme://host:port.
        Column {
          visible: root.editing || root.server === ""
          width: parent.width
          spacing: Style.space(4)

          TextField {
            id: serverField
            width: parent.width
            foreground: root.foreground
            placeholderText: Model.DEFAULT_SERVER
            inputMethodHints: Qt.ImhUrlCharactersOnly | Qt.ImhNoAutoUppercase
            onAccepted: if (!root.saveServer(text)) invalidNote.visible = true
            onTextEdited: invalidNote.visible = false
            Keys.onEscapePressed: { root.editing = false; keys.forceActiveFocus() }
            Connections {
              target: root
              function onEditingChanged() {
                if (!root.editing) return
                serverField.text = root.server
                invalidNote.visible = false
                Qt.callLater(function() { serverField.forceActiveFocus(); serverField.selectAll() })
              }
            }
          }

          Text {
            id: invalidNote
            visible: false
            textFormat: Text.PlainText
            width: parent.width
            text: strings.t("server.invalid")
            color: Commons.Color.urgent
            font.family: root.fontFamily
            font.pixelSize: Style.font.caption
            wrapMode: Text.WordWrap
          }

          Text {
            textFormat: Text.PlainText
            width: parent.width
            text: strings.t("server.hint")
            color: root.foreground
            opacity: 0.55
            font.family: root.fontFamily
            font.pixelSize: Style.font.caption
            wrapMode: Text.WordWrap
          }
        }

        // ------------------------------------------------ inference
        UI.Card {
          visible: root.online && !!root.stats
          foreground: root.foreground

          UI.CardHeader {
            title: strings.t("inference.title")
            detail: root.generating && root.i18nReady
              ? strings.tn("inference.active", root.stats.active).arg(Commons.I18n.formatNumber(root.stats.active))
              : strings.t("inference.idle")
            foreground: root.foreground
            fontFamily: root.fontFamily
          }

          Row {
            width: parent.width
            UI.BigStat {
              width: parent.width / 3
              value: root.stats ? root.fmt(root.speed, 1) : ""
              unit: strings.t("unit.tps")
              label: root.generating ? strings.t("inference.liveSpeed") : strings.t("inference.lastSpeed")
              foreground: root.foreground
              fontFamily: root.fontFamily
            }
            UI.BigStat {
              width: parent.width / 3
              value: root.stats ? root.fmt(root.stats.ttft, 2) : ""
              unit: strings.t("unit.seconds")
              label: strings.t("inference.ttft")
              foreground: root.foreground
              fontFamily: root.fontFamily
            }
            UI.BigStat {
              width: parent.width / 3
              value: root.stats ? Model.compact(root.stats.requests, root.fmt) : ""
              label: strings.t("inference.requests")
              foreground: root.foreground
              fontFamily: root.fontFamily
            }
          }

          UI.HistoryGraph {
            width: parent.width
            height: Style.space(48)
            series: [root.tpsHistory]
            colors: [Commons.Color.accent]
            floor: 10
          }

          UI.StatRow {
            label: strings.t("inference.lastRequest")
            value: root.stats
              ? strings.t("inference.inOut").arg(Model.compact(root.stats.inputTokens, root.fmt))
                .arg(Model.compact(root.stats.outputTokens, root.fmt))
              : ""
            unit: strings.t("unit.tokens")
            foreground: root.foreground
            fontFamily: root.fontFamily
          }
        }

        // ------------------------------------------------ hardware
        UI.Card {
          visible: root.online && !!root.sys
          foreground: root.foreground

          UI.CardHeader {
            title: strings.t("hardware.title")
            detail: root.info ? root.info.processor : ""
            foreground: root.foreground
            fontFamily: root.fontFamily
          }

          UI.HistoryGraph {
            width: parent.width
            height: Style.space(48)
            series: [root.gpuHistory]
            colors: [Commons.Color.accent]
            ceiling: 100
          }

          UI.StatRow {
            label: strings.t("hardware.gpu")
            value: root.sys ? root.fmt(root.sys.gpu, 0) : ""
            unit: "%"
            dot: Commons.Color.accent
            foreground: root.foreground
            fontFamily: root.fontFamily
            trailing: Component { UI.MiniRing { value: root.sys ? root.sys.gpu / 100 : 0; foreground: root.foreground } }
          }
          UI.StatRow {
            label: strings.t("hardware.cpu")
            value: root.sys ? root.fmt(root.sys.cpu, 0) : ""
            unit: "%"
            foreground: root.foreground
            fontFamily: root.fontFamily
            trailing: Component { UI.MiniRing { value: root.sys ? root.sys.cpu / 100 : 0; foreground: root.foreground } }
          }
          UI.StatRow {
            visible: !!root.info && root.info.hasNpu
            label: strings.t("hardware.npu")
            value: root.sys ? root.fmt(root.sys.npu, 0) : ""
            unit: "%"
            foreground: root.foreground
            fontFamily: root.fontFamily
            trailing: Component { UI.MiniRing { value: root.sys ? root.sys.npu / 100 : 0; foreground: root.foreground } }
          }
          UI.StatRow {
            label: strings.t("hardware.ram")
            value: !root.sys ? ""
              : root.info && root.info.ramTotalGb > 0
                ? strings.t("hardware.ofTotal").arg(root.gb(root.sys.ramGb)).arg(root.gb(root.info.ramTotalGb))
                : root.gb(root.sys.ramGb)
            unit: "GB"
            foreground: root.foreground
            fontFamily: root.fontFamily
            trailing: Component {
              UI.MiniRing {
                value: root.sys && root.info && root.info.ramTotalGb > 0 ? root.sys.ramGb / root.info.ramTotalGb : 0
                foreground: root.foreground
              }
            }
          }
          Repeater {
            model: root.sys ? root.sys.gpus : []
            UI.StatRow {
              id: gpuRow
              required property var modelData
              width: parent.width
              label: modelData.shared ? strings.t("hardware.gpuMemoryShared") : strings.t("hardware.vram")
              detail: root.sys.gpus.length > 1 ? modelData.name : ""
              value: modelData.totalGb > 0
                ? strings.t("hardware.ofTotal").arg(root.gb(modelData.usedGb)).arg(root.gb(modelData.totalGb))
                : root.gb(modelData.usedGb)
              unit: "GB"
              foreground: root.foreground
              fontFamily: root.fontFamily
              trailing: Component {
                UI.MiniRing {
                  value: gpuRow.modelData.totalGb > 0 ? gpuRow.modelData.usedGb / gpuRow.modelData.totalGb : 0
                  foreground: root.foreground
                }
              }
            }
          }
        }

        // ------------------------------------------------ models
        UI.Card {
          visible: root.online
          foreground: root.foreground

          UI.CardHeader {
            title: strings.t("models.title")
            detail: Commons.I18n.formatNumber(root.models.length)
            foreground: root.foreground
            fontFamily: root.fontFamily
          }

          Text {
            visible: root.models.length === 0 && root.loadingRows.length === 0
            textFormat: Text.PlainText
            width: parent.width
            text: strings.t("models.none")
            color: root.foreground
            opacity: 0.55
            font.family: root.fontFamily
            font.pixelSize: Style.font.bodySmall
          }

          Repeater {
            model: root.models
            UI.StatRow {
              id: modelRow
              required property var modelData
              readonly property string op: root.opFor(modelData.name)
              width: parent.width
              label: modelData.name
              detail: [modelData.type, modelData.device].filter(function(s) { return s !== "" && s !== "none" }).join(" · ")
              value: op === "unloading" ? strings.t("models.unloading")
                : modelData.busy ? strings.t("models.busy")
                : !modelData.ready ? strings.t("models.loading")
                : modelData.pinned ? strings.t("models.pinned")
                : strings.t("models.ready")
              boldValue: modelData.busy
              dot: modelData.busy ? Commons.Color.accent : "transparent"
              foreground: root.foreground
              fontFamily: root.fontFamily
              trailing: Component {
                PanelActionButton {
                  iconText: "\u{f01ea}"
                  tooltipText: strings.t("models.unload")
                  foreground: root.foreground
                  fontFamily: root.fontFamily
                  enabled: modelRow.op === ""
                  opacity: enabled ? 1 : 0.4
                  onClicked: root.unloadModel(modelRow.modelData.name)
                }
              }
            }
          }

          // Models whose load request is still running.
          Repeater {
            model: root.loadingRows
            UI.StatRow {
              required property var modelData
              width: parent.width
              label: modelData
              value: strings.t("models.loading")
              boldValue: false
              dot: Commons.Color.accent
              foreground: root.foreground
              fontFamily: root.fontFamily
            }
          }

          SearchableDropdown {
            id: loadPicker
            width: parent.width
            showLabel: false
            foreground: root.foreground
            fontFamily: root.fontFamily
            triggerLabel: strings.t("models.loadPicker")
            placeholderText: strings.t("models.search")
            emptyText: strings.t("models.noMatches")
            options: Model.loadOptions(root.catalog, root.models, root.fmt)
            value: ""
            onChanged: function(picked) {
              loadPicker.value = ""
              if (picked !== "") root.loadModel(picked)
            }
          }

          Text {
            visible: root.modelFailureText !== ""
            textFormat: Text.PlainText
            width: parent.width
            text: root.modelFailureText
            color: Commons.Color.urgent
            font.family: root.fontFamily
            font.pixelSize: Style.font.caption
            wrapMode: Text.WordWrap
          }
        }

        // ------------------------------------------------ tokens
        UI.Card {
          visible: root.online && !!root.stats
          foreground: root.foreground

          UI.CardHeader {
            title: strings.t("tokens.title")
            detail: strings.t("tokens.sinceStart")
            foreground: root.foreground
            fontFamily: root.fontFamily
          }
          UI.StatRow {
            label: strings.t("tokens.input")
            value: root.stats ? Model.compact(root.stats.inputTotal, root.fmt) : ""
            foreground: root.foreground
            fontFamily: root.fontFamily
          }
          UI.StatRow {
            label: strings.t("tokens.output")
            value: root.stats ? Model.compact(root.stats.outputTotal, root.fmt) : ""
            foreground: root.foreground
            fontFamily: root.fontFamily
          }
          UI.StatRow {
            label: strings.t("tokens.prompt")
            value: root.stats ? Model.compact(root.stats.promptTotal, root.fmt) : ""
            foreground: root.foreground
            fontFamily: root.fontFamily
          }
          UI.StatRow {
            label: strings.t("tokens.cached")
            value: root.stats ? Model.compact(root.stats.cacheTotal, root.fmt) : ""
            foreground: root.foreground
            fontFamily: root.fontFamily
          }
        }

        Text {
          visible: !root.online && root.server !== ""
          textFormat: Text.PlainText
          width: parent.width
          horizontalAlignment: Text.AlignHCenter
          topPadding: Style.space(6)
          bottomPadding: Style.space(6)
          text: strings.t("offline.help")
          color: root.foreground
          opacity: 0.55
          font.family: root.fontFamily
          font.pixelSize: Style.font.bodySmall
          wrapMode: Text.WordWrap
        }

        Text {
          textFormat: Text.PlainText
          width: parent.width
          horizontalAlignment: Text.AlignHCenter
          text: strings.t("panel.keys")
          color: root.foreground
          opacity: 0.4
          font.family: root.fontFamily
          font.pixelSize: Style.font.caption
          wrapMode: Text.WordWrap
        }
      }
    }
  }
}
