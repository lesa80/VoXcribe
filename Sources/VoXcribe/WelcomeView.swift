import SwiftUI

extension SpeechModel {
  fileprivate var purpose: String {
    switch self {
    case .giga: return "Распознаёт русскую речь и проверяет слова при автозаписи."
    case .vad: return "Находит голос для автозаписи. Требуется GigaAM-v4."
    case .turbo: return "Быстрая расшифровка с автоматическим определением языка."
    case .large: return "Полная многоязычная модель для задач, где важнее точность."
    }
  }
  fileprivate var symbol: String {
    switch self {
    case .giga: return "waveform"
    case .vad: return "waveform.badge.mic"
    case .turbo: return "bolt.fill"
    case .large: return "globe"
    }
  }
  fileprivate var tint: Color {
    switch self {
    case .giga: return .blue
    case .vad: return .purple
    case .turbo: return .orange
    case .large: return .teal
    }
  }
}

struct WelcomeView: View {
  @ObservedObject var job: Transcription
  let setup: ModelSetup
  private var total: Int64 {
    let pending = job.pendingSetup
    return job.models.filter { pending.contains($0.id) }.reduce(0) { $0 + $1.size }
  }
  private var finished: Bool {
    !setup.selection.isEmpty && job.pendingSetup.isEmpty
  }

  private func option(_ item: ModelInfo, small: Bool) -> some View {
    let model = item.id
    let selected = item.installed || setup.selection.contains(model)
    let content = HStack(spacing: small ? 9 : 13) {
      if !small {
        Image(systemName: model.symbol).font(.system(size: 19, weight: .medium))
          .foregroundStyle(model.tint).frame(width: 40, height: 40)
          .background(model.tint.opacity(0.11), in: Circle())
      }
      VStack(alignment: .leading, spacing: 4) {
        HStack(alignment: .firstTextBaseline) {
          Text(model.title).font(.headline)
          Spacer(minLength: 4)
          Text(bytesText(item.size))
            .font(.callout.monospacedDigit()).foregroundStyle(.secondary).fixedSize()
        }
        Text(model.purpose).font(.callout).foregroundStyle(.secondary)
          .fixedSize(horizontal: false, vertical: true)
      }
      Image(systemName: selected ? "checkmark.circle.fill" : "circle")
        .font(.system(size: 20))
        .foregroundStyle(
          item.installed
            ? Color.green : selected ? Color.accentColor : Color.secondary.opacity(0.45))
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(.vertical, small ? 10 : 13).contentShape(Rectangle())
    return Group {
      if item.installed {
        content.help("Установлена").accessibilityValue("Установлена")
      } else {
        Button {
          job.setup?.set(model, enabled: !selected)
        } label: {
          content
        }
        .buttonStyle(.plain).disabled(job.download != nil)
        .accessibilityAddTraits(selected ? .isSelected : [])
      }
    }
  }

  @ViewBuilder private var controls: some View {
    if let transfer = job.download {
      HStack {
        Text(transfer.model.title).font(.headline)
        Spacer()
        Button("Продолжить в фоне") { job.setup = nil }.actionStyle()
          .help("Продолжить загрузку и открыть VoXcribe")
      }
      TransferView(transfer: transfer, stage: job.downloadStage) { job.cancelDownload() }
    } else {
      if let notice = job.modelNotice, notice.error, setup.selection.contains(notice.id) {
        Text(notice.id.title + " · " + notice.text).font(.callout).foregroundStyle(.red)
          .lineLimit(3).help(notice.text)
      }
      HStack {
        if finished {
          Label("Модели установлены", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
          Spacer()
          Button("Готово") { job.setup = nil }.actionStyle(.accentColor).keyboardShortcut(
            .defaultAction)
        } else {
          Button(setup.fromSettings ? "Назад" : "Позже") { job.setup = nil }.actionStyle()
            .keyboardShortcut(.cancelAction)
          Spacer()
          Button {
            job.installSetup()
          } label: {
            Label(
              total == 0 ? "Скачать" : "Скачать · " + bytesText(total),
              systemImage: "arrow.down.circle")
          }.actionStyle(.accentColor).disabled(total == 0).keyboardShortcut(.defaultAction)
        }
      }.controlSize(.large)
    }
  }

  var body: some View {
    GeometryReader { geometry in
      let small = geometry.size.width < 570
      VStack(spacing: 0) {
        ScrollView {
          VStack(alignment: .leading, spacing: small ? 12 : 18) {
            HStack(spacing: 12) {
              Image(nsImage: NSApp.applicationIconImage).resizable().frame(
                width: small ? 48 : 64, height: small ? 48 : 64)
              VStack(alignment: .leading, spacing: 4) {
                Text(
                  job.models.allSatisfy(\.installed) ? "Все модели установлены" : "Выберите модели"
                ).font(small ? .title2.bold() : .title.bold())
                Text(
                  setup.fromSettings
                    ? "Зелёной галочкой отмечены установленные модели."
                    : "Распознавание работает на этом Mac. Запись и импорт доступны сразу."
                )
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
              }
            }
            VStack(spacing: 0) {
              ForEach(ModelSetup.order) { model in
                if let item = job.models.first(where: { $0.id == model }) {
                  if model != ModelSetup.order.first { Divider() }
                  option(item, small: small)
                }
              }
            }.padding(.horizontal, small ? 14 : 18).settingsPanel()
            Text("Управление моделями доступно в разделе «Настройки» → «Транскрибация».")
              .font(.callout).foregroundStyle(.secondary).fixedSize(
                horizontal: false, vertical: true)
          }
          .padding(.horizontal, 18).padding(.vertical, small ? 14 : 20)
          .frame(maxWidth: 652).frame(maxWidth: .infinity)
        }.scrollBounceBehavior(.basedOnSize)
        VStack(alignment: .leading, spacing: 8) { controls }
          .padding(.horizontal, 18).padding(.bottom, 18).padding(.top, 8)
          .frame(maxWidth: 652)
      }.frame(maxWidth: .infinity, maxHeight: job.download == nil ? 510 : 555)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(
          LinearGradient(
            colors: [.blue.opacity(0.08), .teal.opacity(0.04), .purple.opacity(0.08)],
            startPoint: .topLeading, endPoint: .bottomTrailing))
    }
  }
}
