# Lemonitor

An [Omarchy](https://omarchy.org) bar widget that watches a [Lemonade](https://lemonade-server.ai) AI server, like the server's own **Monitor > Performance** page.

- **Bar:** a lemon that ripens with server load (the busier of GPU and NPU): bar colour when idle, then green, yellow, orange and red at 5, 25, 60 and 85%. It dims when the server stops answering; hover for the load and running requests.
- **Panel:** live and last speed, time to first token, request count, a speed history; GPU, CPU and NPU load with a GPU history; memory and VRAM; the loaded models (busy, pinned, ready) with an unload button each, and a searchable picker to load any downloaded model; token totals since the server started.

## Install

```sh
omarchy plugin add https://github.com/douglas/lemonitor.git --enable
```

Then open the panel, press `e`, and type the server address (or paste it from the browser: `http://127.0.0.1:13305/#/monitor/performance` is fine, only scheme, host and port are kept). Add the widget again to watch a second server; each copy keeps its own address.

## Keys and clicks

| Input | Does |
| --- | --- |
| Left click | Open or close the panel |
| Right click / `o` | Open the server's web monitor |
| Middle click / `r` | Poll now |
| `l` | Load a model |
| `e` | Change the server |

## Settings

| Key | Default | Meaning |
| --- | --- | --- |
| `serverUrl` | `http://127.0.0.1:13305` | Lemonade server to watch (http or https) |
| `refreshSeconds` | `2` | Poll interval |

## Network access

While the widget is in the bar it polls the server you set, and nothing else, every `refreshSeconds`: `GET /api/v1/health`, `/api/v1/stats` and `/api/v1/system-stats`, plus `/api/v1/system-info` once per connection and `/api/v1/models` when the panel opens. It only changes anything when you ask: the unload button and the model picker send `POST /api/v1/unload` and `POST /api/v1/load`. Responses are capped at 4 MB, time out, and every field is validated and bounded before it is shown. Remove the widget from the bar to stop polling.

Servers that require an API key are not supported yet: the key would have to live in `shell.json`.

## Development

```sh
test/run
```

The chart and card components in `ui/` come from [OmaStats](https://github.com/crmne/omastats) by Carmine Paolino, under the MIT license (`ui/LICENSE.omastats`).
