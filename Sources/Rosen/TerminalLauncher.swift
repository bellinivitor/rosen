import AppKit
import RosenCore

/// Abre o script de conexão num terminal externo.
protocol TerminalLauncher {
    var app: TerminalApp { get }
    func launch(script: URL) async throws
}

enum TerminalLaunchError: LocalizedError {
    case notInstalled(TerminalApp)
    case failed(TerminalApp, String)

    var errorDescription: String? {
        switch self {
        case .notInstalled(let app): return "O \(app.title) não está instalado. Escolha outro terminal nos Ajustes."
        case .failed(let app, let reason): return "Não foi possível abrir o \(app.title): \(reason)"
        }
    }
}

/// Warp e Terminal.app executam um `.command` aberto com eles (os dois declaram o tipo
/// `com.apple.terminal.shell-script` com papel Shell). Outros terminais podem precisar de outro caminho.
struct OpenCommandLauncher: TerminalLauncher {
    let app: TerminalApp

    func launch(script: URL) async throws {
        guard let appURL = app.applicationURL else { throw TerminalLaunchError.notInstalled(app) }
        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        do {
            _ = try await NSWorkspace.shared.open([script], withApplicationAt: appURL, configuration: config)
        } catch {
            throw TerminalLaunchError.failed(app, error.localizedDescription)
        }
    }
}

/// O Rex usa AppleScript para abrir uma aba já executando um comando.
struct RexLauncher: TerminalLauncher {
    let app = TerminalApp.rex

    // O script e o askpass estão neste Mac, mesmo quando o Rex exibe uma sessão remota.
    static let openTab = """
    on run argv
        set connectionCommand to quoted form of (item 1 of argv)
        tell application id "\(TerminalApp.rex.bundleIdentifier)"
            activate
            set activeSession to current session
            if activeSession is not missing value then
                if not (remote of activeSession) then
                    run command connectionCommand in activeSession
                    return
                end if
            end if
            new session running connectionCommand
            return
        end tell
    end run
    """

    func launch(script: URL) async throws {
        guard app.isInstalled else { throw TerminalLaunchError.notInstalled(app) }
        // A primeira execução pode aguardar a permissão de Automação do macOS.
        try await Task.detached {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
            process.arguments = ["-e", Self.openTab, script.path]
            process.standardOutput = FileHandle.nullDevice
            let errors = Pipe()
            process.standardError = errors
            do {
                try process.run()
            } catch {
                throw TerminalLaunchError.failed(app, error.localizedDescription)
            }
            let data = errors.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            guard process.terminationStatus == 0 else {
                let reason = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
                if reason.contains("(-1743)") {
                    throw TerminalLaunchError.failed(app, "Permita que o Rosen controle o Rex em Ajustes do Sistema → Privacidade e Segurança → Automação.")
                }
                throw TerminalLaunchError.failed(app, reason.isEmpty ? "Falha ao abrir a aba." : reason)
            }
        }.value
    }
}

extension TerminalApp {
    var applicationURL: URL? {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleIdentifier)
    }

    var isInstalled: Bool { applicationURL != nil }

    var launcher: TerminalLauncher {
        switch self {
        case .rex: return RexLauncher()
        case .warp, .terminal: return OpenCommandLauncher(app: self)
        }
    }

    static var installed: [TerminalApp] { allCases.filter(\.isInstalled) }

    // MARK: Preferência

    static let preferenceKey = "preferredTerminal"

    /// Terminal escolhido nos Ajustes; sem escolha, o Warp se estiver instalado.
    static var preferred: TerminalApp {
        if let raw = UserDefaults.standard.string(forKey: preferenceKey), let app = TerminalApp(rawValue: raw), app.isInstalled {
            return app
        }
        return TerminalApp.warp.isInstalled ? .warp : .terminal
    }
}
