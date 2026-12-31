import AppKit
import SwiftUI

struct ProjectFileActions: View {
  let clip: Clip
  @ObservedObject var files: Recordings

  var body: some View {
    if let project = files.projects[clip.id] {
      Button("Переименовать…") { files.renaming = clip }
      Button("Показать папку в Finder") { NSWorkspace.shared.open(project.root) }
    } else {
      Button("Перенести в папку проекта…") { files.migrationTarget = clip.id; files.migrationSheet = true }
        .disabled(clip.missing)
    }
    Button("Показать файл в Finder") { NSWorkspace.shared.activateFileViewerSelecting([clip.id]) }
  }
}

struct FileRow: View {
  @ObservedObject var m: Recordings
  @ObservedObject var job: Transcription
  let clip: Clip
  var openProject: (() -> Void)?
  @FocusState private var rowFocused: Bool
  var over: Bool { m.hover == clip.id }
  var selected: Bool { !m.showingLive && m.selection.contains(clip.id) }
  private var supportsRename: Bool { !m.multi && m.projects[clip.id] != nil }
  var playing: Bool { m.playing == clip.id }
  var body: some View {
    HStack(spacing: 8) {
      if m.multi {
        ZStack {
          Circle().strokeBorder(.secondary.opacity(0.42), lineWidth: 1.4)
          if let order = m.selection.firstIndex(of: clip.id) {
            Circle().fill(.blue)
            Text(String(order + 1)).font(.system(size: 12, weight: .bold)).foregroundStyle(.white)
          }
        }.frame(width: 20, height: 20)
      }
      Button {
        m.play(clip.id)
      } label: {
        Image(systemName: playing ? "pause.fill" : (over ? "play.fill" : clip.glyph))
          .font(.system(size: 16, weight: .medium)).foregroundStyle(clip.ink)
          .frame(width: 29, height: 29).background(clip.ink.opacity(0.115), in: Circle())
      }.buttonStyle(.plain).help("Слушать или приостановить")
      VStack(alignment: .leading, spacing: 4) {
        Text(clip.name).font(.system(size: 14, weight: .medium)).lineLimit(1).truncationMode(
          .middle)
        HStack(spacing: 7) {
          Text(clip.time).monospacedDigit()
          Text("·")
          Text(clip.missing ? "Недоступно" : clip.ext)
          if job.requests.contains(where: { $0.url == clip.id }) {
            Text("·")
            Text(job.backgroundFile == clip.id && job.autoClock != nil ? "Распознаём" : "В очереди")
              .foregroundStyle(Color.accentColor)
          } else if clip.done {
            Text("·")
            Image(systemName: "text.alignleft").accessibilityLabel("Есть текст")
          }
          if playing {
            Image(systemName: "waveform").foregroundStyle(.blue).symbolEffect(
              .variableColor.iterative)
          }
        }.lineLimit(1).font(.system(size: 11.5)).foregroundStyle(.secondary)
      }
      Spacer(minLength: 1)
      Text(durationText(clip.seconds)).font(.system(size: 13, weight: .medium, design: .rounded))
        .monospacedDigit().foregroundStyle(.secondary)
      if !m.multi {
        Menu {
          Button("Редактировать дорожки…") { job.showAudio(clip) }
          ProjectFileActions(clip:clip,files:m)
          Button("Выбрать для объединения") {
            if !m.multi { m.chooseMany() }
            m.select(clip)
          }
          Button(clip.done ? "Показать текст" : "Транскрибировать") {
            guard job.applyReply() else { return }
            m.multi = false
            m.selection = [clip.id]
            if clip.done {
              m.projectSection = .chat
              openProject?()
            } else { job.open(clip.id) }
          }
          if clip.done {
            Button("Распознать заново…") { job.open(clip.id) }
              .disabled(job.media?.url == clip.id && (job.modified || job.reply != nil))
          }
          Divider()
          Button("Убрать из списка") {
            m.forget([clip.id])
          }
          Button("Удалить…", role: .destructive) { m.requestTrash([clip.id], job: job) }
        } label: {
          Image(systemName: "ellipsis").font(.system(size: 15, weight: .semibold)).frame(
            width: 24, height: 30
          ).contentShape(Rectangle())
        }.menuIndicator(.hidden).menuStyle(.borderlessButton).fixedSize().foregroundStyle(
          .secondary).help("Действия с записью").accessibilityLabel("Действия с записью")
      }
    }.padding(.horizontal, 8).frame(height: 56).contentShape(Rectangle())
      .background(
        selected ? Color.blue.opacity(0.13) : (over ? .primary.opacity(0.045) : .clear),
        in: RoundedRectangle(cornerRadius: 13)
      )
      .accessibilityAddTraits(selected ? .isSelected : [])
      // The rounded selection background already indicates the target of Return.
      .focusable(supportsRename).focusEffectDisabled().focused($rowFocused)
      .onChange(of: selected) { _, isSelected in
        if !isSelected && rowFocused { rowFocused = false }
      }
      .onKeyPress(.return) {
        guard selected, supportsRename else { return .ignored }
        m.renaming = clip
        return .handled
      }
      .help(clip.id.path).onTapGesture {
        if job.applyReply() {
          m.select(clip)
          rowFocused = supportsRename
          if !m.multi { openProject?() }
        }
      }.onHover {
        if $0 { m.hover = clip.id } else if over { m.hover = nil }
      }
  }
}

struct ExportStatus: View {
  @ObservedObject var state: Session
  var body: some View {
      if !state.exports.isEmpty {
        VStack(alignment: .leading, spacing: 6) {
          Text("Сохранение · \(state.exports.count)").font(.headline)
          ForEach(state.exports) { item in
            HStack {
              Image(systemName: "waveform")
              Text(item.title).lineLimit(1).truncationMode(.middle)
              Spacer()
              if item.id == state.exports.first?.id {
                ElapsedTime(time: state.exportClock)
                Text("\(state.exportPercent)%").monospacedDigit()
              } else { Text("В очереди").foregroundStyle(.secondary) }
            }
          }
          ProgressView(value: Double(state.exportPercent), total: 100)
        }.font(.callout).padding(12).background(.blue.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
          .padding(.horizontal, 16)
      }
  }
}

struct Library: View {
  @ObservedObject var m: Recordings
  @ObservedObject var job: Transcription
  let state: Session
  let active: Bool
  let folder: RecordingFolder
  var openProject: (() -> Void)?
  @FocusState var focus: Bool
  private var footer: some View {
    AppFooter().padding(.horizontal, 18).padding(.bottom, 16)
  }
  var body: some View {
    let sections = m.listing
    let filtered = sections.ordered
    VStack(spacing: 0) {
      HStack(spacing: 10) {
        if m.search {
          Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
          TextField("Поиск по проектам", text: $m.query).textFieldStyle(.plain).font(
            .system(size: 15)
          ).focused($focus)
          LibraryButton("Закрыть поиск (Esc)", "xmark") { m.closeSearch() }
        } else {
          Text("Проекты").lineLimit(1).font(.system(size: 20, weight: .bold))
          Text(String(m.clips.count + (active && !m.multi ? 1 : 0))).font(
            .system(size: 12, weight: .semibold)
          ).foregroundStyle(
            .secondary
          ).padding(.horizontal, 7).padding(.vertical, 3).background(
            .secondary.opacity(0.11), in: Capsule())
          Spacer()
          LibraryButton("Поиск", "magnifyingglass") {
            m.search = true
            focus = true
          }
          LibraryButton(
            m.multi ? "Завершить выбор (Esc)" : "Выбрать записи",
            m.multi ? "checkmark" : "checklist", tint: m.multi ? .blue : nil
          ) { m.chooseMany() }.disabled(m.clips.isEmpty && !m.multi)
        }
      }.frame(height: 38).padding(.horizontal, 16).padding(.bottom, 5)
      if m.multi {
        SelectionTools(files: m, job: job, folder: folder, filtered: filtered).padding(.horizontal, 10).padding(
          .bottom, 10)
      }
      if active && !m.multi {
        LiveRecordingRow(state: state, selected: m.showingLive)
          .padding(.horizontal, 12).padding(.vertical, 6)
      }
      if filtered.isEmpty && active && !m.multi && m.query.isEmpty {
        footer
      } else if filtered.isEmpty {
        VStack(spacing: 0) {
          if !m.multi { Color.clear }
          ContentUnavailableView(
            m.clips.isEmpty ? "Проектов пока нет" : "Ничего не найдено",
            systemImage: m.clips.isEmpty ? "waveform" : "magnifyingglass",
            description: Text(
              m.clips.isEmpty
                ? "Завершите запись или импортируйте файл." : "Попробуйте другое название.")
          ).fixedSize(horizontal: false, vertical: !m.multi).layoutPriority(1)
          if !m.multi { footer }
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
      } else {
        GeometryReader { viewport in
          ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
              ForEach(sections.days, id: \.self) { day in
                let items = sections.items[day] ?? []
                if !items.isEmpty {
                  Text(day).font(.system(size: 13, weight: .semibold)).foregroundStyle(.secondary)
                    .padding(.horizontal, 12).padding(.top, day == "Сегодня" ? 7 : 14).padding(
                      .bottom, 6)
                  ForEach(items) { row in FileRow(m: m, job: job, clip: row, openProject: openProject).onAppear { m.prioritize(row.id) } }
                }
              }
            }.padding(.horizontal, 12).padding(.bottom, 8)
              .overlay {
                if !m.multi {
                  GeometryReader { list in
                    let free = viewport.size.height - list.size.height
                    if free > 0 {
                      footer.frame(width: list.size.width, height: free).offset(y: list.size.height)
                    }
                  }
                }
              }
          }.scrollIndicators(.hidden)
        }
      }
      if m.multi {
        Divider()
        HStack(spacing: 6) {
          VStack(alignment: .leading) {
            Text("Выбрано · \(m.selection.count)").font(.callout)
            Text(durationText(m.total)).monospacedDigit().font(.caption).foregroundStyle(.secondary)
          }
          Spacer(minLength: 0)
          Button("Удалить…", role: .destructive) { m.requestTrash(m.selection, job: job) }
            .actionStyle().disabled(m.selection.isEmpty)
          Button("Объединить…") { m.confirm = true }.actionStyle(.accentColor).disabled(m.selection.count < 2)
        }.padding(.horizontal, 10).frame(height: 58)
      }
    }.disabled(m.merging || m.deleting || m.exporting)
      .overlay {
        if m.merging || m.deleting {
          ProcessingProgress(
            title: m.deleting ? "Перемещаем в Корзину…" : "Объединяем…", time: m.processing
          ).padding(22)
            .controlSurface()
        }
      }
      .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in m.refreshCalendar() }
      .onReceive(NotificationCenter.default.publisher(for: .NSSystemTimeZoneDidChange)) { _ in m.refreshCalendar() }
      .sheet(isPresented: $m.confirm) { MergeOrder(files: m, job: job, folder: folder) }

  }
}

struct MergeOrder: View {
  @ViewState private var inspected: [URL] = []
  @ViewState private var matches: [Merge.Match] = []
  @ViewState private var joining: Set<Merge.Match.ID> = []
  @ViewState private var issue: String?
  @ObservedObject var files: Recordings
  let job: Transcription
  let folder: RecordingFolder

  var body: some View {
    if #available(macOS 15, *) {
      content.presentationSizing(.fitted)
    } else {
      content
    }
  }

  private var content: some View {
    let clips = files.chosen
    let inputs = files.selection
    let ready = clips.count >= 2 && clips.count == files.selection.count
      && clips.allSatisfy { !$0.missing && $0.seconds > 0 }
    let showMatches = inspected == inputs && issue == nil && !matches.isEmpty
    return VStack(alignment: .leading, spacing: 12) {
      VStack(alignment: .leading, spacing: 6) {
        Label("Объединить проекты", systemImage: "waveform").font(.title2.bold())
        if showMatches { matchHeader }
      }.fixedSize(horizontal: false, vertical: true)
      Divider()
      GeometryReader { space in
        let controls = space.size.width < 580
          ? AnyLayout(VStackLayout(alignment: .trailing, spacing: 8))
          : AnyLayout(HStackLayout(spacing: 12))
        ScrollView(.vertical) {
          VStack(alignment: .leading, spacing: 10) {
            if inspected != inputs {
              HStack {
                ProgressView().controlSize(.small)
                Text("Сравниваем названия и время дорожек…").foregroundStyle(.secondary)
              }
            } else if let issue {
              Label(issue, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                .fixedSize(horizontal: false, vertical: true)
            } else if showMatches {
              Text("Отметьте группы для объединения. Время дорожек в каждой группе не пересекается. Номера соответствуют порядку записей.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
              ForEach(matches) { match in matchRow(match) }
              Text("Порядок записей").font(.headline)
                .frame(maxWidth: .infinity, alignment: .leading).padding(.top, 8)
            }
            Text("Записи идут сверху вниз. Звуковые дорожки сохранятся в M4A, видеофрагменты — рядом с ним на общей шкале времени.")
              .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            ForEach(Array(clips.enumerated()), id: \.element.id) { i, clip in
              HStack(spacing: 12) {
                Text(String(i + 1)).font(.callout.bold()).monospacedDigit()
                  .foregroundStyle(Color.accentColor).padding(.horizontal, 6)
                  .frame(minWidth: 26, minHeight: 26)
                  .background(Color.accentColor.opacity(0.12), in: Capsule())
                RecordingFileInfo(clip: clip)
                controls {
                  RecordingDuration(seconds: clip.seconds)
                  HStack(spacing: 6) {
                    Button { files.selection.swapAt(i, i - 1) } label: {
                      Image(systemName: "chevron.up")
                    }.actionStyle(icon: true).disabled(i == 0)
                      .help("Переместить выше").accessibilityLabel("Переместить выше")
                    Button { files.selection.swapAt(i, i + 1) } label: {
                      Image(systemName: "chevron.down")
                    }.actionStyle(icon: true).disabled(i + 1 == clips.count)
                      .help("Переместить ниже").accessibilityLabel("Переместить ниже")
                  }.fixedSize()
                }.fixedSize()
              }.padding(14)
                .background(.quaternary.opacity(0.55), in: RoundedRectangle(cornerRadius: 12))
            }
          }.padding(.trailing, 12)
        }
      }.frame(minHeight: 0, maxHeight: .infinity)
      Divider()
      if files.canOfferCleanup {
        Toggle("После объединения предложить удалить исходные наборы", isOn: $files.cleanupAfterMerge)
          .toggleStyle(.checkbox)
          .fixedSize(horizontal: false, vertical: true)
          .help("Перед удалением можно проверить список файлов.")
      } else {
        Text("Исходные проекты останутся на диске.").foregroundStyle(.secondary)
      }
      HStack {
        let duration = ready ? RecordingDuration.format(files.total) : "—"
        ViewThatFits(in: .horizontal) {
          Text("Итого  " + duration).fixedSize()
          Text(duration).help("Общая длительность")
        }.font(.headline).monospacedDigit()
        Spacer(minLength: 0)
        Button("Отмена") { files.confirm = false }.actionStyle().keyboardShortcut(.cancelAction)
          .fixedSize()
        Button("Объединить") {
          files.confirm = false
          files.combine(in: folder.url, job: job, joining: joining)
        }.actionStyle(.blue).keyboardShortcut(.defaultAction)
          .fixedSize()
          .disabled(!ready || inspected != inputs || issue != nil)
      }.controlSize(.large)
    }.padding(20)
      // macOS may keep the initial sheet frame after asynchronous track inspection.
      // Let only the scrollable list grow as matches arrive.
      .workspaceDialog(minimumWidth: 500)
      .task(id: inputs) {
        do {
          let result = try await Merge.inspect(inputs)
          try Task.checkCancellation()
          matches = result
          joining.formIntersection(result.map(\.id))
          issue = nil
        } catch {
          guard !Task.isCancelled else { return }
          issue = "Не удалось проверить дорожки. " + error.localizedDescription
        }
        inspected = inputs
      }
  }

  private var matchHeader: some View {
    HStack {
      Text("Одноимённые дорожки").font(.headline)
      Spacer(minLength: 4)
      if matches.count > 1 {
        Button(joining.count == matches.count ? "Снять выбор" : "Выбрать все") {
          joining = joining.count == matches.count ? [] : Set(matches.map(\.id))
        }.actionStyle().fixedSize()
      }
    }
  }

  private func matchRow(_ match: Merge.Match) -> some View {
    let selected = joining.contains(match.id)
    let variants = match.tracks.map { MeetingLabel.display($0.name) }.reduce(into: [String]()) {
      if !$0.contains($1) { $0.append($1) }
    }
    let ranges = match.tracks.map { track in
      let times = track.ranges.map { span in
        let a = Double(span.lowerBound) / 48000, b = Double(span.upperBound) / 48000
        return "\(RecordingDuration.format(a, allowZero: true))–\(RecordingDuration.format(b, allowZero: true))"
      }
      return "№\(track.lane.project + 1)  " + times.joined(separator: ", ")
    }.joined(separator: "    ·    ")
    return Toggle(isOn: Binding(get: { selected }, set: { value in
      if value { joining.insert(match.id) } else { joining.remove(match.id) }
    })) {
      VStack(alignment: .leading, spacing: 4) {
        HStack {
          Label(match.title, systemImage: match.isVideo ? "video" : "waveform").font(.headline)
          Spacer()
          Text(selected ? "\(match.tracks.count) → 1" : "Раздельно").foregroundStyle(.secondary)
        }
        if variants.count > 1 || variants.first != match.title {
          Text(verbatim: variants.joined(separator: "  ·  ")).font(.callout)
            .fixedSize(horizontal: false, vertical: true)
        }
        Text(verbatim: ranges).font(.callout).monospacedDigit().foregroundStyle(.secondary)
          .lineLimit(2).help(ranges)
      }.frame(maxWidth: .infinity, alignment: .leading)
    }.toggleStyle(.checkbox).padding(12)
      .background(selected ? Color.accentColor.opacity(0.13) : Color.secondary.opacity(0.08),
        in: RoundedRectangle(cornerRadius: 12))
  }
}

private struct RecordingDuration: View {
  let seconds: Double

  var body: some View {
    VStack(alignment: .trailing, spacing: 4) {
      Text("Длительность").font(.caption).foregroundStyle(.secondary)
      Text(Self.format(seconds)).font(.system(size: 14, weight: .medium, design: .rounded))
        .monospacedDigit()
    }.fixedSize()
  }

  static func format(_ seconds: Double, allowZero: Bool = false) -> String {
    guard seconds.isFinite, seconds > 0 || (allowZero && seconds == 0) else { return "—" }
    let hundredths = Int((seconds * 100).rounded())
    return clockText(Double(hundredths / 100)) + String(format: ",%02d", hundredths % 100)
  }
}

private struct RecordingFileInfo: View {
  let clip: Clip

  private var details: String {
    var parts = [clip.source]
    if let size = clip.fileSize {
      parts.append(size.formatted(.byteCount(style: .file)).replacingOccurrences(of: " ", with: "\u{a0}"))
    }
    if clip.done { parts.append("Есть текст") }
    return parts.joined(separator: "  ·  ")
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 5) {
      Text(verbatim: clip.id.lastPathComponent).font(.system(size: 14, weight: .semibold))
      if clip.missing {
        Label("Файл недоступен", systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
      } else if clip.fileSize != nil {
        Text(clip.mergeTime).monospacedDigit()
        Text(details).foregroundStyle(.secondary)
      } else {
        Text("Читаем сведения о файле…").foregroundStyle(.secondary)
      }
    }.font(.callout).lineLimit(nil).fixedSize(horizontal: false, vertical: true)
      .frame(maxWidth: .infinity, alignment: .leading).help(clip.id.path)
  }
}

private struct LibraryButton: View {
  let title: String
  let symbol: String
  let tint: Color?
  let action: () -> Void
  init(
    _ title: String, _ symbol: String, tint: Color? = nil,
    action: @escaping () -> Void
  ) {
    self.title = title
    self.symbol = symbol
    self.tint = tint
    self.action = action
  }
  var body: some View {
    Button(action: action) {
      Image(systemName: symbol).font(.system(size: 15, weight: .medium)).frame(
        width: 16, height: 19)
    }.actionStyle(tint, icon: true).controlSize(.large)
      .help(title).accessibilityLabel(title)
  }
}

private struct SelectionTools: View {
  @ObservedObject var files: Recordings
  @ObservedObject var job: Transcription
  let folder: RecordingFolder
  let filtered: [Clip]
  var body: some View {
    HStack(spacing: 10) {
      LibraryButton("Добавить файлы к выбору", "plus") { job.choose(in: folder.url, adding: true) }
        .disabled(!job.canImport)
      LibraryButton("Выбрать все", "checkmark.circle.fill") { files.selection = filtered.map(\.id) }
        .disabled(filtered.isEmpty)
      LibraryButton("Снять выбор", "circle.dashed") { files.selection = [] }
        .disabled(files.selection.isEmpty)
      Spacer(minLength: 0)
      Button {
        files.forget(files.selection)
      } label: {
        Label("Убрать из списка", systemImage: "minus.circle")
      }.actionStyle().controlSize(.large).disabled(files.selection.isEmpty)
        .help("Убрать из списка, оставив файлы на диске")
    }
  }
}

struct TrashDialog: View {
  let plan: RecordingTrash
  @ObservedObject var files: Recordings
  let job: Transcription
  private var include: Bool { files.includeArtifacts }
  private var count: Int { plan.sources.count + (include ? plan.artifacts.count : 0) }

  var body: some View {
    if #available(macOS 15, *) {
      content.presentationSizing(.fitted)
    } else {
      content
    }
  }

  private var content: some View {
    let clips = Dictionary(uniqueKeysWithValues: files.clips.map { ($0.id, $0) })
    let groups = plan.groupedArtifacts()
    let bytes = plan.sources.reduce(0) { $0 + $1.size }
      + (include ? plan.artifacts.reduce(0) { $0 + $1.size } : 0)
    let preferred = (plan.merged == nil ? 195 : 225) + plan.sources.count * 110 + plan.artifacts.count * 45
    return VStack(alignment: .leading, spacing: 16) {
      VStack(alignment: .leading, spacing: 6) {
        Label(plan.merged != nil ? "Удалить исходные наборы?" :
          (plan.sources.count == 1 ? "Удалить запись?" : "Удалить выбранные записи?"),
          systemImage: "trash").font(.title2.bold())
        if let merged = plan.merged {
          Label {
            Text(verbatim: merged.id.lastPathComponent)
          } icon: {
            Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
          }.help(merged.id.path)
          Text("Новый проект сохранён. Проверьте список исходных файлов перед удалением.")
            .foregroundStyle(.secondary)
        } else {
          Text("В Корзину попадут исходные файлы, включая импортированные.")
            .foregroundStyle(.secondary)
        }
      }.fixedSize(horizontal: false, vertical: true)
      ScrollView {
        LazyVStack(spacing: 10) {
          ForEach(plan.sources) { source in
            let clip = clips[source.id] ?? Clip(id: source.id, date: Date(), missing: true)
            VStack(alignment: .leading, spacing: 9) {
              HStack(alignment: .top, spacing: 12) {
                Image(systemName: clip.glyph).foregroundStyle(clip.ink).frame(width: 20)
                VStack(alignment: .leading, spacing: 5) {
                  RecordingFileInfo(clip: clip)
                  directory(source.id)
                }
                RecordingDuration(seconds: clip.seconds)
              }
              if let artifacts = groups[source.id] {
                Divider()
                ForEach(artifacts) { file in
                  artifact(file, source: source.id)
                }
              }
            }.padding(14)
              .background(.quaternary.opacity(0.55), in: RoundedRectangle(cornerRadius: 12))
          }
        }.padding(.trailing, 12)
      }
      if !plan.artifacts.isEmpty {
        Toggle("Удалить также связанные файлы (\(plan.artifacts.count))", isOn: $files.includeArtifacts)
          .toggleStyle(.checkbox)
      }
      HStack {
        VStack(alignment: .leading, spacing: 2) {
          Text("Файлов в Корзину: \(count)").font(.headline)
          Text(bytes.formatted(.byteCount(style: .file))).font(.caption).foregroundStyle(.secondary)
        }
        Spacer(minLength: 8)
        Button(plan.merged == nil ? "Отмена" : "Оставить исходники") {
          files.pendingTrash = nil
        }.keyboardShortcut(.cancelAction).actionStyle()
        Button("В Корзину", role: .destructive) {
          Task { await files.trash(plan, includeArtifacts: include, job: job) }
        }.actionStyle(.red).disabled(files.deleting || files.exporting)
      }.controlSize(.large)
    }.padding(22)
      .workspaceDialog(minimumWidth: 530, preferredHeight: CGFloat(max(360, preferred)))
  }

  private func directory(_ url: URL) -> some View {
    Text(verbatim: url.deletingLastPathComponent().path).font(.caption).foregroundStyle(.secondary)
      .fixedSize(horizontal: false, vertical: true)
  }

  private func artifact(_ file: RecordingTrash.File, source: URL) -> some View {
    let name = file.id.lastPathComponent
    let kind: (String, String)
    switch RecordingAttachment(name) {
    case .meetingVideo: kind = ("video", "Видео встречи")
    case .screenVideo: kind = ("display", "Запись экрана")
    case .screenLog: kind = ("clock", "Журнал записи экрана")
    case .meetingLog: kind = ("person.2", "Журнал встречи")
    case .oldMetadata: kind = ("info.circle", "Сведения о прежнем документе")
    case .oldDocument: kind = ("doc.richtext", "Прежний документ")
    case .timing: kind = ("text.bubble", "Данные расшифровки")
    case .text: kind = ("doc.text", "Текст расшифровки")
    case nil: kind = ("doc", "Связанный файл")
    }
    return HStack(alignment: .top, spacing: 12) {
      Image(systemName: kind.0).frame(width: 20).foregroundStyle(.secondary)
      VStack(alignment: .leading, spacing: 3) {
        Text(verbatim: name).fixedSize(horizontal: false, vertical: true)
        Text(kind.1 + (plan.isShared(file) ? " · Общий файл" : "") + (include ? "" : " · Останется на диске"))
          .font(.caption).foregroundStyle(.secondary)
        if file.id.deletingLastPathComponent() != source.deletingLastPathComponent() {
          directory(file.id)
        }
      }
      Spacer(minLength: 0)
      Text(file.size.formatted(.byteCount(style: .file))).monospacedDigit().fixedSize()
    }.font(.callout).padding(.leading, 32).help(file.id.path)
  }
}

private struct LiveRecordingRow: View {
  @ObservedObject var state: Session
  let selected: Bool
  private var paused: Bool { state.phase == .paused }
  private var tint: Color { paused ? .orange : .red }
  var body: some View {
    Button {
      state.transcription.showLive()
    } label: {
      HStack(spacing: 12) {
        Image(systemName: paused ? "pause.fill" : "record.circle.fill")
          .font(.system(size: 18, weight: .medium)).foregroundStyle(tint)
          .frame(width: 36, height: 36).background(tint.opacity(0.12), in: Circle())
        VStack(alignment: .leading, spacing: 4) {
          Text(state.liveTitle)
            .font(.system(size: 14, weight: .semibold))
          Text(state.liveStatus).font(.callout).foregroundStyle(tint)
        }.lineLimit(1)
        Spacer(minLength: 0)
        Text(clockText(state.elapsed)).font(.system(size: 13, weight: .medium, design: .rounded))
          .monospacedDigit().fixedSize()
        Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(.secondary)
      }.padding(.horizontal, 8).frame(height: 56).contentShape(Rectangle())
        .background(
          selected ? Color.blue.opacity(0.13) : tint.opacity(0.06),
          in: RoundedRectangle(cornerRadius: 13))
    }.buttonStyle(.plain).help("Показать дорожки текущей записи")
      .accessibilityAddTraits(selected ? .isSelected : [])
  }
}
