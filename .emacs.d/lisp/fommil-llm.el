;;; fommil-llm.el --- LLM chatbot interaction -*- lexical-binding: t -*-

;; Copyright (C) 2026 Sam Halliday
;; License: http://www.gnu.org/licenses/lgpl-3.0.en.html

;;; Commentary:
;;
;; This customises the gptel LLM chatbot interface (M-x gptel) with a suite of
;; tools that assist without getting in the way. It is important that the blast
;; radius of all tools is minimised, any mutations or access to potentially
;; sensitive data requires user consent (there is an allow list of file suffixes
;; that can bypass user auth). As much as possible, everything is done in Emacs
;; for transparency (e.g. the LLM can only open files in Emacs, and cannot close
;; them). The LLM cannot run arbitrary code and cannot create or edit project
;; files. The only way the LLM can edit files in your project is by proposing
;; diffs.
;;
;; The biggest compromise is web search and fetch, which is provided through an
;; MCP (exa or ddg).
;;
;; Note that Emacs' diff-mode is pretty rubbish by default, and we use it
;; heavily in this workflow. I recommend customising diff-mode (see my init.el
;; for my setup).
;;
;;
;; Some thoughts on tooling choice: I used to have a lot more tools that
;; required permissions (e.g. git and arbitrary shell commands) but the LLM
;; reaches for them far too eagerly, so less is more.
;;
;; It would be interesting to have some agents that we can spawn that have a
;; much more limited set of tools, e.g. to summarise an entire codebase one file
;; at a time, then aggregated into packages, etc. But I need to find a suitable
;; CLI for that. It is not too hard to write standalone / one-shot scripts that
;; can use the upstream LLM API (e.g. bedrock) directly.
;;
;;
;; # Backends
;;
;; gptel supports many LLM backends see `M-x finder-commentary RET gptel RET`.
;; However, as a quick start this function defines a few backends. Note that
;; only one can be used at a time, swap between them with
;; gptel-fommil-select-model (defined below)
(defun gptel-fommil-example-backends ()
  (interactive)
  ;; 0.6b is just for testing, it's useless
  ;; ollama pull qwen3:0.6b
  ;; 3.6 27b really needs a GPU with 24GB+
  ;; ollama pull qwen3.6:27b
  ;; and even 8b realistically needs a GPU
  ;; ollama pull qwen3:8b
  (require 'gptel-ollama)
  ;; don't forget to add :capabilities and :media-type if you want extra
  (let ((models '(qwen3:8b qwen3.6:27b qwen3:0.6b)))
    (setq
     gptel-model (car models)
     gptel-backend (gptel-make-ollama "Ollama"
                     :host "localhost:11434"
                     :models models)))

  ;; Anthropic uses your account at platform.claude.com (not claude.ai)
  ;;
  ;; Store API keys in ~/.authinfo
  ;;
  ;;   machine api.anthropic.com login apikey password sk-ant-...
  (require 'gptel-anthropic)
  (setq
   gptel-model 'claude-opus-4-7
   gptel-backend (gptel-make-anthropic "Anthropic"
                   :key #'gptel-api-key-from-auth-source))

  ;; OpenAI uses your account at platform.openai.com (not chatgpt.com)
  ;;
  ;; Store API keys in ~/.authinfo
  ;;
  ;;   machine api.openai.com login apikey password sk-...
  (require 'gptel-openai)
  (setq
   gptel-model 'gpt-5.5
   gptel-backend (gptel-make-openai "OpenAI"
                   :key #'gptel-api-key-from-auth-source))

  ;; AWS Bedrock uses external tools to manage authentication. If you have
  ;; a personal account you might just be using credential tokens.
  (require 'gptel-bedrock)
  (setq
   gptel-bedrock--aws-profile-cache nil ;; force cache refresh
   gptel-model 'claude-opus-4-7
   gptel-backend (gptel-make-bedrock "Bedrock"
                   :region "us-east-1"
                   ;;:aws-profile "my-profile-name"
                   :model-region 'us))
  )

(defun gptel-fommil--terse-reminder ()
  (insert "\n\n(Automated reminder: keep your response short and terse)"))
(add-hook 'gptel-prompt-transform-functions #'gptel-fommil--terse-reminder 90)

(defvar gptel-fommil-session-directory
  (expand-file-name "gptel" user-emacs-directory))

(defun gptel-fommil--save-session ()
  "Archive the current buffer if it is an unsaved `gptel-mode' session."
  (when (and (bound-and-true-p gptel-mode)
             (buffer-modified-p)
             (> (buffer-size) 10))
    (with-demoted-errors "gptel session save failed: %S"
      (if buffer-file-name
          (save-buffer)
        (make-directory gptel-fommil-session-directory t)
        (let* ((ext (if (derived-mode-p 'org-mode) ".org" ".md"))
               (stamp (format-time-string "%Y-%m-%d_%H%M"))
               (file (expand-file-name (concat stamp ext)
                                       gptel-fommil-session-directory))
               (n 1))
          (while (file-exists-p file)
            (setq file (expand-file-name (format "%s-%d%s" stamp n ext)
                                         gptel-fommil-session-directory)
                  n (1+ n)))
          (let ((before-save-hook (remq #'gptel--save-state before-save-hook)))
            (write-file file nil)))))))

(defun gptel-fommil--save-all-sessions ()
  "Archive every `gptel-mode' buffer, for `kill-emacs-hook'."
  (dolist (buf (buffer-list))
    (with-current-buffer buf
      (gptel-fommil--save-session))))

;; `kill-buffer-hook' is not run by `kill-emacs', hence both hooks.
(add-hook 'kill-buffer-hook #'gptel-fommil--save-session)
(add-hook 'kill-emacs-hook #'gptel-fommil--save-all-sessions)

(defun gptel-fommil-select-backend-model ()
  "Switch gptel backend and model via `completing-read'."
  (interactive)
  (let* ((choices
          (mapcan (lambda (entry)
                    (let ((name (car entry))
                          (backend (cdr entry)))
                      (mapcar (lambda (model)
                                (cons (format "%s:%s" name (gptel--model-name model))
                                      (list backend model)))
                              (gptel-backend-models backend))))
                  gptel--known-backends))
         (selected (completing-read
                    (format "Model [%s:%s]: "
                            (gptel-backend-name gptel-backend)
                            (gptel--model-name gptel-model))
                    (mapcar #'car choices) nil t))
         (sel (cdr (assoc selected choices))))
    (when sel
      (setq gptel-backend (car sel)
            gptel-model (cadr sel))
      (message "gptel: %s" selected))))

;;; Code:

(defvar gptel-fommil-safe-suffixes
  '(".el" ".scala" ".sbt" ".java" ".rs" ".py" ".hs" ".cabal"
    ".c" ".h" ".cpp" ".hpp"
    ".go"
    ".v" ".sv"
    ".md" ".txt" ".org"
    ".diff" ".patch"
    ".sql"
    "Makefile" "README" "NEWS"
    ;;".log" ;; not sure about this, possibly dangerous
    ".json" ".yaml" ".yml" ".xml" ".proto"
    ".sh"
    ".toml" ".conf" ".cfg" ".ini" ".properties"
    ".html" ".css" ".js"))

(defun gptel-fommil-calc ()
  (gptel-make-tool
   :name "calc"
   :description "Evaluate a math expression using Emacs Calc. Supports arithmetic, algebra, units, and scientific functions. Uses radian angles."
   :args '((:name "expr" :type string :description "Algebraic expression, e.g. \"2^10\", \"sin(pi/4)\", \"1+2/3\""))
   :category "math"
   :function
   (lambda (expr)
     (message "[gptel-tool] [calc] %S" expr)
     (require 'calc)
     (condition-case err
         (calc-eval (list (format "evalvn(%s)" expr) 'calc-angle-mode 'rad))
       (error (format "[ERROR] %s" (error-message-string err)))))))

(defun gptel-fommil-emacs-state ()
  (let ((sections nil))
    (push (format "system-type: %s" (symbol-name system-type)) sections)
    (push (format "emacs-version: %s" emacs-version) sections)
    (push (format "chat history: %s" gptel-fommil-session-directory) sections)
    (push (format "open projects:\n%s"
                  (string-join (seq-take (projectile-open-projects) 50) "\n"))
          sections)
    (push (format "projectile-known-projects:\n%s"
                  (string-join (seq-take projectile-known-projects 50) "\n"))
          sections)
    (push (format "open buffers:\n%s"
                  (string-join
                   (seq-filter
                    #'identity
                    (mapcar (lambda (buf)
                              (let ((name (buffer-name buf)))
                                (unless (or (string-prefix-p " " name)
                                            (string-match-p "\\`\\*.*\\*\\'" name)
                                            (with-current-buffer buf (derived-mode-p 'dired-mode))
                                            (string-match-p "TAGS\\'" (or (buffer-file-name buf) "")))
                                  (let ((file (buffer-file-name buf))
                                        (safe (gptel-fommil--buffer-safe-p buf))
                                        (win (get-buffer-window buf t)))
                                    (format "%s%s%s"
                                            (or file name)
                                            (if safe "" " (requires permission)")
                                            (if win
                                                (with-selected-window win
                                                  (format " [visible lines %d-%d]"
                                                          (line-number-at-pos (window-start win))
                                                          (line-number-at-pos (max (window-start win)
                                                                                   (1- (window-end win t))))))
                                              (with-current-buffer buf
                                                (format " [point at line %d]"
                                                        (line-number-at-pos (point))))))))))
                            (buffer-list)))
                   "\n"))
          sections)
    (string-join (nreverse sections) "\n")))

(defvar gptel-fommil--allowed-buffers nil
  "List of buffer names the user has approved for reading this session.
Appended to automatically when the user confirms a read.
Remove entries manually to retract permission.")

(defun gptel-fommil--buffer-safe-p (buf)
  "Return non-nil if BUF can be read without confirmation.
A buffer is safe if:
- its file has a suffix in `gptel-fommil-safe-suffixes', or
- it is a compilation-mode buffer, or
- its name is in `gptel-fommil--allowed-buffers'.
When BUF is a string that doesn't match any buffer, it is treated as a
file path and checked by suffix."
  (let* ((b (if (stringp buf) (or (get-buffer buf) (find-buffer-visiting buf)) buf))
         (name (and b (buffer-name b)))
         (file (and b (buffer-file-name b))))
    (or (member name gptel-fommil--allowed-buffers)
        (and (stringp buf) (member buf gptel-fommil--allowed-buffers))
        (and b (with-current-buffer b
                 (derived-mode-p 'compilation-mode)))
        (and file
             (let ((ext (file-name-extension file t)))
               (or (member ext gptel-fommil-safe-suffixes)
                   (member (file-name-nondirectory file) gptel-fommil-safe-suffixes))))
        ;; fallback: buf is a string path not yet visiting a buffer
        (and (stringp buf) (not b)
             (let ((ext (file-name-extension buf t)))
               (or (member ext gptel-fommil-safe-suffixes)
                   (member (file-name-nondirectory buf) gptel-fommil-safe-suffixes)))))))

;; could consider persisting this to disk, but perhaps its best to seek explicit permission
(defun gptel-fommil--approve-buffer (name)
  (unless (or (member name gptel-fommil--allowed-buffers)
              (gptel-fommil--buffer-safe-p name))
    (push name gptel-fommil--allowed-buffers)))

(defvar gptel-fommil-tool-max-chars 1000000)
(defun gptel-fommil--truncate (output)
  (if (> (length output) gptel-fommil-tool-max-chars)
      (format "%s\n\n[TRUNCATED at %d chars]"
              (substring output 0 gptel-fommil-tool-max-chars)
              gptel-fommil-tool-max-chars)
    output))

(defun gptel-fommil-read ()
  (gptel-make-tool
   :name "read"
   :description "Read the contents of a file or Emacs buffer."
   :args (list '(:name "name" :type string :description "Buffer name (e.g. absolute filename or buffer name)")
               '(:name "lines" :type array :description "Optional [start, end] line range, 1-indexed inclusive"))
   :category "emacs"
   :confirm
   (lambda (name &optional _lines)
     (not (gptel-fommil--buffer-safe-p name)))
   :function
   (lambda (name &optional lines)
     (gptel-fommil--read name t lines))))

(defun gptel-fommil--read (name &optional wait lines)
  ;;(message "[gptel-tool] [read] %S wait=%S lines=%S" name wait lines)
  ;; WORKAROUND https://github.com/karthink/gptel/issues/714
  (setq wait (not (memq wait '(nil :json-false))))
  (gptel-fommil--truncate
   (if-let ((buf (or (get-buffer name)
                     (find-buffer-visiting name)
                     ;; open the file if it exists on disk
                     (and (stringp name)
                          (file-readable-p (expand-file-name name))
                          (find-file-noselect (expand-file-name name))))))
       (progn
         (gptel-fommil--approve-buffer (buffer-name buf))
         (when wait
           (let ((proc (get-buffer-process buf))
                 (timeout 10)
                 (elapsed 0))
             (while (and proc (process-live-p proc) (< elapsed timeout))
               (sleep-for 0.5)
               (setq elapsed (+ elapsed 0.5))
               (setq proc (get-buffer-process buf)))
             (when (>= elapsed timeout)
               (message "[gptel-tool] [read] timed out waiting for process"))))
         (with-current-buffer buf
           (let ((content (buffer-substring-no-properties (point-min) (point-max))))
             (if lines
                 (let* ((lines (if (vectorp lines) (append lines nil) lines))
                        (all-lines (split-string content "\n"))
                        (start (max 0 (1- (nth 0 lines))))
                        (end (min (length all-lines) (nth 1 lines))))
                   (string-join (seq-subseq all-lines start end) "\n"))
               content))))
     (format "No buffer named %s" name))))

(defun gptel-fommil-ls ()
  (gptel-make-tool
   :name "ls"
   :description "List the contents of a given directory (multiple layers deep)."
   :args (list '(:name "directory" :type string :description "The path to the directory to list")
               '(:name "maxDepth" :type number :description "Optional maximum depth to recurse (default 3)")
               '(:name "suffix" :type string :description "Optional only include files ending with this suffix, e.g. \".el\" or \".rs\"")
               '(:name "hidden" :type boolean :description "Optional flag to show hidden files, which will trigger the user to confirm"))
   :category "filesystem"
   :confirm
   (lambda (dir &optional _max-depth _suffix hidden)
     (setq hidden (not (memq hidden '(nil :json-false))))
     (or hidden
         (let ((parts (split-string (expand-file-name dir) "/" t)))
           (seq-some (lambda (part)
                       (and (string-prefix-p "." part)
                            (not (string= part ".emacs.d"))))
                     parts))))
   :function
   (lambda (dir &optional max-depth suffix hidden)
     "List DIR recursively to MAX-DEPTH (default 3), optionally filtering by SUFFIX."
     ;;(message "[gptel-tool] [ls] %S depth=%S suffix=%S" dir max-depth suffix)
     (setq hidden (not (memq hidden '(nil :json-false))))
     (let* ((root (file-name-as-directory (expand-file-name dir))))
       (if (not (file-directory-p root))
           (format "[ERROR] Not a directory: %s" root)
         (let* ((max-depth (or max-depth 3))
                (max-files 1024)
                (count 0)
                (pred (lambda (d)
                        (let ((rel (file-relative-name d root)))
                          (< (length (split-string rel "/" t)) max-depth))))
                (regexp (if suffix (regexp-quote suffix) ""))
                (files (catch 'too-many
                         (let ((result nil))
                           (mapc (lambda (f)
                                   (let ((rel (file-relative-name f root)))
                                     (when (or hidden
                                               (not (seq-some
                                                     (lambda (part)
                                                       (string-prefix-p "." part))
                                                     (split-string rel "/" t))))
                                       (setq count (1+ count))
                                       (when (> count max-files)
                                         (throw 'too-many 'overflow))
                                       (push rel result))))
                                 (directory-files-recursively root regexp t pred))
                           (nreverse result)))))
           (gptel-fommil--truncate
            (if (eq files 'overflow)
                (format "[ERROR] Directory too dense: exceeded %d entries. Use a suffix filter or lower max-depth." max-files)
              (string-join files "\n")))))))))



(defun gptel-fommil-buffer-search ()
  (gptel-make-tool
   :name "buffer-search"
   :description "Search for a literal string in all open file-visiting buffers. Returns matches in grep-like format (file:line:content). Prefer this over projectile_search when the relevant files are already open."
   :args '((:name "query" :type string :description "Literal string to search for"))
   :category "emacs"
   :function
   (lambda (query)
     ;;(message "[gptel-tool] [buffer-search] %S" query)
     (let ((results nil))
       (dolist (buf (buffer-list))
         (when (and (buffer-file-name buf)
                    (gptel-fommil--buffer-safe-p buf))
           (with-current-buffer buf
             (save-excursion
               (goto-char (point-min))
               (while (search-forward query nil t)
                 (push (format "%s:%d:%s"
                               (file-name-nondirectory (buffer-file-name buf))
                               (line-number-at-pos (point))
                               (string-trim (thing-at-point 'line t)))
                       results))))))
       (gptel-fommil--truncate
        (if results
            (string-join (nreverse results) "\n")
          (format "No matches for: %s" query)))))))

(defun gptel-fommil-projectile-search ()
  (gptel-make-tool
   :name "project-search"
   :description "Search for a literal string in a projectile project in grep like format. Requires user confirmation."

   :args (list '(:name "context"
                       :type "string"
                       :description "Any file or directory in the project")
               '(:name "query"
                       :type "string"
                       :description "Literal string to search for"))
   :category "emacs"

   :confirm
   (lambda (context _query)
     ;;(message "[gptel projectile_search_confirm] %s" context)
     (let ((dir (if (file-directory-p context)
                    context
                  (file-name-directory context))))
       (not (projectile-project-root dir))))

   :function
   (lambda (context query)
     (require 'ag)
     ;;(message "[gptel-tool] [projectile-search] %S %S" context query)
     (save-window-excursion
       (let* ((default-directory (if (file-directory-p context) context
                                   (file-name-directory context)))
              (root (projectile-project-root))
              ;; suppress context for privacy
              (ag-arguments (cons "-o" ag-arguments)))
         (cl-letf (((symbol-function 'display-buffer) #'ignore))
           (projectile-ag query))
         (let* ((buf-name (ag/buffer-name query root nil))
                (result (gptel-fommil--read buf-name t nil)))
           (kill-buffer buf-name)
           result))))))

(defun gptel-fommil-find-tag ()
  (gptel-make-tool
   :name "find-tag"
   :description "Find definitions of a symbol using the project's TAGS file. Returns file:line locations. Always prefer this instead of generic project search for functions and variables, following up with a search if it is stale or doesn't find anything."
   :args (list '(:name "symbol" :type string :description "The symbol/tag name to look up")
               '(:name "context" :type string :description "Any file or directory in the project"))
   :category "emacs"
   :function
   (lambda (symbol context)
     ;;(message "[gptel-tool] [find-tag] %S in %S" symbol context)
     (let* ((default-directory (if (file-directory-p context) context
                                 (file-name-directory context)))
            (root (projectile-project-root))
            (tags-file (expand-file-name "TAGS" root))
            (tags-file-name tags-file)
            (tags-table-list (list tags-file)))
       (if (not (file-exists-p tags-file))
           (format "[ERROR] No TAGS file at %s" tags-file)
         (let* ((age-seconds (float-time
                              (time-subtract (current-time)
                                             (file-attribute-modification-time
                                              (file-attributes tags-file)))))
                (age-hours (/ age-seconds 3600.0))
                (age-msg (if (> age-hours (* 24 7))
                             (format "[WARNING] The TAGS file is %.0f hours (%.1f days) old and likely very stale.\n"
                                     age-hours (/ age-hours 24.0))
                           (format "The TAGS file is %.1f hours old.\n" age-hours)))
                (xrefs (xref-backend-definitions 'etags symbol)))
           (if (null xrefs)
               (concat age-msg (format "No tag found for: %s" symbol))
             (concat age-msg
                     (gptel-fommil--truncate
                      (string-join
                       (mapcar (lambda (xref)
                                 (let ((loc (xref-item-location xref)))
                                   (format "%s:%d"
                                           (xref-location-group loc)
                                           (or (xref-location-line loc) 0))))
                               xrefs)
                       "\n"))))))))))

(defun gptel-fommil-project-files ()
  (gptel-make-tool
   :name "project-files"
   :description "List all files in a projectile project (respects .gitignore). Returns a flat newline-separated list of paths relative to the project root."
   :args (list '(:name "context" :type string :description "Any file or directory in the project"))
   :category "filesystem"
   :function
   (lambda (context)
     (let* ((default-directory (if (file-directory-p context) context
                                 (file-name-directory context)))
            (root (projectile-project-root)))
       (if (not root)
           (format "[ERROR] No projectile project found for: %s" context)
         (gptel-fommil--truncate
          (string-join (projectile-project-files root) "\n")))))))

(defun gptel-fommil-man ()
  (gptel-make-tool
   :name "man"
   :description "Query a UNIX man page for an installed tool."
   :args '((:name "page" :type string :description "Man page topic, e.g. \"grep\" or \"printf\""))
   :category "documentation"
   :function
   (lambda (page)
     ;;(message "[gptel-tool] [man] %S" page)
     (require 'woman)
     (condition-case err
         (let ((file (woman-file-name page)))
           (if (not file)
               (format "[ERROR] No man page for: %s" page)
             (with-temp-buffer
               (insert-file-contents file)
               (woman-decode-buffer)
               (gptel-fommil--truncate (buffer-string)))))
       (error (format "[ERROR] %s" (error-message-string err)))))))

(defun gptel-fommil-describe-emacs-symbol ()
  (gptel-make-tool
   :name "describe-emacs-symbol"
   :description "Look up documentation for an Emacs Lisp symbol (function or variable). Returns signature, docstring, and current value for variables."
   :args '((:name "symbol" :type string :description "The Emacs Lisp symbol name, e.g. \"mapcar\" or \"load-path\""))
   :category "documentation"
   :function
   (lambda (symbol)
     "Return documentation for an Emacs Lisp SYMBOL (function or variable)."
     ;; intentionally does not return current values, as that can leak
     ;; sensitive information.
     ;;(message "[gptel-tool] [describe-symbol] %S" symbol)
     (let ((sym (intern symbol)))
       (gptel-fommil--truncate
        (cond
         ((fboundp sym)
          (let ((doc (documentation sym t))
                (arglist (help-function-arglist sym t)))
            (format "Function: %s\nSignature: (%s %s)\n\n%s"
                    symbol symbol
                    (mapconcat (lambda (a) (format "%s" a)) arglist " ")
                    (or doc "[no documentation]"))))
         ((boundp sym)
          (let ((doc (documentation-property sym 'variable-documentation t)))
            (format "Variable: %s\n\n%s" symbol (or doc "[no documentation]"))))
         (t (format "Symbol `%s' is not bound as a function or variable." symbol))))))))

(defvar gptel-fommil-memory-file
  (expand-file-name "gptel-memory.md" "~/.emacs.d/"))

(defun gptel-fommil-diff-propose ()
  (gptel-make-tool
   :name "diff-propose"
   :description "Propose changes to a file via a list of search-and-replace operations. Each operation finds the first occurrence of SEARCH in the (progressively modified) file content and replaces it with REPLACE. Operations are applied in order. This is best for changes that span more than 10 lines. Never call this more than once per file per response, always bundle the changes into one call."
   :args '((:name "path"
                  :type string
                  :description "Absolute path of the target file")
           (:name "edits"
                  :type array
                  :description "Ordered list of search-and-replace operations"
                  :items (:type object
                                :required ["search" "replace"]
                                :properties
                                (:search (:type string
                                                :description "Exact text to find (first occurrence)")
                                         :replace (:type string
                                                         :description "Replacement text")))))
   :category "filesystem"
   :function
   (lambda (path edits)
     ;;(message "[gpt-tool] [diff-propose] %S %S" path edits)
     (let ((expanded (expand-file-name path)))
       (if (not (file-readable-p expanded))
           (format "[ERROR] Target file not readable: %s" expanded)
         (let* ((original (with-temp-buffer
                            (insert-file-contents expanded)
                            (buffer-string)))
                (content original)
                (err nil))
           (catch 'abort
             (seq-do-indexed
              (lambda (edit idx)
                (let* ((search (plist-get edit :search))
                       (replace (plist-get edit :replace))
                       (pos (string-search search content)))
                  (if (not pos)
                      (progn
                        (setq err (format "[ERROR] Edit %d: search text not found. Show proposed changes inline instead." idx))
                        (throw 'abort nil))
                    (setq content (concat (substring content 0 pos)
                                          replace
                                          (substring content (+ pos (length search))))))))
              edits))
           (if err err
             (if (string= original content)
                 "[NO-OP] Edits produced no change."
               (let* ((tmp-dir (make-temp-file "gptel-diff-" t))
                      (fname (file-name-nondirectory expanded))
                      (tmp-orig (expand-file-name (concat fname ".orig") tmp-dir))
                      (tmp-new (expand-file-name (concat fname ".new") tmp-dir))
                      (tmp-patch (make-temp-file "gptel-patch-" nil ".diff")))
                 (with-temp-file tmp-orig (insert original))
                 (with-temp-file tmp-new (insert content))
                 (with-temp-file tmp-patch
                   (call-process "diff" nil t nil "-u"
                                 "--label" fname
                                 "--label" fname
                                 tmp-orig tmp-new))
                 (delete-file tmp-orig)
                 (delete-file tmp-new)
                 (delete-directory tmp-dir)
                 (let ((buf (find-file-noselect tmp-patch)))
                   (delete-file tmp-patch)
                   (with-current-buffer buf
                     (set-buffer-modified-p nil)
                     (diff-mode)
                     (setq buffer-read-only t)
                     (setq-local default-directory (file-name-directory expanded))
                     (rename-buffer (format "*diff: %s*" fname) t))
                   (display-buffer buf)
                   (format "The proposal is available as a diff-mode window. Use `C-c C-a` to apply each hunk.")))))))))))

;; https://github.com/karthink/gptel/issues/1418
(defun gptel-fommil--mark-history-read-only (_beg end)
  ;; END is the tracking marker, i.e. the end of the response.  Anything
  ;; after it (response separator, prompt prefix) stays editable so that
  ;; the next question can be typed.
  (when (and gptel-mode (> end (point-min)))
    (let ((inhibit-read-only t))
      (put-text-property (point-min) end 'read-only t)
      (put-text-property (1- end) end 'rear-nonsticky '(read-only)))))
(defun gptel-fommil--inhibit-read-only (orig-fn &rest args)
  (when (and gptel-mode (not (use-region-p)))
    (goto-char (point-max)))
  (let ((inhibit-read-only t))
    (apply orig-fn args)))
(advice-add 'gptel-send :around #'gptel-fommil--inhibit-read-only)

(defun gptel-fommil-unlock-history ()
  "Make the read-only chat history editable again.
Useful for manually fixing formatting errors. Note that the history is
re-locked after the next `gptel-send' response."
  (interactive)
  (let ((inhibit-read-only t))
    (remove-list-of-text-properties
     (point-min) (point-max) '(read-only rear-nonsticky))))

(defun fommil-gptel--right-align-human ()
  ;; compliments using a specific gptel-prompt-prefix-alist
  (font-lock-add-keywords
   nil
   '(("^## Human$" 0 '(face nil line-prefix (space :align-to (- right 9))) append)))
  (add-to-list (make-local-variable 'font-lock-extra-managed-props) 'line-prefix)
  (font-lock-flush))
(add-hook 'gptel-mode-hook #'fommil-gptel--right-align-human)

(use-package gptel
  :ensure t
  ;;:ensure nil
  ;;:load-path "~/Projects/gptel"
  :config
  (require 'gptel-context)

  ;;(add-hook 'gptel-post-response-functions #'gptel-end-of-response)
  (add-hook 'gptel-post-response-functions #'gptel-fommil--mark-history-read-only)

  ;;(push '(markdown-mode . "> ") gptel-prompt-prefix-alist)
  (setf (alist-get 'markdown-mode gptel-prompt-prefix-alist) "## Human\n\n") ;; see above
  (setf (alist-get 'markdown-mode gptel-response-prefix-alist) "## Machine\n\n")

  (setq
   ;; org-mode integration is not great, and there are keybinding collisions
   ;;gptel-default-mode 'org-mode
   gptel-directives
   `((custom . ,(lambda () (with-temp-buffer
                             (insert (format "The current date and time is %s. The user is %s (%s), who is communicating with you via gptel inside Emacs. Be terse. State facts. Always cite your sources. Always admit when you don't know. Always use tools instead of guessing. You do not have access to the results of a tool call in subsequent messages, so repeat anything that you wish to remember.\n\nRequest context:\n"
                                             (format-time-string "%Y-%m-%d %H:%M:%S %Z")
                                             (user-full-name)
                                             (user-login-name)))
                             (when (file-exists-p gptel-fommil-memory-file)
                               (insert-file-contents gptel-fommil-memory-file)
                               (goto-char (point-max)))
                             (insert
                              "\n\nEmacs context:"
                              (gptel-fommil-emacs-state))
                             (buffer-string)))))
   gptel--system-message (alist-get 'custom gptel-directives)
   gptel-include-tool-results nil
   gptel-use-context 'user
   gptel-max-tokens 16000 ;; possibly needs to be set per model
   gptel-tools (list
                (gptel-fommil-calc)
                (gptel-fommil-read)
                (gptel-fommil-ls)
                (gptel-fommil-buffer-search)
                (gptel-fommil-projectile-search)
                (gptel-fommil-find-tag)
                (gptel-fommil-man)
                (gptel-fommil-describe-emacs-symbol)
                (gptel-fommil-diff-propose)
                (gptel-fommil-project-files)
                )))

(use-package mcp
  :ensure t
  :config
  (setq
   mcp-hub-servers
   (list
    ;; token is optional, it'll use it if its there
    ;; https://exa.ai/docs/reference/exa-mcp#api-key
    (if-let ((key (getenv "EXA_API_KEY")))
        `("exa-search"
          :url "https://mcp.exa.ai/mcp?tools=web_search_exa,web_fetch_exa,web_search_advanced_exa"
          :headers (("x-api-key" . ,key)))
      '("exa-search" :url "https://mcp.exa.ai/mcp"))
    ;;
    ;; or locally hosted, `devx install duckduckgo-mcp-server`
    ;; '("ddg-search" . (:command "duckduckgo-mcp-server"))
    )))

(add-hook
 'gptel-mode-hook
 (lambda ()
   (require 'gptel-integrations)
   (mcp-hub-start-all-server
    (lambda () (ignore-errors (gptel-mcp-connect))))))

;; Temporary browser access. Run Firefox with a dedicated profile first:
;;
;;   firefox -CreateProfile firefox-mcp
;;   firefox -P firefox-mcp --marionette --remote-debugging-port
;;
;; Deliberately not in `mcp-hub-servers' so that it is never started by
;; `gptel-mode-hook'. Tools are allowlisted, so calls run unconfirmed.
(defvar fommil-firefox-mcp-server
  '("firefox" :command "npx"
    :args ("-y" "@mozilla/firefox-devtools-mcp"
           "--connect-existing" "--marionette-port" "2828"
           "--tool-preset" "basic" "--idle-timeout" "300")))

(defvar fommil-firefox-mcp-tools
  '("list_pages" "get_page_text" "navigate_page"
    "take_snapshot" ;; "evaluate_script"
    "click_by_uid" "hover_by_uid" "press_key" "type_text"))

(defvar fommil-firefox-process nil)

(defun fommil-firefox-grant ()
  "Give gptel temporary access to the firefox-mcp profile."
  (interactive)
  (require 'gptel-integrations)
  (unless (process-live-p fommil-firefox-process)
    (setq fommil-firefox-process
          (start-process "firefox-mcp" nil "firefox" "-P" "firefox-mcp"
                         "--marionette" "--remote-debugging-port")))
  (add-to-list 'mcp-hub-servers fommil-firefox-mcp-server)
  (gptel-mcp-connect
   (list (cons (car fommil-firefox-mcp-server) fommil-firefox-mcp-tools))))

(defun fommil-firefox-revoke ()
  "Remove gptel's access to Firefox and stop the MCP server."
  (interactive)
  (let ((name (car fommil-firefox-mcp-server)))
    (gptel-mcp-disconnect (list name))
    (when (gethash name mcp-server-connections)
      (mcp-stop-server name))
    (setq mcp-hub-servers (assoc-delete-all name mcp-hub-servers))
    (when (process-live-p fommil-firefox-process)
      (kill-process fommil-firefox-process))
    ))

;;(setq gptel-log-level 'debug)

(provide 'fommil-llm)
;;; fommil-llm.el ends here
