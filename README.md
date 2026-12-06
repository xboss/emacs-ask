# emacs-ask 0.1.0

**Local, cross-language command search for Emacs.** Ask a question such as “How do I open a file?” to find registered interactive commands, inspect their actual key bindings in the current buffer, and choose whether to view the original help, copy a command name, execute a command, or translate its documentation. This is not a generative Q&A chatbot: it does not rely on a model to invent commands or key bindings.

[简体中文](README_CN.md)

## 1. Installation (macOS / Linux)

- Emacs 29.1 or later, Python 3.10+, and a recent version of Ollama that supports `/api/embed`. The default model is `qwen3-embedding:0.6b`, with 384-dimensional embeddings.
- On macOS, you can use Homebrew. If GUI Emacs cannot locate Python, configure its absolute path (run `command -v python3` in your terminal to find it).
- The backend uses only the Python standard library. No pip packages, vector database, Axum, or additional persistent HTTP service are required. Ollama is the only required model service.

```sh
brew install ollama python
# In one terminal: start the local service (skip if already running)
ollama serve
# In another terminal: download the local model (requires internet access initially)
ollama pull qwen3-embedding:0.6b
curl http://127.0.0.1:11434/api/tags
```

Extract the entire `emacs-ask` directory to `~/.emacs.d/lisp/emacs-ask/`, preserving the relative locations of `lisp/` and `emacs_ask.py`. Add the following to your `init.el`, adjusting the paths as needed:

```elisp
(add-to-list 'load-path
             (expand-file-name "lisp/emacs-ask/lisp/" user-emacs-directory))
(require 'emacs-ask)

;; If GUI Emacs cannot locate python3, specify its actual path:
;; (setq emacs-ask-python "/opt/homebrew/bin/python3")

(global-set-key (kbd "C-c a") #'emacs-ask)
```

Alternatively, use `use-package`. Installation from MELPA is not required:

```elisp
(use-package emacs-ask
  :ensure nil
  :load-path "lisp/emacs-ask/lisp/"
  :bind (("C-c a" . emacs-ask)))
```

Reload your configuration (`M-x eval-buffer` or restart Emacs). After loading your frequently used modes and packages, run:

```
M-x emacs-ask-index RET
```

This exports registered interactive functions with documentation from the current Emacs session and computes their embeddings in batches in a separate process. The `*emacs-ask index*` log buffer displays progress and reports `index ready` when indexing is complete. The initial full indexing operation may take a while, depending on the number of commands and model inference speed. Subsequent updates are incremental. You can continue editing while indexing is in progress. The initial command export runs on the Emacs main thread and may briefly block the editor.

## 2. Usage

```
C-c a
Ask Emacs: How do I open a file? RET
Command (possible matches): find-file RET
find-file: help RET
```

Possible candidates include the following (illustrative examples, not measured model output):

```
find-file                 C-x C-f     Edit a file.
find-file-other-window    C-x 4 f     Edit a file in another window.
find-file-other-frame     C-x 5 f     Edit a file in another frame.
```

Key bindings are queried live from your Emacs instance. Default bindings may vary depending on your configuration and active modes. When no verified key binding exists, `M-x` is displayed instead. Special mouse events, menu events, and command remapping events are filtered out. The interface uses native `completing-read` and is compatible with completion frontends such as Vertico. Candidates are returned in search relevance order, although third-party completion frontends that enforce their own sorting may display them differently.

| Command | Description |
|---|---|
| `emacs-ask` | Search for and select a command, then choose help / execute / translate / copy. |
| `emacs-ask-help` | Search for a command and immediately open its help. |
| `emacs-ask-execute` | Search for and execute the selected command; confirmation is required by default. |
| `emacs-ask-translate` | Search for a command and translate its original docstring (requires configuration). |
| `emacs-ask-index` | Update the index incrementally. |
| `emacs-ask-rebuild-index` | Force a rebuild of embeddings; preserve the previous index if rebuilding fails. |
| `emacs-ask-cancel-index` | Cancel indexing. Both incremental updates and rebuilds can be retried with the same configuration. |
| `emacs-ask-index-log` | View indexing progress and errors. |
| `emacs-ask-status` | Inspect the number of indexed entries, model, vector dimensions, and cache size in entries. |
| `emacs-ask-export` | Export a standalone UTF-8 JSON file for debugging or command-line indexing. |

Use `C-g` to cancel waiting for a search or translation. Use `emacs-ask-cancel-index` to cancel an indexing task. After the local process is terminated, Ollama may still finish inference requests it has already received, but the task will no longer publish its uncommitted index.

For an experience closer to `M-x`:

```elisp
(setq emacs-ask-default-action 'execute
      emacs-ask-confirm-execute nil)
```

You must still explicitly select a command; the top-ranked result is never executed automatically. Use `C-u C-c a` to pass the original prefix argument to the selected command. Commands that depend on specific invoking key events (such as `self-insert-command`) are not suitable for execution through this command search interface, much like regular `M-x`. Execution takes place in the window and buffer from which the search was initiated. If the window no longer displays the original buffer, execution is canceled.

## 3. On-Demand Chinese Translation (Optional)

By default, only an embedding model is required; no generative model is installed. Each candidate displays the first line of its English docstring. Chinese queries do not require the knowledge base to be translated in advance.

To translate the complete docstring of a selected command, install an additional small local model:

```sh
ollama pull qwen3:0.6b
```

```elisp
(setq emacs-ask-translation-model "qwen3:0.6b")
```

Then choose `translate` or run `M-x emacs-ask-translate`. The translation is displayed alongside the original text. Common command names, key bindings, and Emacs docstring references are protected and validated. Model output that fails placeholder integrity checks produces an error rather than being cached as a valid translation. The translation cache key is derived from the original text, model digest, and prompt version.

Small generative models may produce inaccurate translations. Placeholder validation cannot guarantee that all code and meaning remain unchanged. By default, the model is not invoked for long documents (over 12,000 characters). Treat the original help as the authoritative source. Translation uses a separate local model and does not participate in command retrieval. If you already have a local Apple Translation.framework service, you can integrate it through a custom function without making assumptions about its HTTP API format:

```elisp
;; Implement this function yourself: it accepts the original docstring
;; as a string and returns a Chinese translation as a string.
;; The custom adapter is responsible for caching, timeouts,
;; format preservation, and error handling.
;; (setq emacs-ask-translate-function #'my-local-translate)
```

## 4. Common Configuration Options

```elisp
(setq emacs-ask-model "qwen3-embedding:0.6b"
      emacs-ask-profile 'qwen3
      emacs-ask-dimensions 384
      emacs-ask-result-limit 20
      emacs-ask-batch-size 16
      emacs-ask-keep-alive "2m"
      emacs-ask-timeout 120
      emacs-ask-query-timeout 150
      emacs-ask-translation-timeout 300)
```

- `emacs-ask-min-score` defaults to `nil`. You can set a threshold based on empirical results. Cosine similarity scores are not probabilities, and thresholds should not be reused across models without evaluation.
- Set `emacs-ask-keep-alive` to `"0s"` to request that Ollama unload the model after each call. This increases the startup latency of the next request and slows down batch indexing.
- Rerun `emacs-ask-index` after changing the model, embedding dimensions, or input profile. Qwen3 models support reduced-dimensional embeddings. For other models, configure dimensions and the `e5` or `plain` input format according to their capabilities. Not all Ollama models support custom embedding dimensions.
- `emacs-ask-data-directory` defaults to `~/.emacs.d/emacs-ask/`. You can use separate directories for different configurations or Emacs versions.
- The application accepts only local HTTP loopback URLs, does not use proxies or follow redirects, and rejects remote model identifiers returned by Ollama. To strictly disable Ollama's own cloud features, configure `OLLAMA_NO_CLOUD=1` if supported by your Ollama version, or restrict Ollama using your system firewall. Internet access is required for the initial model download, but subsequent local inference does not require an internet connection.

## 5. Implementation and Reliability

```
Emacs / Elisp
  export -> JSON -> Python CLI index -> Ollama /api/embed -> SQLite
  query  -> Python CLI search -> query embedding -> cosine similarity
         <- candidates from SQLite (real command names only)
  verify live command + key-binding -> completing-read -> chosen action
```

- Command export uses `mapatoms`, `commandp`, and `documentation` to collect interactive functions from the current Emacs session. It does not deliberately load all unregistered libraries. Commands without documentation and keyboard macros are excluded, and the number of skipped entries is recorded. The complete original documentation is preserved, while the embedding input uses only the first 3,200 characters of the documentation, together with the command name and its tokenized form. Indexing official Info manuals and supporting multi-step Q&A are future extensions and have not yet been implemented.
- The `qwen3` profile wraps queries in an English task instruction. Source documents do not use the same query prefix. The `e5` profile uses `query:` and `passage:` prefixes.
- SQLite uses write-ahead logging (WAL). Content SHA-256 hashes, embedding configuration, and model digests jointly determine cache compatibility. Embeddings are persisted in batches, and the command snapshot is published in a single transaction after successful indexing. The previous snapshot is preserved if indexing fails, is canceled, receives an empty export, or encounters a model change. Both incremental updates and rebuilds can be retried with the same input. Deleted commands are removed from the next successfully published snapshot. Staged embeddings for a rebuild are isolated from the previous index.
- Search reads a single SQLite snapshot and validates the model digest and embedding dimensions. Cosine similarity ranking is computed using the dot product of normalized float32 vectors. Exact command-name matches take precedence, with a small additional boost for English command-name matches. Results contain actual documentation rather than generated answers. Ranking may be inaccurate. Without a minimum score threshold, the search always returns the closest candidates when available; this does not imply that a correct answer exists.
- Emacs validates commands using `intern-soft` and `commandp`. Key bindings are verified using `current-active-maps`, `where-is-internal`, and `key-binding` in the original buffer, avoiding bindings that have been overridden or remapped. Stale candidates are filtered out rather than executed. Before returning to the original context, the application checks that the window still displays the original buffer.
- Approximately 20,000 embeddings with 384 dimensions occupy 29.3 MiB, excluding SQLite overhead, docstrings, the Python runtime, and Ollama. By default, each query starts a short-lived Python subprocess and performs a linear scan using standard-library arrays. Larger knowledge bases could use a Rust/SIMD backend or a vector index instead. Actual latency on macOS has not been measured.

## 6. Command-Line Usage and Troubleshooting

From the project directory:

```sh
# For a non-default index location, specify --db /path/to/index.sqlite3
# before the subcommand.
python3 emacs_ask.py status
python3 emacs_ask.py search --limit 5 -- 'How do I open a file?'
# Use the file exported through M-x emacs-ask-export.
python3 emacs_ask.py index /path/to/commands.json
python3 emacs_ask.py index /path/to/commands.json --rebuild
```

Standard output contains JSON. Progress messages and error details are written to standard error. Exit code 0 indicates success; a nonzero exit code indicates failure. `emacs-ask-status` does not require Ollama to be running.

| Issue | Solution |
|---|---|
| `Cannot find python3` | Set `emacs-ask-python` to an absolute path and verify that Python is version 3.10 or later. |
| `Cannot reach Ollama` | Check `ollama serve`, the service port, and `emacs-ask-ollama-url`. |
| `Local model ... not found` | Run `ollama pull qwen3-embedding:0.6b` first. |
| `Embedding dimension mismatch` | Upgrade Ollama or check whether the model supports `dimensions`; adjust the dimensions and rebuild the index. |
| `model ... changed` | Rerun `emacs-ask-index`. Embeddings that need to be recomputed are detected automatically. |
| `No live matching commands` | Load the relevant packages or modes and reindex. |
| Searches consistently return irrelevant results | Try more specific queries, increase `emacs-ask-result-limit`, or change the model. |
| Translation corrupts protected placeholders | Consult the original help, use a more capable translation model, or integrate a custom translation function. |
| Indexing fails | Run `M-x emacs-ask-index-log`. Fix the error and retry; deleting the database is not necessary. |

Manually delete `emacs-ask-data-directory` only when you are sure the previous index is no longer needed and all tasks have finished. Using `emacs-ask-rebuild-index` is generally safer.

## 7. Testing and Validation Status

```sh
# Backend tests: real subprocesses, HTTP, and SQLite with mocked
# model responses. Ollama is not required.
python3 -m unittest discover -s tests -v

# Emacs ERT tests: only a local Emacs and Python installation is required.
# No model is needed.
emacs -Q --batch -L lisp -l tests/emacs-ask-test.el \
  -f ert-run-tests-batch-and-exit

# Optional: byte-compile the Emacs Lisp source.
emacs -Q --batch -L lisp -f batch-byte-compile lisp/emacs-ask.el

# Actual retrieval quality evaluation: run after building your own
# index and starting Ollama.
python3 tests/evaluate.py
```

The environment in which this project was delivered did not have Emacs, Rust, or a real Ollama instance available, so ERT tests, actual model inference, and macOS GUI integration tests could not be performed. Backend integration tests using a mock HTTP model service were run. Please run the ERT tests and actual model evaluation on your Mac. `evaluate.py` includes 24 Chinese-language queries about Emacs operations and reports Recall@1/5/10 to help evaluate and select models in practice. Other reasonable candidates can be inspected manually. No fabricated recall or performance figures are provided.

## 8. Project Structure

```
emacs-ask/
├── README.md
├── LICENSE
├── emacs_ask.py
├── lisp/
│   └── emacs-ask.el
└── tests/
    ├── test_backend.py
    ├── emacs-ask-test.el
    └── evaluate.py
```

API references:
- Ollama Embed: https://docs.ollama.com/api/embed
- Ollama local model list: https://docs.ollama.com/api/tags
- Qwen3 Embedding: https://huggingface.co/Qwen/Qwen3-Embedding-0.6B
- Emacs Interactive Call: https://www.gnu.org/software/emacs/manual/html_node/elisp/Interactive-Call.html
