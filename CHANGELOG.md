# Changelog

<!-- Entries are one line per item and section headings repeat for every release,
     so the line-length and duplicate-heading rules don't fit this file. -->
<!-- markdownlint-disable MD013 MD024 -->

## master (unreleased)

## 1.8.0 (2026-12-31)

### Bugs fixed

* [#223](https://github.com/bbatsov/helm-projectile/pull/223): Fix the find-files actions that act on a directory (`M-g a`, `M-g g`, `C-/`, locate, copy, touch and others) failing with `(wrong-type-argument stringp nil)` in helm-projectile's commands; they now act on the project root.
* [#225](https://github.com/bbatsov/helm-projectile/pull/225): Fix the streaming file picker (`helm-projectile-find-file-streaming`, and `helm-projectile-find-file` with the `streaming` strategy) not narrowing on the typed pattern, restarting its listing on every keystroke, listing files Projectile leaves out, and coming back from `helm-resume` with only the files listed before it was quit.
* [#226](https://github.com/bbatsov/helm-projectile/pull/226): Fix users' `helm-setup-user-source` methods on helm-projectile's sources: one on a source class now reaches its other-window, other-frame and other-tab variants, and one on the project sources no longer replaces their actions and keymap.
* [#226](https://github.com/bbatsov/helm-projectile/pull/226): Start `helm-projectile-ag` and `helm-projectile-rg` with the region or symbol at point outside `helm-projectile-mode` too, which no longer advises `helm-grep-ag-1` for every caller (the advice dropped the `DEFAULT` argument Helm 4.0.5 added).
* [#226](https://github.com/bbatsov/helm-projectile/pull/226): Fix a resumed (`helm-resume`) search losing helm-projectile's settings once its pattern changed: `helm-projectile-grep` and `helm-projectile-ack` then found nothing, and `helm-projectile-ag` and `helm-projectile-rg` searched the ignored files.

### Changes

* [#223](https://github.com/bbatsov/helm-projectile/pull/223): Require Helm 4.0.1, the first release with the "Find file in other tab" action the other-tab commands rely on (with older Helm they silently opened files in the current window).
* [#224](https://github.com/bbatsov/helm-projectile/pull/224): Open `helm-projectile-find-file`, its variants and the dwim commands much faster on large projects (0.4s instead of 5.7s on a 150k-file project), and without a remote call per project file on remote ones.

## 1.7.1 (2026-12-24)

### Bugs fixed

* [#221](https://github.com/bbatsov/helm-projectile/issues/221): Build the search ignores from Projectile's gitignore-style patterns (`projectile-filtering-patterns`), instead of the `projectile-ignored-files-rel`/`projectile-ignored-directories-rel`/`projectile-patterns-to-ignore` path lists that Projectile 3.3 removed.

### Changes

* Require Projectile 3.3.0, which is where the ignore rules became a single list of patterns.

## 1.7.0 (2026-07-08)

### New features

* Add other-tab variants (`helm-projectile-find-file-other-tab`, `helm-projectile-find-dir-other-tab`, `helm-projectile-switch-project-other-tab`), matching Helm 4.x's tab-bar support alongside the existing other-window and other-frame variants. "Open in other tab" is also available as an action (bound to `C-c t`) in the project and directory sources.
* Add `helm-projectile-mode`, a proper global minor mode that installs and removes the Projectile command remaps. `helm-projectile-on`, `helm-projectile-off` and `helm-projectile-toggle` still work but are now deprecated in favor of the mode. The advice helm-projectile installs on Helm (`helm-find-file-or-marked`, `helm-grep-ag-1`) and the `C-c p f` binding in `helm-etags-map` now live with the mode too, so they are only active while it is enabled instead of unconditionally at load.

### Changes

* Require Emacs 28.1 and Projectile 3.1.0. Projectile 3.1.0 raised its own minimum to Emacs 28.1 (and pulls in `compat`), so helm-projectile can no longer be installed on Emacs 27. The CI matrix drops the 27.2 job accordingly.
* Drop the dead "Find file in Elscreen" grep/ack action. Helm removed elscreen support (`helm-grep-jump-elscreen` no longer exists), so that action errored for anyone who still had elscreen installed.
* Deprecate `helm-projectile-ack`. ack has been superseded by ripgrep and the silver searcher, and Projectile itself dropped `projectile-ack`; use `helm-projectile-rg` or `helm-projectile-ag` instead. The command still works for now but is marked obsolete and will be removed in a future release.

### Internal

* Add a shared test helper module (`test/helm-projectile-test-helper.el`) with a temporary-project sandbox, and broaden unit coverage of the pure helpers (`helm-projectile-hack-actions`, `helm-projectile--wildcard-to-ack-match`, `helm-projectile--move-selection-p`, `helm-projectile--files-display-real`) and `helm-projectile-files-in-current-dired-buffer`.
* Cover the search-command construction: the grep/git-grep/ack command templates built by `helm-projectile-grep-or-ack`, the per-searcher ignore globs (`--ignore` vs `--glob !`) built by `helm-projectile--ag-1`, and the ignored-files/directories unions.
* Measure test coverage with `undercover` and report it to Codecov from a dedicated (non-blocking) CI job.
* Raise test coverage from ~34% to ~46%: cover `helm-projectile-ack`'s ignore-argument building and executable detection, the ag/rg default-input helpers, `helm-projectile-remove-known-project`, `helm-projectile-all-dired-buffers`, the `helm-projectile-switch-project-by-name` variants, and the `helm-projectile-dired-files-new-action` virtual-Dired builder.
* Raise test coverage further to ~55%: cover the `helm-projectile` entry point, `helm-projectile-grep`, `helm-projectile-file-persistent-action`, the `find-file-dwim` / `find-other-file` single-candidate paths, and the `helm-projectile-dired-files-delete-action` virtual-Dired action.
* Replace the fixed `run-with-timer` delay in `helm-projectile-grep`/`helm-projectile-ack` (used so a search invoked as an action didn't start until the current Helm session tore down) with `helm-run-after-exit` when a session is live, and a direct call otherwise. No more arbitrary 10ms latency on the standalone commands, and the deferral is now explicit.
* Tidy up top-level dependencies: `require` `grep` from the helpers that actually use `grep-find-ignored-files`/`-directories` (`helm-projectile--ignored-files`/`-directories`) instead of relying on it being pulled in transitively, and drop the unused `helm-locate` and `helm-global-bindings` requires. (No startup-time change - Helm loads all three transitively anyway; this just makes the dependencies honest.)
* Give every `defcustom` a `:package-version`, so Customize and `M-x customize-changed` can tell users which release each option was introduced in.

## 1.6.0 (2026-07-01)

### New features

* Add `helm-projectile-find-file-strategy`. Set it to `streaming` to make `helm-projectile-find-file` (and its other-window/other-frame variants) stream candidates as the project is indexed instead of blocking on the full index, without having to switch to the separate `helm-projectile-find-file-streaming` command. Defaults to `sync` (the original behavior).

### Bugs fixed

* Fix a crash in the "switch project and search" ag/rg actions when the selected path contained a `%`: the path was handed to `error` as a format string.
* Report a failed `helm-rg` auto-install instead of silently swallowing the error.
* Honor `helm-projectile-fuzzy-match` in the file, directory and project sources. They stored the option's symbol rather than its value, so fuzzy matching was effectively always on and setting the variable to `nil` had no effect.

### Changes

* Speed up typing in `helm-projectile-find-file`: the file source's per-keystroke transformer no longer opens a temp buffer and walks the tree for `.dir-locals.el` on every input change (it never used those dir-locals anyway).
* Signal normal situations (not in a project, no other file found, `ack` missing, etc.) with `user-error` instead of `error`, so they no longer drop into the debugger when `debug-on-error` is enabled.
* Fix the `:type` of `helm-projectile-grep-or-ack-actions`, which was declared as `symbol` but holds a list, so Customize could not edit it.
* Give each command generated by `helm-projectile-command` a docstring describing what it actually does, instead of every command (buffer switching, grep, recentf, ...) claiming to find files.
* `helm-projectile-virtual-dired-remote-enable` is now a `defcustom`, so it can be set through Customize.
* Remove projects via Projectile's public `projectile-remove-known-project` instead of editing `projectile-known-projects` directly, keeping helm-projectile correct if Projectile changes how it stores that list.

### Internal

* Drive `helm-projectile-toggle`'s command remaps from a single table (`helm-projectile--command-remaps`) instead of two hand-maintained copies of ~20 `define-key` calls.
* Extract the remote virtual-Dired guard duplicated across the three Dired file actions into a `helm-projectile--with-virtual-dired` macro.
* Sharp-quote (`#'`) function references so the byte-compiler can catch typos in them.

## 1.5.0 (2026-06-30)

### New features

* Add `helm-projectile-find-file-streaming`, a Helm file picker that streams candidates as Projectile's indexing command lists them (using a Helm async source) instead of waiting for the whole project to be indexed. Useful on large or remote projects. For Git projects it lists exactly what the indexing command prints, so unlike `helm-projectile-find-file' it doesn't fold in submodule files or drop deleted-but-unstaged ones.

### Changes

* Restore compatibility with Projectile's `master`, which removed several commands helm-projectile relied on:
  * Drop the Helm commander bindings. Projectile removed its single-key commander (`def-projectile-commander-method` / `projectile-commander-bindings`) in favor of the `projectile-dispatch` transient menu, so `C-c p m` now opens that menu. Without this change, enabling `helm-projectile` errored against current Projectile.
  * Remove `helm-projectile-browse-dirty-projects`, mirroring Projectile dropping `projectile-browse-dirty-projects` (and the slow `vc-dir`-scraping helper it called).
* Require Emacs 27.1+, matching Projectile's own minimum.

### Bugs fixed

* Fix loading/byte-compilation on Emacs 27 and 28: the `helm-projectile-define-key` helper used `while-let`, which only exists on Emacs 29.1+, so the package failed to load on older Emacsen despite declaring support for them. Replaced with a portable loop.
* Silence an obsolete bare `any` form in an `rx` expression (it now warns on recent Emacs); use `nonl`, preserving the original meaning.

### Internal

* Add a Buttercup test suite and a GitHub Actions CI workflow (running inside the `silex/emacs` Docker images across Emacs 27.2-30.2 and snapshot).

## 1.4.0 (2025-09-02)

### New features

* [#155](https://github.com/bbatsov/helm-projectile/issues/155): Allow to specify files/types to include when searching with `grep`
  and `ack`.
* [#175](https://github.com/bbatsov/helm-projectile/issues/175): Add a setting to allow the current buffer
  in `helm-source-projectile-buffers-list`.

### Fixes

* [#168](https://github.com/bbatsov/helm-projectile/pull/168): `helm-source-projectile-files-list` collects candidates `with-temp-buffer`.
* Ensure ignored directories elements are unique.
* Ensure `helm-source-grep` is not set to a `helm-projectile` specific one.

### Changes

* [#179](https://github.com/bbatsov/helm-projectile/issues/179) Only install package `helm-rg` when it is really needed.
* Make `helm-projectile-ag` to use common ignore list.
* Don't add ** to ignored globs in helm-projectile-rg.

## 1.3.2 (2025-08-14)

### Fixes

* [#196](https://github.com/bbatsov/helm-projectile/issues/196): Opening project no longer respects `projectile-switch-project-action`.

## 1.3.1 (2025-08-07)

Snap release - bump version only.

## 1.3.0 (2025-08-07)

### New features

* Add `helm-projectile` actions to search projects with rg and ag. The new
  actions are bound to `C-S-a` and `C-S-d` respectively and they are available
  in all sources that complete projects and directories.
* Add `helm-projectile` specific commands to switch projects, to switch to
  buffers and to find files in other window and other frame. Most of new
  commands is bound after `C-c p 4` and `C-c p 5`.

### Fixes

* When searching with rg, ensure the directory is chosen based on projectile.

### Changes

* Add faces to sources that use files.
* Add faces to `helm-projectile-browse-dirty-projects`
* Add autoloads to `helm-projectile` commands defined
  with `helm-projectile-command`.

## 1.2.0 (2025-07-21)

### Changes

* [#193](https://github.com/bbatsov/helm-projectile/issues/193), [#195](https://github.com/bbatsov/helm-projectile/pull/195): Switch  to use built-in `helm-grep-ag`.

### Bugs fixed

* Fix `checkdoc` and (some of) `package-lint` diagnostics.
* Fix side effects in `helm-projectile-grep-or-ack` and `helm-projectile-ag`
* [#173](https://github.com/bbatsov/helm-projectile/pull/191): Fix `helm-rg--extra-args` losing dynamic scope due to use of setq
* [#173](https://github.com/bbatsov/helm-projectile/pull/173), [#194](https://github.com/bbatsov/helm-projectile/pull/194): Respect `helm-buffer-max-length` if it's `nil`.
* [#189](https://github.com/bbatsov/helm-projectile/pull/192): Fix `helm-projectile-rg` specifying incorrect extra args.
* [#188](https://github.com/bbatsov/helm-projectile/pull/178): Fix `helm-projectile-projects-source` slots.

## 1.1.0 (2025-02-14)

### New features

* Improve `helm-source-proctile-project-list` by also inheriting the
  `helm-type-file` class to benefit of it's functionality such as candidate
  transformer or file cache.
* [#180](https://github.com/bbatsov/helm-projectile/pull/180): Introduce `helm-projectile-ignore-strategy` defcustom.

### Changes

* [#151](https://github.com/bbatsov/helm-projectile/pull/157): Teach `helm-projectile-rg` to respect ignored files and directories.
* [#151](https://github.com/bbatsov/helm-projectile/issues/151): Rename `helm-projectile-switch-to-eshell` -> `helm-projectile-switch-to-shell`.

### Bugs fixed

* [#176](https://github.com/bbatsov/helm-projectile/pull/178): Correctly remove current buffer from `helm-source-projectile-buffers-list`.
* [#143](https://github.com/bbatsov/helm-projectile/issues/143): Fix rg command for helm-ag arity.
* [#145](https://github.com/bbatsov/helm-projectile/issues/145): Fix bug in `M-D` / remove from project list action for first project in the list.
* [#143](https://github.com/bbatsov/helm-projectile/issues/143): Fix `rg` command for `helm-ag` arity.
* [#140](https://github.com/bbatsov/helm-projectile/pull/140): Fix interactive options for `helm-projectile-grep` and `helm-projectile-ack`.

## 1.0.0 (2020-05-18)

Initial stable release.
