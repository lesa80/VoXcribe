import AppKit
import Foundation

@main struct Entry {
  static func main() {
    let args = CommandLine.arguments
    if args.dropFirst() == ["--check-screen-access"] {
      // Preflight only. Never request access or capture screen contents here.
      print(CGPreflightScreenCaptureAccess() ? "granted" : "not-granted")
      return
    }
    if args.dropFirst() == ["--check-update"] {
      Task.detached {
        do {
          let release = try await GitHubRelease.fetch()
          let installed = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
          print(try release.updateInfo(installed: installed ?? ""))
          exit(0)
        } catch let error as GitHubRelease.PublicQuotaExceeded {
          // Tools/update.sh may retry through the user's authenticated GitHub CLI.
          FileHandle.standardError.write(Data((error.localizedDescription + "\n").utf8))
          exit(75)
        } catch {
          FileHandle.standardError.write(Data((error.localizedDescription + "\n").utf8))
          exit(1)
        }
      }
      dispatchMain()
    }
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
