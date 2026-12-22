import AppKit
import SwiftUI

struct FileRow: View {
  @ObservedObject var m: Recordings
  @ObservedObject var job: Transcription
  let clip: Clip
  var over: Bool { m.hover == clip.id }
  var selected: Bool { m.selection.contains(clip.id) }
  var playing: Bool { m.playing == clip.id }
  var body: some View {
    HStack(spacing: 12) {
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
          .frame(width: 36, height: 36).background(clip.ink.opacity(0.115), in: Circle())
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
            Label("Есть текст", systemImage: "text.alignleft").labelStyle(.titleAndIcon)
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
          Button("Показать в Finder") { NSWorkspace.shared.activateFileViewerSelecting([clip.id]) }
          Button("Выбрать для объединения") {
            if !m.multi { m.chooseMany() }
            m.select(clip)
          }
          Button(clip.done ? "Показать текст" : "Транскрибировать") {
            m.multi = false
            m.selection = [clip.id]
            job.open(clip.id, existing: clip.done)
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
    }.padding(.horizontal, 12).frame(height: 60).contentShape(Rectangle())
      .background(
        selected ? Color.blue.opacity(0.13) : (over ? .primary.opacity(0.045) : .clear),
        in: RoundedRectangle(cornerRadius: 13)
      )
      .help(clip.id.path).onTapGesture { m.select(clip) }.onHover {
        if $0 { m.hover = clip.id } else if over { m.hover = nil }
      }
  }
}

private struct ExportStatus: View {
  @ObservedObject var state: Session
  var body: some View {
      if !state.exports.isEmpty {
        VStack(alignment: .leading, spacing: 6) {
          Text("Сохранение · \(state.exports.count)").font(.headline)
          ForEach(Array(state.exports.prefix(3))) { item in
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
  let narrow: Bool
  let choice: Bool
  @AppStorage("stackWhenWide") private var stacked = false
  @FocusState var focus: Bool
  @Environment(\.colorScheme) var scheme
  var body: some View {
    let (_, filtered, sections) = m.listing
    VStack(spacing: 0) {
      HStack(spacing: 10) {
        if m.search {
          Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
          TextField("Поиск по записям", text: $m.query).textFieldStyle(.plain).font(
            .system(size: 15)
          ).focused($focus)
          LibraryButton("Закрыть поиск", "xmark") {
            m.query = ""
            m.search = false
          }
        } else {
          Text("Записи").lineLimit(1).font(.system(size: 23, weight: .bold))
          Text(String(m.clips.count + (active && !m.multi ? 1 : 0))).font(
            .system(size: 12, weight: .semibold)
          ).foregroundStyle(
            .secondary
          ).padding(.horizontal, 7).padding(.vertical, 3).background(
            .secondary.opacity(0.11), in: Capsule())
          Spacer()
          if choice && !m.multi {
            LibraryButton(
              stacked ? "Показать три колонки" : "Поместить список под диктофоном",
              stacked ? "rectangle.split.3x1" : "rectangle.split.2x1"
            ) { stacked.toggle() }
          }
          LibraryButton("Поиск", "magnifyingglass") {
            m.search = true
            focus = true
          }
          LibraryButton(
            m.multi ? "Завершить выбор (Esc)" : "Выбрать записи",
            m.multi ? "checkmark" : "checklist", tint: m.multi ? .blue : nil
          ) { m.chooseMany() }.disabled(m.clips.isEmpty && !m.multi)
        }
      }.frame(height: 42).padding(.horizontal, 22).padding(.top, 12).padding(.bottom, 5)
      if m.multi {
        SelectionTools(files: m, filtered: filtered).padding(.horizontal, narrow ? 12 : 22).padding(
          .bottom, 10)
      }
      ExportStatus(state: state)
      if let url = job.backgroundFile, job.autoClock != nil {
        HStack(spacing: 8) {
          Button {
            job.open(url)
          } label: {
            HStack(spacing: 8) {
              ProgressView().controlSize(.small)
              Text(job.requests.count > 1 ? "В очереди · \(job.requests.count)" : "Транскрибация")
              Spacer(minLength: 0)
              if job.autoProgress >= 0 { Text("\(Int(job.autoProgress*100))%").monospacedDigit() }
              ElapsedTime(time: job.autoClock)
            }.contentShape(Rectangle())
          }.buttonStyle(.plain).help(url.lastPathComponent)
          Button {
            job.cancelBackground()
          } label: {
            Image(systemName: "xmark.circle.fill")
          }.buttonStyle(.plain).help("Отменить для текущей записи")
        }.font(.callout).padding(12).background(
          Color.blue.opacity(0.09), in: RoundedRectangle(cornerRadius: 14)
        )
        .padding(.horizontal, 16)
      }
      if job.locked && (!narrow || !job.showing) {
        Button {
          job.revealJob()
        } label: {
          HStack {
            if job.phase == .running {
              ProgressView().controlSize(.small)
              Text("Транскрибация")
              ElapsedTime(time: job.processing)
            } else {
              Label("Сохранить готовый текст", systemImage: "doc.badge.ellipsis")
            }
            Spacer()
            Image(systemName: "chevron.right")
          }.padding(12)
        }.buttonStyle(.plain).background(
          Color.blue.opacity(0.09), in: RoundedRectangle(cornerRadius: 14)
        ).padding(.horizontal, 16)
      }
      if active && !m.multi {
        LiveRecordingRow(state: state, selected: m.showingLive)
          .padding(.horizontal, 12).padding(.vertical, 6)
      }
      if filtered.isEmpty && active && !m.multi && m.query.isEmpty {
        Spacer(minLength: 0)
      } else if filtered.isEmpty {
        ContentUnavailableView(
          m.clips.isEmpty ? "Записей пока нет" : "Ничего не найдено",
          systemImage: m.clips.isEmpty ? "waveform" : "magnifyingglass",
          description: Text(
            m.clips.isEmpty
              ? "Завершите запись или импортируйте файл." : "Попробуйте другое название.")
        )
        .frame(maxWidth: .infinity, maxHeight: .infinity)
      } else {
        ScrollView {
          LazyVStack(alignment: .leading, spacing: 0) {
            ForEach(sections.days, id: \.self) { day in
              let items = sections.items[day] ?? []
              if !items.isEmpty {
                Text(day).font(.system(size: 13, weight: .semibold)).foregroundStyle(.secondary)
                  .padding(.horizontal, 12).padding(.top, day == "Сегодня" ? 7 : 14).padding(
                    .bottom, 6)
                ForEach(items) { row in FileRow(m: m, job: job, clip: row).onAppear { m.prioritize(row.id) } }
              }
            }
          }.padding(.horizontal, 12).padding(.bottom, 8)
        }.scrollIndicators(.hidden)
      }
      if m.multi || (!narrow && m.current != nil) {
        Divider().padding(.horizontal, narrow ? 14 : 22)
        HStack(spacing: narrow ? 6 : 10) {
          if m.multi {
            VStack(alignment: .leading, spacing: 4) {
              Text("Выбрано: " + String(m.selection.count))
                .font(.system(size: 13, weight: .medium))
              Text(durationText(m.total)).monospacedDigit().font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            Button {
              m.requestTrash(m.selection, job: job)
            } label: {
              Group {
                if narrow { Text("Удалить…") }
                else { Label("Удалить…", systemImage: "trash") }
              }.foregroundStyle(.red)
            }.actionStyle().fixedSize().disabled(m.selection.isEmpty)
              .help("Выбрать файлы для перемещения в Корзину")
            Button {
              m.confirm = true
            } label: {
              if narrow { Text("Объединить…") }
              else { Label("Объединить…", systemImage: "arrow.triangle.merge") }
            }.actionStyle(.accentColor).fixedSize().disabled(m.selection.count < 2)
              .help(m.selection.count < 2 ? "Выберите минимум две записи" : "Выбрать порядок и объединить в M4A")
          } else if let file = m.current {
            Button {
              m.play(file.id)
            } label: {
              Image(systemName: m.playing == file.id ? "pause.fill" : "play.fill").font(
                .system(size: 14)
              ).frame(width: 14, height: 22)
            }.actionStyle(icon: true).help("Слушать или приостановить")
            VStack(alignment: .leading, spacing: 4) {
              Text(file.name).font(.system(size: 13, weight: .medium)).lineLimit(1)
              Text(file.source + "  ·  " + durationText(file.seconds)).font(.caption)
                .foregroundStyle(
                  .secondary)
            }
            Spacer(minLength: 0)
            Button {
              job.showAudio(file)
            } label: {
              Image(systemName: "slider.horizontal.3").frame(width: 16, height: 22)
            }.actionStyle(icon: true).help("Редактировать дорожки")
              .accessibilityLabel("Редактировать дорожки")
            Button {
              job.open(file.id, existing: file.done)
            } label: {
              Label(
                file.done ? "Показать текст" : "Транскрибировать", systemImage: "text.alignleft"
              )
              .frame(height: 22)
            }.actionStyle(.blue)
          } else {
            Text("Выберите запись").foregroundStyle(.secondary)
            Spacer()
          }
        }.controlSize(narrow ? .regular : .large).padding(.horizontal, narrow ? 14 : 22).frame(
          height: narrow ? 60 : 80)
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
      .sheet(item: $m.pendingTrash) { plan in
        TrashDialog(plan: plan, files: m, job: job)
      }
      .sheet(isPresented: $m.confirm) { MergeOrder(files: m, folder: folder) }
      .alert(
        "Записи",
        isPresented: Binding(get: { m.problem != nil }, set: { if !$0 { m.problem = nil } })
      ) {
        Button("OK") { m.problem = nil }
      } message: {
        Text(m.problem ?? "")
      }
      .background((scheme == .dark ? Color(white: 0.131) : .white).ignoresSafeArea())
  }
}

struct MergeOrder: View {
  @ObservedObject var files: Recordings
  let folder: RecordingFolder
  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      Label("Объединить в M4A", systemImage: "waveform").font(.title2.bold())
      Text("Файлы склеятся сверху вниз. Исходники останутся на диске.").foregroundStyle(.secondary)
      ScrollView {
        ForEach(Array(files.chosen.enumerated()), id: \.element.id) { i, clip in
          HStack(spacing: 10) {
            Text(String(i + 1)).foregroundStyle(.white).frame(width: 22, height: 22).background(
              .blue, in: Circle())
            Text(clip.name).lineLimit(1).truncationMode(.middle)
            Spacer()
            Text(durationText(clip.seconds)).monospacedDigit().foregroundStyle(.secondary)
            Button {
              files.selection.swapAt(i, i - 1)
            } label: {
              Image(systemName: "chevron.up")
            }.actionStyle(icon: true).disabled(i == 0)
              .help("Переместить выше").accessibilityLabel("Переместить выше")
            Button {
              files.selection.swapAt(i, i + 1)
            } label: {
              Image(systemName: "chevron.down")
            }.actionStyle(icon: true).disabled(i + 1 == files.selection.count)
              .help("Переместить ниже").accessibilityLabel("Переместить ниже")
          }.padding(10).background(
            .quaternary.opacity(0.55), in: RoundedRectangle(cornerRadius: 12))
        }
      }.frame(height: min(256, CGFloat(files.selection.count) * 52))
      HStack {
        Text("Итого " + durationText(files.total)).font(.headline)
        Spacer()
        Button("Отмена") { files.confirm = false }.actionStyle().keyboardShortcut(.cancelAction)
        Button("Объединить") {
          files.confirm = false
          files.combine(in: folder.url)
        }.actionStyle(.blue).keyboardShortcut(.defaultAction)
      }.controlSize(.large)
    }.padding(22).frame(width: 460)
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
  let filtered: [Clip]
  var body: some View {
    HStack(spacing: 10) {
      LibraryButton("Добавить файлы к выбору", "plus") { files.pick() }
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

private struct TrashDialog: View {
  let plan: RecordingTrash
  @ObservedObject var files: Recordings
  @ObservedObject var job: Transcription
  private var include: Bool { files.includeArtifacts }
  private var count: Int { plan.sources.count + (include ? plan.artifacts.count : 0) }
  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      HStack(spacing: 12) {
        Image(systemName: "trash").font(.title2).foregroundStyle(.red)
          .frame(width: 42, height: 42).background(.red.opacity(0.1), in: Circle())
        VStack(alignment: .leading, spacing: 4) {
          Text(plan.sources.count == 1 ? "Удалить запись?" : "Удалить выбранные записи?").font(
            .title2.bold())
          Text("В Корзину попадут исходные файлы, включая импортированные.")
            .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
      }
      ScrollView {
        VStack(alignment: .leading, spacing: 10) {
          ForEach(plan.sources) { file in row(file.id, icon: "waveform") }
          if !plan.artifacts.isEmpty {
            Divider()
            ForEach(plan.artifacts) { file in
              row(file.id, icon: "doc.text").opacity(include ? 1 : 0.5)
            }
          }
        }.padding(14)
      }.frame(height: min(188, CGFloat(plan.sources.count + plan.artifacts.count) * 48 + 32))
        .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 16))
      if !plan.artifacts.isEmpty {
        Toggle("Удалить также связанные файлы (\(plan.artifacts.count))", isOn: $files.includeArtifacts)
          .toggleStyle(.checkbox)
      } else {
        Text("Связанных файлов нет. Остальные файлы останутся на диске.").foregroundStyle(
          .secondary)
      }
      HStack {
        Text("Файлов в Корзину: \(count)").foregroundStyle(.secondary)
        Spacer()
        Button("Отмена") { files.pendingTrash = nil }.keyboardShortcut(.cancelAction).actionStyle()
        Button("В Корзину", role: .destructive) {
          Task { await files.trash(plan, includeArtifacts: include, job: job) }
        }.actionStyle(.red).disabled(files.deleting)
      }.controlSize(.large)
    }.padding(22).frame(width: 490)
  }
  private func row(_ file: URL, icon: String) -> some View {
    HStack(spacing: 10) {
      Image(systemName: icon).foregroundStyle(.secondary).frame(width: 22)
      VStack(alignment: .leading, spacing: 2) {
        Text(file.lastPathComponent).font(.headline)
        Text(file.deletingLastPathComponent().path).font(.caption).foregroundStyle(.secondary)
      }.lineLimit(1).truncationMode(.middle)
      Spacer(minLength: 0)
    }.help(file.path)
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
      }.padding(.horizontal, 12).frame(height: 60).contentShape(Rectangle())
        .background(
          selected ? Color.blue.opacity(0.13) : tint.opacity(0.06),
          in: RoundedRectangle(cornerRadius: 13))
    }.buttonStyle(.plain).help("Показать дорожки текущей записи")
      .accessibilityAddTraits(selected ? .isSelected : [])
  }
}
