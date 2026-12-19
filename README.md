# EmacsCtl

### Features
- Use menu on mac status bar to control(start, restart, new window...) emacs deamon process just like systemctl does on linux.
  - Set `serverFile` in the machine-local config to use a TCP server; otherwise
    EmacsCtl uses the traditional Unix socket connection.
- Request macOS Automation permissions for tools you run in Emacs.
  - When EmacsCtl starts the Emacs daemon, macOS may name EmacsCtl in prompts to control other apps.
  - Review access for each app under System Settings → Privacy & Security → Automation → EmacsCtl.
- Activate emacs window with global shortcut.
  - When a custom elisp snippet (`focusCode`) is configured and a visible GUI frame exists, the shortcut runs it directly (e.g. to toggle between Emacs and another app); otherwise it activates Emacs.
- Support `org-protocol` scheme so you don't need to create an applescript app to do that.
- Support edit captured content when using `org-roam-protocol`.
- Register EmacsCtl as the default opener for configurable file extensions.
  - Route opens into the running Emacs session via `emacsclient`.
  - Focus Emacs before opening a file directly so prompts such as LSP setup are visible.
  - Optionally run an Emacs Lisp expression when opening a file and let it focus the appropriate Emacs window. Use `%file` for the absolute path.
  - Templates that use `%gitdir` run only when the file is inside a Git repository.
- Native macOS notifications via `emacsctl://notify` URL scheme.
  - Parameters: `title`, `body`, `group`, `actionType`, `actionEval`, `actionDeeplink`.
  - `actionType` defaults to `eval`: clicking evaluates `actionEval`, or focuses Emacs when it is omitted.
  - `noop` does nothing when clicked; `deeplink` opens `actionDeeplink` without evaluating or focusing Emacs.
  - Notifications sharing the same `group` replace each other instead of stacking.
- Save and restore window layouts for multi-monitor setups.
  - EmacsCtl saves and restores the first visible, permanent Emacs frame.
    Temporary editor and ECP frames keep their size and position.
  - Optionally auto-restore when pressing the shortcut if windows have drifted
    (e.g. after wake from sleep).
- Edit the JSON config file directly in Emacs from the status bar menu.
  - External edits are detected and applied live, without restarting the app.
  - Shareable settings live in `~/.config/emacsctl/config.json`; machine-local
    paths, login state, and window layouts live in `~/.config/emacsctl/local.json`.
  - `config.json` may be a symlink; EmacsCtl preserves it when saving and watches
    the resolved target for external changes.
- Open the EmacsCtl log from the status bar menu; logs rotate weekly.

### Install

- Latest app can be downloaded from [Releases](../../releases) page.
- Or you can clone this project and build your own.

### How to use

- First write your emacs pid to file.

    For spacemacs user, just use following code:
    ```elisp
    (unless (spacemacs/system-is-mswindows)
      (let ((pidfile (concat dotspacemacs-ignore-directory "emacs.pid"))
            (pid (number-to-string (emacs-pid))))

        (with-temp-file pidfile
          (message (format "write pid %s to %s" pid pidfile))
          (insert pid))

        (add-hook 'kill-emacs-hook
                  `(lambda ()
                     (with-temp-file ',pidfile)
                      (insert "")))
        )
      )

    (provide 'pidfile)
    ```

- Second configure your pid file path and emacs path.

    ![](./assets/setting.png)

    At least, you should set `Pid File Path` and `Emacs Binary Directory`.

    Also, you can set a shortcut to activate window window.

- Finally control your emacs from status bar menu.

    ![](./assets/menu.png)
