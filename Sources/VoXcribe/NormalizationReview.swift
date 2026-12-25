import SwiftUI

@MainActor final class NormalizationReview: ObservableObject {
  let plan: LanguagePlan
  let changes: [Int]
  let flagged: [Int]
  let notes: [[String]]
  @Published private(set) var draft: LanguageDraft
  @Published var issue = ""
  @Published var editingRow: Int?

  init(draft: LanguageDraft, plan: LanguagePlan) {
    self.draft = draft
    self.plan = plan
    let warnings = plan.groups.map { LanguageGroup.risks($0.text,$0.proposal) }
    notes = warnings
    flagged = warnings.indices.filter { !warnings[$0].isEmpty }
    changes = plan.groups.indices.filter {
      let group = plan.groups[$0]
      return group.text != group.proposal || group.rows.count > 1 || draft.edits[group.id] != nil
    }
  }
  func update(_ change: (inout LanguageDraft) -> Void) {
    var copy = draft
    change(&copy)
    do {
      try copy.store()
      draft = copy
      issue = ""
    } catch { issue = "Не удалось записать изменение. " + error.localizedDescription }
  }
}

extension Transcription {
  func presentReview(_ review: NormalizationReview) {
    revealLanguageResult(for: review.draft.audio)
    artifacts = false
    if !showing { files.projectSection = .normalized }
    activeReview = review
  }

  func openReview(_ draft: LanguageDraft, media: Media) {
    guard !locked, draft.audio == media.url, applyReply(), !showing || !modified,
      let path = files.versions(media.url).first(where:{ $0.path == draft.origin.source })
      else { problem = "Сохраните текущие правки и проверьте доступность исходной версии."; return }
    do {
      let plan = try draft.restore(path:path,labels:media.tracks.map { media.label(for:$0) },duration:media.duration)
      presentReview(NormalizationReview(draft: draft, plan: plan))
      if languageWork?.draft?.id == draft.id { languageWork = nil }
    } catch { problem = error.localizedDescription }
  }

  func commitReview(_ review: NormalizationReview) {
    let draft = review.draft
    guard activeReview === review, files.current?.id == draft.audio, reply == nil, !showing || !modified,
      !files.deleting, files.pendingTrash == nil else { return }
    do {
      var folder = draft.audio.deletingLastPathComponent()
      if !FileManager.default.isWritableFile(atPath:folder.path) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        guard panel.runModal() == .OK, let selected = panel.url else { return }
        folder = selected
      }
      let name = draft.title.replacingOccurrences(of:"/",with:"-").trimmingCharacters(in:.whitespacesAndNewlines)
      let prefix = draft.audio.deletingPathExtension().lastPathComponent.prefix(29)
      let suffix = (name.isEmpty ? "Нормализованная" : name).prefix(28)
      let path = folder.appendingPathComponent("\(prefix) · \(suffix) · \(UUID().uuidString.prefix(8)).txt")
      try draft.accepting(review.plan).save(path)
      files.noteText(path,for:draft.audio,paired:true)
      if showing {
        selectVersion(path)
        guard resultURL == path else { return }
      } else {
        files.rememberVersion(path, normalized: true)
      }
      activeReview = nil
      do { try FileManager.default.removeItem(at:draft.file(in:LanguageLibrary.folder)) }
      catch { problem = "Версия сохранена. Не удалось удалить черновик. " + error.localizedDescription }
    } catch { review.issue = error.localizedDescription }
  }
}

struct NormalizationShelf: View {
  @ObservedObject var job: Transcription
  let drafts: [LanguageDraft]
  let media: Media
  private func open(_ draft: LanguageDraft) {
    job.openReview(draft, media: media)
  }
  var body: some View {
    Group {
      if let recent = drafts.first {
        HStack(spacing:9) {
          Image(systemName:"doc.badge.clock").foregroundStyle(Color.accentColor)
          VStack(alignment:.leading,spacing:2) {
            Text("Черновик нормализации").font(.headline)
            Text(recent.origin.date.formatted(date:.abbreviated,time:.shortened) + " · " + recent.origin.profile.model)
              .font(.caption).foregroundStyle(.secondary)
          }.lineLimit(1)
          Spacer(minLength:0)
          if drafts.count == 1 {
            Button("Открыть правки") { open(recent) }.actionStyle(.accentColor).fixedSize()
          } else {
            Menu("Черновики · \(drafts.count)") {
              ForEach(drafts) { item in
                Button(item.title + " · " + item.origin.date.formatted() + " · " + item.origin.profile.model) {
                  open(item)
                }
              }
            }.fixedSize()
          }
        }.padding(10).background(Color.accentColor.opacity(0.08),in:RoundedRectangle(cornerRadius:12))
          .disabled((job.showing && job.modified) || job.reply != nil)
      }
    }
  }
}

struct NormalizationPane: View {
  @ObservedObject var job: Transcription
  @ObservedObject var review: NormalizationReview
  let media: Media
  let width: CGFloat
  private enum Mode { case changes, flagged, result }
  @ViewState private var mode = Mode.changes
  private var rows: [Int] {
    switch mode {
    case .changes: return review.changes
    case .flagged: return review.flagged
    case .result: return Array(review.plan.groups.indices)
    }
  }
  private var filters: some View {
    Picker("Показать",selection:$mode) {
      Text("Изменения · \(review.changes.count)").tag(Mode.changes)
      if !review.flagged.isEmpty { Text("Проверить · \(review.flagged.count)").tag(Mode.flagged) }
      Text("Результат").tag(Mode.result)
    }.labelsHidden().pickerStyle(.segmented).controlSize(width < 420 ? .small : .regular)
      .frame(maxWidth:480,alignment:.leading)
  }
  private var title: some View {
    VStack(alignment:.leading,spacing:3) {
      HStack(spacing:6) {
        Image(systemName:"sparkles").foregroundStyle(Color.accentColor)
        TextField("Нормализованная",text:Binding(get:{review.draft.title},set:{ name in review.update { $0.title = name } }))
          .textFieldStyle(.plain).font(.title3.bold()).help("Название новой версии")
          .accessibilityLabel("Название новой версии")
      }.frame(maxWidth:360,alignment:.leading)
      Text(review.plan.path.lastPathComponent).lineLimit(1).truncationMode(.middle)
        .font(.callout).foregroundStyle(.secondary).help(review.plan.path.lastPathComponent)
    }
  }
  private var actions: some View {
    HStack(spacing:9) {
      Button("Позже") { job.activeReview = nil }.actionStyle().help("Вернуться к расшифровке (Esc). Черновик сохранён.")
      Button { job.commitReview(review) } label: {
        Label(review.draft.originals.isEmpty ? "Принять все" : "Сохранить версию",systemImage:"checkmark")
      }.actionStyle(.accentColor).help("Сохранить весь результат новой версией. Исходная расшифровка останется без изменений.")
    }.fixedSize().controlSize(.large)
  }
  var body: some View {
    VStack(alignment:.leading,spacing:0) {
      VStack(alignment:.leading,spacing:12) {
        HStack {
          title
          Spacer(minLength:5)
          if width >= 550 { actions }
        }
        HStack {
          filters
          Spacer(minLength:0)
          if width >= 690 { status }
        }
        if !review.issue.isEmpty { Text(review.issue).foregroundStyle(.orange).textSelection(.enabled) }
      }.padding(.vertical,14)
      Divider()
      ScrollView {
        LazyVStack(alignment:.leading,spacing:0) {
          ForEach(rows,id:\.self) { i in
            NormalizationRow(review:review,index:i,result:mode == .result) {
              if let t = review.plan.groups[i].start { job.files.play(media.url,from:t) }
            }
            Divider()
          }
        }.padding(.horizontal,6).frame(maxWidth:920).frame(maxWidth:.infinity)
      }.id(mode).onChange(of: mode) { _, _ in review.editingRow = nil }
      if width < 690 {
        Divider()
        HStack {
          status
          Spacer(minLength:2)
          if width < 550 { actions }
        }.padding(.vertical,10)
      }
    }.onAppear { if review.changes.isEmpty { mode = .result } }
  }
  private var status: some View {
    let count = review.draft.originals.count
    return Label(count == 0 ? (width < 470 ? "Сохранено" : "Черновик сохранён") : "Оставлено исходных · \(count)",
      systemImage:"checkmark.circle").font(.callout).foregroundStyle(.secondary).lineLimit(1)
  }
}

private struct NormalizationRow: View {
  @ObservedObject var review: NormalizationReview
  let index: Int
  let result: Bool
  let play: () -> Void
  private var editing: Bool { review.editingRow == index }
  var body: some View {
    let group = review.plan.groups[index]
    let kept = review.draft.originals.contains(group.id)
    let value = review.draft.text(group)
    VStack(alignment:.leading,spacing:7) {
      HStack(spacing:9) {
        if !group.label.isEmpty { Text(group.label).font(.headline).lineLimit(1) }
        if let start = group.start {
          Button(action:play) { Label(clockText(start),systemImage:"play.fill").monospacedDigit() }
            .buttonStyle(.plain).foregroundStyle(Color.accentColor).fixedSize().help("Слушать с этой реплики")
        }
        Spacer(minLength:0)
        if kept {
          Button("Вернуть правку") { review.update { $0.originals.remove(group.id) } }.actionStyle()
        } else {
          Button { review.editingRow = editing ? nil : index } label: {
            Image(systemName:editing ? "checkmark" : "square.and.pencil").frame(width:24,height:24)
          }.help(editing ? "Готово" : "Править текст").accessibilityLabel(editing ? "Готово" : "Править текст")
          if !editing && (value != group.text || group.rows.count > 1) {
            Button { review.update { $0.originals.insert(group.id) } } label: {
              Image(systemName:"arrow.uturn.backward").frame(width:24,height:24)
            }.help("Оставить исходные реплики").accessibilityLabel("Оставить исходные реплики")
          }
        }
      }.controlSize(.small).buttonStyle(.plain).foregroundStyle(.secondary)
      if !result && !kept {
        let notes = review.notes[index]
        if !notes.isEmpty {
          Label("Проверить " + notes.joined(separator:" · "),systemImage:"exclamationmark.triangle")
            .font(.callout).foregroundStyle(.orange)
        }
        if group.rows.count > 1 {
          Text("Объединено реплик · \(group.rows.count)").foregroundStyle(.secondary).font(.caption)
        }
      }
      Group {
        if kept {
          Text(verbatim:group.rows.map(\.clean).joined(separator:"\n")).textSelection(.enabled)
        } else if editing {
          TextField("Исправленная реплика",text:Binding(get:{review.draft.text(group)},set:{ text in
            review.update { $0.edits[group.id] = text.components(separatedBy:.newlines).joined(separator:" ") }
          }),axis:.vertical).textFieldStyle(.plain).padding(9)
            .background(Color.accentColor.opacity(0.08),in:RoundedRectangle(cornerRadius:9))
        } else if result {
          Text(verbatim:value).textSelection(.enabled)
        } else {
          NormalizationDiff(original:group.text,result:value)
        }
      }.font(.system(size:15)).lineSpacing(4).fixedSize(horizontal:false,vertical:true)
    }.padding(.vertical,13)
  }
}

struct NormalizationDiff: View {
  let original: String
  let result: String
  var body: some View {
    let base = TranscriptArchive(engine:"",duration:0,segments:[],original:original)
    let doc = TranscriptDocument(archive:base,text:result,labels:[],review:true)
    let text = NSMutableAttributedString(string:doc.display)
    for change in doc.changes {
      let color: NSColor = change.removed ? .diffRed : .diffGreen
      let style: NSAttributedString.Key = change.removed ? .strikethroughStyle : .underlineStyle
      text.addAttributes([.foregroundColor:color,.backgroundColor:color.withAlphaComponent(0.10),
        style:NSUnderlineStyle.single.rawValue],range:change.range)
    }
    return Text(AttributedString(text)).textSelection(.enabled)
  }
}
