import SwiftUI

@MainActor final class ImportJob: ObservableObject {
  let plans: [MediaImport.Plan]
  var sources: [URL] { plans.map(\.source.id) }
  let folder: URL
  @Published var index = 0
  @Published var progress: MediaImport.Progress?
  @Published private(set) var cancelling = false
  var task: Task<Void, Never>?

  init(_ plans: [MediaImport.Plan], folder: URL) {
    self.plans = plans
    self.folder = folder
  }

  func cancel() {
    cancelling = true
    task?.cancel()
  }
}

struct ImportStatus: View {
  @ObservedObject var job: ImportJob

  var body: some View {
    let plan = job.plans[job.index]
    let source = plan.source.id
    let progress = job.progress
    let title = plan.original ? (plan.copyOriginal ? "Копируем файл" : "Добавляем файл") : "Конвертация в " + plan.format
    HStack(spacing: 14) {
      VStack(alignment: .leading, spacing: 6) {
        HStack(spacing: 6) {
          Text(job.cancelling ? "Отменяем импорт…" : title).font(.headline)
          if job.plans.count > 1 { Text("\(job.index + 1) из \(job.plans.count)") }
          Spacer(minLength: 0)
          if let progress {
            if let duration = progress.duration {
              Text("\(Int(min(99, 100 * progress.seconds / duration))) %").monospacedDigit()
            } else { Text(clockText(progress.seconds)).monospacedDigit() }
          }
        }
        Text(source.lastPathComponent).lineLimit(1).truncationMode(.middle)
          .foregroundStyle(.secondary).help(source.path)
        if let progress, let duration = progress.duration {
          ProgressView(value: min(0.999, progress.seconds / duration))
        } else { ProgressView().progressViewStyle(.linear) }
      }
      Button("Отменить") { job.cancel() }.actionStyle().fixedSize().disabled(job.cancelling)
    }.padding(.horizontal, 18).padding(.vertical, 12)
      .background(Color.accentColor.opacity(0.08))
      .help("Конвертированные копии сохраняются в \(job.folder.path). Исходные файлы остаются на месте.")
  }
}
