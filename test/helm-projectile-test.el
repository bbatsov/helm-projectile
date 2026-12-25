;;; helm-projectile-test.el --- Tests for helm-projectile -*- lexical-binding: t -*-

;; Copyright © 2011-2026 Bozhidar Batsov

;; This file is NOT part of GNU Emacs.

;; This program is free software: you can redistribute it and/or
;; modify it under the terms of the GNU General Public License as
;; published by the Free Software Foundation, either version 3 of the
;; License, or (at your option) any later version.
;;
;; This program is distributed in the hope that it will be useful, but
;; WITHOUT ANY WARRANTY; without even the implied warranty of
;; MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the GNU
;; General Public License for more details.
;;
;; You should have received a copy of the GNU General Public License
;; along with this program.  If not, see `http://www.gnu.org/licenses/'.

;;; Commentary:

;; Tests for helm-projectile.

;;; Code:

;; Instrument the package for coverage when `UNDERCOVER_FORCE' is set (the CI
;; coverage job sets it).  Eldev loads the package before the test files, so
;; once `undercover' is watching `load' we re-load it from source to
;; instrument it.  Gated on the env var so ordinary local runs and the main
;; CI matrix are untouched; needs `--loading=source' to load the .el.
(when (and (getenv "UNDERCOVER_FORCE")
           (require 'undercover nil t))
  (undercover "helm-projectile.el"
              (:report-format 'lcov)
              (:report-file "coverage/lcov.info")
              (:send-report nil))
  (load "helm-projectile" nil t))

(require 'helm-projectile)
(require 'buttercup)
(require 'helm-projectile-test-helper)

(describe "helm-projectile package"
  (it "defines its core entry-point commands"
    (expect (commandp 'helm-projectile) :to-be-truthy)
    (expect (commandp 'helm-projectile-find-file) :to-be-truthy)
    (expect (commandp 'helm-projectile-switch-project) :to-be-truthy)
    (expect (commandp 'helm-projectile-switch-to-buffer) :to-be-truthy)))

(describe "helm-projectile-mode"
  ;; This is the regression guard for helm-projectile referencing Projectile
  ;; internals that no longer exist (the commander macro/bindings were the
  ;; breakage that prompted this suite).  Toggling must not error and must
  ;; (un)install the command remaps on `projectile-mode-map', plus the advice
  ;; the mode owns.
  (after-each
    ;; Always leave a clean slate regardless of what the example did.
    (helm-projectile-mode -1))

  (it "enables without error and remaps core commands to their Helm versions"
    (expect (helm-projectile-mode 1) :not :to-throw)
    (expect (lookup-key projectile-mode-map [remap projectile-find-file])
            :to-be 'helm-projectile-find-file)
    (expect (lookup-key projectile-mode-map [remap projectile-switch-to-buffer])
            :to-be 'helm-projectile-switch-to-buffer)
    (expect (lookup-key projectile-mode-map [remap projectile-grep])
            :to-be 'helm-projectile-grep)
    ;; `ripgrep' is the one remap whose Helm command doesn't share the
    ;; `helm-projectile-<name>' shape, so guard it explicitly.
    (expect (lookup-key projectile-mode-map [remap projectile-ripgrep])
            :to-be 'helm-projectile-rg))

  (it "installs a remap for every command in the table"
    (helm-projectile-mode 1)
    (dolist (entry helm-projectile--command-remaps)
      (expect (lookup-key projectile-mode-map (vector 'remap (car entry)))
              :to-be (cdr entry))))

  (it "installs its advice only while enabled"
    (require 'nadvice)
    (expect (advice-member-p #'helm-projectile-run-projectile-hooks-after-find-file
                             'helm-find-file-or-marked)
            :not :to-be-truthy)
    (helm-projectile-mode 1)
    (expect (advice-member-p #'helm-projectile-run-projectile-hooks-after-find-file
                             'helm-find-file-or-marked)
            :to-be-truthy))

  (it "disables without error, clears the remaps and removes the advice"
    (helm-projectile-mode 1)
    (expect (helm-projectile-mode -1) :not :to-throw)
    (dolist (entry helm-projectile--command-remaps)
      (expect (lookup-key projectile-mode-map (vector 'remap (car entry)))
              :to-be nil))
    (expect (advice-member-p #'helm-projectile-run-projectile-hooks-after-find-file
                             'helm-find-file-or-marked)
            :not :to-be-truthy))

  (it "keeps helm-projectile-on/off/toggle as obsolete aliases"
    (expect (get 'helm-projectile-on 'byte-obsolete-info) :to-be-truthy)
    (expect (get 'helm-projectile-off 'byte-obsolete-info) :to-be-truthy)
    (expect (get 'helm-projectile-toggle 'byte-obsolete-info) :to-be-truthy)
    (helm-projectile-on)
    (expect helm-projectile-mode :to-be-truthy)
    (helm-projectile-off)
    (expect helm-projectile-mode :not :to-be-truthy)))

(describe "helm-projectile--files-display-real"
  (it "maps each file to its absolute path under the project root"
    ;; The display (car) is formatted by Helm and may be propertized, so we
    ;; only assert on the real (cdr) part, which is the absolute path.
    (let ((result (helm-projectile--files-display-real
                   '("a.el" "src/b.el") "/proj/")))
      (expect (mapcar #'cdr result)
              :to-equal '("/proj/a.el" "/proj/src/b.el"))))

  (it "keeps the directory component in the display of a nested file"
    ;; Exercises the `file-name-directory' branch: a file in a subdirectory
    ;; must keep its directory prefix in the display string, while a
    ;; top-level file has none.
    (let ((result (helm-projectile--files-display-real
                   '("a.el" "src/b.el") "/proj/")))
      (expect (substring-no-properties (car (nth 0 result))) :not :to-match "/")
      (expect (substring-no-properties (car (nth 1 result))) :to-match "\\`src/"))))

(describe "helm-projectile-hack-actions"
  ;; Pure action-list surgery that drives which actions each source offers
  ;; and in what order; every source's action list is built through it.
  (let ((base '(("Open" . open-fn) ("Delete" . delete-fn) ("Rename" . rename-fn))))

    (it "deletes an action named by a bare symbol"
      (expect (helm-projectile-hack-actions base 'delete-fn)
              :to-equal '(("Open" . open-fn) ("Rename" . rename-fn))))

    (it "substitutes an action's function"
      (expect (helm-projectile-hack-actions base '(open-fn . identity))
              :to-equal '(("Open" . identity) ("Delete" . delete-fn) ("Rename" . rename-fn))))

    (it "renames an existing action's description"
      (expect (helm-projectile-hack-actions base '(open-fn . "Open file"))
              :to-equal '(("Open file" . open-fn) ("Delete" . delete-fn) ("Rename" . rename-fn))))

    (it "appends a new action for an unknown function"
      (expect (helm-projectile-hack-actions base '(new-fn . "Brand new"))
              :to-equal '(("Open" . open-fn) ("Delete" . delete-fn)
                          ("Rename" . rename-fn) ("Brand new" . new-fn))))

    (it "promotes an action to the front with :make-first"
      (expect (helm-projectile-hack-actions base '(rename-fn . :make-first))
              :to-equal '(("Rename" . rename-fn) ("Open" . open-fn) ("Delete" . delete-fn))))

    (it "does not mutate the input action list"
      (helm-projectile-hack-actions base 'delete-fn '(open-fn . "x") '(rename-fn . :make-first))
      (expect base
              :to-equal '(("Open" . open-fn) ("Delete" . delete-fn) ("Rename" . rename-fn))))))

(describe "helm-projectile--wildcard-to-ack-match"
  ;; Characterization tests: they pin the current glob->ack-regex transform
  ;; (`.'->`\\.', `?'->`.', `*'->`.*', anchored with ^...$).
  (it "escapes dots and expands glob wildcards, anchored"
    (expect (helm-projectile--wildcard-to-ack-match "*.el") :to-equal "^.*\\.el$")
    (expect (helm-projectile--wildcard-to-ack-match "foo?.txt") :to-equal "^foo.\\.txt$")
    (expect (helm-projectile--wildcard-to-ack-match "*.min.js") :to-equal "^.*\\.min\\.js$")
    (expect (helm-projectile--wildcard-to-ack-match "test_*.rb") :to-equal "^test_.*\\.rb$"))

  (it "turns a leading [!...] negation into [^...]"
    (expect (helm-projectile--wildcard-to-ack-match "[!x].c") :to-equal "^[^x]\\.c$")))

(describe "helm-projectile--move-selection-p"
  ;; Decides whether the selector should skip past a candidate to reach a
  ;; real file.  Skip a plain non-existent pattern; stay on a real file or a
  ;; non-string.
  (it "returns non-nil for a plain non-existent pattern"
    (expect (helm-projectile--move-selection-p "no-such-file-xyzzy.qqq") :to-be-truthy))

  (it "returns nil for a non-string selection"
    (expect (helm-projectile--move-selection-p nil) :not :to-be-truthy)
    (expect (helm-projectile--move-selection-p 42) :not :to-be-truthy))

  (it "returns nil for an existing file"
    (helm-projectile-test-with-sandbox
      (helm-projectile-test-with-files '("real.el")
        (expect (helm-projectile--move-selection-p (expand-file-name "real.el"))
                :not :to-be-truthy)))))

(describe "helm-projectile-files-in-current-dired-buffer"
  ;; Fixture-backed: build a throwaway project on disk and a *virtual* Dired
  ;; buffer from an explicit file list (the way the dired-files actions do),
  ;; then assert the helper reads those entries back as truenames.
  (it "returns the truenames of the files listed in the Dired buffer"
    (helm-projectile-test-with-sandbox
      (helm-projectile-test-with-files '("a.el" "b.el")
        (let ((buf (dired (cons "virtual-dired" '("a.el" "b.el")))))
          (unwind-protect
              (with-current-buffer buf
                (expect (sort (helm-projectile-files-in-current-dired-buffer)
                              #'string<)
                        :to-equal
                        (sort (list (file-truename (expand-file-name "a.el"))
                                    (file-truename (expand-file-name "b.el")))
                              #'string<)))
            (kill-buffer buf)))))))

(describe "helm-projectile streaming file source"
  (it "defines the streaming command and its source"
    (expect (commandp 'helm-projectile-find-file-streaming) :to-be-truthy)
    (expect (boundp 'helm-source-projectile-files-streaming) :to-be-truthy))

  (it "lists with the producer's command, which carries the ignore rules"
    (spy-on 'projectile-project-files-producer
            :and-return-value '(:vcs git :command "git ls-files -zco -- ':(exclude)vendor/**'"))
    (spy-on 'projectile-get-ext-command :and-return-value "git ls-files -zco")
    (expect (helm-projectile--stream-command "/proj/")
            :to-equal (cons "git ls-files -zco -- ':(exclude)vendor/**'" nil)))

  (it "applies the ignore rules itself when the command could not take them"
    (spy-on 'projectile-project-files-producer
            :and-return-value '(:vcs none :command "find . -type f -print0"))
    (spy-on 'projectile-get-ext-command :and-return-value "find . -type f -print0")
    (expect (helm-projectile--stream-command "/proj/")
            :to-equal (cons "find . -type f -print0" t)))

  (it "leaves the ignore rules out when alien indexing skips them"
    (spy-on 'projectile-project-files-producer
            :and-return-value '(:vcs none :command "find . -type f -print0"))
    (spy-on 'projectile-get-ext-command :and-return-value "find . -type f -print0")
    (let ((projectile-indexing-method 'alien)
          (projectile-alien-honors-ignores nil))
      (expect (cdr (helm-projectile--stream-command "/proj/")) :to-be nil)))

  (it "errors when external-command indexing is unavailable"
    (spy-on 'projectile-project-files-producer :and-return-value '(:command nil))
    (expect (helm-projectile--stream-command "/proj/") :to-throw 'user-error))

  (it "appends complete names to the buffer and hands back the incomplete one"
    (with-temp-buffer
      (expect (helm-projectile--stream-insert (current-buffer) "" "./a.el\0sub/b" nil)
              :to-equal "sub/b")
      (expect (helm-projectile--stream-insert (current-buffer) "sub/b" ".el\0" nil)
              :to-equal "")
      (expect (buffer-string) :to-equal "a.el\nsub/b.el\n")))

  (it "filters the names in the candidate buffer, where the dir-locals apply"
    (let (filtered-in)
      (with-temp-buffer
        (let ((candidates (current-buffer)))
          (with-temp-buffer
            (helm-projectile--stream-insert
             candidates "" "a.el\0vendor/c.el\0"
             (lambda (files)
               (setq filtered-in (current-buffer))
               (remove "vendor/c.el" files))))
          (expect (buffer-string) :to-equal "a.el\n")
          (expect filtered-in :to-be candidates)))))

  (it "has no filter when Projectile would list every name"
    (spy-on 'projectile-get-project-directories :and-return-value '("/proj/"))
    (let ((projectile-indexing-method 'alien))
      (cl-progv (list (helm-projectile-test--global-regexps-var)) '(("\\.log\\'"))
        (expect (helm-projectile--stream-filter "/proj/" nil) :to-be nil))))

  (it "drops the ignored names when the command can't"
    (spy-on 'projectile-get-project-directories :and-return-value '("/proj/"))
    (spy-on 'projectile-remove-ignored
            :and-call-fake (lambda (files) (remove "vendor/c.el" files)))
    (expect (funcall (helm-projectile--stream-filter "/proj/" t) '("a.el" "vendor/c.el"))
            :to-equal '("a.el")))

  (it "keeps only the dirconfig's kept directories"
    (helm-projectile-test-with-sandbox
      (helm-projectile-test-with-files '("src/" "lib/")
        (write-region "+src\n+/lib\n" nil ".projectile" nil 'silent)
        (expect (funcall (helm-projectile--stream-filter default-directory nil)
                         '("src/a.el" "srcx/b.el" "lib/c.el" "test/d.el" ".projectile"))
                :to-equal '("src/a.el" "lib/c.el")))))

  (it "drops the names the global ignore regexps match under native indexing"
    (spy-on 'projectile-get-project-directories :and-return-value '("/proj/"))
    (let ((projectile-indexing-method 'native))
      (cl-progv (list (helm-projectile-test--global-regexps-var))
          '(("\\`/proj/tmp/" "\\.log\\'"))
        (expect (funcall (helm-projectile--stream-filter "/proj/" nil)
                         '("a.el" "b.log" "tmp/c.el" "x/tmp/d.el"))
                :to-equal '("a.el" "x/tmp/d.el")))))

  (it "fills the candidate buffer from the listing process"
    (helm-projectile-test-with-sandbox
      (with-temp-buffer
        (let ((candidates (current-buffer)))
          (spy-on 'projectile-project-root :and-return-value default-directory)
          ;; The last name has no NUL after it, as with some listing tools.
          (spy-on 'helm-projectile--stream-command
                  :and-return-value '("printf 'a.el\\000./b.el\\000c.el'"))
          (spy-on 'helm-init-candidates-in-buffer :and-return-value candidates)
          (spy-on 'helm-projectile--stream-schedule-update)
          (unwind-protect
              (progn
                (helm-projectile--stream-init)
                (while (process-live-p helm-projectile--stream-process)
                  (accept-process-output helm-projectile--stream-process 0.1))
                ;; Let the sentinel run.
                (accept-process-output nil 0.1)
                (expect (buffer-string) :to-equal "a.el\nb.el\nc.el\n")
                (expect 'helm-projectile--stream-schedule-update :to-have-been-called))
            (helm-projectile--stream-cleanup))))))

  (it "says so when the listing command fails"
    (helm-projectile-test-with-sandbox
      (with-temp-buffer
        (spy-on 'projectile-project-root :and-return-value default-directory)
        (spy-on 'helm-projectile--stream-command :and-return-value '("exit 3"))
        (spy-on 'helm-init-candidates-in-buffer :and-return-value (current-buffer))
        (spy-on 'helm-projectile--stream-schedule-update)
        (spy-on 'message)
        (unwind-protect
            (progn
              (helm-projectile--stream-init)
              (while (process-live-p helm-projectile--stream-process)
                (accept-process-output helm-projectile--stream-process 0.1))
              (accept-process-output nil 0.1)
              (expect 'message :to-have-been-called-with
                      "Listing the project's files failed (exit status %d)" 3))
          (helm-projectile--stream-cleanup)))))

  (it "says so when the listing can't be started"
    (helm-projectile-test-with-sandbox
      (with-temp-buffer
        (spy-on 'projectile-project-root :and-return-value default-directory)
        (spy-on 'helm-projectile--stream-command :and-return-value '("true"))
        (spy-on 'helm-init-candidates-in-buffer :and-return-value (current-buffer))
        (spy-on 'make-process :and-return-value nil)
        (expect (helm-projectile--stream-init) :to-throw 'user-error))))

  (it "lists the files again, for the session's project, when the session is resumed"
    (expect (assoc-default 'resume helm-source-projectile-files-streaming)
            :to-be 'helm-projectile--stream-resume)
    (spy-on 'helm-projectile--session-root :and-return-value "/proj/")
    (spy-on 'helm-projectile--stream-init)
    (helm-projectile--stream-resume)
    (expect 'helm-projectile--stream-init :to-have-been-called-with "/proj/"))

  (it "stops the listing when the session ends"
    (helm-projectile-test-with-sandbox
      (with-temp-buffer
        (spy-on 'projectile-project-root :and-return-value default-directory)
        (spy-on 'helm-projectile--stream-command :and-return-value '("sleep 10"))
        (spy-on 'helm-init-candidates-in-buffer :and-return-value (current-buffer))
        (helm-projectile--stream-init)
        (helm-projectile--stream-schedule-update)
        (let ((process helm-projectile--stream-process)
              (timer helm-projectile--stream-timer))
          (helm-projectile--stream-cleanup)
          (expect (process-live-p process) :not :to-be-truthy)
          (expect (memq timer timer-list) :not :to-be-truthy)
          (expect helm-projectile--stream-timer :to-be nil)))))

  (it "defines an other-window and other-frame streaming source"
    (expect (boundp 'helm-source-projectile-files-streaming-other-window) :to-be-truthy)
    (expect (boundp 'helm-source-projectile-files-streaming-other-frame) :to-be-truthy))

  (it "promotes the matching default action in each streaming variant"
    (cl-flet ((first-action (src) (cdar (helm-get-attr 'action src))))
      (expect (first-action helm-source-projectile-files-streaming-other-window)
              :to-be 'helm-find-files-other-window)
      (expect (first-action helm-source-projectile-files-streaming-other-frame)
              :to-be 'find-file-other-frame))))

(describe "helm-projectile-find-file-strategy"
  (before-each
    (spy-on 'helm)
    (spy-on 'projectile-project-p :and-return-value t)
    (spy-on 'projectile-maybe-invalidate-cache)
    (spy-on 'projectile-project-name :and-return-value "demo")
    (spy-on 'projectile-prepend-project-name :and-call-fake #'identity))

  (it "defaults to sync"
    (expect helm-projectile-find-file-strategy :to-be 'sync))

  (it "picks the sync sources for each variant by default"
    (helm-projectile-find-file)
    (expect (helm-projectile-test--sources)
            :to-equal '(helm-source-projectile-dired-files-list
                        helm-source-projectile-files-list)))

  (it "picks the streaming source for each variant when set to streaming"
    (let ((helm-projectile-find-file-strategy 'streaming))
      (helm-projectile-find-file)
      (expect (helm-projectile-test--sources)
              :to-be 'helm-source-projectile-files-streaming)
      (spy-calls-reset 'helm)
      (helm-projectile-find-file-other-window)
      (expect (helm-projectile-test--sources)
              :to-be 'helm-source-projectile-files-streaming-other-window)
      (spy-calls-reset 'helm)
      (helm-projectile-find-file-other-frame)
      (expect (helm-projectile-test--sources)
              :to-be 'helm-source-projectile-files-streaming-other-frame))))

(describe "helm-ff-default-directory in a helm-projectile session"
  ;; The file sources reuse `helm-find-files-map' and its actions, and several
  ;; of those (`M-g a', `M-g g', `C-/'...) act on `helm-ff-default-directory'.
  ;; Outside `helm-find-files' it is nil, so they failed with
  ;; (wrong-type-argument stringp nil).
  (it "binds it to the project root for every session that offers those actions"
    (helm-projectile-test-with-sandbox
      (helm-projectile-test-with-files '(".projectile" "foo.h" "foo.c" "foo.cpp")
        (let (seen)
          (spy-on 'helm :and-call-fake (lambda (&rest _) (push helm-ff-default-directory seen)))
          (helm-projectile-find-file)
          (helm-projectile)
          (helm-projectile-find-file-dwim)
          (with-current-buffer (find-file-noselect "foo.h")
            (unwind-protect (helm-projectile-find-other-file)
              (kill-buffer)))
          (expect seen :to-equal (make-list 4 (projectile-project-root))))))))

(describe "helm-projectile--switch-project-and-ag-action"
  ;; A directory name can legally contain a `%'; the error path used to feed
  ;; it straight to `error' as a format string, which crashed with "Not enough
  ;; arguments for format string" instead of reporting the real problem.
  (it "reports a non-directory argument containing `%' without a format crash"
    (spy-on 'file-directory-p :and-return-value nil)
    (expect (helm-projectile--switch-project-and-ag-action "/no/such/dir%s")
            :to-throw 'user-error)))

(describe "helm-projectile--with-virtual-dired"
  (it "runs the body on a local project root"
    (spy-on 'projectile-project-root :and-return-value "/proj/")
    (let ((ran nil))
      (helm-projectile--with-virtual-dired (setq ran t))
      (expect ran :to-be t)))

  (it "skips the body on a remote root when disabled"
    (spy-on 'projectile-project-root :and-return-value "/ssh:host:/proj/")
    (let ((helm-projectile-virtual-dired-remote-enable nil)
          (ran nil))
      (helm-projectile--with-virtual-dired (setq ran t))
      (expect ran :to-be nil)))

  (it "runs the body on a remote root when explicitly enabled"
    (spy-on 'projectile-project-root :and-return-value "/ssh:host:/proj/")
    (let ((helm-projectile-virtual-dired-remote-enable t)
          (ran nil))
      (helm-projectile--with-virtual-dired (setq ran t))
      (expect ran :to-be t))))

(describe "helm-projectile-command generated docstrings"
  ;; Every command used to inherit the same "finding files in project"
  ;; docstring; each should now describe what it actually does.
  (it "derives an accurate docstring from each command's prompt"
    (expect (documentation 'helm-projectile-switch-to-buffer)
            :to-match "\\`Switch to buffer")
    (expect (documentation 'helm-projectile-recentf)
            :to-match "\\`Recently visited file")
    (expect (documentation 'helm-projectile-find-file)
            :not :to-match "finding files in project")))

(describe "helm-projectile file source transformer"
  ;; The transformers run on every keystroke, so they must not do the
  ;; `.dir-locals.el' filesystem walk that the data function needs.
  (it "does not hack dir-local variables on every update"
    (spy-on 'hack-dir-local-variables-non-file-buffer)
    (spy-on 'projectile-project-root :and-return-value "/proj/")
    (let* ((src (helm-source-projectile-file :name "t"))
           (shown (list (funcall (slot-value src 'filter-one-by-one) "a.el")))
           (helm-pattern ""))
      (expect (mapcar #'cdr (funcall (slot-value src 'filtered-candidate-transformer)
                                     shown src))
              :to-equal '("/proj/a.el"))
      (expect 'hack-dir-local-variables-non-file-buffer
              :not :to-have-been-called))))

(describe "helm-projectile-fuzzy-match"
  ;; The EIEIO file/dir/project sources used to store the *symbol*
  ;; `helm-projectile-fuzzy-match' in their `fuzzy-match' slot, which Helm
  ;; reads as a constant non-nil, so disabling the option had no effect.
  (it "propagates a disabled setting to the source's fuzzy-match slot"
    (let ((helm-projectile-fuzzy-match nil))
      (expect (slot-value (helm-source-projectile-file :name "t") 'fuzzy-match)
              :to-be nil)))

  (it "propagates an enabled setting to the source's fuzzy-match slot"
    (let ((helm-projectile-fuzzy-match t))
      (expect (slot-value (helm-source-projectile-file :name "t") 'fuzzy-match)
              :to-be t))))

(describe "helm-projectile-grep-or-ack-actions"
  ;; Guard against dead action references: Helm dropped elscreen support, so
  ;; every function named in the default action list must actually exist.
  (it "names only functions that are defined"
    (let ((actions (apply #'helm-make-actions helm-projectile-grep-or-ack-actions)))
      (dolist (action actions)
        (expect (fboundp (cdr action)) :to-be-truthy)))))

(describe "helm-projectile ignore lists"
  ;; The union of Projectile's ignores with the `grep-find-ignored-*'
  ;; defaults feeds every search command; several past bugs lived here.
  ;; Projectile hands over gitignore-style patterns: a trailing slash means
  ;; directory-only, a leading `/' or `**/' is an anchoring marker.
  (before-each
    (spy-on 'projectile-filtering-patterns
            :and-return-value '(("TAGS" "a.log" "build/" "node_modules/"))))

  (it "unions the Projectile and grep ignored files, de-duplicated"
    (let ((grep-find-ignored-files '("*.o" "TAGS")))
      (expect (sort (copy-sequence (helm-projectile--ignored-files)) #'string<)
              :to-equal '("*.o" "TAGS" "a.log"))))

  (it "unions ignored directories as directory names, de-duplicated"
    (let ((grep-find-ignored-directories '(".git" "build")))
      (expect (sort (copy-sequence (helm-projectile--ignored-directories)) #'string<)
              :to-equal '(".git/" "build/" "node_modules/"))))

  (it "strips the anchoring markers the search tools don't understand"
    ;; A rule that is nothing but markers ("/" here) is left with no glob at
    ;; all and drops out.
    (spy-on 'projectile-filtering-patterns
            :and-return-value '(("/TAGS" "**/*.log" "/" "/build/" "**/vendor/")))
    (let ((grep-find-ignored-files nil)
          (grep-find-ignored-directories nil))
      (expect (helm-projectile--ignored-files) :to-equal '("TAGS" "*.log"))
      (expect (helm-projectile--ignored-directories)
              :to-equal '("build/" "vendor/")))))

(describe "helm-projectile ignore lists, unstubbed"
  ;; Stubs can't catch API drift - the suite kept passing against a Projectile
  ;; that had dropped the functions these helpers called (#221).
  (it "reads what Projectile actually computes for a project"
    (helm-projectile-test-with-sandbox
      ;; The matching files exist on disk to pin down that the rules come back
      ;; as patterns: `*.log' stays a glob instead of expanding to `a.log',
      ;; which is what the removed path-list API used to hand over.
      (helm-projectile-test-with-files '("build/" "a.log")
        (write-region "-build/\n-*.log\n" nil ".projectile" nil 'silent)
        (let ((projectile-globally-ignored-directories '(".git"))
              (projectile-globally-ignored-files '("TAGS"))
              (projectile-globally-ignored-file-suffixes nil)
              (grep-find-ignored-files nil)
              (grep-find-ignored-directories nil))
          (expect (helm-projectile--ignored-files) :to-equal '("TAGS" "*.log"))
          (expect (helm-projectile--ignored-directories)
                  :to-equal '(".git/" "build/")))))))

(describe "helm-projectile-grep-or-ack command construction"
  (before-each
    (spy-on 'projectile-project-root :and-return-value "/proj/")
    (spy-on 'projectile-project-vcs :and-return-value 'git))

  (it "uses git grep in a git project when projectile-use-git-grep is on"
    (let ((projectile-use-git-grep t))
      (expect (helm-projectile-test--grep-command "/proj/" nil nil nil nil)
              :to-equal helm-projectile-git-grep-command)))

  (it "uses plain grep otherwise"
    (let ((projectile-use-git-grep nil))
      (expect (helm-projectile-test--grep-command "/proj/" nil nil nil nil)
              :to-equal helm-projectile-grep-command)))

  (it "keeps its settings in the session for helm-resume"
    (let ((projectile-use-git-grep nil)
          (helm--local-variables nil)
          (helm-projectile-ignore-strategy 'search-tool))
      (spy-on 'helm)
      (helm-projectile-grep-or-ack "/proj/" nil nil nil "*.el")
      (expect (assoc-default 'helm-grep-default-command helm--local-variables)
              :to-equal "grep -a -r %e -n%cH -e %p %f")
      (expect (assoc-default 'helm-grep-include-files helm--local-variables)
              :to-equal "*.el")
      (expect (assoc-default 'helm-grep-in-recurse helm--local-variables) :to-be t)
      (expect (assoc-default 'helm-ff-default-directory helm--local-variables)
              :to-equal "/proj/")
      (expect (assq 'helm-grep-ignored-files helm--local-variables) :to-be-truthy)
      (expect (assq 'helm-grep-ignored-directories helm--local-variables)
              :to-be-truthy)))

  (it "strips the trailing directory from grep when an include is given"
    (let ((projectile-use-git-grep nil))
      (expect (helm-projectile-test--grep-command "/proj/" nil nil nil "*.el")
              :to-equal "grep -a -r %e -n%cH -e %p %f")))

  (it "builds an ack command, inserting the include and ignore slots"
    (expect (helm-projectile-test--grep-command "/proj/" t nil "ack" nil)
            :to-equal "ack -H --no-group --no-color %p %f")
    (expect (helm-projectile-test--grep-command "/proj/" t "--type-add" "ack" "elisp")
            :to-equal "ack -H --no-group --no-color %e --type-add %p %f")))

(describe "helm-projectile--ag-1 ignore globs"
  ;; The ignore syntax differs by searcher: ag/pt take `--ignore', rg takes
  ;; `--glob !'.  Options are appended after the ignores, before the slots.
  (before-each
    (spy-on 'helm-projectile--ignored-files :and-return-value '("TAGS"))
    (spy-on 'helm-projectile--ignored-directories :and-return-value '("build/")))

  (it "hands helm-grep-ag-1 the input"
    (spy-on 'helm-grep-ag-1)
    ;; Helm leaves the command nil when neither ag nor rg is installed.
    (let ((helm-grep-ag-command "ag %s %s %s")
          (helm--local-variables nil))
      (helm-projectile--ag-1 "/proj/" "sym"))
    (expect 'helm-grep-ag-1 :to-have-been-called-with "/proj/" nil "sym"))

  (it "asks for the types to search with a double prefix argument"
    (spy-on 'helm-grep-ag-1)
    (spy-on 'helm-grep-ag-get-types :and-return-value '("elisp" "ruby"))
    (spy-on 'helm-comp-read :and-return-value '("elisp"))
    (let ((current-prefix-arg '(16))
          (helm-grep-ag-command "ag %s %s %s")
          (helm--local-variables nil))
      (helm-projectile--ag-1 "/proj/" nil))
    (expect 'helm-grep-ag-1 :to-have-been-called-with "/proj/" '("elisp") nil))

  (it "keeps the command in the session for helm-resume, after the types prompt"
    (let ((helm--local-variables nil)
          (current-prefix-arg '(16))
          (helm-projectile-ignore-strategy 'projectile)
          (helm-grep-ag-command "ag %s %s %s")
          stored-at-prompt stored-at-search)
      (spy-on 'helm-grep--ag-command :and-return-value "rg")
      (spy-on 'helm-grep-ag-get-types :and-return-value '("elisp"))
      (spy-on 'helm-comp-read
              :and-call-fake (lambda (&rest _)
                               (setq stored-at-prompt
                                     (assq 'helm-grep-ag-command helm--local-variables))
                               '("elisp")))
      ;; `helm-grep-ag-1' starts the session that takes the stored values.
      (spy-on 'helm-grep-ag-1
              :and-call-fake (lambda (&rest _)
                               (setq stored-at-search
                                     (assoc-default 'helm-grep-ag-command
                                                    helm--local-variables))))
      (helm-projectile--ag-1 "/proj/" nil)
      (expect 'helm-comp-read :to-have-been-called)
      (expect stored-at-prompt :to-be nil)
      (expect stored-at-search :to-equal "ag --glob !TAGS --glob !build/ %s %s %s")))

  (it "uses --ignore for ag and pt"
    (expect (helm-projectile-test--ag-command "ag")
            :to-equal "ag --ignore TAGS --ignore build/ %s %s %s")
    (expect (helm-projectile-test--ag-command "pt")
            :to-equal "ag --ignore TAGS --ignore build/ %s %s %s"))

  (it "uses --glob ! for rg"
    (expect (helm-projectile-test--ag-command "rg")
            :to-equal "ag --glob !TAGS --glob !build/ %s %s %s"))

  (it "appends explicit options after the ignore globs"
    (expect (helm-projectile-test--ag-command "ag" "--foo")
            :to-equal "ag --ignore TAGS --ignore build/ --foo %s %s %s")))

(describe "helm-projectile--run-grep-or-ack"
  ;; Replaces the old `run-with-timer' hack: run immediately when no Helm
  ;; session is live, but defer via `helm-run-after-exit' when invoked as an
  ;; action from one (so a new session doesn't start mid-teardown).
  (it "runs the search immediately when no Helm session is live"
    (spy-on 'helm-projectile-grep-or-ack)
    (spy-on 'helm-run-after-exit)
    (let ((helm-alive-p nil))
      (helm-projectile--run-grep-or-ack "/proj/" nil nil nil nil))
    (expect 'helm-projectile-grep-or-ack :to-have-been-called)
    (expect 'helm-run-after-exit :not :to-have-been-called))

  (it "defers via helm-run-after-exit when a Helm session is live"
    (spy-on 'helm-projectile-grep-or-ack)
    (spy-on 'helm-run-after-exit)
    (let ((helm-alive-p t))
      (helm-projectile--run-grep-or-ack "/proj/" nil nil nil nil))
    (expect 'helm-run-after-exit :to-have-been-called)
    (expect 'helm-projectile-grep-or-ack :not :to-have-been-called)))

(describe "helm-projectile-ack deprecation"
  ;; ack is superseded by rg/ag and Projectile dropped `projectile-ack';
  ;; the command is kept working but marked obsolete.
  (it "is marked obsolete"
    (expect (get 'helm-projectile-ack 'byte-obsolete-info) :to-be-truthy)))

(describe "helm-projectile-ack"
  (before-each
    (spy-on 'projectile-project-root :and-return-value "/proj/")
    (spy-on 'helm-projectile--ignored-directories :and-return-value '("build/"))
    (spy-on 'helm-projectile--ignored-files :and-return-value '("TAGS")))

  (it "detects ack and builds --ignore-dir/--ignore-file arguments"
    (spy-on 'executable-find
            :and-call-fake (lambda (e &rest _) (when (string= e "ack") "ack")))
    (let ((args (helm-projectile-test--ack-args)))
      (expect (nth 3 args) :to-equal "ack")
      (expect (nth 2 args) :to-match "--ignore-dir=build")
      (expect (nth 2 args) :to-match "--ignore-file=match:")))

  (it "falls back to ack-grep when only ack-grep is present"
    (spy-on 'executable-find
            :and-call-fake (lambda (e &rest _) (when (string= e "ack-grep") "ack-grep")))
    (expect (nth 3 (helm-projectile-test--ack-args)) :to-equal "ack-grep"))

  (it "signals a user-error when neither ack nor ack-grep is available"
    (spy-on 'executable-find :and-return-value nil)
    (expect (helm-projectile-ack) :to-throw 'user-error)))

(describe "helm-projectile--ag--region-selection"
  ;; The default search input: nil when disabled, otherwise the symbol at
  ;; point (the active-region branch is covered via the grep tests).
  (it "returns nil when automatic input is disabled"
    (let ((helm-projectile-set-input-automatically nil))
      (expect (helm-projectile--ag--region-selection) :to-be nil)))

  (it "returns the symbol at point when enabled"
    (with-temp-buffer
      (insert "foobar")
      (goto-char (point-min))
      (let ((helm-projectile-set-input-automatically t))
        (expect (helm-projectile--ag--region-selection) :to-equal "foobar")))))

(describe "helm-projectile-remove-known-project"
  (it "removes each marked project after confirmation"
    (spy-on 'helm-marked-candidates :and-return-value '("/a/" "/b/"))
    (spy-on 'y-or-n-p :and-return-value t)
    (spy-on 'projectile-remove-known-project)
    (helm-projectile-remove-known-project nil)
    (expect 'projectile-remove-known-project :to-have-been-called-times 2))

  (it "removes nothing when the user declines"
    (spy-on 'helm-marked-candidates :and-return-value '("/a/"))
    (spy-on 'y-or-n-p :and-return-value nil)
    (spy-on 'projectile-remove-known-project)
    (helm-projectile-remove-known-project nil)
    (expect 'projectile-remove-known-project :not :to-have-been-called)))

(describe "helm-projectile-all-dired-buffers"
  (it "returns the names of Dired-mode buffers"
    (helm-projectile-test-with-sandbox
      (helm-projectile-test-with-files '("a.el")
        (let ((buf (dired default-directory)))
          (unwind-protect
              (expect (helm-projectile-all-dired-buffers)
                      :to-contain (buffer-name buf))
            (kill-buffer buf)))))))

(describe "helm-projectile-switch-project-by-name"
  ;; Each variant switches with a Helm-specific `projectile-switch-project-action'.
  (it "swaps projectile-find-file for its Helm version"
    (let ((projectile-switch-project-action #'projectile-find-file)
          captured)
      (cl-letf (((symbol-function 'projectile-switch-project-by-name)
                 (lambda (&rest _) (setq captured projectile-switch-project-action))))
        (helm-projectile-switch-project-by-name "/proj/"))
      (expect captured :to-be 'helm-projectile-find-file)))

  (it "uses the other-window finder for the other-window variant"
    (let (captured)
      (cl-letf (((symbol-function 'projectile-switch-project-by-name)
                 (lambda (&rest _) (setq captured projectile-switch-project-action))))
        (helm-projectile-switch-project-by-name-other-window "/proj/"))
      (expect captured :to-be 'helm-projectile-find-file-other-window))))

(describe "helm-projectile-dired-files-new-action"
  ;; The virtual Dired manager: build a Dired buffer from the marked files.
  (it "creates a Dired buffer named after the user's choice"
    (helm-projectile-test-with-sandbox
      (helm-projectile-test-with-files '("a.el" "b.el")
        (spy-on 'projectile-project-root :and-return-value default-directory)
        (spy-on 'helm-marked-candidates
                :and-return-value (list (expand-file-name "a.el")
                                        (expand-file-name "b.el")))
        (spy-on 'completing-read :and-return-value "hp-test-dired")
        (unwind-protect
            (progn
              (helm-projectile-dired-files-new-action (expand-file-name "a.el"))
              (expect (get-buffer "hp-test-dired") :to-be-truthy)
              (with-current-buffer "hp-test-dired"
                (expect major-mode :to-be 'dired-mode)))
          (when (get-buffer "hp-test-dired")
            (kill-buffer "hp-test-dired")))))))

(describe "helm-projectile source setup"
  ;; `helm-setup-user-source' is the users' own hook: a method of ours on a
  ;; variant class would hide a user's method on its parent class.
  (it "sets up the sources without the users' setup hook"
    (spy-on 'helm-setup-user-source)
    (cl-flet ((first-action (src) (cdar (helm-get-attr 'action src))))
      (expect (first-action (helm-make-source "t" 'helm-source-projectile-file-other-tab))
              :to-be 'helm-ff-find-file-other-tab)
      (expect (first-action (helm-make-source "t" 'helm-projectile-projects-other-window-source))
              :to-be 'helm-projectile-switch-project-by-name-other-window)
      (expect (helm-get-attr 'keymap (helm-make-source "t" 'helm-projectile-projects-source))
              :to-be helm-projectile-projects-map))))

(describe "helm-projectile other-tab support"
  ;; Helm 4.x gained tab-bar actions; helm-projectile exposes them as
  ;; other-tab command/source variants alongside other-window/other-frame.
  (it "defines the other-tab commands"
    (expect (commandp 'helm-projectile-find-file-other-tab) :to-be-truthy)
    (expect (commandp 'helm-projectile-find-dir-other-tab) :to-be-truthy)
    (expect (commandp 'helm-projectile-switch-project-other-tab) :to-be-truthy))

  (it "promotes the other-tab action as the default in each source"
    (cl-flet ((first-action (src) (cdar (helm-get-attr 'action src))))
      (expect (first-action helm-source-projectile-files-other-tab-list)
              :to-be 'helm-ff-find-file-other-tab)
      (expect (first-action helm-source-projectile-files-streaming-other-tab)
              :to-be 'helm-ff-find-file-other-tab)
      (expect (first-action helm-source-projectile-directories-other-tab-list)
              :to-be 'helm-projectile-dired-find-dir-other-tab)))

  (it "installs the other-tab finder as the project switch action"
    (let (captured)
      (cl-letf (((symbol-function 'projectile-switch-project-by-name)
                 (lambda (&rest _) (setq captured projectile-switch-project-action))))
        (helm-projectile-switch-project-by-name-other-tab "/proj/"))
      (expect captured :to-be 'helm-projectile-find-file-other-tab)))

  (it "dispatches find-file-other-tab sync/streaming like the other variants"
    (spy-on 'helm)
    (spy-on 'projectile-project-p :and-return-value t)
    (spy-on 'projectile-maybe-invalidate-cache)
    (spy-on 'projectile-project-name :and-return-value "demo")
    (spy-on 'projectile-prepend-project-name :and-call-fake #'identity)
    (helm-projectile-find-file-other-tab)
    (expect (helm-projectile-test--sources)
            :to-equal '(helm-source-projectile-dired-files-other-tab-list
                        helm-source-projectile-files-other-tab-list))
    (spy-calls-reset 'helm)
    (let ((helm-projectile-find-file-strategy 'streaming))
      (helm-projectile-find-file-other-tab))
    (expect (helm-projectile-test--sources)
            :to-be 'helm-source-projectile-files-streaming-other-tab)))

(describe "helm-projectile (entry point)"
  (before-each
    (spy-on 'projectile-maybe-invalidate-cache)
    (spy-on 'projectile-project-name :and-return-value "demo")
    (spy-on 'projectile-prepend-project-name :and-call-fake #'identity))

  (it "shows the configured project sources when in a project"
    (spy-on 'helm)
    (spy-on 'projectile-project-p :and-return-value t)
    (helm-projectile)
    (expect (helm-projectile-test--sources) :to-equal helm-projectile-sources-list))

  (it "falls back to switching project when not in a project"
    (spy-on 'projectile-project-p :and-return-value nil)
    (spy-on 'helm-projectile-switch-project)
    (helm-projectile)
    (expect 'helm-projectile-switch-project :to-have-been-called)))

(describe "helm-projectile-grep (entry point)"
  (it "hands the project root and includes to the deferred runner"
    (spy-on 'projectile-project-root :and-return-value "/proj/")
    (spy-on 'helm-projectile--run-grep-or-ack)
    (helm-projectile-grep)
    (expect 'helm-projectile--run-grep-or-ack
            :to-have-been-called-with "/proj/" nil nil nil nil)))

(describe "helm-projectile-file-persistent-action"
  (it "previews the file's contents in the preview buffer"
    (spy-on 'helm-get-attr :and-return-value nil)
    (spy-on 'helm-set-attr)
    (helm-projectile-test-with-sandbox
      (helm-projectile-test-with-files '("a.el")
        (write-region "hello preview" nil (expand-file-name "a.el") nil 'silent)
        (unwind-protect
            (progn
              (helm-projectile-file-persistent-action (expand-file-name "a.el"))
              (expect (with-current-buffer " *helm-projectile persistent*"
                        (buffer-string))
                      :to-match "hello preview"))
          (when (get-buffer " *helm-projectile persistent*")
            (kill-buffer " *helm-projectile persistent*")))))))

(describe "helm-projectile--find-file-dwim-1"
  (it "runs the one-candidate action when a single file matches"
    (spy-on 'projectile-project-root :and-return-value "/proj/")
    (spy-on 'projectile-current-project-files :and-return-value '("a.el" "b.el"))
    (spy-on 'projectile-select-files :and-return-value '("a.el"))
    (let (opened)
      (helm-projectile--find-file-dwim-1 (lambda (f) (setq opened f)) nil "Find: ")
      (expect opened :to-equal "/proj/a.el"))))

(describe "helm-projectile in-buffer file sources"
  (it "lists the project's files as plain relative names"
    (helm-projectile-test-with-sandbox
      (helm-projectile-test-with-files '(".projectile" "a.el" "sub/b.el")
        ;; Whether `.projectile' is listed depends on the tool (fd skips it).
        (expect (remove ".projectile"
                        (funcall (slot-value (helm-source-projectile-file :name "t") 'data)))
                :to-have-same-items-as '("a.el" "sub/b.el")))))

  (it "pairs the directories Helm shows with their absolute paths"
    (helm-projectile-test-with-sandbox
      (helm-projectile-test-with-files '(".projectile" "sub/b.el")
        (let ((src (helm-source-projectile-directory :name "t")))
          (expect (funcall (slot-value src 'filter-one-by-one) "sub/")
                  :to-equal `("sub/" . ,(expand-file-name "sub/")))))))

  (it "hands dwim's fallback every project file as plain names"
    (helm-projectile-test-with-sandbox
      (helm-projectile-test-with-files '(".projectile" "a.el" "b.el")
        (spy-on 'projectile-select-files :and-return-value nil)
        (spy-on 'helm)
        (helm-projectile--find-file-dwim-1 #'ignore nil "Find: ")
        (let ((src (helm-projectile-test--sources)))
          (expect (remove ".projectile" (funcall (assoc-default 'data src)))
                  :to-have-same-items-as '("a.el" "b.el"))
          (expect (assoc-default 'filter-one-by-one src)
                  :to-be #'helm-projectile--display-real)))))

  (it "pairs the names with the root of the project the session started in"
    ;; `helm-resume' makes the buffer it is called from `helm-current-buffer'.
    (helm-projectile-test-with-sandbox
      (let ((root default-directory))
        (helm-projectile-test-with-files '("a/.projectile" "a/x.el" "b/.projectile")
          (let ((helm-buffer " *helm-projectile-test*")
                (helm-current-buffer (find-file-noselect (expand-file-name "b/.projectile"))))
            (unwind-protect
                (progn
                  (with-current-buffer (get-buffer-create helm-buffer)
                    (setq default-directory (expand-file-name "a/" root)))
                  (expect (cdr (helm-projectile--display-real "x.el"))
                          :to-equal (expand-file-name "a/x.el" root)))
              (kill-buffer helm-buffer)
              (kill-buffer helm-current-buffer)))))))

  (it "gives dwim an empty list rather than no data in a project without files"
    (spy-on 'projectile-current-project-files :and-return-value nil)
    (spy-on 'projectile-project-root :and-return-value "/proj/")
    (spy-on 'projectile-select-files :and-return-value nil)
    (spy-on 'helm)
    (helm-projectile--find-file-dwim-1 #'ignore nil "Find: ")
    (let ((src (helm-projectile-test--sources)))
      (expect (functionp (assoc-default 'data src)) :to-be-truthy)
      (expect (funcall (assoc-default 'data src)) :to-be nil)))

  (it "skips the faces that need a remote call for each file"
    (spy-on 'helm-ff-filter-candidate-one-by-one)
    (expect (helm-projectile--file-display-real "sub/a.el" "/ssh:host:/proj/")
            :to-equal '("sub/a.el" . "/ssh:host:/proj/sub/a.el"))
    (expect (get-text-property
             0 'face (car (helm-projectile--file-display-real "sub/" "/ssh:host:/proj/")))
            :to-be 'helm-ff-directory)
    (expect 'helm-ff-filter-candidate-one-by-one :not :to-have-been-called)))

(describe "helm-projectile--find-other-file-1"
  (it "runs the one-candidate action when a single other file exists"
    (spy-on 'projectile-project-root :and-return-value "/proj/")
    (spy-on 'buffer-file-name :and-return-value "/proj/a.c")
    (spy-on 'projectile-get-other-files :and-return-value '("a.h"))
    (let (opened)
      (helm-projectile--find-other-file-1 (lambda (f) (setq opened f)) nil "Find: " nil)
      (expect opened :to-equal "/proj/a.h"))))

(describe "helm-projectile-dired-files-delete-action"
  ;; Remove a marked file from a virtual Dired buffer: the buffer is rebuilt
  ;; from the set-exclusive-or of its files and the marked ones.
  (it "rebuilds the Dired buffer without the marked file"
    (helm-projectile-test-with-sandbox
      (helm-projectile-test-with-files '("a.el" "b.el" "c.el")
        (spy-on 'projectile-project-root :and-return-value default-directory)
        (let ((buf (dired (cons "hp-del-dired" '("a.el" "b.el" "c.el"))))
              (helm-current-buffer nil))
          (setq helm-current-buffer buf)
          (spy-on 'helm-marked-candidates
                  :and-return-value (list (file-truename (expand-file-name "b.el"))))
          (unwind-protect
              (progn
                (helm-projectile-dired-files-delete-action
                 (file-truename (expand-file-name "b.el")))
                (with-current-buffer "hp-del-dired"
                  (let ((entries (helm-projectile-files-in-current-dired-buffer)))
                    (expect entries :to-contain (file-truename (expand-file-name "a.el")))
                    (expect entries :to-contain (file-truename (expand-file-name "c.el")))
                    (expect entries :not :to-contain
                            (file-truename (expand-file-name "b.el"))))))
            (when (get-buffer "hp-del-dired") (kill-buffer "hp-del-dired"))))))))

(describe "user-facing error conditions"
  ;; Normal situations (no project, no other file, ...) should signal
  ;; `user-error', not `error', so they don't trip the debugger when a user
  ;; has `debug-on-error' enabled.
  (it "signals user-error when running ag outside a project"
    (spy-on 'projectile-project-p :and-return-value nil)
    (expect (helm-projectile-ag) :to-throw 'user-error))

  (it "signals user-error when there is no other file"
    (spy-on 'projectile-project-root :and-return-value "/proj/")
    (spy-on 'projectile-get-other-files :and-return-value nil)
    (expect (helm-projectile-find-other-file) :to-throw 'user-error)))

(describe "removed features"
  ;; Mirrors Projectile dropping its single-key commander and the
  ;; browse-dirty-projects command; helm-projectile must not resurrect them.
  (it "no longer defines the dirty-projects command"
    (expect (fboundp 'helm-projectile-browse-dirty-projects) :not :to-be-truthy))
  (it "no longer defines the commander bindings helper"
    (expect (fboundp 'helm-projectile-commander-bindings) :not :to-be-truthy)))

(provide 'helm-projectile-test)

;;; helm-projectile-test.el ends here
