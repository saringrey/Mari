import Foundation

/// VS Code-style zsh integration: a private ZDOTDIR whose rc files source the
/// user's real ones, then add an OSC 7 precmd hook so the terminal can track
/// the working directory. Nothing in the user's own configuration is modified.
public enum ZshIntegration {
    private static let version = "2"  // 2: Mari rename (MARI_USER_ZDOTDIR)

    public static func ensureInstalled() -> URL? {
        guard let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else { return nil }
        return install(to: support.appendingPathComponent("MariNative/terminal", isDirectory: true))
    }

    /// Installs the wrapper rc files into `parent/zsh`. Exposed for tests.
    public static func install(to parent: URL) -> URL? {
        let dir = parent.appendingPathComponent("zsh", isDirectory: true)
        let marker = dir.appendingPathComponent(".version")
        if (try? String(contentsOf: marker, encoding: .utf8)) == version { return dir }
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            for name in [".zshenv", ".zprofile", ".zlogin", ".zlogout"] {
                try userFileWrapper(name).write(to: dir.appendingPathComponent(name), atomically: true, encoding: .utf8)
            }
            try zshrc.write(to: dir.appendingPathComponent(".zshrc"), atomically: true, encoding: .utf8)
            try version.write(to: marker, atomically: true, encoding: .utf8)
            return dir
        } catch {
            return nil
        }
    }

    private static func userFileWrapper(_ name: String) -> String {
        """
        # Mari Native shell integration: load your real \(name), unchanged.
        if [[ -n "$MARI_USER_ZDOTDIR" ]]; then
          [[ -f "$MARI_USER_ZDOTDIR/\(name)" ]] && source "$MARI_USER_ZDOTDIR/\(name)"
        else
          [[ -f "$HOME/\(name)" ]] && source "$HOME/\(name)"
        fi
        """
    }

    private static let zshrc = """
    # Mari Native shell integration: your .zshrc, then OSC 7 cwd reporting.
    if [[ -n "$MARI_USER_ZDOTDIR" ]]; then
      [[ -f "$MARI_USER_ZDOTDIR/.zshrc" ]] && source "$MARI_USER_ZDOTDIR/.zshrc"
    else
      [[ -f "$HOME/.zshrc" ]] && source "$HOME/.zshrc"
    fi

    if [[ -z "$INSIDE_EMACS" && -o interactive ]]; then
      __mari_osc7_cwd() {
        local url_path=''
        {
          local i ch hexch LC_CTYPE=C LC_COLLATE=C LC_ALL= LANG=
          for ((i = 1; i <= ${#PWD}; ++i)); do
            ch="$PWD[i]"
            if [[ "$ch" =~ [/._~A-Za-z0-9-] ]]; then
              url_path+="$ch"
            else
              printf -v hexch "%02X" "'$ch"
              url_path+="%$hexch"
            fi
          done
        }
        printf '\\e]7;file://%s%s\\a' "$HOST" "$url_path"
      }
      autoload -Uz add-zsh-hook
      add-zsh-hook precmd __mari_osc7_cwd
    fi
    """
}