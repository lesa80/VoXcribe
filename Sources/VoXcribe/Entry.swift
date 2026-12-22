import AppKit
import Foundation

@main struct Entry {
  static func main() {
    let args = CommandLine.arguments
    if args.count > 1 && ["--asr", "--asr-server"].contains(args[1]) {
      Task.detached {
        do {
          try await worker(args)
          exit(0)
        } catch {
          try? Message(error: error.localizedDescription).send()
          exit(1)
        }
      }
      dispatchMain()
    }
    signal(SIGPIPE, SIG_IGN)
    if Bundle.main.bundleIdentifier == "app.voxcribe.macos" {
      SettingsMigration.run()
    }
    launch()
  }
}
