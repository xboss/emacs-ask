"""Offline integration tests: real CLI/SQLite, fake Ollama HTTP server."""
import array
import contextlib
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import threading
import unittest
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))
import emacs_ask as ea


class State:
    digest = "embed-v1"
    translate_digest = "translate-v1"
    embeds = 0
    chats = 0
    fail_after = None
    wrong_dim = False
    corrupt_translation = False
    signature_only = False
    change_digest = False


class Handler(BaseHTTPRequestHandler):
    def log_message(self, *_):
        pass

    def reply(self, status, payload):
        raw = json.dumps(payload).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(raw)))
        self.end_headers()
        self.wfile.write(raw)

    def do_GET(self):
        s = self.server.state
        if self.path != "/api/tags":
            return self.reply(404, {"error": "unknown"})
        self.reply(200, {"models": [{"name": ea.DEFAULT_MODEL, "digest": s.digest},
                                    {"name": "qwen3:0.6b", "digest": s.translate_digest},
                                    {"name": "remote:latest", "digest": "x", "remote_host": "example.org"}]})

    def do_POST(self):
        s = self.server.state
        data = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
        if self.path == "/api/embed":
            if s.fail_after is not None and s.embeds >= s.fail_after:
                return self.reply(500, {"error": "injected failure"})
            vectors = []
            for text in data["input"]:
                self.assert_input(text)
                dim = data["dimensions"] - int(s.wrong_dim)
                vec = [0.0] * dim
                if "打开" in text or "find-file" in text:
                    vec[0] = 1.0
                    if "other-window" in text:
                        vec[1] = 0.35
                elif "保存" in text or "save-buffer" in text:
                    vec[1] = 1.0
                elif "删除" in text or "kill-line" in text:
                    vec[2] = 1.0
                else:
                    vec[3] = 1.0
                vectors.append(vec)
            s.embeds += len(vectors)
            if s.change_digest:
                s.digest = "embed-changed-mid-batch"
            return self.reply(200, {"embeddings": vectors})
        if self.path == "/api/chat":
            s.chats += 1
            original = data["messages"][-1]["content"]
            text = "(fn START END)" if s.signature_only else "中文：" + (original.replace("[[EA0]]", "") if s.corrupt_translation else original)
            return self.reply(200, {"message": {"content": text}, "done": True, "done_reason": "stop"})
        self.reply(404, {"error": "unknown"})

    @staticmethod
    def assert_input(text):
        if not isinstance(text, str):
            raise AssertionError("expected text")


class BackendTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.server = ThreadingHTTPServer(("127.0.0.1", 0), Handler)
        cls.thread = threading.Thread(target=cls.server.serve_forever, daemon=True)
        cls.thread.start()
        cls.url = f"http://127.0.0.1:{cls.server.server_port}"

    @classmethod
    def tearDownClass(cls):
        cls.server.shutdown()
        cls.server.server_close()
        cls.thread.join(timeout=5)

    def setUp(self):
        self.state = self.server.state = State()
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.db = Path(self.temp.name) / "index.sqlite3"
        self.export = Path(self.temp.name) / "commands.json"
        self.rows = [{"name": "find-file", "documentation": "Edit a file. Use \\[find-file] or C-x C-f.", "source": "files.el"},
                     {"name": "find-file-other-window", "documentation": "Open a file in another window.", "source": "files.el"},
                     {"name": "save-buffer", "documentation": "Save the current buffer.", "source": "files.el"},
                     {"name": "kill-line", "documentation": "Kill to the end of line.", "source": "simple.el"}]
        self.write()

    def write(self):
        self.export.write_text(json.dumps(self.rows, ensure_ascii=False), encoding="utf-8")

    def cli(self, *args, ok=True, extra=()):
        command = [sys.executable, str(ROOT / "emacs_ask.py"), "--db", str(self.db),
                   "--url", self.url, "--dimensions", "32", *extra, *map(str, args)]
        result = subprocess.run(command, capture_output=True, text=True, timeout=15)
        if ok:
            self.assertEqual(result.returncode, 0, result.stderr)
            return json.loads(result.stdout)
        self.assertNotEqual(result.returncode, 0, result.stdout)
        self.assertNotIn("Traceback", result.stderr)
        return result.stderr

    def index(self, *args, **kw):
        return self.cli("index", self.export, "--batch", "1", *args, **kw)

    def search(self, query, *opts, **kw):
        return self.cli("search", *opts, "--", query, **kw)["results"]

    def test_first_index_chinese_and_exact_search(self):
        result = self.index()
        self.assertEqual(result["embedded"], 4)
        self.assertEqual(self.search("如何打开文件")[0]["name"], "find-file")
        self.assertEqual(self.search("find-file-other-window")[0]["name"], "find-file-other-window")
        self.assertEqual(len(self.search("保存文件", "--limit", "2")), 2)
        self.assertEqual(self.search("保存文件", "--min-score", "0.99")[0]["name"], "save-buffer")

    def test_incremental_add_change_remove(self):
        self.index()
        self.assertEqual(self.index()["embedded"], 0)
        self.rows[0]["documentation"] += " Updated."
        self.rows.pop()
        self.rows.append({"name": "other-command", "documentation": "Do something."})
        self.write()
        result = self.index()
        self.assertEqual((result["embedded"], result["cached"], result["count"]), (2, 2, 4))
        self.assertNotIn("kill-line", [r["name"] for r in self.search("删除")])
        self.assertEqual(self.cli("status")["cached_vectors"], 4)

    def test_partial_failure_preserves_snapshot_and_resumes(self):
        self.index()
        self.rows[0]["documentation"] += " New A."
        self.rows[1]["documentation"] += " New B."
        self.write()
        self.state.fail_after = self.state.embeds + 1
        self.assertIn("injected failure", self.index(ok=False))
        self.state.fail_after = None
        self.assertNotIn("New A", self.search("打开文件")[0]["documentation"])
        result = self.index()
        self.assertEqual(result["embedded"], 1)
        self.assertIn("New A", self.search("打开文件")[0]["documentation"])

    def test_rebuild_then_incremental(self):
        self.index()
        self.assertEqual(self.index("--rebuild")["embedded"], 4)
        self.assertEqual(self.index()["embedded"], 0)

    def test_failed_rebuild_preserves_previous(self):
        self.index()
        self.state.fail_after = self.state.embeds + 1
        self.index("--rebuild", ok=False)
        self.state.fail_after = None
        self.assertEqual(self.search("打开文件")[0]["name"], "find-file")
        self.assertEqual(self.index()["embedded"], 0)

    def test_rebuild_resume(self):
        self.index()
        self.state.fail_after = self.state.embeds + 1
        self.index("--rebuild", ok=False)
        self.state.fail_after = None
        self.assertEqual(self.index("--rebuild")["embedded"], 3)
        self.assertEqual(self.index()["embedded"], 0)

    def test_model_change_requires_reindex(self):
        self.index()
        self.state.digest = "embed-v2"
        self.assertIn("changed", self.cli("search", "test", ok=False))
        self.assertEqual(self.index()["embedded"], 4)
        self.assertEqual(self.search("保存文件")[0]["name"], "save-buffer")
        self.assertIn("changed", self.cli("search", "test", extra=("--profile", "plain"), ok=False))

    def test_model_change_mid_batch_does_not_publish(self):
        self.index()
        self.rows[0]["documentation"] += " changed"
        self.write()
        self.state.change_digest = True
        self.assertIn("changed during indexing", self.index(ok=False))
        self.state.change_digest = False
        self.state.digest = "embed-v1"
        self.assertNotIn(" changed", self.search("打开文件")[0]["documentation"])
        self.assertEqual(self.index()["embedded"], 1)

    def test_wrong_dimension_and_empty_export(self):
        self.index()
        self.rows[0]["documentation"] += " Changed."
        self.write()
        self.state.wrong_dim = True
        self.assertIn("dimension mismatch", self.index(ok=False))
        self.state.wrong_dim = False
        self.rows = []
        self.write()
        self.assertIn("nonempty", self.index(ok=False))
        self.assertEqual(len(self.search("打开文件")), 4)

    def test_duplicate_and_missing_index(self):
        self.assertIn("No index", self.cli("search", "test", ok=False))
        self.rows.append(self.rows[0])
        self.write()
        self.assertIn("Duplicate", self.index(ok=False))

    def test_index_lock(self):
        with ea.index_lock(self.db):
            self.assertIn("already running", self.index(ok=False))
        self.index()

    def test_translation_opt_in_cache_and_markers(self):
        self.index()
        self.assertIn("opt-in", self.cli("translate", "find-file", ok=False))
        extra = ("--translation-model", "qwen3:0.6b")
        result = self.cli("translate", "find-file", extra=extra)
        self.assertFalse(result["cached"])
        self.assertIn("\\[find-file]", result["translation"])
        self.assertIn("C-x C-f", result["translation"])
        self.assertTrue(self.cli("translate", "find-file", extra=extra)["cached"])
        self.assertEqual(self.state.chats, 1)
        self.state.translate_digest = "translate-v2"
        self.state.corrupt_translation = True
        self.assertIn("changed protected", self.cli("translate", "find-file", extra=extra, ok=False))
        self.assertEqual(self.cli("status")["cached_translations"], 1)

    def test_signature_only_translation_rejected_and_not_cached(self):
        doc = "Delete the text between START and END.\n\n(fn START END)"
        self.rows.append({"name": "delete-region", "documentation": doc})
        self.write()
        self.index()
        extra = ("--translation-model", "qwen3:0.6b")
        self.state.signature_only = True
        self.assertIn("no Chinese prose", self.cli("translate", "delete-region", extra=extra, ok=False))
        self.assertEqual(self.cli("status")["cached_translations"], 0)
        self.state.signature_only = False
        result = self.cli("translate", "delete-region", extra=extra)
        self.assertTrue(result["translation"].endswith("\n\n(fn START END)"))
        self.assertEqual(result["translation"].count("(fn START END)"), 1)
        self.assertEqual(result["original"], doc)
        self.assertFalse(result["cached"])

    def test_nonlocal_and_remote_model_rejected(self):
        self.assertIn("loopback", self.cli("index", self.export, extra=("--url", "http://example.org:11434"), ok=False))
        self.assertIn("Remote", self.cli("index", self.export, extra=("--model", "remote:latest"), ok=False))

    def test_vector_validation(self):
        for bad in ([0.0] * 32, [float("nan")] * 32, [True] * 32, [1.0] * 31):
            with self.assertRaises(ea.AskError):
                ea.normalize(bad, 32)
        v = ea.normalize([1.0] * 32, 32)
        self.assertEqual(ea.decode_vector(ea.encode_vector(v), 32), v)
        with self.assertRaises(ea.AskError):
            ea.decode_vector(b"x", 32)

    def test_formats_and_query_injection_as_data(self):
        self.assertTrue(ea.query_text("打开文件", "qwen3").startswith("Instruct:"))
        self.assertEqual(ea.query_text("中文", "e5"), "query: 中文")
        self.assertTrue(ea.passage_text("find-file", "Edit.", "e5").startswith("passage: "))
        self.index()
        self.assertEqual(len(self.search("--rebuild")), 4)


if __name__ == "__main__":
    unittest.main()
