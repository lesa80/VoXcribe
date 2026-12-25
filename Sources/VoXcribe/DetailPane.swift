import SwiftUI

struct DetailPane: View {
  @ObservedObject var job: Transcription
  @ObservedObject var files: Recordings

  private var file: URL? { job.displayedURL }
  private var clip: Clip? { files.clips.first { $0.id == file } }
  private var isAudio: Bool { files.editing != nil }

  private var movie: MovieEditor? { files.movieEditor?.url == file ? files.movieEditor : nil }
  private enum Pane { case audio, video, chat, text, documents }

  private func controls(_ file: URL, width: CGFloat, inline: Bool) -> some View {
    let complete = job.media?.url == file && job.phase == .complete
    let hasVideo = files.videoFor == file
    let hasTranscript = !files.versions(file).isEmpty
    let showChat = complete || hasTranscript
    let showDocuments = (complete && job.resultURL != nil) || hasTranscript || !files.documents(file).isEmpty
    return HStack(spacing: 10) {
      if !inline { Spacer(minLength: 0) }
      Picker(
        "Редактор",
        selection: Binding(
          get: { movie != nil ? .video : isAudio ? Pane.audio : (job.artifacts && showDocuments ? .documents : (complete && job.chat ? .chat : .text)) },
          set: { pane in
            guard let clip, job.applyReply() else { return }
            job.activeReview = nil
            job.artifacts = pane == .documents
            if pane == .video {
              files.showMovie(file)
              return
            }
            files.closeMovie()
            if pane == .audio {
              job.showAudio(clip)
            } else if job.media?.url == clip.id && (complete || job.phase == .ready || job.locked) {
              if complete { job.chat = pane == .chat }
              job.revealJob()
            } else {
              job.open(clip.id, existing: clip.done, asChat: pane == .chat, destination: pane == .documents ? .documents : .transcript, keepPlayback: true)
            }
          })
      ) {
        Text("Аудио").tag(Pane.audio)
        if hasVideo { Text("Видео").tag(Pane.video) }
        if showChat { Text("Чат").tag(Pane.chat) }
        Text("Текст").tag(Pane.text)
        if showDocuments {
          Text("Документы").tag(Pane.documents)
        }
      }.labelsHidden().pickerStyle(.segmented).controlSize(width < 960 ? .regular : .large)
        .fixedSize()
        .disabled(clip == nil || (job.locked && job.media?.url != file))
      if !inline { Spacer(minLength: 0) }
      if !isAudio && !complete && movie == nil {
        Button {
          NSWorkspace.shared.activateFileViewerSelecting([file])
        } label: {
          Image(systemName: "folder").frame(width: 16, height: 19)
        }.actionStyle(icon: true).help("Показать исходник в Finder")
          .accessibilityLabel("Показать исходник в Finder")
      }
    }.controlSize(.large).frame(height: 56)
  }
  private func title(_ file: URL, width: CGFloat) -> some View {
    VStack(alignment: .leading, spacing: 5) {
      Text(file.deletingPathExtension().lastPathComponent)
        .font(.system(size: width < 550 ? 19 : 23, weight: .bold)).lineLimit(1).truncationMode(
          .middle
        ).help(file.path)
      HStack(spacing: 8) {
        if let clip {
          Text(clip.source)
          Text("·")
          Text(durationText(clip.seconds)).monospacedDigit()
          Text("·")
          Text(clip.ext)
        }
        if !isAudio && job.media?.url == file && job.phase == .complete {
          ElapsedTime(time: job.processing)
        }
        Spacer()
        if let editor = files.editing {
          EditStatus(editor: editor)
        } else if job.modified && job.resultURL != nil {
          Text("Изменено").foregroundStyle(.orange)
        }
      }.font(.callout).lineLimit(1).foregroundStyle(.secondary)
    }
  }
  var body: some View {
    GeometryReader { bounds in
      let width = bounds.size.width
      let height = bounds.size.height
      let margin: CGFloat = width < 550 ? 16 : min(36, width * 0.036)
      VStack(alignment: .leading, spacing: 0) {
        if let file {
          let inline = width >= (files.videoFor == file ? 850 : 740)
          if inline {
            HStack(spacing: 20) {
              title(file, width: width)
              controls(file, width: width, inline: true)
            }.frame(height: 84)
          } else {
            title(file, width: width).padding(.top, 10)
            controls(file, width: width, inline: false)
          }
          Divider()
          if let movie {
            MoviePane(editor: movie, job: files.movieJob, files: files).id(ObjectIdentifier(movie))
          } else if let editor = files.editing {
            TrackEditor(
              editor: editor, files: files, width: width - margin * 2,
              height: height - (inline ? 84 : 118)
            )
            .id(editor.id)
          } else {
            if let clip, job.phase == .complete || job.artifacts {
              ProjectPlayer(clip: clip, files: files, clock: files.playhead,
                            showFollow: job.activeReview == nil && !job.artifacts)
                .padding(.vertical, 8)
              Divider()
            }
            TranscriptView(job: job, width: width - margin * 2).frame(maxWidth: .infinity, maxHeight: .infinity)
          }
        } else {
          ContentUnavailableView(
            "Выберите запись", systemImage: "waveform",
            description: Text("Здесь откроются дорожки и текст.")
          )
          .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
      }.disabled(files.exporting || files.deleting || files.merging || files.multi).padding(
        .horizontal, margin
      )
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
      .background(Color(nsColor: .textBackgroundColor))
      .task(id: file) { await files.checkVideo(file) }
    }
  }
}

private struct EditStatus: View {
  @ObservedObject var editor: EditSession
  var body: some View {
    if !editor.history.isEmpty { Text("Изменено").foregroundStyle(.orange) }
  }
}

struct TranscriptView: View {
  @AppStorage("transcriptInspectorWidth") private var preferred = 0.0
  @ObservedObject var job: Transcription
  let width: CGFloat
  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      if job.media == nil {
        ProcessingProgress(title: "Читаем файл…", time: job.processing).frame(
          maxWidth: .infinity, maxHeight: .infinity)
      }
      transcript
    }.sheet(item:$job.launch) { launch in
      if let media = job.media { LanguageSheet(job:job,media:media,launch:launch) }
    }.sheet(isPresented:Binding(get:{job.details != nil},set:{if !$0 { job.details = nil }})) {
      VStack(alignment:.leading) {
        ScrollView { if let origin = job.details { LanguageDetails(origin:origin) } }
        Button("Готово") { job.details = nil }.keyboardShortcut(.cancelAction)
      }.padding(20).workspaceDialog(minimumWidth: 430)
    }
  }

  @ViewBuilder private var transcript: some View {
    if let media = job.media {
      if job.phase == .complete, let review = job.activeReview, review.draft.audio == media.url {
        NormalizationPane(job:job,review:review,media:media,width:width).id(review.draft.id)
      } else if (job.phase == .complete || job.phase == .ready) && job.artifacts {
        LanguageDocuments(job:job,files:job.files,media:media).id(media.url)
      } else if job.phase == .complete {
        let clock = job.files.playhead
        let wide = width >= 895 && job.resultURL != nil
        let bounds = 250...max(250, min(480, width - 619))
        let inspector = bounds.fit(preferred, fallback: 276)
        HStack(spacing: 0) {
          VStack(alignment: .leading, spacing: 0) {
            TranscriptActions(job: job, media: media, width: wide ? width - inspector - 37 : width, inspector: wide)
            transcriptText(media, clock)
          }
          if wide {
            ColumnHandle(preferred: $preferred, width: inspector, bounds: bounds, trailing: true, thickness: 37)
            TranscriptInspector(job: job, files: job.files, media: media).frame(width: inspector)
          }
        }
      } else if let request = job.requests.first(where: { $0.url == media.url }) {
        let active = job.backgroundFile == media.url && job.autoClock != nil
        Spacer()
        VStack(spacing: 16) {
          ProcessingProgress(
            title: active ? "Распознаём запись" : "В очереди", time: active ? job.autoClock : nil)
          Text(request.model.title).foregroundStyle(.secondary)
          if active {
            if job.autoProgress >= 0 { ProgressView(value: min(1, job.autoProgress)) }
            Button("Отменить") { job.cancelBackground() }.actionStyle()
          }
        }.frame(maxWidth: .infinity).padding(20).controlSurface()
        Spacer()
      } else if job.phase == .running {
        Spacer(minLength: 0)
        VStack(spacing: 16) {
          Image(systemName: "waveform").font(.system(size: 38)).foregroundStyle(.teal).symbolEffect(
            .variableColor.iterative)
          Text(job.progress < 0 ? "Подготовка Core ML" : "Распознаём речь").font(.title3.bold())
          ElapsedTime(time: job.processing).font(.title2.weight(.medium))
          if job.progress >= 0 {
            HStack {
              ProgressView(value: min(1, job.progress))
              Text("\(Int(job.progress*100))%").monospacedDigit()
            }
          } else {
            ProgressView().controlSize(.small)
          }
          ProcessingEstimate(job: job)
          Text(job.selectedModel.title + " · На этом Mac")
            .foregroundStyle(.secondary)
          Button("Отменить") { job.cancel() }.actionStyle().controlSize(.large)
        }.frame(maxWidth: .infinity).padding(20).controlSurface()
        Spacer()
      } else {
        ScrollView {
          VStack(alignment: .leading, spacing: 14) {
            if job.files.current?.done == true {
              Button {
                job.open(media.url, existing: true)
              } label: {
                Label("К расшифровке", systemImage: "chevron.left")
              }.actionStyle().help("Открыть сохранённую расшифровку без повторного распознавания")
            }
            Text("Модель и язык").font(.headline)
            VStack(alignment: .leading, spacing: 12) {
              ModelPicker(job: job)
              if job.engine == "giga" { Text("Русский язык").foregroundStyle(.secondary) }
            }.frame(maxWidth: .infinity, alignment: .leading).padding(16).controlSurface()
            Text("Дорожки").font(.headline)
            VStack(alignment: .leading, spacing: 12) {
              ForEach(media.tracks) { track in
                Toggle(
                  media.label(for: track),
                  isOn: Binding(
                    get: { job.ids.contains(track.id) },
                    set: { on in
                      if on { job.ids.insert(track.id) } else { job.ids.remove(track.id) }
                    })
                ).toggleStyle(.checkbox)
              }
            }.padding(16).frame(maxWidth: .infinity, alignment: .leading).controlSurface()
            Label("Новые TXT и JSON сохранятся рядом с записью", systemImage: "doc.plaintext").font(
              .callout
            ).foregroundStyle(.secondary)
          }.padding(2).padding(.vertical, 16)
        }
        Divider()
        HStack {
          if job.hasBackgroundWork {
            Label("Идёт обработка записи", systemImage: "clock").foregroundStyle(.secondary)
          } else if !job.canTranscribe {
            Button("Выбрать модели…") { job.reopenSetup() }.actionStyle()
          } else if job.ids.isEmpty {
            Text("Выберите дорожку").foregroundStyle(.secondary)
          } else {
            Label("На этом Mac", systemImage: "lock").foregroundStyle(.secondary)
          }
          Spacer()
          Button("Транскрибировать") { job.transcribe() }.actionStyle(.accentColor).disabled(
            job.ids.isEmpty || job.hasBackgroundWork
              || !job.canTranscribe)
        }.controlSize(.large).frame(height: 64)
      }
    }
  }
  @ViewBuilder private func transcriptText(_ media: Media, _ clock: TranscriptPlayhead) -> some View {
    if let doc = job.document {
      ZStack(alignment: .bottom) {
        if job.chat {
          TranscriptChat(doc: doc, media: media, job: job, files: job.files, focus: clock.focus)
        } else {
          TranscriptEditor(job: job, focus: clock.focus, doc: doc, url: media.url)
            .id(job.review)
            .background(.quaternary.opacity(0.2), in: RoundedRectangle(cornerRadius: 15))
            .help("⌥ + щелчок — слушать с этой фразы")
        }
        if job.reply == nil { FollowButton(focus: clock.focus) }
      }.id(media.url).padding(.bottom, 12)
    } else {
      ProgressView("Подготовка текста…").frame(maxWidth: .infinity, maxHeight: .infinity)
    }
  }
}

private struct TranscriptInspector: View {
  @ObservedObject var job: Transcription
  @ObservedObject var files: Recordings
  let media: Media
  @AppStorage("chatEmphasis") private var emphasis = "Слово"
  @ViewState private var drafts = [LanguageDraft]()
  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 14) {
        Text("Версии текста").font(.title3.bold())
        ForEach(files.versions(media.url).reversed(), id: \.self) { path in
          let selected = path == job.resultURL
          Button { job.selectVersion(path) } label: {
            HStack {
              Image(systemName: selected ? "checkmark.circle.fill" : "doc.text")
              Text(path.deletingPathExtension().lastPathComponent).multilineTextAlignment(.leading)
                .lineLimit(2).truncationMode(.middle)
              Spacer()
            }.padding(10).background(Color.blue.opacity(selected ? 0.12 : 0), in: RoundedRectangle(cornerRadius: 10))
          }.buttonStyle(.plain).disabled(job.modified || job.reply != nil).help(path.path)
        }
        if let origin = job.languageOrigin {
          Button("Как создана версия") { job.details = origin }.buttonStyle(.link)
        }
        if job.chat {
          Picker("Подсветка", selection: $emphasis) {
            ForEach(["Выкл.", "Фраза", "Слово"], id: \.self) { Text($0) }
          }
        }
        Divider()
        Text("Из этой версии").font(.headline)
        Button { job.processText(LanguageLaunch(false)) } label: {
          Label("Создать документ…", systemImage: "doc.badge.plus").frame(maxWidth: .infinity)
        }.actionStyle(.blue)
        Button { job.processText(LanguageLaunch(true)) } label: {
          Label("Нормализовать…", systemImage: "sparkles").frame(maxWidth: .infinity)
        }.actionStyle()
        if files.videoFor == media.url, let path = job.resultURL {
          Button {
            files.showMovie(media.url)
            files.movieEditor?.chooseVersion(path)
          } label: {
            Label("Использовать в видео", systemImage: "video").frame(maxWidth: .infinity)
          }.actionStyle().disabled(job.modified || job.reply != nil)
        }
        if !drafts.isEmpty { NormalizationShelf(job: job, drafts: drafts) }
        Divider()
        Button("Распознать заново…") { job.open(media.url) }
          .actionStyle().disabled(job.modified || job.reply != nil)
      }.padding(.vertical, 18).padding(.horizontal, 4)
    }.task(id: [media.url.path, job.languageWork?.launch.id.uuidString ?? ""]) {
      do { drafts = try LanguageDraft.list(media.url) }
      catch { job.problem = error.localizedDescription }
    }
  }
}
