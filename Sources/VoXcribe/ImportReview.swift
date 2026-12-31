import SwiftUI

struct ImportReview: Identifiable {
  let id = UUID()
  let sources: [URL]
  let folder: URL
  let adding: Bool
}

struct ImportReviewSheet: View {
  let review: ImportReview
  @ObservedObject var job: Transcription
  @ViewState private var entries: [Entry] = []

  private struct Entry: Identifiable {
    let id = UUID()
    let source: URL
    var plan: MediaImport.Plan?
    var frames = [Int: CGImage]()
    var issue: String?
    var included = true
  }

  private var selected: [MediaImport.Plan] {
    entries.filter(\.included).compactMap(\.plan)
  }

  var body: some View {
    let plans = selected
    let ready = entries.count == review.sources.count && !plans.isEmpty && !plans.contains { $0.tracks.isEmpty }
    let copies = !plans.isEmpty
    let videoOnly = ready && plans.allSatisfy { $0.audio == 0 }
    VStack(alignment: .leading, spacing: 12) {
      HStack {
        Label("Импорт", systemImage: "square.and.arrow.down").font(.title2.bold())
        Spacer()
        if review.sources.count > 1 {
          Text("Файлов выбрано · \(plans.count) из \(review.sources.count)").foregroundStyle(.secondary)
        }
      }
      Text("Отметьте дорожки, которые хотите сохранить. Исходные файлы останутся на месте.")
        .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
      Divider()
      ScrollView {
        VStack(alignment: .leading, spacing: 14) {
          ForEach($entries) { $entry in
            VStack(alignment: .leading, spacing: 12) {
              HStack(alignment: .top) {
                if review.sources.count > 1 && entry.plan != nil {
                  Toggle("Импортировать " + entry.source.lastPathComponent, isOn: $entry.included)
                    .labelsHidden().toggleStyle(.checkbox)
                }
                VStack(alignment: .leading, spacing: 4) {
                  Text(verbatim: entry.source.lastPathComponent).font(.headline).lineLimit(2)
                    .truncationMode(.middle).help(entry.source.path)
                  if let plan = entry.plan {
                    Text([plan.duration.map(clockText), bytesText(Int64(plan.source.size))]
                      .compactMap { $0 }.joined(separator: "  ·  ")).foregroundStyle(.secondary)
                  }
                }
              }
              if let issue = entry.issue {
                Label(issue, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                  .fixedSize(horizontal: false, vertical: true)
              } else if entry.included, let binding = Binding($entry.plan) {
                ImportTrackList(plan: binding, frames: entry.frames)
              }
            }.padding(14).frame(maxWidth: .infinity, alignment: .leading)
              .background(Color.secondary.opacity(0.09), in: RoundedRectangle(cornerRadius: 14))
          }
          if entries.count < review.sources.count {
            HStack {
              ProgressView().controlSize(.small)
              Text("Читаем дорожки · " + review.sources[entries.count].lastPathComponent)
                .lineLimit(1).truncationMode(.middle)
            }.padding(12)
          }
        }.padding(.trailing, 8)
      }.frame(minHeight: 0, maxHeight: .infinity)
      Divider()
      if copies {
        if plans.allSatisfy(\.original) {
          Text("Для копирования · " + bytesText(plans.reduce(Int64(0)) { $0 + Int64($1.source.size) }))
            .foregroundStyle(.secondary)
        } else { Text("Размер результата зависит от выбранных дорожек и сжатия.").foregroundStyle(.secondary) }
        Label((review.folder.path as NSString).abbreviatingWithTildeInPath, systemImage: "folder")
          .foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle).help(review.folder.path)
      }
      HStack {
        Spacer(minLength: 0)
        Button("Отмена") { job.importReview = nil }.actionStyle().keyboardShortcut(.cancelAction)
        Button(videoOnly ? "Сохранить" : "Импортировать") {
          job.confirmImport(review, plans: plans)
        }.actionStyle(.accentColor).keyboardShortcut(.defaultAction).disabled(!ready)
      }.controlSize(.large).fixedSize(horizontal: false, vertical: true)
    }.padding(20)
      .workspaceDialog(minimumWidth: 540, preferredHeight: review.sources.count == 1 ? 570 : nil)
      .task {
        for source in review.sources.dropFirst(entries.count) {
          var entry = Entry(source: source)
          do { entry.plan = try await MediaImport.inspect(source) }
          catch { entry.issue = error.localizedDescription }
          guard !Task.isCancelled else { return }
          entries.append(entry)
        }
        // Bound the number of decoders even when the user drops a large batch.
        for index in entries.indices {
          guard let plan = entries[index].plan else { continue }
          for stream in plan.streams where stream.video {
            guard !Task.isCancelled else { return }
            let image = try? await MediaImport.preview(plan, stream: stream.id)
            guard !Task.isCancelled else { return }
            entries[index].frames[stream.id] = image
          }
        }
      }
  }
}

private struct ImportTrackList: View {
  @Binding var plan: MediaImport.Plan
  let frames: [Int: CGImage]

  private var outcome: String {
    if plan.tracks.isEmpty { return "Выберите хотя бы одну дорожку." }
    if plan.audio == 0 { return "MP4 без звука. Сохраним в папке записей без добавления в проекты." }
    if plan.original {
      return "Копия без перекодирования в отдельной папке проекта."
    }
    if plan.video == 0 { return "Только звук · M4A · дорожек \(plan.audio)" }
    return "MP4 · видео \(plan.video) · звуковых дорожек \(plan.audio)"
  }

  var body: some View {
    Divider()
    ForEach(plan.streams) { stream in
      HStack(spacing: 10) {
        Toggle(isOn: Binding(get: { plan.selected.contains(stream.id) }, set: { on in
          if on { plan.selected.insert(stream.id) } else { plan.selected.remove(stream.id) }
        })) {
          VStack(alignment: .leading, spacing: 4) {
            Label(stream.title, systemImage: stream.video ? "video" : "waveform").font(.headline)
              .lineLimit(2).help(stream.title)
            Text(stream.detail).font(.callout).foregroundStyle(.secondary)
              .fixedSize(horizontal: false, vertical: true)
          }.frame(maxWidth: .infinity, alignment: .leading)
        }.toggleStyle(.checkbox).disabled(plan.bin == nil)
        if stream.video {
          ZStack {
            Color.black.opacity(0.85)
            if let frame = frames[stream.id] {
              Image(decorative: frame, scale: 1).resizable().scaledToFit()
            } else { Image(systemName: "film").foregroundStyle(.white.opacity(0.65)) }
          }.frame(width: 112, height: 63).clipShape(RoundedRectangle(cornerRadius: 7))
        }
      }
    }
    if plan.bin == nil && plan.streams.count > 1 {
      Text("Для выбора отдельных дорожек нужен FFmpeg. Можно импортировать весь файл.")
        .font(.callout).foregroundStyle(.secondary)
    }
    Divider()
    Label(outcome, systemImage: plan.tracks.isEmpty ? "exclamationmark.circle" : "arrow.right")
      .foregroundStyle(plan.tracks.isEmpty ? Color.orange : Color.secondary)
      .fixedSize(horizontal: false, vertical: true)
  }
}
