;;; helm-projectile.el --- Helm integration for Projectile         -*- lexical-binding: t; -*-

;; Copyright (C) 2011-2025 Bozhidar Batsov

;; Author: Bozhidar Batsov
;; URL: https://github.com/bbatsov/helm-projectile
;; Maintainer: Przemysław Kryger
;; Created: 2011-31-07
;; Keywords: project, convenience
;; Version: 1.7.1
;; Package-Requires: ((emacs "28.1") (helm "4.0.1") (projectile "3.3.0"))

;; This file is NOT part of GNU Emacs.

;;; License:

;; This program is free software; you can redistribute it and/or modify
;; it under the terms of the GNU General Public License as published by
;; the Free Software Foundation; either version 3, or (at your option)
;; any later version.
;;
;; This program is distributed in the hope that it will be useful,
;; but WITHOUT ANY WARRANTY; without even the implied warranty of
;; MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
;; GNU General Public License for more details.
;;
;; You should have received a copy of the GNU General Public License
;; along with GNU Emacs; see the file COPYING.  If not, write to the
;; Free Software Foundation, Inc., 51 Franklin Street, Fifth Floor,
;; Boston, MA 02110-1301, USA.

;;; Commentary:
;;
;; This library provides easy project management and navigation.  The
;; concept of a project is pretty basic - just a folder containing
;; special file.  Currently git, mercurial and bazaar repos are
;; considered projects by default.  If you want to mark a folder
;; manually as a project just create an empty .projectile file in
;; it.  See the README for more details.
;;
;;; Code:

;; built-in libraries
(require 'subr-x)
(require 'cl-lib)
;; `grep' is loaded lazily (only when computing ignores for a search); see
;; `helm-projectile--ignored-files'.

(require 'helm-core)
(require 'helm-types)
(require 'helm-buffers)
(require 'helm-files)
(require 'helm-grep)

(require 'projectile)

(declare-function eshell "eshell")
(declare-function dired-get-filename "dired")

(defvar grep-find-ignored-directories)
(defvar grep-find-ignored-files)

(defgroup helm-projectile nil
  "Helm support for projectile."
  :prefix "helm-projectile-"
  :group 'projectile
  :group 'helm
  :link `(url-link :tag "GitHub" "https://github.com/bbatsov/helm-projectile"))

(defcustom helm-projectile-truncate-lines nil
  "Truncate lines in helm projectile commands when non--nil.

Some `helm-projectile' commands have similar behavior with existing
Helms.  In these cases their respective custom var for truncation
of lines will be honored.  E.g. `helm-buffers-truncate-lines'
dictates the truncation in `helm-projectile-switch-to-buffer'."
  :group 'helm-projectile
  :type 'boolean
  :package-version '(helm-projectile . "1.0.0"))

(defcustom helm-projectile-remove-current-buffer nil
  "Non-nil if current buffer should be removed from buffer sources.
For example from `helm-projectile' (when invoked from a project) as well
as from `helm-projectile-switch-to-buffer',
`helm-projectile-switch-to-buffer-other-window', and
`helm-projectile-switch-to-buffer-other-frame'."
  :type 'boolean
  :group 'helm-projectile
  :package-version '(helm-projectile . "1.4.0"))

;;;###autoload
(defcustom helm-projectile-fuzzy-match t
  "Enable fuzzy matching for Helm Projectile commands.
This needs to be set before loading helm-projectile.el."
  :group 'helm-projectile
  :type 'boolean
  :package-version '(helm-projectile . "0.14.0"))

(defmacro helm-projectile-define-key (keymap &rest bindings)
  "In KEYMAP, define BINDINGS.
BINDINS is a list in a form of (KEY1 DEF1 KEY2 DEF2 ...)."
  (declare (indent defun))
  (when (or (< (length bindings) 2)
            (= 1 (% 2 (length bindings))))
    (error "Expected BINDINGS to be KEY1 DEF1 KEY2 DEF2 ... "))
  (let ((ret '(progn)))
    ;; A plain `while' (rather than `while-let') keeps this macro usable on
    ;; Emacs < 29.1; the length check above guarantees BINDINGS comes in pairs.
    (while bindings
      (let ((key (car bindings))
            (def (cadr bindings)))
        (push
         `(define-key ,keymap ,key
                      (lambda ()
                        (interactive)
                        (helm-exit-and-execute-action ,def)))
         ret))
      (setq bindings (cddr bindings)))
    (reverse ret)))

(defun helm-projectile-hack-actions (actions &rest prescription)
  "Given a Helm action list and a prescription, return a hacked Helm action list.
Optionally applies the PRESCRIPTION beforehand.

The Helm action list ACTIONS is of the form:

\(\(DESCRIPTION1 . FUNCTION1\)
 \(DESCRIPTION2 . FUNCTION2\)
 ...
 \(DESCRIPTIONn . FUNCTIONn\)\)

PRESCRIPTION is in the form:

\(INSTRUCTION1 INSTRUCTION2 ... INSTRUCTIONn\)

If an INSTRUCTION is a symbol, the action with function name
INSTRUCTION is deleted.

If an INSTRUCTION is of the form \(FUNCTION1 . FUNCTION2\), the
action with function name FUNCTION1 will change it's function to
FUNCTION2.

If an INSTRUCTION is of the form \(FUNCTION . DESCRIPTION\), and
if an action with function name FUNCTION exists in the original
Helm action list, the action in the Helm action list, with
function name FUNCTION will change it's description to
DESCRIPTION.  Otherwise, (FUNCTION . DESCRIPTION) will be added to
the action list.

If an INSTRUCTION is of the form \(FUNCTION . :make-first\), and if the
an action with function name FUNCTION exists in the th Helm action list
concatenated with new actions from PRESCRIPTION, the action will become
the first (default) action.

Please check out how `helm-projectile-file-actions' is defined
for an example of how this function is being used."
  (let* ((to-delete (cl-remove-if (lambda (entry) (listp entry)) prescription))
         (actions (cl-delete-if (lambda (action) (memq (cdr action) to-delete))
                                (copy-alist actions)))
         new)
    (cl-dolist (action actions)
      (when (setq new (cdr (assq (cdr action) prescription)))
        (cond
         ((stringp new) (setcar action new))
         ((functionp new) (setcdr action new)))))
    ;; Add new actions from PRESCRIPTION
    (setq new nil)
    (cl-dolist (instruction prescription)
      (when (and (listp instruction)
                 (null (rassq (car instruction) actions))
                 (symbolp (car instruction)) (stringp (cdr instruction)))
        (push (cons (cdr instruction) (car instruction)) new)))
    ;; Push to front the desired action
    (let ((actions (append actions (nreverse new))))
      (if-let* ((first-function (car (rassq :make-first prescription)))
                (first-action-p (lambda (action)
                                  (eq (cdr action)
                                      first-function)))
                (first-action (cl-find-if first-action-p actions)))
          (cons first-action
                (cl-remove-if first-action-p actions))
        actions))))

(defun helm-projectile-vc (dir)
  "A Helm action for jumping to project root using `vc-dir' or Magit.
DIR is a directory to be switched"
  (let ((projectile-require-project-root nil))
    (projectile-vc dir)))

(defun helm-projectile-compile-project (dir)
  "A Helm action for compile a project.
DIR is the project root."
  (let ((helm--reading-passwd-or-string t)
        (default-directory dir))
    (projectile-compile-project helm-current-prefix-arg)))

(defun helm-projectile-test-project (dir)
  "A Helm action for test a project.
DIR is the project root."
  (let ((helm--reading-passwd-or-string t)
        (default-directory dir))
    (projectile-test-project helm-current-prefix-arg)))

(defun helm-projectile-run-project (dir)
  "A Helm action for run a project.
DIR is the project root."
  (let ((helm--reading-passwd-or-string t)
        (default-directory dir))
    (projectile-run-project helm-current-prefix-arg)))

(defun helm-projectile-remove-known-project (_ignore)
  "Remove selected projects from projectile project list.
_IGNORE means the argument does not matter.
It is there because Helm requires it."
  (let* ((projects (helm-marked-candidates :with-wildcard t))
         (len (length projects)))
    (with-helm-display-marked-candidates
      helm-marked-buffer-name
      projects
      (if (not (y-or-n-p (format "Remove *%s projects(s)? " len)))
          (message "(No removal performed)")
        (mapc #'projectile-remove-known-project projects)
        (message "%s projects(s) removed" len)))))

(defun helm-projectile-switch-project-by-name (project)
  "Switch to PROJECT and execute `projectile-switch-project-action' in it.
When `projectile-switch-project-action' is `projectile-find-file' a
`helm-projectile-find-file' will be used instead."
  (let ((projectile-completion-system 'helm)
        (projectile-switch-project-action
         (if (eq projectile-switch-project-action 'projectile-find-file)
             #'helm-projectile-find-file
           projectile-switch-project-action)))
    (projectile-switch-project-by-name project)))

(defun helm-projectile-switch-project-by-name-other-window (project)
  "Switch to PROJECT and find file in it in other window."
  (let ((projectile-completion-system 'helm)
        (projectile-switch-project-action #'helm-projectile-find-file-other-window))
    (projectile-switch-project-by-name project)))

(defun helm-projectile-switch-project-by-name-other-frame (project)
  "Switch to PROJECT and find file in it in other frame."
  (let ((projectile-completion-system 'helm)
        (projectile-switch-project-action #'helm-projectile-find-file-other-frame))
    (projectile-switch-project-by-name project)))

(defun helm-projectile-switch-project-by-name-other-tab (project)
  "Switch to PROJECT and find file in it in other tab."
  (let ((projectile-completion-system 'helm)
        (projectile-switch-project-action #'helm-projectile-find-file-other-tab))
    (projectile-switch-project-by-name project)))

(defvar helm-projectile-projects-map
  (let ((map (make-sparse-keymap)))
    (set-keymap-parent map helm-map)
    (helm-projectile-define-key map
      (kbd "C-d") #'dired
      (kbd "C-c o") #'helm-projectile-switch-project-by-name-other-window
      (kbd "C-c C-o") #'helm-projectile-switch-project-by-name-other-frame
      (kbd "C-c t") #'helm-projectile-switch-project-by-name-other-tab
      (kbd "M-g") #'helm-projectile-vc
      (kbd "M-e") #'helm-projectile-switch-to-shell
      (kbd "C-s") #'helm-projectile-grep
      (kbd "M-c") #'helm-projectile-compile-project
      (kbd "M-t") #'helm-projectile-test-project
      (kbd "M-r") #'helm-projectile-run-project
      (kbd "M-D") #'helm-projectile-remove-known-project
      (kbd "C-S-a") #'helm-projectile--switch-project-and-ag-action
      (kbd "C-S-r") #'helm-projectile--switch-project-and-rg-action)
    map)
  "Mapping for known projectile projects.")

(defcustom helm-source-projectile-projects-actions
  (helm-make-actions
   "Switch to project" #'helm-projectile-switch-project-by-name
   "Switch to project other window `C-c o'" #'helm-projectile-switch-project-by-name-other-window
   "Switch to project other frame `C-c C-o'" #'helm-projectile-switch-project-by-name-other-frame
   "Switch to project other tab `C-c t'" #'helm-projectile-switch-project-by-name-other-tab
   "Open Dired in project's directory `C-d'" #'dired
   "Open project root in vc-dir or magit `M-g'" #'helm-projectile-vc
   "Switch to Eshell `M-e'" #'helm-projectile-switch-to-shell
   "Grep in projects `C-s'" #'helm-projectile-grep
   "Compile project `M-c'. With C-u, new compile command" #'helm-projectile-compile-project
   "Remove project(s) from project list `M-D'" #'helm-projectile-remove-known-project
   "Silver searcher (ag) in project `C-S-a'" #'helm-projectile--switch-project-and-ag-action
   "Ripgrep (rg) in project `C-S-r'" #'helm-projectile--switch-project-and-rg-action)
  "Actions for `helm-source-projectile-projects'."
  :group 'helm-projectile
  :type '(alist :key-type string :value-type function)
  :package-version '(helm-projectile . "1.0.0"))

(defclass helm-projectile-projects-source (helm-source-sync helm-type-file)
  ((candidates :initform (lambda () (with-helm-current-buffer
                                      (mapcar #'copy-sequence
                                              (projectile-known-projects)))))
   ;; Read the variable's *value* here.  A bare or quoted symbol initform
   ;; would store the symbol itself, which Helm reads as a constant non-nil,
   ;; forcing fuzzy matching on regardless of `helm-projectile-fuzzy-match'.
   (fuzzy-match :initform (symbol-value 'helm-projectile-fuzzy-match))
   (keymap :initform 'helm-projectile-projects-map)
   (mode-line :initform 'helm-read-file-name-mode-line-string)
   (action :initform 'helm-source-projectile-projects-actions))
  "Helm source for known projectile projects.")

(cl-defmethod helm--setup-source :after ((source helm-projectile-projects-source))
  "Make SOURCE specific to project switching.
The `helm-projectile-projects-source` inherits from
`helm-type-file` (which see), which sets up actions, keymap, and
help message slots to file specific ones.  Override these slots
to be specific to `helm-projectile-projects-source'."
  (setf (slot-value source 'action) 'helm-source-projectile-projects-actions)
  (setf (slot-value source 'keymap) helm-projectile-projects-map)
  ;; Use `ignore' as a persistent action, to actually keep `helm' session
  ;; when `helm-execute-persistent-action' is executed.
  (setf (slot-value source 'persistent-action) #'ignore)
  (let ((persistent-help "Do Nothing"))
    (setf (slot-value source 'persistent-help) persistent-help)
    (setf (slot-value source 'header-line)
          (helm-source--persistent-help-string
           persistent-help
           source)))
  (setf (slot-value source 'mode-line)
        (list "Project(s)" helm-mode-line-string)))

(defvar helm-source-projectile-projects
  (helm-make-source "Projectile projects" 'helm-projectile-projects-source))

(defclass helm-projectile-projects-other-window-source (helm-projectile-projects-source)
  ())

(cl-defmethod helm--setup-source :after ((source helm-projectile-projects-other-window-source))
  "Set `helm-projectile-switch-project-by-name-other-window' as the first action."
  (setf (slot-value source 'action)
        (helm-projectile-hack-actions
         helm-source-projectile-projects-actions
         '(helm-projectile-switch-project-by-name-other-window . :make-first))))

(defclass helm-projectile-projects-other-frame-source (helm-projectile-projects-source)
  ())

(cl-defmethod helm--setup-source :after ((source helm-projectile-projects-other-frame-source))
  "Set `helm-projectile-switch-project-by-name-other-frame' as the first action."
  (setf (slot-value source 'action)
        (helm-projectile-hack-actions
         helm-source-projectile-projects-actions
         '(helm-projectile-switch-project-by-name-other-frame . :make-first))))

(defclass helm-projectile-projects-other-tab-source (helm-projectile-projects-source)
  ())

(cl-defmethod helm--setup-source :after ((source helm-projectile-projects-other-tab-source))
  "Set `helm-projectile-switch-project-by-name-other-tab' as the first action."
  (setf (slot-value source 'action)
        (helm-projectile-hack-actions
         helm-source-projectile-projects-actions
         '(helm-projectile-switch-project-by-name-other-tab . :make-first))))

(defun helm-projectile-file-persistent-action (candidate)
  "Previews the contents of a file CANDIDATE in a temporary buffer.
This is a persistent action for file-related functionality."
  (let ((buf (get-buffer-create " *helm-projectile persistent*")))
    (cl-flet ((preview (candidate)
                       (switch-to-buffer buf)
                       (setq inhibit-read-only t)
                       (erase-buffer)
                       (insert-file-contents candidate)
                       (let ((buffer-file-name candidate))
                         (set-auto-mode))
                       (font-lock-ensure)
                       (setq inhibit-read-only nil)))
      (if (and (helm-get-attr 'previewp)
               (string= candidate (helm-get-attr 'current-candidate)))
          (progn
            (kill-buffer buf)
            (helm-set-attr 'previewp nil))
        (preview candidate)
        (helm-set-attr 'previewp t)))
    (helm-set-attr 'current-candidate candidate)))

(defun helm-projectile-find-files-eshell-command-on-file-action (candidate)
  "Execute an eshell command on a file CANDIDATE."
  (interactive)
  (let* ((helm-ff-default-directory (file-name-directory candidate)))
    (helm-find-files-eshell-command-on-file candidate)))

(defun helm-projectile-ff-etags-select-action (candidate)
  "Jump to etags for file CANDIDATE.
See also `helm-etags-select'."
  (interactive)
  (let* ((helm-ff-default-directory (file-name-directory candidate)))
    (helm-ff-etags-select candidate)))

(defun helm-projectile-switch-to-shell (dir)
  "Within DIR, switch to a shell corresponding to `helm-ff-preferred-shell-mode'."
  (interactive)
  (let* ((projectile-require-project-root nil)
         (helm-ff-default-directory (file-name-directory (projectile-expand-root dir))))
    (helm-ff-switch-to-shell dir)))

(defun helm-projectile-files-in-current-dired-buffer ()
  "Return a list of files (only) in the current Dired buffer."
  (let (flist)
    (cl-flet ((fpush (fname) (push fname flist)))
      (save-excursion
        (let (file buffer-read-only)
          (goto-char (point-min))
          (while (not (eobp))
            (save-excursion
              (and (not (eolp))
                   (setq file (dired-get-filename t t)) ; nil on non-file
                   (progn (end-of-line)
                          (funcall #'fpush file))))
            (forward-line 1)))))
    (mapcar #'file-truename (nreverse flist))))

(defun helm-projectile-all-dired-buffers ()
  "Get all current Dired buffers."
  (mapcar (lambda (b)
            (with-current-buffer b (buffer-name)))
          (cl-remove-if-not
           (lambda (b)
             (with-current-buffer b
               (and (eq major-mode 'dired-mode)
                    (buffer-name))))
           (buffer-list))))

(defcustom helm-projectile-virtual-dired-remote-enable nil
  "When non-nil, enable the virtual Dired manager on remote hosts.
It is disabled by default because building a Dired buffer from a
project's files over TRAMP can be slow."
  :type 'boolean
  :group 'helm-projectile
  :package-version '(helm-projectile . "1.6.0"))

(defmacro helm-projectile--with-virtual-dired (&rest body)
  "Evaluate BODY unless the virtual Dired manager is disabled here.
When the project root is remote and
`helm-projectile-virtual-dired-remote-enable' is nil, show a message
pointing at that option instead of evaluating BODY."
  (declare (indent 0) (debug t))
  `(if (and (file-remote-p (projectile-project-root))
            (not helm-projectile-virtual-dired-remote-enable))
       (message "Virtual Dired manager is disabled in remote host. Enable with %s."
                (propertize "helm-projectile-virtual-dired-remote-enable"
                            'face 'font-lock-keyword-face))
     ,@body))

(defun helm-projectile-dired-files-new-action (candidate)
  "Create a Dired buffer from chosen files.
CANDIDATE is the selected file, but choose the marked files if available."
  (helm-projectile--with-virtual-dired
    (let ((files (cl-remove-if-not
                  (lambda (f)
                    (not (string= f "")))
                  (mapcar (lambda (file)
                            (replace-regexp-in-string (projectile-project-root) "" file))
                          (helm-marked-candidates :with-wildcard t))))
          (new-name (completing-read "Select or enter a new buffer name: "
                                     (helm-projectile-all-dired-buffers)))
          (helm--reading-passwd-or-string t)
          (default-directory (projectile-project-root)))
      ;; create a unique buffer that is unique to any directory in default-directory
      ;; or opened buffer; when Dired is passed with a non-existence directory name,
      ;; it only creates a buffer and insert everything. If a new name user supplied
      ;; exists as default-directory, Dired throws error when insert anything that
      ;; does not exist in current directory.
      (with-current-buffer (dired (cons (make-temp-name new-name)
                                        (if files
                                            files
                                          (list candidate))))
        (when (get-buffer new-name)
          (kill-buffer new-name))
        (rename-buffer new-name)))))

(defun helm-projectile-dired-files-add-action (candidate)
  "Add files to a Dired buffer.
CANDIDATE is the selected file.  Used when no file is explicitly marked."
  (helm-projectile--with-virtual-dired
    (if (eq (with-helm-current-buffer major-mode) 'dired-mode)
        (let* ((marked-files (helm-marked-candidates :with-wildcard t))
               (helm--reading-passwd-or-string t)
               (root (projectile-project-root)) ; store root for later use
               (dired-buffer-name (or (and (eq major-mode 'dired-mode) (buffer-name))
                                      (completing-read "Select a Dired buffer:"
                                                       (helm-projectile-all-dired-buffers))))
               (dired-files (with-current-buffer dired-buffer-name
                              (helm-projectile-files-in-current-dired-buffer)))
               (files (sort (mapcar (lambda (file)
                                      (replace-regexp-in-string (projectile-project-root) "" file))
                                    (cl-nunion (if marked-files
                                                   marked-files
                                                 (list candidate))
                                               dired-files
                                               :test #'string-equal))
                            #'string-lessp)))
          (kill-buffer dired-buffer-name)
          ;; Rebind default-directory because after killing a buffer, we
          ;; could be in any buffer and default-directory is set to that
          ;; random buffer
          ;;
          ;; Also use saved root directory, because after killing a buffer,
          ;; we could be outside of current project
          (let ((default-directory root))
            (with-current-buffer (dired (cons (make-temp-name dired-buffer-name)
                                              (if files
                                                  (mapcar (lambda (file)
                                                            (replace-regexp-in-string root "" file))
                                                          files)
                                                (list candidate))))
              (rename-buffer dired-buffer-name))))
      (user-error "You're not in a Dired buffer to add"))))

(defun helm-projectile-dired-files-delete-action (candidate)
  "Delete selected entries from a Dired buffer.
CANDIDATE is the selected file.  Used when no file is explicitly marked."
  (helm-projectile--with-virtual-dired
    (let* ((helm--reading-passwd-or-string t)
           (root (projectile-project-root))
           (dired-buffer-name (with-helm-current-buffer (buffer-name)))
           (dired-files (with-current-buffer dired-buffer-name
                          (helm-projectile-files-in-current-dired-buffer)))
           (files (sort (cl-set-exclusive-or (helm-marked-candidates :with-wildcard t)
                                             dired-files
                                             :test #'string-equal) #'string-lessp)))
      (kill-buffer dired-buffer-name)
      ;; similar reason to `helm-projectile-dired-files-add-action'
      (let ((default-directory root))
        (with-current-buffer (dired (cons (make-temp-name dired-buffer-name)
                                          (if files
                                              (mapcar (lambda (file)
                                                        (replace-regexp-in-string root "" file))
                                                      files)
                                            (list candidate))))
          (rename-buffer dired-buffer-name))))))

(defun helm-projectile-run-projectile-hooks-after-find-file (_orig-fun &rest _args)
  "Run `projectile-find-file-hook' if using projectile.
Installed as advice on `helm-find-file-or-marked' by `helm-projectile-mode'."
  (when (and projectile-mode (projectile-project-p))
    (run-hooks 'projectile-find-file-hook)))

(defvar helm-projectile-find-file-map
  (let ((map (copy-keymap helm-find-files-map)))
    (helm-projectile-define-key map
      (kbd "C-c f") #'helm-projectile-dired-files-new-action
      (kbd "C-c a") #'helm-projectile-dired-files-add-action
      (kbd "M-e") #'helm-projectile-switch-to-shell
      (kbd "M-.") #'helm-projectile-ff-etags-select-action
      (kbd "M-!") #'helm-projectile-find-files-eshell-command-on-file-action)
    (define-key map (kbd "<left>") #'helm-previous-source)
    (define-key map (kbd "<right>") #'helm-next-source)
    (dolist (cmd '(helm-find-files-up-one-level
                   helm-find-files-down-last-level))
      (substitute-key-definition cmd nil map))
    map)
  "Mapping for file commands in Helm Projectile.")

(defvar helm-projectile-file-actions
  (helm-projectile-hack-actions
   helm-find-files-actions
   ;; Delete these actions
   'helm-ff-browse-project
   'helm-insert-file-name-completion-at-point
   'helm-ff-find-sh-command
   'helm-ff-cache-add-file
   ;; Substitute these actions
   '(helm-ff-switch-to-shell . helm-projectile-switch-to-shell)
   '(helm-ff-etags-select     . helm-projectile-ff-etags-select-action)
   '(helm-find-files-eshell-command-on-file
     . helm-projectile-find-files-eshell-command-on-file-action)
   ;; Change action descriptions
   '(helm-find-file-as-root . "Find file as root `C-c r'")
   ;; New actions
   '(helm-projectile-dired-files-new-action
     . "Create Dired buffer from files `C-c f'")
   '(helm-projectile-dired-files-add-action
     . "Add files to Dired buffer `C-c a'"))
  "Action for files.")

(defun helm-projectile--move-selection-p (selection)
  "Return non-nil if should move Helm selector after SELECTION.

SELECTION should be moved unless it's one of:

- Non-string
- Existing file
- Non-remote file that matches `helm-tramp-file-name-regexp'"
  (not (or (not (stringp selection))
         (file-exists-p selection)
         (and (string-match helm-tramp-file-name-regexp selection)
              (not (file-remote-p selection nil t))))))

(defun helm-projectile--move-to-real ()
  "Move to first real candidate.

Similar to `helm-ff--move-to-first-real-candidate', but without
unnecessary complexity."
  (while (let* ((src (helm-get-current-source))
                (selection (and (not (helm-empty-source-p))
                                (helm-get-selection nil nil src))))
           (and (not (helm-end-of-source-p))
                (helm-projectile--move-selection-p selection)))
    (helm-next-line)))

(defun helm-projectile--remove-move-to-real ()
  "Hook function to remove `helm-projectile--move-to-real'.

Meant to be added to `helm-cleanup-hook', from which it removes
 itself at the end."
  (remove-hook 'helm-after-update-hook #'helm-projectile--move-to-real)
  (remove-hook 'helm-cleanup-hook #'helm-projectile--remove-move-to-real))

(defvar helm-source-projectile-files-list-before-init-hook
  (lambda ()
    (add-hook 'helm-after-update-hook #'helm-projectile--move-to-real)
    (add-hook 'helm-cleanup-hook #'helm-projectile--remove-move-to-real)))

(defun helm-projectile--call-with-dir-locals (fn)
  "Call FN with the current project's dir-local settings applied.
Return nil outside a project."
  (when (projectile-project-p)
    (with-temp-buffer
      (hack-dir-local-variables-non-file-buffer)
      (funcall fn))))

;; Helm matches the plain relative names, and only the candidates it shows
;; become (DISPLAY . REAL) pairs.
(defclass helm-source-projectile-file (helm-source-in-buffer)
  ((before-init-hook :initform 'helm-source-projectile-files-list-before-init-hook)
   (data :initform (lambda ()
                     (helm-projectile--call-with-dir-locals
                      #'projectile-current-project-files)))
   (filter-one-by-one :initform #'helm-projectile--display-real)
   (filtered-candidate-transformer
    ;; Runs on every input change, so keep it cheap: unlike the data function
    ;; it doesn't list project files, so it needs neither a temp buffer nor a
    ;; `hack-dir-local-variables-non-file-buffer' filesystem walk (which
    ;; would search for `.dir-locals.el' up the tree on each keystroke).
    :initform (lambda (files _source)
                (let* ((root (projectile-project-root))
                       (file-at-root (file-relative-name (expand-file-name helm-pattern root))))
                  (if (or (string-empty-p helm-pattern)
                          (assoc helm-pattern files))
                      files
                    (if (equal helm-pattern file-at-root)
                        (cl-acons (helm-ff-prefix-filename helm-pattern nil t)
                                  (expand-file-name helm-pattern)
                                  files)
                      (cl-pairlis (list (helm-ff-prefix-filename helm-pattern nil t)
                                        (helm-ff-prefix-filename file-at-root nil t))
                                  (list (expand-file-name helm-pattern)
                                        (expand-file-name helm-pattern root))
                                  files))))))
   (fuzzy-match :initform (symbol-value 'helm-projectile-fuzzy-match))
   (keymap :initform 'helm-projectile-find-file-map)
   (help-message :initform 'helm-ff-help-message)
   (mode-line :initform 'helm-read-file-name-mode-line-string)
   (action :initform 'helm-projectile-file-actions)
   (persistent-action :initform #'helm-projectile-file-persistent-action)
   (persistent-help :initform "Preview file")))

(defvar helm-source-projectile-files-list
  (helm-make-source "Projectile files" 'helm-source-projectile-file)
  "Helm source definition for Projectile files.")

(defclass helm-source-projectile-file-other-window (helm-source-projectile-file)
  ())

(cl-defmethod helm--setup-source :after ((source helm-source-projectile-file-other-window))
  "Make `helm-find-files-other-window' the first action in SOURCE."
  (setf (slot-value source 'action)
        (helm-projectile-hack-actions
         helm-projectile-file-actions
         '(helm-find-files-other-window . :make-first))))

(defvar helm-source-projectile-files-other-window-list
  (helm-make-source "Projectile files" 'helm-source-projectile-file-other-window)
  "Helm source definition for Projectile files.")

(defclass helm-source-projectile-file-other-frame (helm-source-projectile-file)
  ())

(cl-defmethod helm--setup-source :after ((source helm-source-projectile-file-other-frame))
  "Make `find-file-other-frame' the first action in SOURCE."
  (setf (slot-value source 'action)
        (helm-projectile-hack-actions
         helm-projectile-file-actions
         '(find-file-other-frame . :make-first))))

(defvar helm-source-projectile-files-other-frame-list
  (helm-make-source "Projectile files" 'helm-source-projectile-file-other-frame)
  "Helm source definition for Projectile files.")

(defclass helm-source-projectile-file-other-tab (helm-source-projectile-file)
  ())

(cl-defmethod helm--setup-source :after ((source helm-source-projectile-file-other-tab))
  "Make `helm-ff-find-file-other-tab' the first action in SOURCE."
  (setf (slot-value source 'action)
        (helm-projectile-hack-actions
         helm-projectile-file-actions
         '(helm-ff-find-file-other-tab . :make-first))))

(defvar helm-source-projectile-files-other-tab-list
  (helm-make-source "Projectile files" 'helm-source-projectile-file-other-tab)
  "Helm source definition for Projectile files.")

(defvar helm-source-projectile-files-in-all-projects-list
  (helm-build-in-buffer-source "Projectile files in all Projects"
    :data (lambda ()
            (with-helm-current-buffer
              (let ((projectile-require-project-root nil))
                (projectile-all-project-files))))
    :keymap helm-projectile-find-file-map
    :help-message 'helm-ff-help-message
    :mode-line helm-read-file-name-mode-line-string
    :action helm-projectile-file-actions
    :persistent-action #'helm-projectile-file-persistent-action
    :persistent-help "Preview file")
  "Helm source definition for all Projectile files in all projects.")

(defvar helm-projectile-dired-file-actions
  (helm-projectile-hack-actions
   helm-projectile-file-actions
   ;; New actions
   '(helm-projectile-dired-files-delete-action . "Remove entry(s) from Dired buffer `C-c d'")))

(defclass helm-source-projectile-dired-file (helm-source-in-buffer)
  ((data :initform (lambda ()
                     (if (and (file-remote-p (projectile-project-root))
                              (not helm-projectile-virtual-dired-remote-enable))
                         nil
                       (when (eq major-mode 'dired-mode)
                         (helm-projectile-files-in-current-dired-buffer)))))
   (filter-one-by-one :initform (lambda (file)
                                  (let ((helm-ff-transformer-show-only-basename t))
                                    (helm-ff-filter-candidate-one-by-one file))))
   (action-transformer :initform (lambda (actions candidate)
                                   (let ((actions  (helm-find-files-action-transformer actions candidate)))
                                     (if (file-directory-p candidate)
                                         (append
                                          actions
                                          '(("Silver searcher (ag) in directory `C-S-a'" . helm-projectile--switch-project-and-ag-action)
                                            ("Ripgrep (rg) in directory `C-S-r'" . helm-projectile--switch-project-and-rg-action)))
                                       actions))))
   (keymap :initform (let ((map (copy-keymap helm-projectile-find-file-map)))
                       (helm-projectile-define-key map
                         (kbd "C-c d") #'helm-projectile-dired-files-delete-action
                         (kbd "C-S-a") #'helm-projectile--switch-project-and-ag-action
                         (kbd "C-S-r") #'helm-projectile--switch-project-and-rg-action)
                       map))
    (help-message :initform 'helm-ff-help-message)
    (mode-line :initform 'helm-read-file-name-mode-line-string)
    (action :initform 'helm-projectile-dired-file-actions)))

(defvar helm-source-projectile-dired-files-list
  (helm-make-source "Projectile files in current Dired buffer"
    'helm-source-projectile-dired-file)
  "Helm source definition for Projectile delete files.")

(defclass helm-source-projectile-dired-file-other-window (helm-source-projectile-dired-file)
  ())

(cl-defmethod helm--setup-source :after ((source helm-source-projectile-dired-file-other-window))
  "Make `helm-find-files-other-window' the first action in SOURCE."
  (setf (slot-value source 'action)
        (helm-projectile-hack-actions
         helm-projectile-dired-file-actions
         '(helm-find-files-other-window . :make-first))))

(defvar helm-source-projectile-dired-files-other-window-list
  (helm-make-source "Projectile files in current Dired buffer"
    'helm-source-projectile-dired-file-other-window)
  "Helm source definition for Projectile delete files.")

(defclass helm-source-projectile-dired-file-other-frame (helm-source-projectile-dired-file)
  ())

(cl-defmethod helm--setup-source :after ((source helm-source-projectile-dired-file-other-frame))
  "Make `find-file-other-frame' the first action in SOURCE."
  (setf (slot-value source 'action)
        (helm-projectile-hack-actions
         helm-projectile-dired-file-actions
         '(find-file-other-frame . :make-first))))

(defvar helm-source-projectile-dired-files-other-frame-list
  (helm-make-source "Projectile files in current Dired buffer"
    'helm-source-projectile-dired-file-other-frame)
  "Helm source definition for Projectile delete files.")

(defclass helm-source-projectile-dired-file-other-tab (helm-source-projectile-dired-file)
  ())

(cl-defmethod helm--setup-source :after ((source helm-source-projectile-dired-file-other-tab))
  "Make `helm-ff-find-file-other-tab' the first action in SOURCE."
  (setf (slot-value source 'action)
        (helm-projectile-hack-actions
         helm-projectile-dired-file-actions
         '(helm-ff-find-file-other-tab . :make-first))))

(defvar helm-source-projectile-dired-files-other-tab-list
  (helm-make-source "Projectile files in current Dired buffer"
    'helm-source-projectile-dired-file-other-tab)
  "Helm source definition for Projectile delete files.")

(defun helm-projectile-dired-find-dir (dir)
  "Jump to a selected directory DIR from `helm-projectile'."
  (dired (expand-file-name dir (projectile-project-root)))
  (run-hooks 'projectile-find-dir-hook))

(defun helm-projectile-dired-find-dir-other-window (dir)
  "Jump to a selected directory DIR from `helm-projectile' (in other window)."
  (dired-other-window (expand-file-name dir (projectile-project-root)))
  (run-hooks 'projectile-find-dir-hook))

(defun helm-projectile-dired-find-dir-other-frame (dir)
  "Jump to a selected directory DIR from `helm-projectile' (in other frame)."
  (dired-other-frame (expand-file-name dir (projectile-project-root)))
  (run-hooks 'projectile-find-dir-hook))

(defun helm-projectile-dired-find-dir-other-tab (dir)
  "Jump to a selected directory DIR from `helm-projectile' (in other tab)."
  (dired-other-tab (expand-file-name dir (projectile-project-root)))
  (run-hooks 'projectile-find-dir-hook))

(defvar helm-source-projectile-directory-actions
  '(("Open Dired" . helm-projectile-dired-find-dir)
    ("Open Dired in other window `C-c o'" . helm-projectile-dired-find-dir-other-window)
    ("Open Dired in other frame `C-c C-o'" . helm-projectile-dired-find-dir-other-frame)
    ("Open Dired in other tab `C-c t'" . helm-projectile-dired-find-dir-other-tab)
    ("Switch to Eshell `M-e'" . helm-projectile-switch-to-shell)
    ("Grep in projects `C-s'" . helm-projectile-grep)
    ("Create Dired buffer from files `C-c f'" . helm-projectile-dired-files-new-action)
    ("Add files to Dired buffer `C-c a'" . helm-projectile-dired-files-add-action)
    ("Silver searcher (ag) in directory `C-S-a'" . helm-projectile--switch-project-and-ag-action)
    ("Ripgrep (rg) in directory `C-S-r'" . helm-projectile--switch-project-and-rg-action)))

(defclass helm-source-projectile-directory (helm-source-in-buffer)
  ((data :initform (lambda ()
                     (helm-projectile--call-with-dir-locals
                      (lambda ()
                        (if projectile-find-dir-includes-top-level
                            (cons "./" (projectile-current-project-dirs))
                          (projectile-current-project-dirs))))))
   (filter-one-by-one :initform #'helm-projectile--display-real)
   (fuzzy-match :initform (symbol-value 'helm-projectile-fuzzy-match))
   (action-transformer :initform #'helm-find-files-action-transformer)
   (keymap :initform (let ((map (make-sparse-keymap)))
                       (set-keymap-parent map helm-map)
                       (helm-projectile-define-key map
                         (kbd "<left>") #'helm-previous-source
                         (kbd "<right>") #'helm-next-source
                         (kbd "C-c o") #'helm-projectile-dired-find-dir-other-window
                         (kbd "C-c C-o") #'helm-projectile-dired-find-dir-other-frame
                         (kbd "C-c t") #'helm-projectile-dired-find-dir-other-tab
                         (kbd "M-e")   #'helm-projectile-switch-to-shell
                         (kbd "C-c f") #'helm-projectile-dired-files-new-action
                         (kbd "C-c a") #'helm-projectile-dired-files-add-action
                         (kbd "C-s")   #'helm-projectile-grep
                         (kbd "C-S-a") #'helm-projectile--switch-project-and-ag-action
                         (kbd "C-S-r") #'helm-projectile--switch-project-and-rg-action)
                       map))
   (help-message :initform 'helm-ff-help-message)
   (mode-line :initform 'helm-read-file-name-mode-line-string)
   (action :initform 'helm-source-projectile-directory-actions)))

(defvar helm-source-projectile-directories-list
  (helm-make-source "Projectile directories" 'helm-source-projectile-directory)
  "Helm source for listing project directories.")

(defclass helm-source-projectile-directory-other-window (helm-source-projectile-directory)
  ())

(cl-defmethod helm--setup-source :after ((source helm-source-projectile-directory-other-window))
  "Make `helm-projectile-dired-find-dir-other-window' the first action in SOURCE."
  (setf (slot-value source 'action)
        (helm-projectile-hack-actions
         helm-source-projectile-directory-actions
         '(helm-projectile-dired-find-dir-other-window . :make-first))))

(defvar helm-source-projectile-directories-other-window-list
  (helm-make-source "Projectile directories" 'helm-source-projectile-directory-other-window)
  "Helm source for listing project directories.")

(defclass helm-source-projectile-directory-other-frame (helm-source-projectile-directory)
  ())

(cl-defmethod helm--setup-source :after ((source helm-source-projectile-directory-other-frame))
  "Make `helm-projectile-dired-find-dir-other-frame' the first action in SOURCE."
  (setf (slot-value source 'action)
        (helm-projectile-hack-actions
         helm-source-projectile-directory-actions
         '(helm-projectile-dired-find-dir-other-frame . :make-first))))

(defvar helm-source-projectile-directories-other-frame-list
  (helm-make-source "Projectile directories" 'helm-source-projectile-directory-other-frame)
  "Helm source for listing project directories.")

(defclass helm-source-projectile-directory-other-tab (helm-source-projectile-directory)
  ())

(cl-defmethod helm--setup-source :after ((source helm-source-projectile-directory-other-tab))
  "Make `helm-projectile-dired-find-dir-other-tab' the first action in SOURCE."
  (setf (slot-value source 'action)
        (helm-projectile-hack-actions
         helm-source-projectile-directory-actions
         '(helm-projectile-dired-find-dir-other-tab . :make-first))))

(defvar helm-source-projectile-directories-other-tab-list
  (helm-make-source "Projectile directories" 'helm-source-projectile-directory-other-tab)
  "Helm source for listing project directories.")

(defvar helm-projectile-buffers-list-cache nil)

(defclass helm-source-projectile-buffer (helm-source-sync helm-type-buffer)
  ((init :initform (lambda ()
                     ;; Issue #51 Create the list before `helm-buffer' creation.
                     (setq helm-projectile-buffers-list-cache
                           (ignore-errors
                             (let* ((buffers (projectile-project-buffer-names))
                                    (current-buffer (buffer-name)))
                               (append (remove current-buffer buffers)
                                       (unless helm-projectile-remove-current-buffer
                                         ;; Allow current buffer to be shown,
                                         ;; but push it to the end.
                                         (list current-buffer))))))
                     (let ((result (cl-loop for b in helm-projectile-buffers-list-cache
                                            maximize (length b) into len-buf
                                            maximize (length (with-current-buffer b
                                                               (symbol-name major-mode)))
                                            into len-mode
                                            finally return (cons len-buf len-mode))))
                       (unless (default-value 'helm-buffer-max-length)
                         (helm-set-local-variable 'helm-buffer-max-length (car result)))
                       (unless (default-value 'helm-buffer-max-len-mode)
                         ;; If a new buffer is longer that this value
                         ;; this value will be updated
                         (helm-set-local-variable 'helm-buffer-max-len-mode (cdr result))))))
   (candidates :initform 'helm-projectile-buffers-list-cache)
   (matchplugin :initform nil)
   (match :initform #'helm-buffers-match-function)
   (persistent-action :initform #'helm-buffers-list-persistent-action)
   (keymap :initform 'helm-buffer-map)
   (volatile :initform t)
   (persistent-help
    :initform
    "Show this buffer / C-u \\[helm-execute-persistent-action]: Kill this buffer")))

(defvar helm-source-projectile-buffers-list
  (helm-make-source "Project buffers" 'helm-source-projectile-buffer))

(defclass helm-source-projectile-buffer-other-window (helm-source-projectile-buffer)
  ())

(cl-defmethod helm--setup-source :after ((source helm-source-projectile-buffer-other-window))
  "Make `helm-buffer-switch-buffers-other-window' first action in SOURCE."
  (setf (slot-value source 'action)
        (helm-projectile-hack-actions
         helm-type-buffer-actions
         '(helm-buffer-switch-buffers-other-window . :make-first))))

(defvar helm-source-projectile-buffers-other-window-list
  (helm-make-source "Project buffers" 'helm-source-projectile-buffer-other-window))

(defclass helm-source-projectile-buffer-other-frame (helm-source-projectile-buffer)
  ())

(cl-defmethod helm--setup-source :after ((source helm-source-projectile-buffer-other-frame))
  "Make `helm-buffer-switch-to-buffer-other-frame' first action in SOURCE."
  (setf
   (slot-value source 'action)
   (helm-projectile-hack-actions
    helm-type-buffer-actions
    '(helm-buffer-switch-to-buffer-other-frame . :make-first))))

(defvar helm-source-projectile-buffers-other-frame-list
  (helm-make-source "Project buffers" 'helm-source-projectile-buffer-other-frame))

(defvar helm-source-projectile-recentf-list
  (helm-build-sync-source "Projectile recent files"
    :candidates (lambda ()
                  (helm-projectile--call-with-dir-locals
                   (lambda ()
                     (helm-projectile--files-display-real (projectile-recentf-files)
                                                          (projectile-project-root)))))
    :fuzzy-match helm-projectile-fuzzy-match
    :keymap helm-projectile-find-file-map
    :help-message 'helm-ff-help-message
    :mode-line helm-read-file-name-mode-line-string
    :action helm-projectile-file-actions
    :persistent-action #'helm-projectile-file-persistent-action
    :persistent-help "Preview file")
  "Helm source definition for recent files in current project.")

(defcustom helm-projectile-git-grep-command
  "git --no-pager grep --no-color -n%c -e %p -- %f"
  "Command to execute when performing `helm-grep' inside a projectile git project.
See documentation of `helm-grep-default-command' for the format."
  :type 'string
  :group 'helm-projectile
  :package-version '(helm-projectile . "1.0.0"))

(defcustom helm-projectile-grep-command
  "grep -a -r %e -n%cH -e %p %f ."
  "Command to execute when performing `helm-grep' outside a projectile git project.
See documentation of `helm-grep-default-command' for the format."
  :type 'string
  :group 'helm-projectile
  :package-version '(helm-projectile . "1.0.0"))


(defcustom helm-projectile-sources-list
  '(helm-source-projectile-buffers-list
    helm-source-projectile-files-list
    helm-source-projectile-projects)
  "Default sources for `helm-projectile'."
  :type '(repeat symbol)
  :group 'helm-projectile
  :package-version '(helm-projectile . "0.14.0"))

(defmacro helm-projectile-command (command source prompt &optional not-require-root truncate-lines-var)
  "Template for generic `helm-projectile' commands.
COMMAND is a command name to be appended with \"helm-projectile\" prefix.
SOURCE is a Helm source that should be Projectile specific.
PROMPT is a string for displaying as a prompt.
NOT-REQUIRE-ROOT specifies the command doesn't need to be used in a
project root.
TRUNCATE-LINES-VAR is the symbol used dictate truncation of lines.
Defaults is `helm-projectile-truncate-lines'."
  (unless truncate-lines-var (setq truncate-lines-var 'helm-projectile-truncate-lines))
  ;; Derive the docstring from PROMPT so each command documents what it
  ;; actually does, rather than every command claiming to find files.
  `(defun ,(intern (concat "helm-projectile-" command)) (&optional arg)
     ,(format "%s (Helm-Projectile).\n\nWith a prefix ARG invalidate the cache first."
              (string-trim-right prompt "[: ]+"))
     (interactive "P")
     (if (projectile-project-p)
         (projectile-maybe-invalidate-cache arg)
       (unless ,not-require-root
         (user-error "You're not in a project")))
     (let ((helm-ff-transformer-show-only-basename nil)
           ;; The find-files actions the file sources reuse (`M-g a', `C-/',
           ;; copy, touch...) act on it, and only `helm-find-files' sets it.
           (helm-ff-default-directory (or (projectile-project-root) default-directory))
           ;; for consistency, we should just let Projectile take care of ignored files
           (helm-boring-file-regexp-list nil))
       (helm :sources ,source
             :buffer (concat "*helm projectile: " (projectile-project-name) "*")
             :truncate-lines ,truncate-lines-var
             :prompt (projectile-prepend-project-name ,prompt)))))

;; You can evaluate the following command to help inserting autoloads for the
;; `helm-projectile-command' macro. To use: move point to a form that calls
;; `helm-projectile-command' and type:
;;
;;   M-x helm-projectile-command-insert-autoload
;;
;; (defun helm-projectile-command-insert-autoload ()
;;   "Insert autoload for a helm-projectile-command at point."
;;   (interactive)
;;   (save-excursion
;;     (end-of-defun)
;;     (beginning-of-defun)
;;     (when-let* ((beg (point))
;;                 (form (funcall load-read-function (current-buffer)))
;;                 ((eq (car form) 'helm-projectile-command))
;;                 (command (concat "helm-projectile-" (cadr form)))
;;                 (file (file-name-sans-extension
;;                        (file-name-nondirectory
;;                         (buffer-file-name)))))
;;       (goto-char beg)
;;       (insert ";;;###autoload(autoload '" command " \"" file "\" nil t)\n"))))

;;;###autoload(autoload 'helm-projectile-switch-project "helm-projectile" nil t)
(helm-projectile-command "switch-project"
                         'helm-source-projectile-projects
                         "Switch to project: " t)

;;;###autoload(autoload 'helm-projectile-switch-project-other-window "helm-projectile" nil t)
(helm-projectile-command "switch-project-other-window"
                         (helm-make-source
                             "Projectile projects"
                             'helm-projectile-projects-other-window-source)
                         "Switch to project: " t)

;;;###autoload(autoload 'helm-projectile-switch-project-other-frame "helm-projectile" nil t)
(helm-projectile-command "switch-project-other-frame"
                         (helm-make-source
                             "Projectile projects"
                             'helm-projectile-projects-other-frame-source)
                         "Switch to project: " t)

;;;###autoload(autoload 'helm-projectile-switch-project-other-tab "helm-projectile" nil t)
(helm-projectile-command "switch-project-other-tab"
                         (helm-make-source
                             "Projectile projects"
                             'helm-projectile-projects-other-tab-source)
                         "Switch to project: " t)

(defcustom helm-projectile-find-file-strategy 'sync
  "How `helm-projectile-find-file' lists a project's files.

`sync' (the default) builds the whole file index up front, then hands it
to Helm.  It is battle-tested and pulls in the extra sources, like the
files of the current Dired buffer.

`streaming' streams candidates as Projectile's own indexing command
prints them, so the picker appears instantly on large or remote projects
instead of blocking until indexing finishes.  It lists exactly what the
indexing command prints, so - like `helm-projectile-find-file-streaming'
\(which see) - on Git projects it doesn't fold in submodule files or drop
deleted-but-unstaged ones.

This governs `helm-projectile-find-file' and its other-window,
other-frame and other-tab variants.  The dwim commands and
`helm-projectile-find-file-in-known-projects' always build the full file
list, because they need it (to match the file at point, or to span every
known project)."
  :type '(choice (const :tag "Build the full index first" sync)
                 (const :tag "Stream candidates as they are indexed" streaming))
  :group 'helm-projectile
  :package-version '(helm-projectile . "1.6.0"))

(defmacro helm-projectile--file-sources (streaming &rest sync)
  "Choose file sources per `helm-projectile-find-file-strategy'.
Return the STREAMING source when the strategy is `streaming', otherwise
the list of SYNC sources.  Expanded inside a `helm-projectile-command'
body, so the choice is made on each call and toggling the option takes
effect immediately."
  `(if (eq helm-projectile-find-file-strategy 'streaming)
       ,streaming
     (list ,@sync)))

;;;###autoload(autoload 'helm-projectile-find-file "helm-projectile" nil t)
(helm-projectile-command "find-file"
                         (helm-projectile--file-sources
                          'helm-source-projectile-files-streaming
                          'helm-source-projectile-dired-files-list
                          'helm-source-projectile-files-list)
                         "Find file: ")
;;;###autoload(autoload 'helm-projectile-find-file-other-window "helm-projectile" nil t)
(helm-projectile-command "find-file-other-window"
                         (helm-projectile--file-sources
                          'helm-source-projectile-files-streaming-other-window
                          'helm-source-projectile-dired-files-other-window-list
                          'helm-source-projectile-files-other-window-list)
                         "Find file (other window): ")

;;;###autoload(autoload 'helm-projectile-find-file-other-frame "helm-projectile" nil t)
(helm-projectile-command "find-file-other-frame"
                         (helm-projectile--file-sources
                          'helm-source-projectile-files-streaming-other-frame
                          'helm-source-projectile-dired-files-other-frame-list
                          'helm-source-projectile-files-other-frame-list)
                         "Find file (other frame): ")

;;;###autoload(autoload 'helm-projectile-find-file-other-tab "helm-projectile" nil t)
(helm-projectile-command "find-file-other-tab"
                         (helm-projectile--file-sources
                          'helm-source-projectile-files-streaming-other-tab
                          'helm-source-projectile-dired-files-other-tab-list
                          'helm-source-projectile-files-other-tab-list)
                         "Find file (other tab): ")

;;;###autoload(autoload 'helm-projectile-find-file-in-known-projects "helm-projectile" nil t)
(helm-projectile-command "find-file-in-known-projects" 'helm-source-projectile-files-in-all-projects-list "Find file in projects: " t)

;;;###autoload(autoload 'helm-projectile-find-dir "helm-projectile" nil t)
(helm-projectile-command "find-dir"
                         '(helm-source-projectile-dired-files-list
                           helm-source-projectile-directories-list)
                         "Find dir: ")

;;;###autoload(autoload 'helm-projectile-find-dir-other-window "helm-projectile" nil t)
(helm-projectile-command "find-dir-other-window"
                         '(helm-source-projectile-dired-files-other-window-list
                           helm-source-projectile-directories-other-window-list)
                         "Find dir (other window): ")

;;;###autoload(autoload 'helm-projectile-find-dir-other-frame "helm-projectile" nil t)
(helm-projectile-command "find-dir-other-frame"
                         '(helm-source-projectile-dired-files-other-frame-list
                           helm-source-projectile-directories-other-frame-list)
                         "Find dir (other frame): ")

;;;###autoload(autoload 'helm-projectile-find-dir-other-tab "helm-projectile" nil t)
(helm-projectile-command "find-dir-other-tab"
                         '(helm-source-projectile-dired-files-other-tab-list
                           helm-source-projectile-directories-other-tab-list)
                         "Find dir (other tab): ")

;;;###autoload(autoload 'helm-projectile-recentf "helm-projectile" nil t)
(helm-projectile-command "recentf" 'helm-source-projectile-recentf-list "Recently visited file: ")

;;;###autoload(autoload 'helm-projectile-switch-to-buffer "helm-projectile" nil t)
(helm-projectile-command "switch-to-buffer"
                         'helm-source-projectile-buffers-list
                         "Switch to buffer: " nil helm-buffers-truncate-lines)

;;;###autoload(autoload 'helm-projectile-switch-to-buffer-other-window "helm-projectile" nil t)
(helm-projectile-command "switch-to-buffer-other-window"
                         'helm-source-projectile-buffers-other-window-list
                         "Switch to buffer (other window): " nil helm-buffers-truncate-lines)

;;;###autoload(autoload 'helm-projectile-switch-to-buffer-other-frame "helm-projectile" nil t)
(helm-projectile-command "switch-to-buffer-other-frame"
                         'helm-source-projectile-buffers-other-frame-list
                         "Switch to buffer (other frame): " nil helm-buffers-truncate-lines)

(defun helm-projectile--file-display-real (file root)
  "Return the (DISPLAY . REAL) pair for FILE, a name relative to ROOT.
DISPLAY is FILE with the faces `helm-find-files' gives it, REAL its
absolute name.  A directory is a name ending in a slash."
  (let ((real (expand-file-name file root)))
    (if (file-remote-p root)
        ;; As `helm-find-files' does remotely: the faces would cost a
        ;; remote call or two for each file.
        (cons (propertize file 'face (if (directory-name-p file)
                                         'helm-ff-directory
                                       'helm-ff-file))
              real)
      ;; `helm-ff-filter-candidate-one-by-one' (as `helm-find-files' uses it)
      ;; returns only the last component of a name with a directory in it,
      ;; so the directory part is put back in front of it here.
      (let* ((default-directory root)
             (display (car (helm-ff-filter-candidate-one-by-one file nil t)))
             (directory (file-name-directory file)))
        (cons (if directory
                  (concat (if-let* ((face (get-text-property 0 'face display)))
                              (propertize directory 'face face)
                            directory)
                          (unless (directory-name-p file) display))
                display)
              real)))))

(defun helm-projectile--files-display-real (files root)
  "Create (DISPLAY . REAL) pairs with FILES and ROOT.

  DISPLAY is the short file name.  REAL is the full path."
  (mapcar (lambda (file) (helm-projectile--file-display-real file root)) files))

(defun helm-projectile--session-root ()
  "Return the root of the project the Helm session started in.
That is the project of the session's buffer, which keeps the directory
the session started in, also when `helm-resume' brings it back from
another project's buffer."
  (with-current-buffer (or (get-buffer helm-buffer) (current-buffer))
    (projectile-project-root)))

(defun helm-projectile--display-real (file)
  "Return the (DISPLAY . REAL) pair for FILE, relative to the project root.
The project file sources decorate each candidate Helm shows with it."
  (helm-projectile--file-display-real file (helm-projectile--session-root)))

;; Not an async source: Helm doesn't match what an async source's process
;; prints, and restarts the process on every keystroke.

(defvar helm-projectile--stream-update-delay 0.2
  "Seconds between redisplays of the streaming source while files arrive.
At least 0.2, and three times what the last redisplay took, so that
matching a big buffer doesn't take most of Emacs's time.")

(defvar helm-projectile--stream-process nil
  "The process listing files for the current streaming session.")

(defvar helm-projectile--stream-timer nil
  "The timer that redisplays the streaming session, while one is pending.")

(defun helm-projectile--stream-command (root)
  "Return (COMMAND . FILTER-P) for listing ROOT's files, NUL-separated.
COMMAND is Projectile's indexing command, with the ignore rules folded in
when the tool can take them (see `projectile-project-files-producer');
FILTER-P is non-nil when they have to be applied to its output instead.
Signals a `user-error' when external-command indexing is unavailable."
  (let* ((producer (projectile-project-files-producer root))
         (command (plist-get producer :command)))
    (unless (and (stringp command) (not (string-empty-p command)))
      (user-error "External-command indexing is unavailable for this project"))
    (cons command
          (and (or projectile-alien-honors-ignores
                   (not (eq projectile-indexing-method 'alien)))
               (equal command (projectile-get-ext-command
                               (plist-get producer :vcs) root))))))

(defun helm-projectile--stream-filter (root filter-p)
  "Return a function dropping the names Projectile would not list for ROOT.
It takes and returns a list of root-relative names, and drops those
outside the dirconfig's kept directories, those the ignore rules exclude
when FILTER-P is non-nil (see `helm-projectile--stream-command'), and
under native indexing those `projectile-globally-ignored-file-regexps'
matches.  Return nil when nothing needs dropping.  Call it, and the
function, with the project's dir-local settings in effect."
  (let ((kept (let ((dirs (projectile-get-project-directories root)))
                (unless (equal dirs (list root))
                  (mapcar (lambda (dir)
                            (file-name-as-directory (file-relative-name dir root)))
                          dirs))))
        (regexps (and (eq projectile-indexing-method 'native)
                      ;; Renamed in Projectile 3.4.0.
                      (symbol-value
                       (if (boundp 'projectile-globally-ignored-file-regexps)
                           'projectile-globally-ignored-file-regexps
                         'projectile-global-ignore-file-patterns)))))
    (when (or filter-p kept regexps)
      (lambda (files)
        (when kept
          (setq files (seq-filter (lambda (file)
                                    (seq-some (lambda (dir) (string-prefix-p dir file))
                                              kept))
                                  files)))
        (when filter-p
          (setq files (projectile-remove-ignored files)))
        (when regexps
          (let ((case-fold-search nil))
            (setq files (seq-remove (lambda (file)
                                      (let ((path (expand-file-name file root)))
                                        (seq-some (lambda (re) (string-match-p re path))
                                                  regexps)))
                                    files))))
        files))))

(defun helm-projectile--stream-insert (buffer pending output filter)
  "Append the complete file names in PENDING plus OUTPUT to BUFFER.
Names are NUL-terminated; the trailing incomplete one is returned, to be
passed back as PENDING with the next OUTPUT.  A leading \"./\" is
dropped, and the names are passed through FILTER, when non-nil, in
BUFFER (see `helm-projectile--stream-filter')."
  (let* ((records (split-string (concat pending output) "\0"))
         (files (mapcar (lambda (f) (string-remove-prefix "./" f))
                        (delete "" (butlast records)))))
    (when (buffer-live-p buffer)
      (with-current-buffer buffer
        (when filter
          (setq files (funcall filter files)))
        (save-excursion
          (goto-char (point-max))
          (dolist (file files)
            (insert file "\n")))))
    (car (last records))))

(defun helm-projectile--stream-update ()
  "Redisplay the streaming session with the files listed so far.
The selection stays on the candidate it was on."
  (setq helm-projectile--stream-timer nil)
  (when helm-alive-p
    (let ((start (float-time)))
      (with-helm-window
        (let ((selection (helm-get-selection nil t)))
          (helm-update (and (stringp selection)
                            (concat "^" (regexp-quote selection) "$")))))
      (setq helm-projectile--stream-update-delay
            (max 0.2 (* 3 (- (float-time) start)))))))

(defun helm-projectile--stream-schedule-update ()
  "Redisplay the streaming session soon, unless that is already scheduled."
  (unless helm-projectile--stream-timer
    (setq helm-projectile--stream-timer
          (run-with-timer helm-projectile--stream-update-delay nil
                          #'helm-projectile--stream-update))))

(defun helm-projectile--stream-cleanup ()
  "Stop the listing process and the pending redisplay of a streaming session."
  ;; Forget the process before killing it: its sentinel runs right away and
  ;; must see it is no longer the session's.
  (let ((process helm-projectile--stream-process))
    (setq helm-projectile--stream-process nil)
    (when (process-live-p process)
      (delete-process process)))
  (when (timerp helm-projectile--stream-timer)
    (cancel-timer helm-projectile--stream-timer))
  (setq helm-projectile--stream-timer nil))

(defun helm-projectile--stream-init (&optional root)
  "Start listing the project's files into the source's candidate buffer.
ROOT defaults to the current project's root."
  (helm-projectile--stream-cleanup)
  (setq helm-projectile--stream-update-delay 0.2)
  (let* ((root (or root (projectile-project-root)))
         (buffer (helm-init-candidates-in-buffer 'global nil))
         (default-directory root)
         (shell (if (or (file-remote-p root)
                        (not (memq system-type '(windows-nt ms-dos))))
                    "/bin/sh"
                  (executable-find "sh"))))
    (unless shell
      (user-error "Streaming needs a POSIX shell"))
    ;; The command and the ignore rules are read with the project's
    ;; dir-local settings, in the candidate buffer (a new one each session).
    (with-current-buffer buffer
      (setq default-directory root)
      (hack-dir-local-variables-non-file-buffer))
    (pcase-let* ((`(,command . ,filter-p)
                  (with-current-buffer buffer (helm-projectile--stream-command root)))
                 (filter (with-current-buffer buffer
                           (helm-projectile--stream-filter root filter-p)))
                 (pending ""))
      (setq helm-projectile--stream-process
            (make-process
             :name "helm-projectile-files"
             ;; Under a POSIX shell, as Projectile's async indexer runs it,
             ;; with stderr kept out of the listing.
             :command (list shell "-c" (concat "{ " command "; } 2>/dev/null"))
             :file-handler t
             :noquery t
             :connection-type 'pipe
             :filter (lambda (process output)
                       (when (eq process helm-projectile--stream-process)
                         (setq pending (helm-projectile--stream-insert
                                        buffer pending output filter))
                         (helm-projectile--stream-schedule-update)))
             :sentinel (lambda (process _event)
                         (unless (process-live-p process)
                           ;; Flush the last name, which some tools don't
                           ;; end with a NUL.
                           (funcall (process-filter process) process "\0")
                           (when (and (eq process helm-projectile--stream-process)
                                      (eq (process-status process) 'exit)
                                      (/= (process-exit-status process) 0))
                             (message "Listing the project's files failed (exit status %d)"
                                      (process-exit-status process)))))))
      ;; A remote handler without `make-process' support returns nil.
      (unless helm-projectile--stream-process
        (user-error "Cannot run the listing command for %s" root)))))

(defun helm-projectile--stream-resume ()
  "List the files again when `helm-resume' brings a streaming session back.
Its listing stopped when the session ended, maybe before it finished."
  (helm-projectile--stream-init (helm-projectile--session-root)))

(defclass helm-source-projectile-file-streaming (helm-source-projectile-file)
  ((data :initform nil)
   (init :initform #'helm-projectile--stream-init)
   (resume :initform #'helm-projectile--stream-resume)
   (cleanup :initform #'helm-projectile--stream-cleanup))
  "The in-buffer file source, filled as Projectile's indexing command runs.")

(defun helm-projectile--make-streaming-source (action)
  "Build a Helm source that streams the project's files.
ACTION is the Helm action list attached to the source (which see
`helm-projectile-file-actions')."
  (helm-make-source "Projectile files (streaming)" 'helm-source-projectile-file-streaming
    :action action))

(defvar helm-source-projectile-files-streaming
  (helm-projectile--make-streaming-source helm-projectile-file-actions)
  "Helm source that streams the project's files.
Candidates are produced by Projectile's own indexing command and appear as
they are listed, instead of blocking until the whole project is indexed.

Note: for Git projects this lists exactly what the indexing command prints,
which (unlike `helm-projectile-find-file') does not fold in submodule files
or drop deleted-but-unstaged files.")

(defvar helm-source-projectile-files-streaming-other-window
  (helm-projectile--make-streaming-source
   (helm-projectile-hack-actions
    helm-projectile-file-actions
    '(helm-find-files-other-window . :make-first)))
  "Like `helm-source-projectile-files-streaming', but opening in another window.")

(defvar helm-source-projectile-files-streaming-other-frame
  (helm-projectile--make-streaming-source
   (helm-projectile-hack-actions
    helm-projectile-file-actions
    '(find-file-other-frame . :make-first)))
  "Like `helm-source-projectile-files-streaming', but opening in another frame.")

(defvar helm-source-projectile-files-streaming-other-tab
  (helm-projectile--make-streaming-source
   (helm-projectile-hack-actions
    helm-projectile-file-actions
    '(helm-ff-find-file-other-tab . :make-first)))
  "Like `helm-source-projectile-files-streaming', but opening in another tab.")

;;;###autoload(autoload 'helm-projectile-find-file-streaming "helm-projectile" nil t)
(helm-projectile-command "find-file-streaming"
                         'helm-source-projectile-files-streaming
                         "Find file (streaming): ")

(defun helm-projectile--find-file-dwim-1 (one-candidate-action actions prompt)
  "Find file at point based on context.
Execute ONE-CANDIDATE-ACTION when there is a single file returned by
`projectile-select-files' (which see).  Otherwise display a Helm with
ACTIONS and PROMPT with other selected files."
  (let* ((project-root (projectile-project-root))
         (helm-ff-default-directory project-root)
         (project-files (projectile-current-project-files))
         (files (projectile-select-files project-files)))
    (if (= (length files) 1)
        (funcall one-candidate-action (expand-file-name (car files) (projectile-project-root)))
      (helm :sources (helm-build-in-buffer-source "Projectile files"
                       :data (lambda () (if (> (length files) 1) files project-files))
                       :filter-one-by-one #'helm-projectile--display-real
                       :fuzzy-match helm-projectile-fuzzy-match
                       :action-transformer #'helm-find-files-action-transformer
                       :keymap helm-projectile-find-file-map
                       :help-message helm-ff-help-message
                       :mode-line helm-read-file-name-mode-line-string
                       :action actions
                       :persistent-action #'helm-projectile-file-persistent-action
                       :persistent-help "Preview file")
            :buffer "*helm projectile*"
            :truncate-lines helm-projectile-truncate-lines
            :prompt (projectile-prepend-project-name prompt)))))

;;;###autoload
(defun helm-projectile-find-file-dwim ()
  "Find file at point based on context."
  (interactive)
  (helm-projectile--find-file-dwim-1
   #'find-file helm-projectile-file-actions "Find file: "))

;;;###autoload
(defun helm-projectile-find-file-dwim-other-window ()
  "Find file at point based on context."
  (interactive)
  (helm-projectile--find-file-dwim-1
   #'find-file-other-window
   (helm-projectile-hack-actions
    helm-projectile-file-actions
    '(helm-find-files-other-window . :make-first))
   "Find file (other window): "))

;;;###autoload
(defun helm-projectile-find-file-dwim-other-frame ()
  "Find file at point based on context."
  (interactive)
  (helm-projectile--find-file-dwim-1
   #'find-file-other-frame
   (helm-projectile-hack-actions
    helm-projectile-file-actions
    '(find-file-other-frame . :make-first))
   "Find file (other frame): "))

(defun helm-projectile--find-other-file-1 (one-candidate-action actions prompt flex-matching)
  "Switch between files with the same name but different extensions using Helm.
Execute ONE-CANDIDATE-ACTION when there is a single file returned by
`projectile-get-other-files' (which see).  Otherwise display a Helm with
ACTIONS and PROMPT with other selected files.

With FLEX-MATCHING, match any file that contains the base name of
current file.  Other file extensions can be customized with the
variable `projectile-other-file-alist'."
  (interactive "P")
  (let* ((project-root (projectile-project-root))
         (other-files (projectile-get-other-files (buffer-file-name)
                                                  flex-matching)))
    (if other-files
        (if (= (length other-files) 1)
            (funcall one-candidate-action (expand-file-name (car other-files) project-root))
          (progn
            (let* ((helm-ff-transformer-show-only-basename nil)
                   (helm-ff-default-directory project-root))
              (helm :sources (helm-build-sync-source "Projectile other files"
                               :candidates (helm-projectile--files-display-real other-files project-root)
                               :keymap helm-projectile-find-file-map
                               :help-message helm-ff-help-message
                               :mode-line helm-read-file-name-mode-line-string
                               :action actions
                               :persistent-action #'helm-projectile-file-persistent-action
                               :persistent-help "Preview file")
                    :buffer "*helm projectile*"
                    :truncate-lines helm-projectile-truncate-lines
                    :prompt (projectile-prepend-project-name prompt)))))
      (user-error "No other file found"))))

;;;###autoload
(defun helm-projectile-find-other-file (&optional flex-matching)
  "Switch between files with the same name but different extensions using Helm.
With FLEX-MATCHING, match any file that contains the base name of
current file.  Other file extensions can be customized with the
variable `projectile-other-file-alist'."
  (interactive "P")
  (helm-projectile--find-other-file-1
   #'find-file
   helm-projectile-file-actions
   "Find other file: "
   flex-matching))

;;;###autoload
(defun helm-projectile-find-other-file-other-window (&optional flex-matching)
  "Switch between files with the same name but different extensions using Helm.
With FLEX-MATCHING, match any file that contains the base name of
current file.  Other file extensions can be customized with the
variable `projectile-other-file-alist'."
  (interactive "P")
  (helm-projectile--find-other-file-1
   #'find-file-other-window
   (helm-projectile-hack-actions
    helm-projectile-file-actions
    '(helm-find-files-other-window . :make-first))
   "Find other file (other window): "
   flex-matching))

;;;###autoload
(defun helm-projectile-find-other-file-other-frame (&optional flex-matching)
  "Switch between files with the same name but different extensions using Helm.
With FLEX-MATCHING, match any file that contains the base name of
current file.  Other file extensions can be customized with the
variable `projectile-other-file-alist'."
  (interactive "P")
  (helm-projectile--find-other-file-1
   #'find-file-other-frame
   (helm-projectile-hack-actions
    helm-projectile-file-actions
    '(find-file-other-frame . :make-first))
   "Find other file (other frame): "
   flex-matching))

(defcustom helm-projectile-ignore-strategy 'projectile
  "Allow projectile to compute ignored files and directories.

When set to `projectile', the package will compute ignores and
explicitly add additionally command line arguments to the search
tool.  Note that this might override search tool specific
behaviors (for instance ag would not use VCS ignore files).

When set to `search-tool', the above does not happen."
  :group 'helm-projectile
  :type '(choice (const :tag "Allow projectile to compute ignores" projectile)
                 (const :tag "Let the search tool compute ignores" search-tool))
  :package-version '(helm-projectile . "1.1.0"))

(defun helm-projectile--projectile-ignore-strategy ()
  "True if the ignore strategy is `projectile'."
  (eq 'projectile helm-projectile-ignore-strategy))

(defun helm-projectile--ignore-glob (pattern)
  "Turn the gitignore-style PATTERN into a plain glob.
Projectile anchors a rule to the project root with a leading `/' and
floats one explicitly with a leading `**/'.  The search tools take plain
globs with no notion of anchoring, so those markers - and the trailing
`/' of a directory-only rule - come off."
  (string-remove-prefix
   "/" (string-remove-prefix "**/" (string-remove-suffix "/" pattern))))

(defun helm-projectile--ignore-globs (directories)
  "Return the project's ignore rules as plain globs.
With DIRECTORIES non-nil return the directory-only rules, otherwise all
the others.  The rules come from `projectile-filtering-patterns', the
same list Projectile's own indexing and search commands work from."
  (cl-remove-if
   #'string-empty-p
   (mapcar #'helm-projectile--ignore-glob
           ;; A trailing slash is how Projectile spells a directory-only rule.
           (cl-remove-if (lambda (pattern)
                           (xor directories (string-suffix-p "/" pattern)))
                         (car (projectile-filtering-patterns))))))

(defun helm-projectile--ignored-files ()
  "Compute ignored files."
  ;; `grep' provides `grep-find-ignored-files'; load it on demand rather than
  ;; at startup, since it is only needed when a search computes ignores.
  (require 'grep)
  (cl-union (helm-projectile--ignore-globs nil) grep-find-ignored-files
            :test #'equal))

(defun helm-projectile--ignored-directories ()
  "Compute ignored directories."
  (require 'grep)
  (cl-union (mapcar #'file-name-as-directory (helm-projectile--ignore-globs t))
            (mapcar #'file-name-as-directory grep-find-ignored-directories)
            :test #'equal))

(defcustom helm-projectile-grep-or-ack-actions
  '("Find file" helm-grep-action
    "Find file other frame" helm-grep-other-frame
    "Save results in grep buffer" helm-grep-save-results
    "Find file other window" helm-grep-other-window)
  "Available actions for `helm-projectile-grep-or-ack'.
The contents of this list are passed as the arguments to `helm-make-actions'."
  :type '(repeat sexp)
  :group 'helm-projectile
  :package-version '(helm-projectile . "1.0.0"))

(defcustom helm-projectile-set-input-automatically t
  "If non-nil, attempt to set search input automatically.
Automatic input selection uses the region (if there is an active
region), otherwise it uses the current symbol at point (if there is
one).  Applies to `helm-projectile-grep', `helm-projectile-ack', and
`helm-projectile-ag'."
  :group 'helm-projectile
  :type 'boolean
  :package-version '(helm-projectile . "1.0.0"))

(defun helm-projectile-grep-or-ack (&optional dir use-ack-p ack-ignored-pattern ack-executable include)
  "Perform helm-grep at project root.
DIR directory where to search.  USE-ACK-P indicates whether to use ack
or not.  ACK-IGNORED-PATTERN is a file regex to exclude from searching.
ACK-EXECUTABLE is the actual ack binary name.  It is usually \"ack\" or
\"ack-grep\".  If it is nil, or ack/ack-grep not found then use default
grep command.  INCLUDE is a string with patterns (for \"grep\") or
types (for \"ack\") to include in search."
  (let* ((default-directory (or dir (projectile-project-root)))
         (helm-ff-default-directory default-directory)
         (helm-grep-in-recurse t)
         (helm-grep-ignored-files (if (helm-projectile--projectile-ignore-strategy)
                                      (helm-projectile--ignored-files)
                                    helm-grep-ignored-files))
         (helm-grep-ignored-directories (if (helm-projectile--projectile-ignore-strategy)
                                            (mapcar #'directory-file-name
                                                    (helm-projectile--ignored-directories))
                                          helm-grep-ignored-directories))
         (helm-grep-default-command
          (if use-ack-p
              (concat ack-executable " -H --no-group --no-color "
                      (when include "%e ")
                      (when ack-ignored-pattern (concat ack-ignored-pattern " "))
                      "%p %f")
            (if (and projectile-use-git-grep (eq (projectile-project-vcs) 'git))
                helm-projectile-git-grep-command
              (if include
                  (replace-regexp-in-string (rx (one-or-more whitespace)
                                                "."
                                                (zero-or-more whitespace)
                                                string-end)
                                            ""
                                            helm-projectile-grep-command)
                helm-projectile-grep-command))))
         (helm-grep-default-recurse-command helm-grep-default-command)
         (helm-grep-include-files include)
         (helm-source-grep
          (helm-build-async-source
              (capitalize (helm-grep-command t))
            :header-name (lambda (_name)
                           (let ((name (if use-ack-p
                                           "Helm Projectile Ack"
                                         "Helm Projectile Grep")))
                             (concat name " " "(C-c ? Help)")))
            :candidates-process #'helm-grep-collect-candidates
            :filter-one-by-one #'helm-grep-filter-one-by-one
            :candidate-number-limit 9999
            :nohighlight t
            ;; We need to specify keymap here and as :keymap arg [1]
            ;; to make it available in further resuming.
            :keymap helm-grep-map
            :history 'helm-grep-history
            :action (apply #'helm-make-actions helm-projectile-grep-or-ack-actions)
            :persistent-action #'helm-grep-persistent-action
            :persistent-help "Jump to line (`C-u' Record in mark ring)"
            :requires-pattern 2)))
    ;; Keep the settings in the session's buffer, as `helm-do-grep-1' does,
    ;; or `helm-resume' would search with Helm's defaults.
    (helm-set-local-variable
     'helm-grep-default-command helm-grep-default-command
     'helm-grep-default-recurse-command helm-grep-default-recurse-command
     'helm-grep-in-recurse helm-grep-in-recurse
     'helm-grep-include-files helm-grep-include-files
     'helm-grep-ignored-files helm-grep-ignored-files
     'helm-grep-ignored-directories helm-grep-ignored-directories
     ;; Where grep runs: Helm falls back to its global value, which
     ;; `helm-locate' leaves set to wherever it last ran.
     'helm-ff-default-directory helm-ff-default-directory)
    (helm
     :sources 'helm-source-grep
     :input (when helm-projectile-set-input-automatically
              (if (region-active-p)
                  (buffer-substring-no-properties (region-beginning) (region-end))
                (thing-at-point 'symbol)))
     :buffer (format "*helm %s*" (if use-ack-p
                                     "ack"
                                   "grep"))
     :default-directory default-directory
     :keymap helm-grep-map
     :history 'helm-grep-history
     :truncate-lines helm-grep-truncate-lines)))

;;;###autoload
(defun helm-projectile-on ()
  "Turn on `helm-projectile-mode'.
This function is obsolete; use `helm-projectile-mode' instead."
  (declare (obsolete helm-projectile-mode "1.7.0"))
  (interactive)
  (helm-projectile-mode 1))

;;;###autoload
(defun helm-projectile-off ()
  "Turn off `helm-projectile-mode'.
This function is obsolete; use `helm-projectile-mode' instead."
  (declare (obsolete helm-projectile-mode "1.7.0"))
  (interactive)
  (helm-projectile-mode -1))

(defun helm-projectile--run-grep-or-ack (&rest args)
  "Call `helm-projectile-grep-or-ack' with ARGS.
When invoked from an action of a live Helm session, defer the search
until that session has exited (via `helm-run-after-exit'), because a new
Helm session must not start while the current one is tearing down.
Otherwise run it right away.  This replaces an old `run-with-timer' that
guessed a fixed 10ms delay for the same purpose."
  (if helm-alive-p
      (apply #'helm-run-after-exit #'helm-projectile-grep-or-ack args)
    (apply #'helm-projectile-grep-or-ack args)))

;;;###autoload
(defun helm-projectile-grep (&optional dir files)
  "Helm version of `projectile-grep'.
DIR is the project root, if not set then current project root is used.
FILES is a list of file patterns to search in.  When called with a
prefix argument then ask for FILES."
  (interactive)
  (let* ((project-root (or dir (projectile-project-root) (user-error "You're not in a project")))
         (include (if (equal current-prefix-arg '(4))
                      (read-string (projectile-prepend-project-name "Grep in: "))
                    files)))
    (helm-projectile--run-grep-or-ack project-root nil nil nil include)))

(defun helm-projectile--wildcard-to-ack-match (wildcard)
  "Transform WILDCARD into a form expected by \"match:\" filter of \"ack\"."
  ;; FIXME: Make the following more robust such that [...[!...] won't be
  ;; changed.
  (thread-last
    wildcard
    (replace-regexp-in-string (rx ".") ;; "." -> "\."
                              "\\\\.")
    (replace-regexp-in-string (rx "?") ;; "?" -> "."
                              ".")
    (replace-regexp-in-string (rx "*") ;; "*" -> ".*"
                              ".*")
    (replace-regexp-in-string (rx (or string-start (not "[")) "[!") ;; [!...] -> [^...], but don't change [[!]
                              "[^")
    (replace-regexp-in-string (rx (group (one-or-more nonl))) ;; Wrap everything in ^...$
                              "^\\1$")))

;;;###autoload
(defun helm-projectile-ack (&optional dir types)
  "Run an ack search in the current project with Helm.
DIR directory where to search, if not set then current project root is
used.  TYPES is a list of types to include in search.  When called with
a prefix argument, then ask for TYPES.

This command is obsolete: ack has been superseded by ripgrep and the
silver searcher, and Projectile itself has dropped `projectile-ack'.
Use `helm-projectile-rg' or `helm-projectile-ag' instead."
  (interactive)
  (let* ((project-root (or dir (projectile-project-root) (user-error "You're not in a project")))
         (ignored (when (helm-projectile--projectile-ignore-strategy)
                    (mapconcat
                     #'identity
                     (cl-union (mapcar (lambda (path)
                                         (concat "--ignore-dir="
                                                 (file-name-nondirectory
                                                  (directory-file-name path))))
                                       (helm-projectile--ignored-directories))
                               (mapcar (lambda (path)
                                         (concat "--ignore-file=match:"
                                                 (thread-last
                                                   path
                                                   (helm-projectile--wildcard-to-ack-match)
                                                   (shell-quote-argument))))
                                       (helm-projectile--ignored-files))
                               :test #'equal)
                     " ")))
         (helm-ack-grep-executable (cond
                                    ((executable-find "ack") "ack")
                                    ((executable-find "ack-grep") "ack-grep")
                                    (t (user-error "Neither 'ack' nor 'ack-grep' is available"))))
         (include (if (equal current-prefix-arg '(4))
                      (let ((helm-grep-default-recurse-command helm-ack-grep-executable)
                            (helm-grep-default-command helm-ack-grep-executable))
                        (helm-grep-read-ack-type))
                    types)))
    (helm-projectile--run-grep-or-ack project-root t ignored helm-ack-grep-executable include)))

(make-obsolete 'helm-projectile-ack
               "use `helm-projectile-rg' or `helm-projectile-ag' instead."
               "1.7.0")

(defun helm-projectile--ag--region-selection ()
  "Return the initial input for `helm-projectile-ag'."
  (when helm-projectile-set-input-automatically
    (if (region-active-p)
        (buffer-substring-no-properties (region-beginning) (region-end))
      (thing-at-point 'symbol))))

(defun helm-projectile--ag-1 (directory input &optional options)
  "Search DIRECTORY with `helm-grep-ag-1'.
DIRECTORY is the directory to search in.  INPUT is the value of default
input to use for the search.  OPTIONS are explicit command line
arguments to `helm-grep-ag-command'.  When called with a double or a
triple prefix argument, ask for TYPES (see `helm-grep-ag')."
  (let* ((ignored (when (helm-projectile--projectile-ignore-strategy)
                    (mapconcat (lambda (i)
                                 (helm-acase (helm-grep--ag-command)
                                   ;; `helm-grep-ag-command' suggests
                                   ;; that PT is obsolete, but support
                                   ;; still persist in Helm. Likely
                                   ;; remove after Helm drops support.
                                   (("ag" "pt")
                                    (concat "--ignore " (shell-quote-argument i)))
                                   ("rg"
                                    (concat "--glob !" (shell-quote-argument i)))))
                               (append (helm-projectile--ignored-files)
                                       (helm-projectile--ignored-directories))
                               " ")))
         (helm-grep-ag-command (format helm-grep-ag-command
                                       (mapconcat #'identity
                                                  (delq nil (list ignored options "%s"))
                                                  " ")
                                       "%s" "%s"))
         (with-types (member current-prefix-arg '((16) (64))))
         (current-prefix-arg nil)
         ;; Not `helm-grep-ag', which takes no INPUT: this is its TYPES prompt.
         (types (helm-aif (and with-types (helm-grep-ag-get-types))
                    (let ((com (capitalize (helm-grep--ag-command))))
                      (require 'helm-adaptive)
                      (helm-comp-read (format "%s type: " com) it
                                      :must-match t
                                      :marked-candidates t
                                      :fc-transformer 'helm-adaptive-sort
                                      :buffer (format "*helm %s types*" com))))))
    ;; Kept in the session's buffer, or `helm-resume' would search without
    ;; the ignore rules.  After the types prompt, which is a session of its
    ;; own and would take it.
    (helm-set-local-variable 'helm-grep-ag-command helm-grep-ag-command)
    (helm-grep-ag-1 directory types input)))

;;;###autoload
(defun helm-projectile-ag (&optional options)
  "Helm version of `projectile-ag'.
When called with a single or a triple prefix argument, ask for OPTIONS.
When called with a double or a triple prefix argument, ask for
TYPES (see `helm-grep-ag').'

This command uses `helm-grep-ag-1' to perform the search, so the actual
searcher used is determined by the value of `helm-grep-ag-command'."
  (interactive (if (member current-prefix-arg '((4) (64)))
                   (list (helm-read-string "option: " ""
                                           'helm-ag--extra-options-history))))
  (if (projectile-project-p)
      (helm-projectile--ag-1 (projectile-project-root)
                             (helm-projectile--ag--region-selection)
                             options)
    (user-error "You're not in a project")))

(defun helm-projectile--switch-project-and-ag-action (directory)
  "Switch to a project containing DIRECTORY then run ag in the DIRECTORY."
  (if (and (file-directory-p directory)
           (projectile-project-p directory))
      (let* ((input (helm-projectile--ag--region-selection))
             (projectile-switch-project-action
              (lambda ()
                (helm-projectile--ag-1 (file-truename directory) input))))
        (projectile-switch-project-by-name (projectile-project-root directory)))
    (user-error "%s" (if (file-directory-p directory)
                         (format "Directory %s is not in any project!" directory)
                       (format "Not a directory %s" directory)))))

;; Declare/define these to satisfy the byte compiler
(defvar helm-rg-prepend-file-name-line-at-top-of-matches)
(defvar helm-rg-include-file-on-every-match-line)
(defvar helm-rg-default-directory)
(defvar helm-rg--extra-args)
(declare-function helm-rg "ext:helm-rg")
(declare-function helm-rg--get-thing-at-pt "ext:helm-rg")

(defcustom helm-projectile-ask-to-install-helm-rg t
  "Whether to ask user to install `helm-rg' when searching with ripgrep (rg).
The question is presented to user when the `helm-grep-ag-command' is not
pointing to ripgrep (rg) executable and the package `helm-rg' is not
installed."
  :type 'boolean
  :group 'helm-projectile
  :package-version '(helm-projectile . "1.4.0"))

(defun helm-projectile-rg--region-selection ()
  "Return a default input for `helm-rg'."
  (when helm-projectile-set-input-automatically
    (if (region-active-p)
        (buffer-substring-no-properties (region-beginning) (region-end))
      (helm-rg--get-thing-at-pt))))

(defmacro helm-projectile--with-helm-rg (fallback &rest body)
  "Execute BODY if package `helm-rg'is installed.
Otherwise if `helm-grep-ag-command' is pointing to ripgrep (rg) call the
FALLBACK, which is expected to be some version of `helm-projectile-ag'.
Otherwise ask to install package`helm-rg' and execute BODY."
  (declare (indent 1) (debug t))
  `(cond ((require 'helm-rg nil t)
          (progn ,@body))
         ((equal "rg" (helm-grep--ag-command))
          (funcall ,fallback))
         ((and
           helm-projectile-ask-to-install-helm-rg
           (yes-or-no-p "`helm-rg' is not installed.  Install it? "))
          (condition-case nil
              (progn
                (package-refresh-contents)
                (package-install 'helm-rg)
                ,@body)
            (error (user-error "`helm-rg' is not available.  Is MELPA in your `package-archives'?"))))
         (t
          (user-error "Cannot execute search with ripgrep (rg)"))))

(defun helm-projectile--rg-1 (directory input)
  "Call `helm-rg' with DIRECTORY.
DIRECTORY is the directory to search in.  INPUT is the value of default
input to use for the search."
  (let* ((helm-rg-prepend-file-name-line-at-top-of-matches nil)
         (helm-rg-include-file-on-every-match-line t)
         (helm-rg-default-directory 'default)
         (default-directory directory)
         (helm-rg--extra-args
          (if (helm-projectile--projectile-ignore-strategy)
              (mapcan (lambda (path) (list "--glob" path))
                      (mapcar (lambda (path)
                                (concat "!" path))
                              (append (helm-projectile--ignored-files)
                                      (helm-projectile--ignored-directories))))
            helm-rg--extra-args)))
    (helm-rg input nil)))

;;;###autoload
(defun helm-projectile-rg ()
  "Projectile version of `helm-rg'.
When package `helm-rg' is not installed and `helm-grep-ag-command' is
pointing to ripgrep (rg) then use `helm-projectile-ag'.  Otherwise if
`helm-projectile-ask-to-install-helm-rg' is non nil then ask to install
package `helm-rg'."
  (interactive)
  (helm-projectile--with-helm-rg
      #'helm-projectile-ag
    (if (projectile-project-p)
        (helm-projectile--rg-1 (projectile-project-root)
                               (helm-projectile-rg--region-selection))
      (user-error "You're not in a project"))))

(defun helm-projectile--switch-project-and-rg-action (directory)
  "Switch to a project containing DIRECTORY then run rg in the DIRECTORY.
When package `helm-rg' is not installed and `helm-grep-ag-command' is
pointing to ripgrep (rg) then use
`helm-projectile--switch-project-and-ag-action'.  Otherwise if
`helm-projectile-ask-to-install-helm-rg' is non nil then ask to install
package `helm-rg'."
  (helm-projectile--with-helm-rg
      (lambda ()
        (helm-projectile--switch-project-and-ag-action directory))
    (if (and (file-directory-p directory)
             (projectile-project-p directory))
        (let* ((input (helm-projectile-rg--region-selection))
               (projectile-switch-project-action
                (lambda ()
                  (helm-projectile--rg-1 (file-truename directory) input))))
          (projectile-switch-project-by-name (projectile-project-root directory)))
      (user-error "%s" (if (file-directory-p directory)
                           (format "Directory %s is not in any project!" directory)
                         (format "Not a directory %s" directory))))))

;;;###autoload
(defconst helm-projectile--command-remaps
  '((projectile-find-other-file . helm-projectile-find-other-file)
    (projectile-find-other-file-other-window . helm-projectile-find-other-file-other-window)
    (projectile-find-other-file-other-frame . helm-projectile-find-other-file-other-frame)
    (projectile-find-file . helm-projectile-find-file)
    (projectile-find-file-other-window . helm-projectile-find-file-other-window)
    (projectile-find-file-other-frame . helm-projectile-find-file-other-frame)
    (projectile-find-file-in-known-projects . helm-projectile-find-file-in-known-projects)
    (projectile-find-file-dwim . helm-projectile-find-file-dwim)
    (projectile-find-file-dwim-other-window . helm-projectile-find-file-dwim-other-window)
    (projectile-find-file-dwim-other-frame . helm-projectile-find-file-dwim-other-frame)
    (projectile-find-dir . helm-projectile-find-dir)
    (projectile-find-dir-other-window . helm-projectile-find-dir-other-window)
    (projectile-find-dir-other-frame . helm-projectile-find-dir-other-frame)
    (projectile-switch-project . helm-projectile-switch-project)
    (projectile-recentf . helm-projectile-recentf)
    (projectile-switch-to-buffer . helm-projectile-switch-to-buffer)
    (projectile-switch-to-buffer-other-window . helm-projectile-switch-to-buffer-other-window)
    (projectile-switch-to-buffer-other-frame . helm-projectile-switch-to-buffer-other-frame)
    (projectile-grep . helm-projectile-grep)
    (projectile-ag . helm-projectile-ag)
    (projectile-ripgrep . helm-projectile-rg))
  "Alist mapping Projectile commands to their `helm-projectile' replacements.
`helm-projectile-toggle' installs and removes these as command remaps on
`projectile-mode-map'.  The `switch-project' other-window/other-frame
commands are handled separately because they need a compatibility
fallback.")

(defun helm-projectile--setup (enable)
  "Install Helm-Projectile's bindings and advice when ENABLE, else remove them.
This backs `helm-projectile-mode': it (un)installs the command remaps on
`projectile-mode-map', swaps `projectile-switch-project-action', and the
advice and key binding Helm-Projectile relies on.  The advice lives here,
rather than at load time, so it only affects plain Helm while the mode is
enabled."
  (if enable
      (when (eq projectile-switch-project-action #'projectile-find-file)
        (setq projectile-switch-project-action #'helm-projectile-find-file))
    (when (eq projectile-switch-project-action #'helm-projectile-find-file)
      (setq projectile-switch-project-action #'projectile-find-file)))
  (pcase-dolist (`(,command . ,helm-command) helm-projectile--command-remaps)
    (define-key projectile-mode-map (vector 'remap command)
                (and enable helm-command)))
  (if enable
      (progn
        ;; At the time of writing projectile didn't have neither
        ;; `projectile-switch-to-project-other-window' nor
        ;; `projectile-switch-to-project-other-frame' (hopefully these will be
        ;; names should they be added).  Adding `helm-projectile' bindings in a
        ;; - hopefully - backward compatible way, by setting up keys in
        ;; `projectile-command-map'.
        (if (where-is-internal 'projectile-switch-project-other-window projectile-mode-map nil t t)
            (define-key projectile-mode-map [remap projectile-switch-project-other-window] #'helm-projectile-switch-project-other-window)
          (define-key projectile-command-map (kbd "4 p") #'helm-projectile-switch-project-other-window))
        (if (where-is-internal 'projectile-switch-project-other-frame projectile-mode-map nil t t)
            (define-key projectile-mode-map [remap projectile-switch-project-other-frame] #'helm-projectile-switch-project-other-frame)
          (define-key projectile-command-map (kbd "5 p") #'helm-projectile-switch-project-other-frame))
        (define-key helm-etags-map (kbd "C-c p f")
                    (lambda ()
                      (interactive)
                      (helm-run-after-exit 'helm-projectile-find-file nil)))
        (advice-add 'helm-find-file-or-marked
                    :after #'helm-projectile-run-projectile-hooks-after-find-file))
    (if (where-is-internal 'helm-projectile-switch-project-other-window projectile-command-map nil t t)
        (define-key projectile-mode-map (kbd "4 p") nil)
      (define-key projectile-mode-map [remap projectile-switch-project-other-window] nil))
    (if (where-is-internal 'helm-projectile-switch-project-other-frame projectile-command-map nil t t)
        (define-key projectile-mode-map (kbd "5 p") nil)
      (define-key projectile-mode-map [remap projectile-switch-project-other-frame] nil))
    (define-key helm-etags-map (kbd "C-c p f") nil)
    (advice-remove 'helm-find-file-or-marked
                   #'helm-projectile-run-projectile-hooks-after-find-file)))

;;;###autoload
(define-minor-mode helm-projectile-mode
  "Toggle the Helm version of Projectile commands.

When enabled, remap Projectile's file, directory, buffer and search
commands to their Helm-Projectile equivalents on `projectile-mode-map',
and install the advice and key binding Helm-Projectile relies on.
Disabling removes all of them."
  :group 'helm-projectile
  :require 'helm-projectile
  :global t
  (helm-projectile--setup helm-projectile-mode))

(defun helm-projectile-toggle (toggle)
  "Toggle the Helm version of Projectile commands.
Turn them on when TOGGLE is greater than 0, off otherwise.

This function is obsolete; use the `helm-projectile-mode' minor mode
instead."
  (declare (obsolete helm-projectile-mode "1.7.0"))
  (helm-projectile-mode (if (> toggle 0) 1 -1)))

;;;###autoload
(defun helm-projectile (&optional arg)
  "Use projectile with Helm instead of ido.

With a prefix ARG invalidates the cache first.
If invoked outside of a project, displays a list of known projects to jump."
  (interactive "P")
  (if (not (projectile-project-p))
      (helm-projectile-switch-project arg)
    (projectile-maybe-invalidate-cache arg)
    (let ((helm-ff-transformer-show-only-basename nil)
          (helm-ff-default-directory (projectile-project-root)))
      (helm :sources helm-projectile-sources-list
            :buffer "*helm projectile*"
            :truncate-lines helm-projectile-truncate-lines
            :prompt (projectile-prepend-project-name (if (projectile-project-p)
                                                         "pattern: "
                                                       "Switch to project: "))))))

;;;###autoload
(with-eval-after-load 'projectile
  (define-key projectile-command-map (kbd "h") #'helm-projectile))

(provide 'helm-projectile)

;;; helm-projectile.el ends here
