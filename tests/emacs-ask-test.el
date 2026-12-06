;;; emacs-ask-test.el --- ERT tests -*- lexical-binding: t; -*-
(require 'ert)
(require 'cl-lib)
(require 'emacs-ask)

(defun emacs-ask-test-command ()
  "A documented test command for semantic search."
  (interactive))

(defun emacs-ask-test-not-command ()
  "A documented ordinary function, not a command.")

(ert-deftest emacs-ask-export-live-command ()
  (let ((file (make-temp-file "emacs-ask-ert-" nil ".json")))
    (unwind-protect
        (progn
          (should (> (emacs-ask-export file) 0))
          (let* ((rows (with-temp-buffer
                         (insert-file-contents file)
                         (json-parse-buffer :object-type 'alist :array-type 'list)))
                 (names (mapcar (lambda (row) (alist-get 'name row)) rows)))
            (should (member "emacs-ask-test-command" names))
            (should (member "find-file" names))
            (should-not (member "emacs-ask-test-not-command" names))))
      (delete-file file))))

(ert-deftest emacs-ask-keys-live-local-map ()
  (save-window-excursion
    (let ((buf (generate-new-buffer " *emacs-ask-ert-keys*")))
      (unwind-protect
          (progn
            (switch-to-buffer buf)
            (use-local-map (make-sparse-keymap))
            (local-set-key (kbd "C-c a") #'emacs-ask-test-command)
            (should (member "C-c a" (emacs-ask--keys 'emacs-ask-test-command)))
            (local-set-key (kbd "C-c a") #'ignore)
            (should-not (member "C-c a" (emacs-ask--keys 'emacs-ask-test-command))))
        (kill-buffer buf)))))

(ert-deftest emacs-ask-filters-stale-commands ()
  (let* ((rows (emacs-ask--candidates
                '(((name . "emacs-ask-test-command") (score . 0.9) (documentation . "Test."))
                  ((name . "emacs-ask-this-command-does-not-exist") (score . 0.8))
                  ((name . "emacs-ask-test-not-command") (score . 0.7))
                  ((name . "emacs-ask-test-command") (score . 0.6))))))
    (should (= 1 (length rows)))
    (should (eq 'emacs-ask-test-command (nth 1 (car rows))))))

(ert-deftest emacs-ask-completion-uses-ranked-candidates ()
  (let ((rows '(("save-buffer" save-buffer ("C-x C-s") "Save." 0.9 "Save.")
                ("find-file" find-file ("C-x C-f") "Edit." 0.8 "Edit."))))
    (cl-letf (((symbol-function 'completing-read)
               (lambda (_prompt table &rest _)
                 (let* ((metadata (funcall table "" nil 'metadata))
                        (annotation (cdr (assq 'annotation-function (cdr metadata)))))
                   (should (eq (cdr (assq 'display-sort-function (cdr metadata))) 'identity))
                   (should (string-match-p "C-x C-s" (funcall annotation "save-buffer")))
                   (should (equal (funcall table "" nil t) '("save-buffer" "find-file")))
                   "save-buffer"))))
      (should (eq (nth 1 (emacs-ask--read-candidate rows)) 'save-buffer)))))

(ert-deftest emacs-ask-rejects-changed-origin ()
  (save-window-excursion
    (let ((win (selected-window))
          (original (current-buffer))
          (new (generate-new-buffer " *emacs-ask-ert-origin*")))
      (unwind-protect
          (progn
            (set-window-buffer win new)
            (should-error (emacs-ask--ensure-origin win original) :type 'user-error))
        (kill-buffer new)))))

(ert-deftest emacs-ask-request-json-and-error ()
  (skip-unless (executable-find emacs-ask-python))
  (let ((script (make-temp-file "emacs-ask-test-backend-" nil ".py"))
        (emacs-ask-backend nil))
    (unwind-protect
        (progn
          (setq emacs-ask-backend script)
          (with-temp-file script
            (insert "import json, sys\nif sys.argv[-1] == 'fail':\n    print('injected error', file=sys.stderr)\n    sys.exit(1)\nprint(json.dumps({'name': 'find-file', 'text': '\\u4e2d\\u6587'}))\n"))
          (should (equal (alist-get 'name (emacs-ask--request 5 "status")) "find-file"))
          (should (equal (alist-get 'text (emacs-ask--request 5 "status")) "中文"))
          (should-error (emacs-ask--request 5 "fail") :type 'user-error))
      (delete-file script))))
