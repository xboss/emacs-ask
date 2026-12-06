;;; emacs-ask.el --- Local semantic Emacs command search -*- lexical-binding: t; -*-
;; Version: 0.1.0
;; Package-Requires: ((emacs "29.1"))
;; SPDX-License-Identifier: MIT

;;; Commentary:
;; Find commands using natural language, without inventing command names or keys.
;; Requires Python 3.10+ and local Ollama. See README.md for setup.

;;; Code:
(require 'cl-lib)
(require 'json)
(require 'seq)
(require 'subr-x)

(defgroup emacs-ask nil
  "Local semantic search of Emacs commands."
  :group 'help :prefix "emacs-ask-")

(defconst emacs-ask--package-root
  (expand-file-name ".." (file-name-directory
                           (or load-file-name buffer-file-name default-directory))))

(defcustom emacs-ask-python "python3"
  "Python executable (3.10 or newer); use an absolute path for GUI Emacs if needed."
  :type 'string)
(defcustom emacs-ask-backend
  (expand-file-name "emacs_ask.py" emacs-ask--package-root)
  "Absolute path to the Python backend script."
  :type 'file)
(defcustom emacs-ask-data-directory
  (expand-file-name "emacs-ask/" user-emacs-directory)
  "Index and export directory. Use separate directories for separate Emacs profiles."
  :type 'directory)
(defcustom emacs-ask-ollama-url "http://127.0.0.1:11434"
  "Local Ollama HTTP origin. Only loopback addresses are supported."
  :type 'string)
(defcustom emacs-ask-model "qwen3-embedding:0.6b"
  "Local Ollama embedding model. Reindex after changing this setting."
  :type 'string)
(defcustom emacs-ask-dimensions 384
  "Number of embedding dimensions. Reindex after changing this setting."
  :type 'integer)
(defcustom emacs-ask-profile 'qwen3
  "Embedding input format. Reindex after changing this setting."
  :type '(choice (const qwen3) (const e5) (const plain)))
(defcustom emacs-ask-keep-alive "2m"
  "How long Ollama should retain a model in memory."
  :type 'string)
(defcustom emacs-ask-timeout 120
  "Network timeout per Ollama request, in seconds."
  :type 'integer)
(defcustom emacs-ask-query-timeout 150
  "Wall-clock timeout in seconds for a complete search or status request."
  :type 'integer)
(defcustom emacs-ask-translation-timeout 300
  "Wall-clock timeout for the translation subprocess, in seconds."
  :type 'integer)
(defcustom emacs-ask-batch-size 16
  "Number of docstrings per indexing request."
  :type 'integer)
(defcustom emacs-ask-result-limit 20
  "Maximum number of candidates requested from the backend."
  :type 'integer)
(defcustom emacs-ask-min-score nil
  "Optional minimum cosine similarity; nil shows the best available candidates.
Scores are not probabilities; calibrate on real queries before setting this."
  :type '(choice (const :tag "No threshold" nil) float))
(defcustom emacs-ask-default-action 'choose
  "Action after choosing a result. Never executes a command automatically.
`choose' prompts for the action; `help' displays help; `execute' executes the
explicitly chosen command; `translate' shows a translated document."
  :type '(choice (const choose) (const help) (const execute) (const translate)))
(defcustom emacs-ask-translation-model nil
  "Optional local Ollama chat model for on-demand translation, e.g. qwen3:0.6b.
Nil disables the built-in translation feature. Search never uses this model."
  :type '(choice (const :tag "Disabled" nil) string))
(defcustom emacs-ask-translate-function nil
  "Optional custom function accepting a raw docstring and returning Chinese text.
It overrides the built-in translation backend. The function must handle its own
caching, timeout and errors. This can adapt an existing local translation service."
  :type '(choice (const :tag "Use optional built-in model" nil) function))
(defcustom emacs-ask-confirm-execute t
  "Whether to confirm a selected command before executing it.
Set nil for M-x-like execution after explicitly choosing a result."
  :type 'boolean)

(defvar emacs-ask--index-process nil)
(defvar emacs-ask--log-buffer "*emacs-ask index*")
(defvar emacs-ask--last-export-count 0)
(defvar emacs-ask--last-export-skipped 0)
(defvar emacs-ask-history nil)
(defvar emacs-ask-command-history nil)

(defun emacs-ask--db-file ()
  (expand-file-name "index.sqlite3" emacs-ask-data-directory))

(defun emacs-ask--argv (&rest arguments)
  "Return the backend invocation for ARGUMENTS. No shell is involved."
  (let ((python (executable-find emacs-ask-python)))
    (unless python
      (user-error "Cannot find %s; set emacs-ask-python to an absolute path" emacs-ask-python))
    (unless (file-readable-p emacs-ask-backend)
      (user-error "Cannot read emacs-ask-backend: %s" emacs-ask-backend))
    (when (or (file-remote-p emacs-ask-backend)
              (file-remote-p emacs-ask-data-directory))
      (user-error "emacs-ask requires a local backend and index directory"))
    (append (list python "-X" "utf8" (expand-file-name emacs-ask-backend)
                  "--db" (emacs-ask--db-file)
                  "--url" emacs-ask-ollama-url
                  "--model" emacs-ask-model
                  "--dimensions" (number-to-string emacs-ask-dimensions)
                  "--profile" (symbol-name emacs-ask-profile)
                  "--timeout" (number-to-string emacs-ask-timeout)
                  "--keep-alive" emacs-ask-keep-alive)
            (when emacs-ask-translation-model
              (list "--translation-model" emacs-ask-translation-model))
            arguments)))

(defun emacs-ask--collect-commands ()
  "Collect documented interactive functions currently registered in `obarray'.
Autoloaded commands with accessible documentation are included. Libraries not
registered in this Emacs session are not forcibly loaded."
  (let (rows (skipped 0))
    (mapatoms
     (lambda (sym)
       (condition-case nil
           (when (commandp sym t)
             (let ((doc (documentation sym t)))
               (if (and (stringp doc) (not (string-blank-p doc)))
                   (push `((name . ,(symbol-name sym))
                           (documentation . ,(substring-no-properties doc))
                           (source . ,(or (ignore-errors (symbol-file sym 'defun)) "")))
                         rows)
                 (cl-incf skipped))))
         (error (cl-incf skipped)))))
    (setq emacs-ask--last-export-count (length rows)
          emacs-ask--last-export-skipped skipped)
    (sort rows (lambda (a b) (string< (alist-get 'name a) (alist-get 'name b))))))

(defun emacs-ask-export (file)
  "Export current documented commands as UTF-8 JSON to FILE."
  (interactive (list (read-file-name "Export commands to: " nil nil nil "commands.json")))
  (let ((rows (emacs-ask--collect-commands))
        (coding-system-for-write 'utf-8-unix)
        (file (expand-file-name file)))
    (unless rows (user-error "No documented commands found; index not changed"))
    (make-directory (file-name-directory file) t)
    (let ((tmp (make-temp-file (expand-file-name ".emacs-ask-export-" (file-name-directory file)))))
      (unwind-protect
          (progn
            (with-temp-file tmp
              (insert (json-serialize (vconcat rows))))
            (rename-file tmp file t))
        (when (file-exists-p tmp) (delete-file tmp))))
    (when (called-interactively-p 'interactive)
      (message "Exported %d commands (%d skipped)" (length rows) emacs-ask--last-export-skipped))
    (length rows)))

(defun emacs-ask--index-sentinel (process _event)
  (when (and (memq (process-status process) '(exit signal failed))
             (not (process-get process 'emacs-ask-finished)))
    (process-put process 'emacs-ask-finished t)
    (let ((success (and (eq (process-status process) 'exit)
                        (zerop (process-exit-status process))))
          (file (process-get process 'emacs-ask-export)))
      (when (and file (file-exists-p file)) (ignore-errors (delete-file file)))
      (when (eq process emacs-ask--index-process)
        (setq emacs-ask--index-process nil))
      (if success
          (message "emacs-ask: index ready. Run M-x emacs-ask")
        (message "emacs-ask: indexing stopped or failed; see %s" emacs-ask--log-buffer)))))

(defun emacs-ask-index (&optional rebuild)
  "Export registered commands and update the index asynchronously.
With REBUILD (interactively C-u), regenerate all vectors. The old index remains
usable until the new snapshot is fully committed."
  (interactive "P")
  (when (and (processp emacs-ask--index-process)
             (process-live-p emacs-ask--index-process))
    (user-error "An index job is already running; use M-x emacs-ask-index-log"))
  (make-directory emacs-ask-data-directory t)
  (let* ((file (make-temp-file (expand-file-name "commands-" emacs-ask-data-directory) nil ".json"))
         (default-directory (file-name-as-directory (expand-file-name emacs-ask-data-directory)))
         (buffer (get-buffer-create emacs-ask--log-buffer))
         (started nil))
    (unwind-protect
        (progn
          (message "emacs-ask: collecting command documentation...")
          (emacs-ask-export file)
          (with-current-buffer buffer
            (let ((inhibit-read-only t))
              (erase-buffer)
              (insert (format "Exported %d commands; %d skipped.\n" emacs-ask--last-export-count emacs-ask--last-export-skipped))))
          (let* ((argv (apply #'emacs-ask--argv
                              (append (list "index" file "--batch" (number-to-string emacs-ask-batch-size))
                                      (when rebuild '("--rebuild")))))
                 ;; Set a custom sentinel only after storing process metadata.
                 (proc (make-process :name "emacs-ask-index" :buffer buffer
                                     :command argv :connection-type 'pipe
                                     :coding 'utf-8-unix :noquery t :sentinel #'ignore)))
            (setq emacs-ask--index-process proc started t)
            (process-put proc 'emacs-ask-export file)
            (set-process-sentinel proc #'emacs-ask--index-sentinel)
            (unless (process-live-p proc) (emacs-ask--index-sentinel proc "finished")))
          (display-buffer buffer)
          (message "emacs-ask: indexing %d commands (see %s)" emacs-ask--last-export-count emacs-ask--log-buffer))
      (unless started (when (file-exists-p file) (delete-file file))))))

(defun emacs-ask-rebuild-index ()
  "Rebuild all embeddings without destroying the active index first."
  (interactive)
  (emacs-ask-index t))

(defun emacs-ask-index-log ()
  "Show the indexing log."
  (interactive)
  (if-let* ((buffer (get-buffer emacs-ask--log-buffer)))
      (display-buffer buffer)
    (user-error "No indexing log yet")))

(defun emacs-ask-cancel-index ()
  "Cancel the indexing subprocess; completed batches remain cached."
  (interactive)
  (if (and (processp emacs-ask--index-process) (process-live-p emacs-ask--index-process))
      (progn (delete-process emacs-ask--index-process) (message "emacs-ask: indexing cancelled"))
    (message "emacs-ask: no index job running")))

(defun emacs-ask--request (timeout &rest args)
  "Run backend ARGS, returning parsed JSON. Cancel safely with C-g.
The synchronous command loop preserves the original interactive command context;
process waits yield to Emacs timers and redisplay. TIMEOUT is a wall-clock limit."
  (let ((stdout (generate-new-buffer " *emacs-ask-out*"))
        (stderr (generate-new-buffer " *emacs-ask-err*"))
        (deadline (+ (float-time) timeout))
        (default-directory (expand-file-name "~/"))
        proc)
    (unwind-protect
        (progn
          (setq proc (make-process :name "emacs-ask-request"
                                   :buffer stdout :stderr stderr
                                   :command (apply #'emacs-ask--argv args)
                                   :connection-type 'pipe :coding 'utf-8-unix
                                   :noquery t :sentinel #'ignore))
          (when-let* ((errproc (get-buffer-process stderr)))
            (set-process-query-on-exit-flag errproc nil)
            (set-process-sentinel errproc #'ignore))
          (while (process-live-p proc)
            (when (>= (float-time) deadline)
              (user-error "emacs-ask: request timed out (%ss)" timeout))
            (accept-process-output proc 0.05))
          ;; Drain pending output for both pipes after exit.
          (while (accept-process-output proc 0.01))
          (when-let* ((errproc (get-buffer-process stderr)))
            (while (accept-process-output errproc 0.01)))
          (unless (and (eq (process-status proc) 'exit) (zerop (process-exit-status proc)))
            (user-error "%s" (with-current-buffer stderr
                                (let ((str (string-trim (buffer-string))))
                                  (if (string-empty-p str) "emacs-ask backend failed" str)))))
          (with-current-buffer stdout
            (condition-case err
                (json-parse-string (buffer-string) :object-type 'alist :array-type 'list
                                   :null-object nil :false-object nil)
              (error (user-error "Invalid emacs-ask response: %s" (error-message-string err))))))
      (when (and (processp proc) (process-live-p proc)) (delete-process proc))
      (when-let* ((errproc (and (buffer-live-p stderr) (get-buffer-process stderr))))
        (when (process-live-p errproc) (delete-process errproc)))
      (when (buffer-live-p stdout) (kill-buffer stdout))
      (when (buffer-live-p stderr) (kill-buffer stderr)))))

(defun emacs-ask-status ()
  "Display index configuration and cache counts without contacting Ollama."
  (interactive)
  (let* ((data (emacs-ask--request 15 "status"))
         (active (alist-get 'active data))
         (spec (alist-get 'spec active)))
    (if active
        (message "emacs-ask: %s commands; model %s (%s dims); %s cached vectors; %s translations"
                 (alist-get 'count active) (alist-get 'model spec) (alist-get 'dimensions spec)
                 (alist-get 'cached_vectors data) (alist-get 'cached_translations data))
      (message "emacs-ask: no completed index"))))

(defun emacs-ask--keyboard-key-p (key)
  "Exclude mouse, menu and synthetic remapping bindings from KEY."
  (not (string-match-p
        "\\(?:mouse-\\|wheel-\\|<menu-bar>\\|<tool-bar>\\|<tab-bar>\\|<remap>\\|<touchscreen\\|<scroll-bar>\\)"
        (key-description key))))

(defun emacs-ask--keys (command)
  "Return verified keyboard shortcuts of COMMAND in the current buffer/window."
  (let* ((maps (current-active-maps t))
         (keys (where-is-internal command maps nil nil))
         (valid (cl-loop for key in keys
                         when (and (emacs-ask--keyboard-key-p key)
                                   (eq (key-binding key) command))
                         collect (key-description key))))
    (sort (delete-dups valid)
          (lambda (a b) (if (= (length a) (length b)) (string< a b) (< (length a) (length b)))))))

(defun emacs-ask--short-doc (command row)
  "Return a one-line summary, preferring COMMAND's live doc over ROW's snapshot."
  (let* ((doc (or (ignore-errors (documentation command t))
                  (alist-get 'documentation row) ""))
         (first (or (seq-find (lambda (line) (not (string-blank-p line)))
                              (split-string doc "\n")) ""))
         (text (or (ignore-errors (substitute-command-keys first)) first)))
    (truncate-string-to-width (string-trim (replace-regexp-in-string "[\n\r\t]+" " " text)) 90 nil nil "…")))

(defun emacs-ask--candidates (results)
  "Build annotated candidates in the originating buffer's context.
Omit commands that no longer exist or are no longer interactive."
  (let ((seen (make-hash-table :test 'equal)) rows)
    (dolist (row results)
      (let* ((name (alist-get 'name row))
             (sym (and (stringp name) (intern-soft name))))
        (when (and sym (ignore-errors (commandp sym t)) (not (gethash name seen)))
          (puthash name t seen)
          (let* ((keys (ignore-errors (emacs-ask--keys sym)))
                 (summary (emacs-ask--short-doc sym row))
                 (score (alist-get 'score row)))
            (push (list name sym keys summary score (alist-get 'documentation row)) rows)))))
    (nreverse rows)))

(defun emacs-ask--read-candidate (rows)
  "Read one candidate from ROWS while preserving retrieval order."
  (let* ((table (make-hash-table :test 'equal))
         (names (mapcar #'car rows))
         (completion
          (lambda (string predicate action)
            (if (eq action 'metadata)
                `(metadata
                  (category . emacs-ask-command)
                  (display-sort-function . identity)
                  (cycle-sort-function . identity)
                  (annotation-function .
                   ,(lambda (name)
                      (let* ((row (gethash name table))
                             (keys (nth 2 row))
                             (label (if keys (string-join (seq-take keys 2) ", ") "M-x")))
                        (concat "  " (propertize label 'face 'font-lock-keyword-face)
                                "  " (propertize (or (nth 3 row) "") 'face 'completions-annotations))))))
              (complete-with-action action names string predicate)))))
    (dolist (row rows) (puthash (car row) row table))
    (gethash (completing-read "Command (possible matches): " completion nil t nil
                              'emacs-ask-command-history (car names)) table)))

(defun emacs-ask--ensure-origin (window buffer)
  "Return to WINDOW/BUFFER or refuse to run in a different editing context."
  (unless (and (window-live-p window) (buffer-live-p buffer) (eq (window-buffer window) buffer))
    (user-error "Original window/buffer changed; run emacs-ask again"))
  (select-window window))

(defun emacs-ask--show-translation (row)
  "Translate the selected ROW, preserving the original documentation."
  (let* ((command (nth 1 row))
         (live (documentation command t))
         (data (cond
                ((functionp emacs-ask-translate-function)
                 (let ((text (funcall emacs-ask-translate-function live)))
                   (unless (and (stringp text) (not (string-blank-p text)))
                     (user-error "Custom translator returned no text"))
                   `((original . ,live) (translation . ,text))))
                (emacs-ask-translation-model
                 (unless (equal live (nth 5 row))
                   (user-error "Documentation changed; run emacs-ask-index before translating"))
                 (message "emacs-ask: translating documentation (C-g to cancel)...")
                 (emacs-ask--request emacs-ask-translation-timeout "translate" "--" (car row)))
                (t (user-error "Set emacs-ask-translation-model or emacs-ask-translate-function first"))))
         (translated (alist-get 'translation data))
         (original (alist-get 'original data))
         (keys (emacs-ask--keys command)))
    (unless (and (stringp translated) (not (string-blank-p translated)) (equal original live))
      (user-error "Translation is missing or its source changed; update the index"))
    (unless (string-match-p "\\cC" translated)
      (user-error "Translator returned no Chinese text; try a stronger model or custom translator"))
    (with-help-window "*emacs-ask translation*"
      (princ (format "%s\nKeys: %s\n\nChinese translation (verify against original):\n\n%s\n\nOriginal:\n\n%s\n"
                     command (if keys (string-join keys ", ") (concat "M-x " (symbol-name command)))
                     translated (substitute-command-keys original))))))

(defun emacs-ask--run (action prefix)
  "Search, choose a command and apply ACTION with original PREFIX."
  (when (minibufferp) (user-error "Run emacs-ask from an editing buffer"))
  (let* ((origin-window (selected-window))
         (origin-buffer (current-buffer))
         (query (string-trim (read-string "Ask Emacs: " nil 'emacs-ask-history))))
    (when (string-empty-p query) (user-error "Empty query"))
    (message "emacs-ask: searching (C-g to cancel)...")
    (let* ((data (apply #'emacs-ask--request emacs-ask-query-timeout
                        (append (list "search" "--limit" (number-to-string emacs-ask-result-limit))
                                (when emacs-ask-min-score (list "--min-score" (number-to-string emacs-ask-min-score)))
                                (list "--" query))))
           (rows (progn (emacs-ask--ensure-origin origin-window origin-buffer)
                        (emacs-ask--candidates (alist-get 'results data)))))
      (unless rows (user-error "No live matching commands; try another query or update the index"))
      (let* ((row (emacs-ask--read-candidate rows))
             (command (nth 1 row)))
        (unless (and command (commandp command t)) (user-error "Command no longer available"))
        (when (eq action 'choose)
          (setq action (intern (completing-read (format "%s: " command)
                                                '("help" "execute" "translate" "copy") nil t nil nil "help"))))
        (emacs-ask--ensure-origin origin-window origin-buffer)
        (pcase action
          ('help (describe-function command))
          ('translate (emacs-ask--show-translation row))
          ('copy (kill-new (symbol-name command)) (message "Copied %s" command))
          ('execute
           (when (or (not emacs-ask-confirm-execute)
                     (yes-or-no-p (format "Execute %s? " command)))
             (emacs-ask--ensure-origin origin-window origin-buffer)
             ;; Commands execute only after an explicit selection, with live validation.
             (unless (commandp command t) (user-error "Command no longer available"))
             (let ((current-prefix-arg prefix))
               (setq this-command command real-this-command command)
               (command-execute command 'record))))
          (_ (user-error "Unknown emacs-ask action %S" action)))))))

;;;###autoload
(defun emacs-ask (&optional prefix)
  "Find an Emacs command by natural language, then choose what to do with it."
  (interactive "P")
  (emacs-ask--run emacs-ask-default-action prefix))

;;;###autoload
(defun emacs-ask-execute (&optional prefix)
  "Find an Emacs command by natural language and explicitly execute it."
  (interactive "P")
  (emacs-ask--run 'execute prefix))

;;;###autoload
(defun emacs-ask-help ()
  "Find an Emacs command by natural language and show its original help."
  (interactive)
  (emacs-ask--run 'help nil))

;;;###autoload
(defun emacs-ask-translate ()
  "Find an Emacs command by natural language and show its translated documentation."
  (interactive)
  (emacs-ask--run 'translate nil))

(provide 'emacs-ask)
;;; emacs-ask.el ends here
