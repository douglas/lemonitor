"""Static checks of the plugin against Omarchy's plugin rules.

Run: python3 -m unittest discover -s test -p '*_test.py'
Rules: $OMARCHY_PATH/default/agents/skills/omarchy/plugins.md
"""
import http.server
import json
import os
import re
import shutil
import socketserver
import subprocess
import tempfile
import threading
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
QML = (ROOT / "BarWidget.qml").read_text()
ALL_QML = {p.name: p.read_text() for p in [ROOT / "BarWidget.qml", *sorted((ROOT / "ui").glob("*.qml"))]}
EN = json.loads((ROOT / "i18n/en.json").read_text())
KEYS = set(re.findall(r'strings\.tn?\("([^"]+)"', QML))


def blocks(source, opener):
    """Yield the body of each `opener {` block, matching braces."""
    for match in re.finditer(rf"(?<![\w.]){opener}\s*\{{", source):
        depth, i = 1, match.end()
        while depth:
            depth += {"{": 1, "}": -1}.get(source[i], 0)
            i += 1
        yield source[match.end():i - 1]


def own_lines(body):
    out, depth = [], 0
    for line in body.splitlines():
        if depth == 0:
            out.append(line)
        depth += line.count("{") - line.count("}")
    return "\n".join(out)


class PlainTextTest(unittest.TestCase):
    def test_every_text_is_plain_text(self):
        """Model names come from the server; AutoText would render markup in them."""
        for name, source in ALL_QML.items():
            for body in blocks(source, "Text"):
                self.assertIn("textFormat: Text.PlainText", own_lines(body), f"{name}: {body[:80]}")

    def test_shared_sinks_are_plain_text(self):
        # tooltipText goes to Omarchy's PanelToolTip; PanelHero shows title and meta.
        omarchy_root = Path(os.environ.get("OMARCHY_PATH", "")) if os.environ.get("OMARCHY_PATH") else Path.home() / ".local/share/omarchy"
        ui = omarchy_root / "shell/Ui"
        for sink in ["PanelToolTip.qml", "PanelHero.qml", "WidgetButton.qml", "SearchableDropdown.qml"]:
            if (ui / sink).exists():
                self.assertIn("Text.PlainText", (ui / sink).read_text(), sink)

    def test_model_names_stay_out_of_the_tooltip(self):
        tooltip = re.search(r"tooltipText:(.+?)onPressed", QML, re.S).group(1)
        self.assertNotIn("models", tooltip)


class TranslationTest(unittest.TestCase):
    def test_every_key_used_is_in_english(self):
        self.assertTrue(KEYS)
        self.assertEqual(sorted(KEYS - EN.keys()), [])

    def test_no_unused_english_keys(self):
        self.assertEqual(sorted(EN.keys() - KEYS), [])

    def test_plural_strings_use_tn(self):
        plural = {k for k, v in EN.items() if isinstance(v, dict)}
        used_tn = set(re.findall(r'strings\.tn\("([^"]+)"', QML))
        self.assertEqual(plural, used_tn)

    def test_no_bare_english_in_text_bindings(self):
        for match in re.finditer(r'^\s*(text|title|meta|label|detail|tooltipText|placeholderText):\s*"([^"]*)"',
                                 QML, re.MULTILINE):
            self.assertFalse(re.search(r"[A-Za-z]{3}", match.group(2)), match.group(0))


class MotionAndLayoutTest(unittest.TestCase):
    def test_durations_go_through_style(self):
        for name, source in ALL_QML.items():
            for match in re.finditer(r"duration:\s*(.+)", source):
                self.assertTrue(match.group(1).startswith("Style.duration("), f"{name}: {match.group(0)}")

    def test_no_explicit_x_so_layouts_mirror(self):
        self.assertIsNone(re.search(r"^\s*x:", QML, re.MULTILINE))


class NetworkTest(unittest.TestCase):
    def test_requests_only_go_to_the_normalized_server(self):
        opens = re.findall(r"xhr\.open\((.+)\)", QML)
        self.assertEqual(opens, ['"GET", target + path'])
        self.assertIn("Model.modelOpCommand(target, op, name)", QML)
        self.assertEqual(QML.count("let target = root.server"), 2)
        self.assertIn("Model.normalizeServer(setting(", QML)

    def test_polling_only_reads(self):
        paths = set(re.findall(r'fetchJson\("([^"]+)"', QML))
        self.assertEqual(paths, {"/api/v1/health", "/api/v1/stats", "/api/v1/system-stats",
                                 "/api/v1/system-info", "/api/v1/models"})

    def test_the_only_writes_are_load_and_unload_on_a_click(self):
        model_js = (ROOT / "Model.js").read_text()
        self.assertEqual(set(re.findall(r'"(/api/[^"]+)"', model_js)), {"/api/v1/load", "/api/v1/unload"})
        self.assertIn("JSON.stringify({ model_name: name })", model_js)
        # Only buttons and the picker start them, never the poll timer.
        callers = re.findall(r"root\.(?:un)?loadModel\(", QML)
        self.assertEqual(len(callers), 2)

    @unittest.skipUnless(shutil.which("curl") and shutil.which("node"), "needs curl and node")
    def test_model_actions_never_follow_redirects(self):
        """A 307/308 from the configured server must never forward POST to another server."""
        other_hits = []
        received = []

        class OtherServer(http.server.BaseHTTPRequestHandler):
            def do_POST(self):
                other_hits.append(self.path)
                self.send_response(200)
                self.end_headers()

            def log_message(self, *args):
                pass

        other = socketserver.TCPServer(("127.0.0.1", 0), OtherServer)
        other_port = other.server_address[1]

        class ConfiguredServer(http.server.BaseHTTPRequestHandler):
            def do_POST(self):
                length = int(self.headers.get("Content-Length", "0"))
                body = self.rfile.read(length).decode()
                received.append((self.path, body))
                if "redirect307" in body:
                    self.send_response(307)
                    self.send_header("Location", f"http://127.0.0.1:{other_port}{self.path}")
                    self.end_headers()
                elif "redirect308" in body:
                    self.send_response(308)
                    self.send_header("Location", f"http://127.0.0.1:{other_port}{self.path}")
                    self.end_headers()
                else:
                    self.send_response(200)
                    self.end_headers()
                    self.wfile.write(b'{"status":"ok"}')

            def log_message(self, *args):
                pass

        configured = socketserver.TCPServer(("127.0.0.1", 0), ConfiguredServer)
        cfg_port = configured.server_address[1]
        threading.Thread(target=other.serve_forever, daemon=True).start()
        threading.Thread(target=configured.serve_forever, daemon=True).start()

        try:
            with tempfile.TemporaryDirectory() as tmp:
                # Even if the user's .curlrc enables redirects, -q must ignore it.
                (Path(tmp) / ".curlrc").write_text("location\n")
                env = {**os.environ, "CURL_HOME": tmp, "HOME": tmp}

                for op, model_id, expected_status in [
                    ("unloading", "redirect307", 307),
                    ("loading", "redirect308", 308),
                    ("unloading", "ok-model", 200),
                ]:
                    cmd_json = subprocess.check_output(
                        ["node", "-e",
                         f"const M=require({json.dumps(str(ROOT / 'Model.js'))});"
                         f"console.log(JSON.stringify(M.modelOpCommand('http://127.0.0.1:{cfg_port}', {json.dumps(op)}, {json.dumps(model_id)})))"],
                        text=True,
                    )
                    argv = json.loads(cmd_json)
                    res = subprocess.run(argv, capture_output=True, text=True, env=env, check=False)
                    parsed = json.loads(subprocess.check_output(
                        ["node", "-e",
                         f"const M=require({json.dumps(str(ROOT / 'Model.js'))});"
                         f"console.log(JSON.stringify(M.parseCurlResponse({json.dumps(res.stdout)}, {res.returncode})))"],
                        text=True,
                    ))
                    self.assertEqual(parsed["status"], expected_status)

            self.assertEqual(other_hits, [])
            self.assertEqual(len(received), 3)
        finally:
            configured.shutdown()
            configured.server_close()
            other.shutdown()
            other.server_close()

    def test_responses_are_bounded(self):
        self.assertIn("responseText.length > root.maxBytes", QML)
        self.assertIn("old.xhr.abort()", QML)

    def test_background_polling_can_be_turned_off(self):
        self.assertIn('setting("backgroundPolling", true)', QML)
        self.assertIn('running: root.server !== "" && !root.paused', QML)

    def test_model_requests_time_out(self):
        self.assertIn("Model.MODEL_OP_TIMEOUT_MS", QML)
        self.assertIn("root.expireModelOps()", QML)

    def test_no_ipc_target_shared_by_several_copies(self):
        manifest = json.loads((ROOT / "manifest.json").read_text())
        if manifest["barWidget"].get("allowMultiple"):
            self.assertIn('ipcTarget: ""', QML)

    def test_no_symlinks_in_the_plugin_folder(self):
        links = [p for p in ROOT.rglob("*") if p.is_symlink() and ".git" not in p.parts]
        self.assertEqual(links, [])

    def test_commands_take_values_as_arguments(self):
        for match in re.finditer(r"execDetached\((.+)\)", QML):
            self.assertTrue(match.group(1).startswith("["), match.group(0))
            self.assertNotIn('"-c"', match.group(1))


class ManifestTest(unittest.TestCase):
    def test_manifest_matches_the_plugin(self):
        manifest = json.loads((ROOT / "manifest.json").read_text())
        self.assertEqual(manifest["id"], "io.github.douglas.lemonitor")
        self.assertIn(f'moduleName: "{manifest["id"]}"', QML)
        keys = {s["key"] for s in manifest["barWidget"]["schema"]}
        self.assertEqual(keys, set(re.findall(r'setting\("([^"]+)"', QML)))

    @unittest.skipUnless(shutil.which("omarchy-plugin-validate"), "needs Omarchy")
    def test_omarchy_validates_the_folder(self):
        result = subprocess.run(["omarchy-plugin-validate", str(ROOT)],
                                capture_output=True, text=True, check=False)
        self.assertEqual(result.returncode, 0, result.stderr)


if __name__ == "__main__":
    unittest.main()
