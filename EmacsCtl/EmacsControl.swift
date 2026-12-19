//
//  Control.swift
//  EmacsCtl
//
//  Created by Tony Tang on 2023/12/8.
//

import Foundation
import AppKit
import ApplicationServices
import UserNotifications

class EmacsControl: NSObject {

    static let Emacs = "emacs"
    static let EmacsClient = "emacsclient"
    
    /// Find the Emacs server socket path. macOS stores it in
    /// `$TMPDIR/emacs$UID/server` when `server-use-tcp` is disabled.
    static func findSocketPath() -> String? {
        let uid = getuid()
        
        // Use NSTemporaryDirectory() which works correctly for GUI apps on macOS
        let nsTemp = NSTemporaryDirectory()
        let nsTempSocketPath = "\(nsTemp)emacs\(uid)/server"
        Logger.debug("checking socket at NSTemporaryDirectory: \(nsTempSocketPath)")
        if FileManager.default.fileExists(atPath: nsTempSocketPath) {
            Logger.debug("found socket at: \(nsTempSocketPath)")
            return nsTempSocketPath
        }
        
        // Try TMPDIR environment variable
        if let tmpdir = ProcessInfo.processInfo.environment["TMPDIR"] {
            let socketPath = "\(tmpdir)emacs\(uid)/server"
            Logger.debug("checking socket at TMPDIR: \(socketPath)")
            if FileManager.default.fileExists(atPath: socketPath) {
                Logger.debug("found socket at: \(socketPath)")
                return socketPath
            }
        } else {
            Logger.debug("TMPDIR not set in environment")
        }
        
        // Try /tmp/emacs$UID (Linux default)
        let tmpSocket = "/tmp/emacs\(uid)/server"
        if FileManager.default.fileExists(atPath: tmpSocket) {
            Logger.debug("found socket at: \(tmpSocket)")
            return tmpSocket
        }
        
        // Try XDG_RUNTIME_DIR (some Linux systems)
        if let xdgRuntime = ProcessInfo.processInfo.environment["XDG_RUNTIME_DIR"] {
            let socketPath = "\(xdgRuntime)/emacs/server"
            if FileManager.default.fileExists(atPath: socketPath) {
                Logger.debug("found socket at: \(socketPath)")
                return socketPath
            }
        }
        
        return nil
    }

    /// Build emacsclient arguments for either a Unix socket or TCP server.
    static func buildEmacsClientArgs(_ args: [String]) -> [String] {
        if let serverFile = ConfigStore.shared.config.emacsServerFile,
           !serverFile.isEmpty {
            Logger.debug("using configured TCP server file: \(serverFile)")
            return ["-f", serverFile] + args
        }
        if let socketPath = findSocketPath() {
            return ["-s", socketPath] + args
        }
        Logger.warning("could not find emacs socket")
        return args
    }

    static func startEmacsDaemon(_ succeed: ((Bool) -> Void)? = nil) {
        (NSApplication.shared.delegate as! AppDelegate).isDeamonStarting = true

        // Run emacs --daemon in background using shell, since Process doesn't support '&'
        runShellCommandViaShell("\(ConfigStore.shared.config.emacsInstallDir!)/\(Emacs) --daemon &") { code, msg in
            (NSApplication.shared.delegate as! AppDelegate).isDeamonStarting = false

            Logger.info("startEmacsDaemon result: \(code) \(msg)")
            if code == 0 {
                // Wait a bit for daemon to be fully ready before creating window
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                    newEmacsWindow(succeed)
                }
            } else {
                displayError(#function, code, msg)
                succeed?(false)
            }
        }
    }

    static func newEmacsWindow(_ succeed: ((Bool) -> Void)? = nil) {
        // Use --eval to explicitly create a macOS GUI frame (ns = NextStep/Cocoa)
        runShellCommand(EmacsClient, buildEmacsClientArgs(["-n", "--eval", "(make-frame '((window-system . ns)))"])) { code, msg in
            Logger.info("newEmacsWindow result: \(code) \(msg)")
            if code == 0 {
                focusOnEmacs(succeed)
            } else {
                displayError(#function, code, msg)
                succeed?(false)
            }
        }
    }

    private static func configuredFocusCode() -> String? {
        guard let focusCode = ConfigStore.shared.config.focusCode else {
            return nil
        }
        let trimmed = focusCode.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : focusCode
    }

    private static func runCustomFocusCode(_ focusCode: String,
                                           _ succeed: ((Bool) -> Void)? = nil) {
        Logger.debug("using custom focus code: \(focusCode)")
        runShellCommand(
            EmacsClient,
            buildEmacsClientArgs(["--eval", focusCode])
        ) { code, msg in
            Logger.info("focusOnEmacs (custom) result: \(code) \(msg)")
            if code == 0 {
                succeed?(true)
            } else {
                displayError("focusOnEmacs", code, msg)
                succeed?(false)
            }
        }
    }

    static func focusOnEmacs(_ succeed: ((Bool) -> Void)? = nil) {
        let workspace = NSWorkspace.shared

        if isRunning() {
            Logger.debug("emacs is running")
            
            if isFrontMost() {
                if let focusCode = configuredFocusCode() {
                    runCustomFocusCode(focusCode, succeed)
                    return
                }

            } else {
                // Fallback to default behavior: bring Emacs app to front
                if let appURL = workspace.urlForApplication(withBundleIdentifier: EmacsBundleId) {
                    Logger.debug("focus on running emacs")
                    workspace.openApplication(at: appURL, configuration: .init())
                    
                    succeed?(true)
                    return
                } else {
                    Logger.debug("emacs is not running")
                }
            }
        }
        
        succeed?(false)
    }

    static func stopEmacs(_ succeed: ((Bool) -> Void)? = nil) {
        runShellCommand(EmacsClient, buildEmacsClientArgs(["--eval", "(kill-emacs)"])) { code, msg in
            Logger.info("stopEmacs result: \(code) \(msg)")
            if code == 0 {
                succeed?(true)
            } else {
                displayError(#function, code, msg)
                succeed?(false)
            }
        }
    }

    static func restartEmacsDaemon(_ succeed: ((Bool) -> Void)? = nil) {
        if !isRunning() {
            Logger.info("Emacs is not running, start it directly")
            startEmacsDaemon(succeed)
            return
        }

        stopEmacs { ok in
            if ok {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                    startEmacsDaemon(succeed)
                }
            } else {
                succeed?(false)
            }
        }
    }

    /// Evaluate `elisp` in the running Emacs (or start the daemon first),
    /// then bring Emacs to the foreground.  Used by notification click
    /// handlers to focus Emacs and run an action.
    static func evalAndFocus(_ elisp: String, _ succeed: ((Bool) -> Void)? = nil) {
        let run: () -> Void = {
            runShellCommand(EmacsClient, buildEmacsClientArgs(["-n", "--eval", elisp])) { code, msg in
                Logger.info("evalAndFocus result: \(code) \(msg)")
                if code == 0 {
                    focusOnEmacs(succeed)
                } else {
                    displayError("evalAndFocus", code, msg)
                    succeed?(false)
                }
            }
        }

        if isRunning() {
            run()
        } else {
            Logger.info("emacs not running, starting daemon before eval")
            startEmacsDaemon { ok in
                if ok { run() } else { succeed?(false) }
            }
        }
    }

    static func minimizeEmacs(_ succeed: ((Bool) -> Void)? = nil) {
        runShellCommand(EmacsClient, buildEmacsClientArgs(["--eval", "(iconify-or-deiconify-frame)"])) { code, msg in
            Logger.info("minimizeEmacs result: \(code) \(msg)")
            if code == 0 {
                succeed?(true)
            } else {
                displayError(#function, code, msg)
                succeed?(false)
            }
        }
    }

    // Prefer the focus command's selector. Keep older and stock configurations working.
    static let layoutFrame = """
        (if (fboundp 'tc/visible-permanent-graphic-frame)
            (tc/visible-permanent-graphic-frame)
          (seq-find (lambda (f)
                      (and (display-graphic-p f) (eq t (frame-visible-p f))
                           (not (frame-parent f)) (not (frame-parameter f 'client))
                           (not (frame-parameter f 'tctony-ecp-anchor))))
                    (frame-list)))
        """

    static let readLayout = """
        (let ((f \(layoutFrame)))
          (when f
            (vector (car (frame-position f)) (cdr (frame-position f))
                    (frame-outer-width f) (frame-outer-height f))))
        """

    static func restoreFrameCode(_ saved: SavedWindowInfo, ifMoved: Bool) -> String {
        let x = Int(saved.x.rounded())
        let y = Int(saved.y.rounded())
        let width = Int(saved.width.rounded())
        let height = Int(saved.height.rounded())
        // A negative integer alone would be relative to the right or bottom edge.
        return """
            (let ((f \(layoutFrame)))
              (when f
                (let ((pos (frame-position f)) (frame-resize-pixelwise t))
                  (if (and \(ifMoved ? "t" : "nil")
                           (<= (abs (- (car pos) \(x))) 10)
                           (<= (abs (- (cdr pos) \(y))) 10))
                      'unchanged
                    (set-frame-size-and-position
                     f
                     (cons 'text-pixels
                           (- \(width) (- (frame-outer-width f) (frame-text-width f))))
                     (cons 'text-pixels
                           (- \(height) (- (frame-outer-height f) (frame-text-height f))))
                     '(+ \(x)) '(+ \(y)))
                    'restored))))
            """
    }

    static func evaluateLayout(_ elisp: String, completion: @escaping (String?) -> Void) {
        runShellCommand(EmacsClient, buildEmacsClientArgs(["--eval", elisp])) {
            code, stdout, stderr in
            guard code == 0 else {
                Logger.error("Emacs layout query failed: \(stderr)")
                completion(nil)
                return
            }
            completion(stdout)
        }
    }

    @objc static func switchToEmacs() {
        guard isRunning() else {
            // displayError("switchToEmacs", -1, "Emacs is not running!")
            Logger.debug("Emacs is not running, start it")
            startEmacsDaemon { succeed in
                if (!succeed) {
                    displayError("switchToEmacs", -1, "Start emacs failed!");
                }
            }
            return
        }

        let manager = WindowLayoutManager.shared
        let autoRestore = ConfigStore.shared.config.autoRestoreLayout
        let cmuxMoved = autoRestore && manager.cmuxNeedsRestore()
        let saved = autoRestore ? manager.savedEmacsWindow : nil
        let restore = saved.map { restoreFrameCode($0, ifMoved: !cmuxMoved) } ?? "nil"

        // Keep the existing window probe and the layout operation in one round trip.
        let elisp = """
            (or (condition-case nil \(restore) (error 'restore-failed))
                (and (seq-some (lambda (f) (and (display-graphic-p f) (frame-visible-p f)))
                               (frame-list))
                     'visible))
            """
        evaluateLayout(elisp) { result in
            Logger.info("switchToEmacs: layout=\(result ?? "failed"), cmuxMoved=\(cmuxMoved)")
            if cmuxMoved || result == "restored" {
                _ = manager.restoreOtherWindows()
            }
            if result == nil || result == "nil" {
                newEmacsWindow()
            } else if let focusCode = configuredFocusCode() {
                runCustomFocusCode(focusCode)
            } else {
                focusOnEmacs()
            }
        }
    }

    static func handleUrl(_ url: String, _ succeed: ((Bool) -> Void)? = nil) {
        runShellCommand(EmacsClient, buildEmacsClientArgs(["-n", url])) { code, msg in
            Logger.info("handleUrl result: \(code) \(msg)")
            if code == 0 {
                focusOnEmacs(succeed)
            } else {
                displayError(#function, code, msg)
                succeed?(false)
            }
        }
    }

    /// Open a local file using the configured Lisp template, passing its path as `%file`.
    /// Use plain `emacsclient -n` when the template is empty or its required `%gitdir`
    /// cannot be resolved. Start the daemon first if needed.
    static func openFile(_ path: String, _ succeed: ((Bool) -> Void)? = nil) {
        let absolutePath = (path as NSString).standardizingPath
        Logger.info("openFile: \(absolutePath)")

        let openInRunningEmacs: () -> Void = {
            let template = ConfigStore.shared.config.gitOpenFunction?
                .trimmingCharacters(in: .whitespaces) ?? ""
            let needsGitDir = template.contains("%gitdir")
            let gitDir = needsGitDir ? gitToplevel(forFile: absolutePath) : nil

            let args: [String]
            if !template.isEmpty, !needsGitDir || gitDir != nil {
                let escapedDir = escapeForElispString(gitDir ?? "")
                let escapedFile = escapeForElispString(absolutePath)
                let elisp = template
                    .replacingOccurrences(of: "%gitdir", with: escapedDir)
                    .replacingOccurrences(of: "%file", with: escapedFile)
                args = buildEmacsClientArgs(["-n", "--eval", elisp])
            } else {
                if template.isEmpty {
                    Logger.info("no file open template, opening with plain emacsclient")
                } else {
                    Logger.info("no Git root for %gitdir, opening with plain emacsclient")
                }
                // Focus Emacs before opening the file so LSP prompts are visible.
                bringEmacsWindowToFront()
                args = buildEmacsClientArgs(["-n", absolutePath])
            }

            runShellCommand(EmacsClient, args) { code, msg in
                Logger.info("openFile result: \(code) \(msg)")
                if code == 0 {
                    succeed?(true)
                } else {
                    displayError(#function, code, msg)
                    succeed?(false)
                }
            }
        }

        if isRunning() {
            openInRunningEmacs()
        } else {
            Logger.info("emacs not running, starting daemon before opening file")
            startEmacsDaemon { ok in
                if ok {
                    openInRunningEmacs()
                } else {
                    succeed?(false)
                }
            }
        }
    }

    /// Open EmacsCtl's config file in Emacs with a plain `emacsclient -n <path>`,
    /// starting the daemon first if needed. Deliberately bypasses `openFile`'s
    /// git-toplevel / persp logic so editing the config is predictable even when
    /// `~/.config` is itself a git repo.
    static func openConfigFile(_ succeed: ((Bool) -> Void)? = nil) {
        let path = ConfigStore.shared.configFileURL.path
        Logger.info("openConfigFile: \(path)")

        let run: () -> Void = {
            runShellCommand(EmacsClient, buildEmacsClientArgs(["-n", path])) { code, msg in
                Logger.info("openConfigFile result: \(code) \(msg)")
                if code == 0 {
                    focusOnEmacs(succeed)
                } else {
                    displayError("openConfigFile", code, msg)
                    succeed?(false)
                }
            }
        }

        if isRunning() {
            run()
        } else {
            Logger.info("emacs not running, starting daemon before opening config")
            startEmacsDaemon { ok in
                if ok { run() } else { succeed?(false) }
            }
        }
    }

    /// Resolve git toplevel of `file` by running `git -C <dir> rev-parse --show-toplevel`.
    /// Returns nil if not in a git repo or git is not available.
    private static func gitToplevel(forFile file: String) -> String? {
        let dir = (file as NSString).deletingLastPathComponent
        guard !dir.isEmpty else { return nil }

        let process = Process()
        process.launchPath = "/usr/bin/env"
        process.arguments = ["git", "-C", dir, "rev-parse", "--show-toplevel"]
        let stdout = Pipe()
        let stderr = Pipe()
        process.standardOutput = stdout
        process.standardError = stderr
        do {
            try process.run()
            process.waitUntilExit()
            guard process.terminationStatus == 0 else { return nil }
            let data = stdout.fileHandleForReading.readDataToEndOfFile()
            let output = String(data: data, encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return output.isEmpty ? nil : output
        } catch {
            Logger.warning("git rev-parse failed: \(error.localizedDescription)")
            return nil
        }
    }

    private static func escapeForElispString(_ s: String) -> String {
        return s
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
    }

    // MARK: -

    static let EmacsBundleId = "org.gnu.Emacs"

    static func isRunning() -> Bool {
        return NSWorkspace.shared.runningApplications.contains(where: {
            return $0.bundleIdentifier == EmacsBundleId
        })
    }

    static func isFrontMost() -> Bool {
        return NSWorkspace.shared.frontmostApplication?.bundleIdentifier == EmacsBundleId
    }

    /// Activate Emacs and explicitly focus its window. Application activation
    /// alone can update the menu bar without making an existing window key.
    static func bringEmacsWindowToFront() {
        guard let app = NSRunningApplication.runningApplications(
            withBundleIdentifier: EmacsBundleId
        ).first else {
            Logger.warning("cannot bring Emacs to front: app is not running")
            return
        }

        let wasFrontMost = isFrontMost()
        let activated = app.activate(options: [.activateAllWindows])

        let appElement = AXUIElementCreateApplication(app.processIdentifier)
        var windowRef: CFTypeRef?
        var result = AXUIElementCopyAttributeValue(
            appElement, kAXFocusedWindowAttribute as CFString, &windowRef)

        if result != .success {
            var windowsRef: CFTypeRef?
            result = AXUIElementCopyAttributeValue(
                appElement, kAXWindowsAttribute as CFString, &windowsRef)
            windowRef = (windowsRef as? [AXUIElement])?.first
        }

        guard let windowRef else {
            Logger.warning(
                "activated Emacs but could not find a window to raise: "
                    + "wasFrontMost=\(wasFrontMost), activated=\(activated), axResult=\(result.rawValue)"
            )
            return
        }

        let window = windowRef as! AXUIElement
        let raiseResult = AXUIElementPerformAction(window, kAXRaiseAction as CFString)
        let focusWindowResult = AXUIElementSetAttributeValue(
            appElement, kAXFocusedWindowAttribute as CFString, window)
        let mainResult = AXUIElementSetAttributeValue(
            window, kAXMainAttribute as CFString, kCFBooleanTrue)
        let focusResult = AXUIElementSetAttributeValue(
            window, kAXFocusedAttribute as CFString, kCFBooleanTrue)
        Logger.info(
            "focused Emacs window: wasFrontMost=\(wasFrontMost), "
                + "activated=\(activated), raiseResult=\(raiseResult.rawValue), "
                + "focusWindowResult=\(focusWindowResult.rawValue), "
                + "mainResult=\(mainResult.rawValue), focusResult=\(focusResult.rawValue)"
        )
    }

    // MARK: -
    
    /// Run a command via /bin/sh, allowing shell features like '&' for background execution
    static func runShellCommandViaShell(_ command: String,
                                        completion: @escaping ((Int32, String) -> Void)) {
        let queue = DispatchQueue.global()
        let callback: (Int32, String) -> Void = { code, msg in
            DispatchQueue.main.async {
                completion(code, msg)
            }
        }
        queue.async {
            do {
                let process = Process()
                process.launchPath = "/bin/sh"
                process.arguments = ["-c", command]
                
                // Set environment variables
                var env = ProcessInfo.processInfo.environment
                env["TERM"] = env["TERM"] ?? "xterm-256color"
                process.environment = env
                
                // Capture stderr to get error messages
                let stderrPipe = Pipe()
                process.standardError = stderrPipe
                
                Logger.info("run shell command: \(command)")

                try process.run()
                process.waitUntilExit()
                
                // Read stderr output
                let stderrData = stderrPipe.fileHandleForReading.readDataToEndOfFile()
                let stderrOutput = String(data: stderrData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

                Logger.info("shell command finished. status \(process.terminationStatus)")
                if !stderrOutput.isEmpty {
                    Logger.debug("stderr: \(stderrOutput)")
                }

                callback(process.terminationStatus, stderrOutput)
            } catch let error as NSError {
                Logger.error("shell command error: \(error.localizedDescription)")

                callback(numericCast(error.code), error.localizedDescription)
            } catch {
                Logger.error("shell command error: \(error.localizedDescription)")

                callback(-1, "unknown error: \(error.localizedDescription)")
            }
        }
    }

    static func runShellCommand(_ binary: String,
                                _ arguments: [String] ,
                                completion: @escaping ((Int32, String) -> Void)) {
        runShellCommand(binary, arguments) { code, stdout, stderr in
            completion(code, stderr)
        }
    }

    static func runShellCommand(_ binary: String,
                                _ arguments: [String],
                                fullCompletion: @escaping ((Int32, String, String) -> Void)) {
        let queue = DispatchQueue.global()
        let callback: (Int32, String, String) -> Void = { code, stdout, stderr in
            DispatchQueue.main.async {
                fullCompletion(code, stdout, stderr)
            }
        }
        queue.async {
            do {
                let process = Process()
                process.launchPath = "\(ConfigStore.shared.config.emacsInstallDir!)/\(binary)"
                process.arguments = arguments
                
                var env = ProcessInfo.processInfo.environment
                env["TERM"] = env["TERM"] ?? "xterm-256color"
                process.environment = env
                
                let stdoutPipe = Pipe()
                let stderrPipe = Pipe()
                process.standardOutput = stdoutPipe
                process.standardError = stderrPipe
                
                Logger.info("run command: \(process.launchPath ?? "") \((process.arguments ?? []).joined(separator: " "))")

                try process.run()
                process.waitUntilExit()
                
                let stdoutData = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
                let stdoutOutput = String(data: stdoutData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let stderrData = stderrPipe.fileHandleForReading.readDataToEndOfFile()
                let stderrOutput = String(data: stderrData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

                Logger.info("run command finished. status \(process.terminationStatus)")
                if !stdoutOutput.isEmpty {
                    Logger.debug("stdout: \(stdoutOutput)")
                }
                if !stderrOutput.isEmpty {
                    Logger.debug("stderr: \(stderrOutput)")
                }

                callback(process.terminationStatus, stdoutOutput, stderrOutput)
            } catch let error as NSError {
                Logger.error("run command error: \(error.localizedDescription)")

                callback(numericCast(error.code), "", error.localizedDescription)
            } catch {
                Logger.error("run command error: \(error.localizedDescription)")

                callback(-1, "", "unknown error: \(error.localizedDescription)")
            }
        }
    }

    static func displayError(_ action: String, _ code: Int32, _ msg: String) {
        Logger.error("\(action) error: \(msg)")

        let content = UNMutableNotificationContent()
        content.title = action.replacingOccurrences(of: "\\(.*\\)", with: "", options: .regularExpression)
        content.subtitle = "code \(code)"
        content.body = msg.lengthOfBytes(using: .utf8) > 0 ? msg : "unknown"
        content.sound = .default

        displayNotification(content)
    }
}
