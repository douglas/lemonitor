# Lemonitor

An [Omarchy](https://omarchy.org) bar widget that watches a [Lemonade](https://lemonade-server.ai) AI server, like the server's own **Monitor > Performance** page.

- **Bar:** a lemon that ripens with server load (the busier of GPU and NPU): bar colour when idle, then green, yellow, orange and red at 5, 25, 60 and 85%. It dims when the server stops answering; hover for the load and running requests.
- **Panel:** live and last speed, time to first token, request count, a speed history; GPU, CPU and NPU load with a GPU history; memory and VRAM; the loaded models (busy, pinned, ready) with an unload button each, and a searchable picker to load any downloaded model; token totals since the server started.

## Install

```sh
omarchy plugin add https://github.com/douglas/lemonitor.git --enable
```

## Usage

Click the lemon to open the panel. The first time, press `e` and type the server address, or paste it from the browser: `http://127.0.0.1:13305/#/monitor/performance` is fine, only scheme, host and port are kept.

| Input | Does |
| --- | --- |
| Left click | Open or close the panel |
| Right click / `o` | Open the server's web monitor |
| Middle click / `r` | Poll now |
| `l` | Load a model |
| `e` | Change the server |
| Escape | Close the panel |

From a script or keybinding: `omarchy-shell shell summon io.github.douglas.lemonitor '{}'` and `omarchy-shell shell hide io.github.douglas.lemonitor`.

## Configure

Move it in the bar:

```sh
omarchy bar move io.github.douglas.lemonitor --section center
```

Add the widget again to watch a second server; each copy keeps its own settings.

| Key | Default | Meaning |
| --- | --- | --- |
| `serverUrl` | `http://127.0.0.1:13305` | Lemonade server to watch (http or https) |
| `refreshSeconds` | `2` | Poll interval |
| `backgroundPolling` | `true` | Poll while the panel is closed, so the lemon shows the load. Off: poll only while the panel is open |

## Remove

```sh
omarchy plugin remove io.github.douglas.lemonitor
```

## Network access and privileges

Lemonitor runs inside the Omarchy shell with your user's permissions. It starts `curl` (with redirects disabled) when you load or unload a model, and your browser when you ask for the web monitor.

It talks only to the server you set:

- **Polling**, every `refreshSeconds` while it is in the bar (or only while the panel is open, with `backgroundPolling` off): `GET /api/v1/health`, `/api/v1/stats` and `/api/v1/system-stats`, plus `/api/v1/system-info` once per connection and `/api/v1/models` when the panel opens.
- **Changes**, only when you ask: the unload button and the model picker send `POST /api/v1/unload` and `POST /api/v1/load` via `curl` with `.curlrc` and redirects disabled, so a redirect from the configured server is never followed to another host.

Omarchy's guidelines prefer fixed HTTPS sources. Lemonitor deliberately accepts an address you choose, over plain http too, because Lemonade usually runs on your own machine or LAN without TLS. Use an `https://` address for a server elsewhere.

Every response is size-capped and every field is validated and bounded before it is shown. Polls time out after a few seconds, and load or unload requests after 15 minutes, since a large model can take minutes to load.

Servers that require an API key are not supported yet: the key would have to live in `shell.json`.

## Development

```sh
test/run
```

Lint with the `qs.*` imports mapped the way Quickshell maps them at runtime:

```sh
mkdir -p /tmp/lemonitor-lint && ln -sfn "$OMARCHY_PATH/shell" /tmp/lemonitor-lint/qs
/usr/lib/qt6/bin/qmllint -I /tmp/lemonitor-lint BarWidget.qml
```

Omarchy's hot reload does not follow a symlinked plugin folder, so after editing a linked checkout run `omarchy restart shell`.

The chart and card components in `ui/` come from [OmaStats](https://github.com/crmne/omastats) by Carmine Paolino, under the MIT license (`ui/LICENSE.omastats`).
