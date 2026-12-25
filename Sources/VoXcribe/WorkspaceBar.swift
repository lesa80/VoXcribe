import SwiftUI

struct WorkspaceBar: View {
  @ObservedObject var state: Session
  @ObservedObject var job: Transcription
  @ObservedObject var files: Recordings
  @ObservedObject var movie: MovieJob
  let editor: Bool
  @ViewState private var tasks = false

  private var count: Int {
    var n = state.exports.count + job.requests.count
    if job.locked { n += 1 }
    if movie.busy || movie.problem != nil || movie.output != nil { n += 1 }
    if job.languageWork != nil { n += 1 }
    if job.download != nil { n += 1 }
    if files.merging || files.deleting || files.exporting { n += 1 }
    return n
  }

  var body: some View {
    HStack(spacing: 14) {
      if editor {
        Button { job.backToList() } label: {
          Label("К проекту", systemImage: "chevron.left")
        }.actionStyle().disabled(!job.canReturnToProject).help("К проекту (Esc)")
      } else {
        Text(files.multi ? "Выбор проектов" : files.showingLive ? "Текущая запись" : "Обзор проекта")
          .font(.headline)
      }
      Spacer()
      if !editor && !files.multi && files.current != nil && !files.showingLive {
        Button { files.projectFocus.toggle() } label: {
          Label(files.projectFocus ? "К материалам" : "Развернуть",
                systemImage: files.projectFocus ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
        }.actionStyle()
      }
      if (editor || files.projectFocus) && state.hasActiveRecording {
        HStack(spacing: 12) {
          Label(clockText(state.elapsed), systemImage: state.meetingRecording ? "person.2.fill" : "waveform")
            .monospacedDigit().help(state.liveTitle)
          Button { state.perform(state.recordingCommand) } label: {
            Image(systemName: state.recordingCommand.symbol)
          }.disabled(!state.allows(state.recordingCommand)).help(state.recordingCommand.title)
          Button { state.perform(.stop) } label: { Image(systemName: "stop.fill") }
            .disabled(!state.allows(.stop)).help("Стоп")
        }.buttonStyle(.plain).foregroundStyle(state.phase == .paused ? .orange : .red)
          .padding(.horizontal, 14).frame(height: 34).background(.red.opacity(0.08), in: Capsule())
      }
      Button { tasks.toggle() } label: {
        Label(count > 0 ? "Задачи · \(count)" : "Задачи",
          systemImage: movie.problem != nil ? "exclamationmark.triangle" : "checklist")
      }.actionStyle().workspacePopover(isPresented: $tasks, arrowEdge: .bottom) {
        VStack(alignment: .leading, spacing: 12) {
          HStack {
            Text("Фоновые задачи").font(.title2.bold())
            Spacer()
            Button { tasks = false } label: { Image(systemName: "xmark") }.actionStyle(icon: true)
          }
          if count == 0 {
            Label("Нет активных задач", systemImage: "checkmark.circle").foregroundStyle(.secondary)
              .padding(.vertical, 16)
          } else {
            ScrollView {
              VStack(alignment: .leading, spacing: 14) {
                ExportStatus(state: state)
                MovieStatus(job: movie)
                if let work = job.languageWork {
                  LanguageProgress(job: job, work: work, onOpen: { tasks = false })
                }
                if job.locked {
                  HStack {
                    Text(job.phase == .running ? "Распознаём речь" : "Сохраните расшифровку")
                    Spacer()
                    ElapsedTime(time: job.processing)
                    Button("Открыть") { tasks = false; job.revealJob() }.disabled(files.multi)
                  }
                  if job.phase == .running && job.progress >= 0 {
                    ProgressView(value: min(1, job.progress))
                  }
                }
                ForEach(job.requests, id: \.url) { request in
                  let active = job.backgroundFile == request.url && job.autoClock != nil
                  VStack(alignment: .leading, spacing: 5) {
                    HStack {
                      Text(active ? "Распознаём речь" : "В очереди").font(.headline)
                      Spacer()
                      if active {
                        ElapsedTime(time: job.autoClock)
                        Button("Отменить") { job.cancelBackground() }
                      }
                      Button("Открыть") { tasks = false; job.open(request.url) }
                        .disabled(job.locked || files.multi)
                    }
                    Text(request.url.lastPathComponent).lineLimit(1).truncationMode(.middle)
                      .foregroundStyle(.secondary).help(request.url.path)
                    if active && job.autoProgress >= 0 { ProgressView(value: min(1, job.autoProgress)) }
                  }
                }
                if job.download != nil {
                  HStack {
                    Label("Загрузка модели", systemImage: "arrow.down.circle")
                    Spacer()
                    Button("Отменить") { job.cancelDownload() }
                  }
                }
                if files.merging || files.deleting || files.exporting {
                  ProcessingProgress(title: files.merging ? "Объединение" :
                    files.deleting ? "Перемещение в Корзину" : "Экспорт аудио", time: files.processing)
                }
              }.padding(2)
            }.frame(maxHeight: 360).fixedSize(horizontal: false, vertical: true)
          }
        }.padding(18).frame(width: 420)
      }
    }.padding(.horizontal, WorkspaceLayout.projectInset).frame(height: 54)
  }
}
