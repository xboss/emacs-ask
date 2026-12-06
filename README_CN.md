# emacs-ask 0.1.0

**本地、跨语言的 Emacs 命令搜索。** 输入“如何打开文件”，检索已注册的交互命令，查看当前 Buffer 中真实生效的快捷键，选择查看原始帮助、复制、执行或翻译。它不是生成式问答机器人，不会由模型编造命令或快捷键。

## 1. 安装（macOS / Linux）

- Emacs 29.1 或更高版本；Python 3.10+；支持 `/api/embed` 的近期 Ollama。默认模型 `qwen3-embedding:0.6b`，384 维。
- macOS 可使用 Homebrew。GUI Emacs 如找不到 Python，请配置绝对路径（终端 `command -v python3` 可查询）。
- 仅使用 Python 标准库，不需要 pip、向量数据库、Axum 或另一个常驻 HTTP 服务。Ollama 是唯一必需的模型服务。

```sh
brew install ollama python
# 一个终端：启动本地服务（如果已运行，跳过此步）
ollama serve
# 另一个终端：下载本地模型（首次需要网络）
ollama pull qwen3-embedding:0.6b
curl http://127.0.0.1:11434/api/tags
```

解压完整目录 `emacs-ask` 到 `~/.emacs.d/lisp/emacs-ask/`，保留 `lisp/` 和 `emacs_ask.py` 的相对位置。把下面内容加入 `init.el`（路径可调整）：

```elisp
(add-to-list 'load-path
             (expand-file-name "lisp/emacs-ask/lisp/" user-emacs-directory))
(require 'emacs-ask)

;; 如果 GUI Emacs 找不到 python3，按你的实际路径设置：
;; (setq emacs-ask-python "/opt/homebrew/bin/python3")

(global-set-key (kbd "C-c a") #'emacs-ask)
```

也可使用 `use-package`，不需要 MELPA 安装：

```elisp
(use-package emacs-ask
  :ensure nil
  :load-path "lisp/emacs-ask/lisp/"
  :bind (("C-c a" . emacs-ask)))
```

重新加载配置（`M-x eval-buffer` 或重启 Emacs）。建议加载常用 Mode / 插件后运行：

```
M-x emacs-ask-index RET
```

导出当前 session 的已注册且有文档的交互函数，在独立进程中分批计算向量。日志窗口 `*emacs-ask index*` 会显示进度，完成后提示 `index ready`。首次全量索引可能耗时较长，取决于命令数量和模型推理速度；之后增量更新。索引过程中仍可以编辑。首次导出命令的步骤在 Emacs 主线程中执行，可能短暂阻塞。

## 2. 使用

```
C-c a
Ask Emacs: 如何打开文件 RET
Command (possible matches): find-file RET
find-file: help RET
```

候选项可能包括（示例，非实测模型输出）：

```
find-file                 C-x C-f     Edit a file.
find-file-other-window    C-x 4 f     Edit a file in another window.
find-file-other-frame     C-x 5 f     Edit a file in another frame.
```

快捷键实时查询自你的 Emacs，默认键可能因配置和 Mode 而改变。无已验证的键绑定时显示 `M-x`；特殊鼠标、菜单及 remap 事件被过滤。用原生 `completing-read`，兼容 Vertico 等补全前端。候选列表按照检索排序返回（第三方补全前端如果强行重排，显示顺序可能不同）。

| 命令 | 作用 |
|---|---|
| `emacs-ask` | 搜索，选择命令，再选择 help / execute / translate / copy |
| `emacs-ask-help` | 搜索后直接查看帮助 |
| `emacs-ask-execute` | 搜索后执行选择的命令，默认需要二次确认 |
| `emacs-ask-translate` | 搜索后翻译选中的原始 docstring（需配置） |
| `emacs-ask-index` | 增量更新索引 |
| `emacs-ask-rebuild-index` | 强制重建向量；失败不覆盖旧索引 |
| `emacs-ask-cancel-index` | 取消索引，正常增量和重建均可在相同配置下重试 |
| `emacs-ask-index-log` | 查看建库进度和错误 |
| `emacs-ask-status` | 查看索引条数、模型、维度及缓存数量 |
| `emacs-ask-export` | 导出独立 UTF-8 JSON，用于调试或命令行建库 |

`C-g` 可取消搜索或翻译等待；索引任务使用 `emacs-ask-cancel-index` 取消。取消本地进程后，Ollama 可能仍完成已经收到的推理请求，但不会再发布该任务的未提交索引。

若希望更像 M-x：

```elisp
(setq emacs-ask-default-action 'execute
      emacs-ask-confirm-execute nil)
```

仍需明确选择一个命令，不会自动执行 Top 1。可用 `C-u C-c a` 将原始 prefix argument 传给选中命令。依赖特定调用按键事件的命令（例如 `self-insert-command`）不适合从这种命令搜索器执行，和普通 M-x 类似。执行会作用于查询发起时的窗口和 Buffer；若窗口内容改变则取消执行。

## 3. 按需中文翻译（可选）

默认只安装 Embedding，不安装任何生成模型。候选项显示英文 docstring 的第一行，中文提问不需要预先翻译知识库。

如需要翻译选中的完整 docstring，可额外安装一个小型本地模型：

```sh
ollama pull qwen3:0.6b
```

```elisp
(setq emacs-ask-translation-model "qwen3:0.6b")
```

然后选择 `translate`，或运行 `M-x emacs-ask-translate`。译文与原文同时显示；常见命令名、快捷键、Emacs docstring 引用被保护并验证，模型输出不满足标记完整性检查会报错而不是写入错误缓存。翻译缓存以原文、模型 digest、提示词版本作为 key。

小型生成模型可能翻译不准；标记检查不能保证所有代码或语义不变。对长文档（超过 12000 字符）默认不调用模型。使用原始帮助作为权威来源。翻译使用单独的本地模型，并不参与命令检索。若已有本地 Apple Translation.framework 服务，可通过自定义函数接入，不假设其 HTTP API 格式：

```elisp
;; 该函数由你实现：输入原始 docstring 字符串，返回中文字符串。
;; 自定义适配器需自行处理缓存、超时、格式保护及异常。
;; (setq emacs-ask-translate-function #'my-local-translate)
```

## 4. 常用配置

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

- `emacs-ask-min-score` 默认 nil；可按实测设置阈值。余弦分数不是概率，阈值不能跨模型直接复用。
- `emacs-ask-keep-alive` 设为 `"0s"` 可请求 Ollama 在调用结束后卸载模型（会增加下一次启动延迟，也会拖慢批量建库）。
- 调整模型、向量维度、输入 profile 后重新运行 `emacs-ask-index`。Qwen3 模型支持指定低维输出；其他模型需根据其能力配置维度和 `e5`/`plain` 格式。不是所有 Ollama 模型都支持自定义维度。
- `emacs-ask-data-directory` 默认 `~/.emacs.d/emacs-ask/`，可为不同配置或不同 Emacs 版本设置独立目录。
- 本程序只接受本地 HTTP loopback URL，不使用代理，不跟随重定向，拒绝 Ollama 返回的 remote 模型标识。若需要严格禁用 Ollama 自身的云功能，按 Ollama 版本配置 `OLLAMA_NO_CLOUD=1`，或用系统防火墙限制 Ollama。初次下载模型需要联网，之后本地推理不需要联网。

## 5. 实现与稳定性

```
Emacs / Elisp
  export -> JSON -> Python CLI index -> Ollama /api/embed -> SQLite
  query  -> Python CLI search -> query embedding -> cosine similarity
         <- candidates from SQLite (real command names only)
  verify live command + key-binding -> completing-read -> chosen action
```

- 导出由 `mapatoms` / `commandp` / `documentation` 获取的当前会话中的交互函数，不会有意加载所有尚未注册的库。排除无文档命令和键盘宏；记录跳过数量。原始文档完整保存，索引输入只取前 3200 字符，另加入命令名及名称分词。官方 Info 手册和多步骤问答属于未来扩展，并未实现。
- `qwen3` profile 使用英文任务指令包装查询，原始文档不使用同一查询前缀；`e5` profile 使用 `query:` / `passage:`。
- SQLite WAL，内容 SHA-256、向量配置、模型 digest 一起决定缓存兼容性；按 batch 持久化向量，成功后通过一个事务发布命令快照。失败、取消、空导出或模型变化时旧快照不会被替换。正常增量和重建均支持相同输入重试；删除的命令会从下一次成功的快照中移除。重建的暂存向量与旧索引隔离。
- 搜索读取单一 SQLite 快照，验证模型 digest 与维度；以归一化 float32 向量点积做余弦排序，精确命令名优先，再附加小幅英文命令名称匹配加权。返回实际文档，无生成式回答。排序可能不准确；无阈值时总会返回最接近的若干项，并不意味着存在正确答案。
- Emacs 用 `intern-soft` 和 `commandp` 验证命令；以原 Buffer 的 `current-active-maps` / `where-is-internal` / `key-binding` 验证键绑定，避免把已被覆盖或 remap 的键误当作当前绑定。候选过期时过滤，不强行执行；返回时检查窗口仍然对应原 Buffer。
- 约 20,000 条 384 维向量占 29.3 MiB（不含 SQLite、Docstring、Python 运行时及 Ollama）。默认查询启动短命 Python 子进程，使用标准库数组进行线性扫描；对于更大知识库可再替换 Rust/SIMD 后端或向量索引。没有测量真实 Mac 端的延迟。

## 6. 命令行使用和调试

进入项目目录：

```sh
# 如果索引目录不是默认值，使用 --db /path/to/index.sqlite3（在子命令之前）。
python3 emacs_ask.py status
python3 emacs_ask.py search --limit 5 -- '如何打开文件'
# 自己 M-x emacs-ask-export 导出的文件
python3 emacs_ask.py index /path/to/commands.json
python3 emacs_ask.py index /path/to/commands.json --rebuild
```

标准输出为 JSON，进度及失败原因输出到标准错误。退出码 0 成功，非 0 失败。`emacs-ask-status` 不需要 Ollama 在线。

| 问题 | 处理 |
|---|---|
| `Cannot find python3` | 设置 `emacs-ask-python` 为绝对路径；检查 Python >= 3.10 |
| `Cannot reach Ollama` | 检查 `ollama serve`、端口和 `emacs-ask-ollama-url` |
| `Local model ... not found` | 先 `ollama pull qwen3-embedding:0.6b` |
| `Embedding dimension mismatch` | 升级 Ollama 或检查模型是否支持 `dimensions`；调整维度并重建 |
| `model ... changed` | 重新运行 `emacs-ask-index`（会自动识别需要重算的向量） |
| `No live matching commands` | 加载相关插件/Mode 后重新索引 |
| 搜索总返回不相关结果 | 测试更明确的提问、增大 `emacs-ask-result-limit`，或调整模型 |
| 翻译破坏保护标记 | 查看原始帮助、使用较强翻译模型，或接入自定义翻译函数 |
| 建库失败 | `M-x emacs-ask-index-log`；修复错误后重试，不必删除 DB |

只有在确定不需要旧索引并且所有任务结束后，才手动删除 `emacs-ask-data-directory`；`emacs-ask-rebuild-index` 一般更安全。

## 7. 测试与验证状态

```sh
# 后端测试：真实子进程、HTTP、SQLite，模拟模型响应，不需要 Ollama。
python3 -m unittest discover -s tests -v

# Emacs 端 ERT（本机 Emacs + Python 即可，不需要模型）
emacs -Q --batch -L lisp -l tests/emacs-ask-test.el \
  -f ert-run-tests-batch-and-exit

# 可选：Emacs Lisp byte-compile
emacs -Q --batch -L lisp -f batch-byte-compile lisp/emacs-ask.el

# 真正的检索质量评估：建好自己的索引、启动 Ollama 后运行。
python3 tests/evaluate.py
```

交付环境没有 Emacs、Rust 或真实 Ollama，无法执行 ERT、实际模型推理及 macOS GUI 集成测试。已运行后端模拟 HTTP 集成测试；请在你的 Mac 上执行 ERT 和实际模型评估。`evaluate.py` 包含 24 个中文 Emacs 操作查询，报告 Recall@1/5/10，供实际模型选型使用，允许人工检查其他合理候选。没有提供假造的召回率或性能数字。

## 8. 文件结构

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

参考 API：
- Ollama Embed: https://docs.ollama.com/api/embed
- Ollama local model list: https://docs.ollama.com/api/tags
- Qwen3 Embedding: https://huggingface.co/Qwen/Qwen3-Embedding-0.6B
- Emacs Interactive Call: https://www.gnu.org/software/emacs/manual/html_node/elisp/Interactive-Call.html
