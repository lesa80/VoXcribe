import SwiftUI

struct ModelInfo: Identifiable {
  let id: SpeechModel
  let installed: Bool
  let hasFolder: Bool
  let size: Int64
  let updated: Date?
  var path: String {
    return (id.folder.path as NSString).abbreviatingWithTildeInPath
  }
  init(_ model: SpeechModel) {
    id = model
    installed = model.installed
    hasFolder = (try? model.folder.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true
    var count: Int64 = 0
    var newest: Date?
    let keys: Set<URLResourceKey> = [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey]
    if installed,
      let files = FileManager.default.enumerator(
        at: model.folder, includingPropertiesForKeys: Array(keys), options: .skipsHiddenFiles)
    {
      for case let url as URL in files {
        guard let attrs = try? url.resourceValues(forKeys: keys), attrs.isRegularFile == true else {
          continue
        }
        count += Int64(attrs.fileSize ?? 0)
        if let date = attrs.contentModificationDate { newest = max(newest ?? date, date) }
      }
    }
    size = installed ? count : ModelAsset.list(model).reduce(Int64(0)) { $0 + $1.bytes }
    updated = newest
  }
}

final class ModelTransfer: @unchecked Sendable {
  let time = ProcessingTime()
  let model: SpeechModel
  init(_ model: SpeechModel) { self.model = model }
  private var received: Int64 = 0
  var bytes: Int64 { lock.withLock { received } }
  private let lock = NSLock()
  private var samples: [(time: Double, bytes: Int64)] = [(0, 0)]

  func receive(_ count: Int64) {
    let now = time.seconds
    lock.withLock {
      received = count
      if let last = samples.last, now - last.time >= 0.25 {
        samples.append((now, count))
        samples.removeAll { now - $0.time > 6 }
      }
    }
  }
  var rate: Double {
    lock.withLock {
      let now = time.seconds
      guard let base = samples.first(where: { now - $0.time <= 6 }) else { return 0 }
      return Double(received - base.bytes) / max(0.25, now - base.time)
    }
  }
}

func bytesText(_ count: Int64) -> String {
  ByteCountFormatter.string(fromByteCount: count, countStyle: .file)
}

struct TransferView: View {
  let transfer: ModelTransfer
  let stage: ModelStore.Stage
  let cancel: () -> Void
  var body: some View {
    TimelineView(.periodic(from: .now, by: 0.5)) { _ in
      let bytes = transfer.bytes
      let speed = transfer.rate
      VStack(alignment: .leading, spacing: 6) {
        HStack {
          switch stage {
          case .checking: Text("Проверка файлов…")
          case .preparing: Text(transfer.model == .tiny ? "Распаковка TinyASR…" : "Подготовка Core ML…")
          case .downloading(let total): Text(bytesText(bytes) + " из " + bytesText(total))
          }
          Spacer()
          Label(durationText(transfer.time.seconds), systemImage: "timer").help("Прошло времени")
          Button(action: cancel) { Image(systemName: "xmark") }
            .actionStyle(icon: true).help("Отменить загрузку").accessibilityLabel(
              "Отменить загрузку")
        }
        if case .downloading(let total) = stage {
          ProgressView(value: Double(min(total, bytes)), total: Double(total))
          HStack {
            Text(speed > 0 ? bytesText(Int64(speed)) + "/с" : "Ожидание…")
            Spacer()
            Text(
              speed > 0 && total > bytes && bytes >= min(5_000_000, total / 10)
                ? "Ещё ≈ " + durationText(ceil(Double(total - bytes) / speed)) : "Оценка времени…")
          }.foregroundStyle(.secondary)
        } else {
          ProgressView().progressViewStyle(.linear)
        }
      }.font(.callout.monospacedDigit())
    }
  }
}

struct ModelPicker: View {
  @ObservedObject var job: Transcription
  var manage = false
  @AppStorage("tinyLanguage") private var tinyLanguage = "ru"

  private func confirmRemoval(_ model: SpeechModel) {
    let alert = NSAlert()
    alert.messageText = "Удалить \(model.title)?"
    alert.informativeText =
      "Папка модели будет перемещена в Корзину. Записи и тексты сохранятся."
      + (model.automatic ? " Для автозаписи понадобится снова загрузить модель." : "")
    alert.addButton(withTitle: "Отмена").keyEquivalent = "\u{1b}"
    alert.addButton(withTitle: "В Корзину").hasDestructiveAction = true
    alert.window.level = .modalPanel
    if alert.runModal() == .alertSecondButtonReturn { job.removeModel(model) }
  }

  private func icon(
    _ name: String, _ title: String, blocked: String? = nil,
    action: @escaping () -> Void
  ) -> some View {
    let button = Button(action: action) { Image(systemName: name).frame(width: 16, height: 19) }
    return button.actionStyle(icon: true).help(blocked ?? title).accessibilityLabel(title)
      .disabled(blocked != nil)
  }

  private func row(_ item: ModelInfo) -> some View {
    let model = item.id
    let selected = item.installed && job.selectedModel == model
    let reason = job.unavailableReason(model)
    return VStack(alignment: .leading, spacing: 4) {
      HStack(spacing: 6) {
        if model == .vad {
          Image(systemName: "waveform.badge.mic").foregroundStyle(.purple).frame(width: 18)
          Text(model.title).font(.headline)
        } else {
          Button {
            if item.installed {
              job.engine = model.rawValue
            } else {
              job.install(model, select: true)
            }
          } label: {
            HStack(spacing: 7) {
              Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                .foregroundStyle(selected ? Color.accentColor : Color.secondary.opacity(0.5))
                .font(.system(size: 17))
              Text(model.title).font(.headline).fixedSize(horizontal: false, vertical: true)
            }.frame(minHeight: manage ? 34 : nil).contentShape(Rectangle())
          }.buttonStyle(.plain)
            .disabled(job.phase == .running || (!item.installed && reason != nil))
            .accessibilityAddTraits(selected ? .isSelected : [])
            .help(item.installed ? "Выбрать для ручного распознавания" : "Скачать и выбрать")
        }
        Spacer(minLength: 0)
        if manage {
          if !item.installed && job.download?.model != model {
            Button("Скачать") { job.install(model) }.actionStyle()
              .disabled(reason != nil).help(reason ?? "Скачать " + model.title)
              .fixedSize()
          }
          if item.installed || item.hasFolder {
            Menu {
              Button("Показать в Finder") {
                NSWorkspace.shared.activateFileViewerSelecting([model.folder])
              }
              if item.installed {
                Button("Проверить и обновить") { job.install(model) }.disabled(reason != nil)
              }
              Divider()
              Button("Удалить модель…", role: .destructive) { confirmRemoval(model) }.disabled(reason != nil)
            } label: {
              Image(systemName: "ellipsis")
            }.menuStyle(.button).menuIndicator(.hidden).actionStyle(icon: true)
              .help(reason ?? "Действия с моделью").accessibilityLabel("Действия с моделью " + model.title)
          }
        } else if item.installed {
          icon("folder", "Показать в Finder") {
            NSWorkspace.shared.activateFileViewerSelecting([model.folder])
          }
        } else if job.download?.model != model {
          icon("icloud.and.arrow.down", "Скачать \(model.title)", blocked: reason) {
            job.install(model, select: true)
          }
        }
      }
      if manage {
        Text(model.purpose).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
      }
      if let transfer = job.download, transfer.model == model {
        TransferView(transfer: transfer, stage: job.downloadStage) { job.cancelDownload() }
      } else if item.installed {
        HStack(spacing: 5) {
          Text(bytesText(item.size))
          if let date = item.updated {
            Text(
              "· Обновлено " + date.formatted(.dateTime.day().month(.abbreviated).hour().minute())
            )
            .help("Последнее изменение файлов на Mac · " + date.formatted())
          }
        }.font(manage ? .callout : .caption).foregroundStyle(.secondary).help(model.folder.path)
        if !manage {
          Text(item.path).font(.caption).foregroundStyle(.secondary)
            .lineLimit(1).truncationMode(.middle).help(model.folder.path)
        }
      } else {
        Text(
          item.hasFolder
            ? "Неполная установка · Скачать недостающие файлы"
            : "Не установлена · Скачать " + bytesText(item.size)
        ).font(manage ? .callout : .caption).foregroundStyle(.secondary)
      }
      if let note = job.modelNotice, note.id == model {
        Text(note.text).font(.callout).foregroundStyle(note.error ? Color.red : Color.secondary)
          .fixedSize(horizontal: false, vertical: true)
      }
    }
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      ForEach(job.models.filter { manage || $0.id != .vad }) { item in
        if item.id != .giga { Divider() }
        row(item)
      }
      if job.selectedModel == .tiny || (manage && job.models.contains { $0.id == .tiny && $0.installed }) {
        Divider()
        Picker("Язык TinyASR", selection: $tinyLanguage) {
          Text("Русский").tag("ru")
          Text("Английский").tag("en")
          Text("Украинский").tag("uk")
        }.disabled(job.phase == .running)
      }
    }.onAppear { job.refreshModels() }
  }
}

struct ProcessingEstimate: View {
  @ObservedObject var job: Transcription
  var body: some View {
    TimelineView(.periodic(from: .now, by: 1)) { _ in
      let elapsed = job.processing?.seconds ?? 0
      if let load = job.loadSeconds, job.progress > 0, let media = job.media {
        let wall = max(0.001, elapsed - load)
        let rate = media.duration * Double(job.ids.count) * job.progress / wall
        let remaining = wall * (1 - job.progress) / job.progress
        Text(String(format: "%.1f×", rate) + "  ·  Ещё ≈ " + durationText(max(1, ceil(remaining))))
          .monospacedDigit().help("Скорость относительно длительности аудио")
      } else if job.progress < 0 {
        let last = UserDefaults.standard.double(forKey: "modelLoad." + job.engine)
        Text(
          last > elapsed
            ? "Ещё ≈ " + durationText(ceil(last - elapsed)) : "Модель на диске · Оцениваем время…"
        )
        .help("Оценка по предыдущей подготовке модели на этом Mac")
      }
    }.font(.callout).foregroundStyle(.secondary)
  }
}
