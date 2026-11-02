import AppKit

/// Bringt den Nutzer in die Session: Desktop-App per Deep-Link, Terminals per AppleScript.
enum Jump {
    static func to(_ s: Session) -> String? {
        if let host = s.hostId, !host.isEmpty, s.isDesktop {
            if let url = URL(string: "claude://claude.ai/epitaxy/\(host)") {
                NSWorkspace.shared.open(url)
                return nil
            }
        }
        let bundle = s.env["bundle"] ?? ""
        let tty = s.env["tty"] ?? ""
        if let pane = s.env["tmux"], !pane.isEmpty {
            run("/usr/bin/env", ["tmux", "switch-client", "-t", pane])
            run("/usr/bin/env", ["tmux", "select-window", "-t", pane])
        }
        switch bundle {
        case "com.microsoft.VSCode", "com.microsoft.VSCodeInsiders", "com.vscodium", "com.todesktop.230313mzl4w4u92", "com.exafunction.windsurf":
            // Editoren holen das Fenster des Projektordners nach vorn, wenn es offen ist, sonst oeffnen sie es.
            if let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundle) {
                let cfg = NSWorkspace.OpenConfiguration()
                cfg.activates = true
                NSWorkspace.shared.open([URL(fileURLWithPath: s.cwd)], withApplicationAt: appURL, configuration: cfg)
                return nil
            }
            return "Editor \(bundle) nicht gefunden."
        case "com.apple.Terminal":
            return appleScript(terminalScript(tty: tty))
        case "com.googlecode.iterm2":
            return appleScript(itermScript(tty: tty))
        default:
            if !bundle.isEmpty, let app = NSRunningApplication.runningApplications(withBundleIdentifier: bundle).first {
                app.activate(options: [.activateIgnoringOtherApps])
                return nil
            }
            if !bundle.isEmpty, let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundle) {
                NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
                return nil
            }
            return "Kein Weg in diese Session bekannt (kein Terminal, keine Desktop-App)."
        }
    }

    private static func terminalScript(tty: String) -> String {
        """
        tell application "Terminal"
            activate
            repeat with w in windows
                repeat with t in tabs of w
                    if tty of t is "\(tty)" then
                        set selected of t to true
                        set index of w to 1
                        set frontmost of w to true
                        return "ok"
                    end if
                end repeat
            end repeat
        end tell
        return "notfound"
        """
    }

    private static func itermScript(tty: String) -> String {
        """
        tell application "iTerm2"
            activate
            repeat with w in windows
                repeat with t in tabs of w
                    repeat with s in sessions of t
                        if tty of s is "\(tty)" then
                            select s
                            select t
                            select w
                            return "ok"
                        end if
                    end repeat
                end repeat
            end repeat
        end tell
        return "notfound"
        """
    }

    private static func appleScript(_ src: String) -> String? {
        var err: NSDictionary?
        let script = NSAppleScript(source: src)
        let result = script?.executeAndReturnError(&err)
        if let e = err { return "AppleScript: \(e[NSAppleScript.errorMessage] ?? "Fehler")" }
        if result?.stringValue == "notfound" { return "Das Terminal-Fenster dieser Session ist nicht mehr offen." }
        return nil
    }

    @discardableResult
    private static func run(_ path: String, _ args: [String]) -> Int32 {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = args
        p.standardOutput = nil; p.standardError = nil
        do { try p.run(); p.waitUntilExit(); return p.terminationStatus } catch { return -1 }
    }
}
