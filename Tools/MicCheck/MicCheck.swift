import AVFoundation
import SwiftUI

#if !MICROPHONE_TEST
  #error("Build with Tools/test-microphone.sh to use isolated temporary storage.")
#endif

@MainActor final class Check: ObservableObject {
  @Published var running = false
  @Published var working = false
  @Published var seconds = 0.0
  @Published var level = -90
  @Published var noise: Int?
  @Published var activity = "Ожидание речи"
  @Published var message = ""
  @Published var devices = Device.list(input: true)
  @Published var selected = Device.list(input: true).first?.id ?? 0
  private var recorder: Recorder?
  private var test: Task<Void, Never>?
  private var levels = [[Int]](repeating: [], count: 4)
  private var events = [String]()
  private var clips = [AudioClip]()
  private var active = false
  private let durations = [12, 24, 60, 72]
  let prompts = ["Послушаем фон", "Скажите тихо", "Проверим паузу", "Обычным голосом"]
  let details = [
    "Не говорите. Оставьте привычный шум в комнате. Можно немного попечатать.",
    "«Сегодня мы проверяем, как слышно мой голос». Повторите фразу тихо дважды.",
    "Помолчите. Можно пошуршать бумагой. Ждём остановки через 30 секунд без речи.",
    "«Завтра в десять часов состоится встреча». Произнесите дважды для сравнения.",
  ]
  var phase: Int { durations.firstIndex(where: { Double($0) > seconds }) ?? 3 }
  var left: Int { max(0, durations[phase] - Int(seconds)) }
  private func log(_ text: String) {
    print(text)
    fflush(stdout)
  }
  func start() {
    guard !working, let device = devices.first(where: { $0.id == selected }) else { return }
    log("Request: status=" + String(AVCaptureDevice.authorizationStatus(for: .audio).rawValue))
    working = true
    message = "Ожидаем доступ к микрофону…"
    test = Task {
      defer {
        stopInput()
        working = false
        test = nil
      }
      do {
        guard await AVCaptureDevice.requestAccess(for: .audio) else {
          throw Failure(
            "Нет разрешения. Откройте «Конфиденциальность и безопасность» → «Микрофон» и разрешите доступ для VoXcribe Signal Test."
          )
        }
        try Task.checkCancellation()
        let rec = try Recorder(destination: Recorder.recovery, automatic: true)
        recorder = rec
        rec.resume()
        try rec.enable(0, device: device)
        running = true
        levels = [[Int]](repeating: [], count: 4)
        clips = []
        active = false
        events = []
        noise = nil
        seconds = 0
        activity = "Ожидание речи"
        message = ""
        log("START " + device.name)
        var previous = -1
        while rec.seconds < 72 {
          try await Task.sleep(nanoseconds: 60_000_000)
          seconds = rec.seconds
          let status = rec.automaticStatus(directory: Recorder.recovery)
          let (rms, error) = rec.levels()
          if let error { throw Failure(error) }
          if seconds > 4 && rec.stalled(0, since: 0) { throw Failure("Микрофон не передаёт звук.") }
          level = Int((20 * log10(max(0.000032, rms[0]))).rounded())
          if seconds > 0.3 { levels[phase].append(level) }
          noise = status.noiseDB
          if previous != phase {
            log("phase \(phase) t=\(Int(seconds)) noise=\(noise ?? -100)")
            previous = phase
          }
          if (status.duration != nil) != active {
            active.toggle()
            let item = String(format: "%.1f с — ", seconds) + (active ? "старт" : "стоп")
            log(item)
            events.append(item)
          }
          clips += status.finished
          if active {
            activity = "Идёт запись · \(max(0,30-status.silence)) с до остановки"
          } else {
            activity = status.checking ? "Проверяем речь" : "Ожидание речи"
          }
        }
        try rec.close()
        clips += rec.automaticStatus(directory: Recorder.recovery).finished
        running = false
        recorder = nil
        message = "Микрофон выключен. Проверяем фрагменты…"
        var confirmed = 0
        for clip in clips {
          if try await clip.verifier.verify(clip.folder) { confirmed += 1 }
        }
        var lines = [String]()
        for (i, values) in levels.enumerated() where !values.isEmpty {
          let v = values.sorted()
          log("phase \(i) median=\(v[v.count/2]) p90=\(v[v.count*9/10]) max=\(v.last!)")
          lines.append(
            ["Фон", "Тихая речь", "Пауза", "Обычная речь"][i] + "   " + String(v[v.count * 9 / 10])
              + " дБFS")
        }
        let rows = try await Replay().results(rec.measured)
        log("DONE clips=\(clips.count) confirmed=\(confirmed)")
        if levels.flatMap({ $0 }).max() ?? -90 <= -89 {
          message = "Вход не передал слышимого сигнала. Проверьте микрофон."
        } else {
          message =
            "Без VAD   →   Silero VAD\n" + rows.joined(separator: "\n") + "\n"
            + (events.isEmpty ? "Срабатываний нет" : events.joined(separator: "  ·  "))
            + "\nПодтверждено фрагментов с речью: \(confirmed) из \(clips.count)"
        }
      } catch is CancellationError {
        message = "Проверка остановлена."
        log("Stopped")
      } catch {
        message = error.localizedDescription
        log("Error " + message)
      }
    }
  }
  func stopInput() {
    recorder?.pause()
    recorder = nil
    running = false
    if FileManager.default.fileExists(atPath: Recorder.recovery.path) {
      do { try FileManager.default.removeItem(at: Recorder.recovery) } catch {
        message = "Не удалён временный каталог " + Recorder.recovery.path
        log(message)
      }
    }
  }
  func cancel() {
    test?.cancel()
    if !working { stopInput() }
  }
}
struct CheckView: View {
  @StateObject var check = Check()
  func logState() {
    print(
      "Visible, devices", check.devices.count, "selected", check.selected, "permission",
      AVCaptureDevice.authorizationStatus(for: .audio).rawValue)
    fflush(stdout)
  }
  var body: some View {
    VStack(spacing: 17) {
      if check.running {
        HStack {
          Label(check.activity, systemImage: "mic.fill").foregroundStyle(.blue)
          Spacer()
          Text("Фон " + (check.noise.map { String($0) } ?? "…") + " дБFS")
        }
        ProgressView(value: min(72, check.seconds), total: 72)
        Text(check.prompts[check.phase]).font(.title.bold())
        Text(check.details[check.phase]).font(.system(size: 18)).multilineTextAlignment(.center)
          .frame(height: 54)
        Text("\(check.left) с").font(.system(size: 40, weight: .medium, design: .rounded))
          .monospacedDigit()
        HStack {
          ProgressView(value: Double(min(90, max(0, 90 + check.level))), total: 90)
          Text("\(check.level) дБFS").monospacedDigit().frame(width: 85)
        }
        Button("Остановить") { check.cancel() }
      } else {
        Image(systemName: "waveform.badge.mic").font(.system(size: 42)).foregroundStyle(.blue)
        Text("Проверка Silero VAD").font(.title.bold())
        Picker("Микрофон", selection: $check.selected) {
          ForEach(check.devices) { Text($0.name).tag($0.id) }
        }.disabled(check.working)
        if check.message.isEmpty {
          Text(
            "72 секунды. Сравним оба алгоритма на одном сигнале. Сначала послушаем фон, затем попросим говорить тихо, сделать паузу и повторить фразу обычным голосом. Следуйте подсказкам на экране."
          ).font(.body)
        } else {
          Text(check.message).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
        }
        Text(
          "Звук обрабатывается локально и удаляется после сравнения. В отчёте ✓ означает принятую запись, × — отклонённую, прочерк — отсутствие запуска."
        ).foregroundStyle(.secondary)
        Button("Начать проверку") { check.start() }.buttonStyle(.borderedProminent).controlSize(
          .large
        ).disabled(check.working || check.selected == 0)
      }
    }.task {
      if CommandLine.arguments.contains("--fixture") {
        do {
          try await runFixture()
          print("FIXTURE PASSED")
          exit(0)
        } catch {
          print("FAILED", error)
          exit(1)
        }
      }
      logState()
      guard AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined else { return }
      try? await Task.sleep(nanoseconds: 650_000_000)
      if !Task.isCancelled { check.start() }
    }.padding(28).frame(width: 555).frame(minHeight: 382).onDisappear { check.cancel() }
  }
}
@main struct MicCheck: App {
  var body: some Scene {
    Window("VoXcribe · Сравнение с Silero VAD", id: "check") {
      CheckView().onAppear { NSApplication.shared.activate(ignoringOtherApps: true) }
    }.windowResizability(.contentSize).windowLevel(.floating)
  }
}

/// Smoke-test the exact replay path without opening the input device.
private func runFixture() async throws {
  let source = try await Media(URL(fileURLWithPath: CommandLine.arguments.last!))
  let reader = try PCMReader(source, source.tracks[0], sampleRate: 48000)
  var speech = [Float]()
  while let packet = try reader.packet() { speech += packet }
  let root = Recorder.recovery
  defer { try? FileManager.default.removeItem(at: root) }
  var frames = [Frame]()
  for tick in 0..<7200 {
    var data = [Float](repeating: 0, count: 480)
    let i = (tick % 1200) * 480
    if ((1200..<2400).contains(tick) || tick >= 6000) && i + 480 <= speech.count {
      data = speech[i..<(i + 480)].map { $0 * (tick < 2400 ? Float(0.03) : 1) }
    }
    let rms = sqrt(data.reduce(Float(0)) { $0 + $1 * $1 } / 480)
    frames.append(
      Frame(data: data.withUnsafeBytes { Data($0) }, time: Double(tick) / 100, rms: rms))
  }
  let rows = try await Replay().results(frames)
  guard rows.count == 4, rows[0].hasSuffix("—"), rows[1].hasSuffix("✓"), rows[2].hasSuffix("—"),
    rows[3].hasSuffix("✓")
  else {
    throw Failure("Ошибка проверки сравнения VAD")
  }
}
