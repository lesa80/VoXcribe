import SwiftUI

/// Built from the existing recording and its sidecars. No project migration or extra copies.
struct ProjectSummary {
  var media: Media?
  var versions = [URL]()
  var normalized = [URL]()
  var drafts = [LanguageDraft]()
  struct Version {
    let model: String
    let lines: Int
    let date: Date
    let base: String?
    let name: String?
    var description: String {
      [name ?? "", model, lines > 0 ? "Реплик · \(lines)" : ""].filter { !$0.isEmpty }.joined(separator: "   ·   ")
    }
  }
  var versionDetails = [URL: Version]()
  var speakers = [TranscriptDocument.Voice]()
  var tracks = [String]()
  var videoCount = 0
  var issue: String?

  static func load(_ file: URL, versions: [URL]) async -> Self {
    var info = Self()
    do {
      let media = try await Media(file)
      info.media = media
      info.tracks = media.tracks.map { media.label(for: $0) }
      info.videoCount = await MovieProject.videoCount(file)
      var participants = [TranscriptDocument.Voice]()
      for path in versions.reversed() {
        try Task.checkCancellation()
        guard let text = try? String(contentsOf: path, encoding: .utf8) else { continue }
        let archive = TranscriptArchive.read(path, text: text, duration: media.duration)
        let origin = archive.normalization.flatMap { try? JSONDecoder().decode(LanguageOrigin.self, from: $0) }
        let date = (try? path.resourceValues(forKeys: [.creationDateKey]))?.creationDate ?? .distantPast
        let count = archive.aligned?.count ?? archive.segments.count
        info.versionDetails[path] = Version(model: origin?.profile.model ?? archive.engine,
          lines: count, date: date, base: origin?.source, name: archive.versionName)
        if archive.normalization != nil { info.normalized.append(path) }
        else { info.versions.append(path) }
        if participants.isEmpty && media.isMeeting {
          participants = TranscriptDocument(archive: archive, text: text, labels: info.tracks, review: false).voices
        }
      }
      info.versions.sort { info.versionDetails[$0]!.date > info.versionDetails[$1]!.date }
      info.normalized.sort { info.versionDetails[$0]!.date > info.versionDetails[$1]!.date }
      for track in media.tracks {
        let voice = participants.first { $0.id == .track(track.id) }
          ?? TranscriptDocument.Voice(id: .track(track.id), name: media.label(for: track))
        if track.label.hasPrefix(MeetingLabel.prefix) { info.speakers.append(voice) }
      }
      info.speakers.sort { $0.seconds > $1.seconds }
      info.drafts = try LanguageDraft.list(file)
    } catch { info.issue = error.localizedDescription }
    return info
  }
}

struct ProjectOverview: View {
  let clip: Clip
  @ObservedObject var files: Recordings
  @ObservedObject var job: Transcription
  @ViewState private var summary: ProjectSummary?
  @ViewState private var folded = false
  @ViewState private var participants = false
  @AppStorage("projectMenuWidth") private var preferred = 0.0
  private var queued: Bool { job.requests.contains { $0.url == clip.id } }
  private var busyElsewhere: Bool { job.locked && job.media?.url != clip.id }

  var body: some View {
    let paths = files.versions(clip.id)
    let documents = files.documents(clip.id)
    GeometryReader { area in
      let compact = area.size.height < 580
      VStack(alignment: .leading, spacing: compact ? 8 : 14) {
        heading(width: area.size.width, documents: documents)
        if clip.missing {
          Label("Исходный файл недоступен", systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
        } else {
          ProjectPlayer(clip: clip, files: files, clock: files.playhead)
          if let info = summary {
            if let issue = info.issue { Text(issue).foregroundStyle(.orange).lineLimit(2).help(issue) }
            if !compact && !files.projectFocus { nextStep(info) }
            Divider()
            workspace(info, documents, width: area.size.width).environment(\.projectFocus, files.projectFocus)
          } else {
            ProgressView("Читаем материалы…").frame(maxWidth: .infinity).padding()
          }
        }
      }
      .padding(.vertical, compact ? 8 : 16)
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
    .padding(.horizontal, WorkspaceLayout.projectInset)
    .task(id: paths.map(\.path) + [job.languageWork?.launch.id.uuidString ?? "",
      job.languageWork?.draft?.id.uuidString ?? "", job.activeReview?.draft.id.uuidString ?? "", clip.source]) {
      let file = clip.id
      let load = Task.detached(priority: .userInitiated) { await ProjectSummary.load(file, versions: paths) }
      let value = await withTaskCancellationHandler { await load.value } onCancel: { load.cancel() }
      guard !Task.isCancelled else { return }
      summary = value
      await files.checkVideo(file, count: value.videoCount)
    }
  }

  private func heading(width: CGFloat, documents: [URL]) -> some View {
    HStack {
      VStack(alignment: .leading, spacing: 6) {
        Text(clip.name).font(.system(size: 26, weight: .bold)).lineLimit(2)
          .truncationMode(.middle).help(clip.id.path)
        HStack(spacing: 8) {
          if !files.projectFocus, WorkspaceLayout.menuWidth(width, preferred: preferred) == nil, let info = summary {
            let items = info.materials(format: clip.ext, documents: documents)
            let active = files.projectSection ?? (info.normalized.isEmpty ? .transcript : .normalized)
            Menu {
              ForEach(items.dropFirst()) { item in
                Button { select(item.id) } label: {
                  Label(item.description, systemImage: item.id == active ? "checkmark" : item.id.symbol)
                }
              }
            } label: { Label("Материалы", systemImage: "sidebar.left") }.fixedSize()
          }
          Text("\(clip.day), \(clip.time)   ·   \(clip.source)   ·   \(clip.ext)")
            .foregroundStyle(.secondary).lineLimit(2)
        }
      }
      Spacer()
      if let people = summary?.speakers, !people.isEmpty {
        Button { participants = true } label: {
          HStack(spacing: -6) {
            ForEach(people.prefix(3)) { person in
              let initials = person.name.split(separator: " ").prefix(2).compactMap(\.first)
              Text(String(initials).uppercased()).font(.caption.bold())
                .foregroundStyle(.white).frame(width: 32, height: 32)
                .background(avatar(person), in: Circle()).overlay(Circle().stroke(.background, lineWidth: 2))
            }
            if people.count > 3 {
              Text("+\(people.count - 3)").font(.caption.bold()).padding(.leading, 10)
            }
          }
        }.buttonStyle(.plain).help("Участники").accessibilityLabel("Участники")
          .workspacePopover(isPresented: $participants) {
            if let media = summary?.media {
              VStack(alignment: .leading) {
                Text("Участники · \(people.count)").font(.title3.bold())
                ScrollView {
                  LazyVStack(spacing: 8) {
                    ForEach(people) { voice in
                      VoiceBadge(voice: voice, media: media)
                    }
                  }.padding(.trailing, 3)
                }
              }.frame(width: 340, height: min(460, CGFloat(people.count) * 82 + 46)).padding()
            }
          }
      }
      Menu {
        Button("Показать в Finder") { NSWorkspace.shared.activateFileViewerSelecting([clip.id]) }
        Button("Удалить проект…", role: .destructive) { files.requestTrash([clip.id], job: job) }
      } label: { Image(systemName: "ellipsis.circle").font(.title2) }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().accessibilityLabel("Действия с проектом")
    }
  }

  private func avatar(_ voice: TranscriptDocument.Voice) -> Color {
    guard let media = summary?.media, case .track(let i) = voice.id else { return .indigo }
    return voiceColor(track: i, name: voice.name, media: media)
  }

  @ViewBuilder private func nextStep(_ info: ProjectSummary) -> some View {
    if job.activeReview?.draft.audio == clip.id {
      EmptyView()
    } else if job.locked && job.media?.url == clip.id {
      hint(job.phase == .running ? "Распознаём речь" : "Текст готов", "Открыть") { job.revealJob() }
    } else if queued {
      hint("Распознавание в очереди", "Показать") { job.open(clip.id) }
    } else if files.projectSection != .normalized && !(files.projectSection == nil && !info.normalized.isEmpty), let draft = info.drafts.first {
      hint("Текст готов к проверке", "Проверить правки", "Реплик в черновике · \(draft.proposals.count). Оригинал сохранён.") {
        if let media = info.media { job.openReview(draft, media: media) }
      }
    } else if let work = job.languageWork, work.audio == clip.id {
      LanguageProgress(job: job, work: work)
    }
  }

  private func hint(_ title: String, _ button: String, _ detail: String = "", action: @escaping () -> Void) -> some View {
    HStack(spacing: 12) {
      Image(systemName: "sparkles").font(.title2).foregroundStyle(.blue)
      VStack(alignment: .leading, spacing: 4) {
        Text(title).font(.headline)
        if !detail.isEmpty { Text(detail).font(.callout).foregroundStyle(.secondary) }
      }
      Spacer(minLength: 0)
      Button(button, action: action).actionStyle(.blue).controlSize(.large).fixedSize()
        .disabled(busyElsewhere)
    }.padding(16).background(LinearGradient(colors: [.blue.opacity(0.1), .indigo.opacity(0.11)],
      startPoint: .leading, endPoint: .trailing), in: RoundedRectangle(cornerRadius: 15))
  }

  private func workspace(_ info: ProjectSummary, _ documents: [URL], width: CGFloat) -> some View {
    let items = info.materials(format: clip.ext, documents: documents)
    let active = files.projectSection ?? (info.normalized.isEmpty ? .transcript : .normalized)
    let menuWidth = files.projectFocus ? nil : WorkspaceLayout.menuWidth(width, preferred: preferred)
    return HStack(alignment: .top, spacing: 0) {
      if let menuWidth {
        VStack(alignment: .leading, spacing: 10) {
          Text("Материалы").font(.title3.bold()).frame(height: 34)
          ScrollView {
            VStack(spacing: 3) {
              HStack(spacing: 0) {
                option(items[0], active)
                Button { folded.toggle() } label: {
                  Image(systemName: folded ? "chevron.right" : "chevron.down").frame(width: 30, height: 34)
                }.buttonStyle(.plain).accessibilityLabel("Виды транскрипции")
              }
              if !folded {
                VStack(spacing: 3) {
                  ForEach(items[1...2]) { item in option(item, active) }
                }.padding(.leading, 10).overlay(alignment: .leading) { Rectangle().fill(Color.secondary.opacity(0.18)).frame(width: 1) }.padding(.leading, 21)
              }
              Divider().padding(.vertical, 5)
              ForEach(items.dropFirst(3)) { item in option(item, active) }
            }
          }
        }.frame(width: menuWidth)
        ColumnHandle(preferred: $preferred, width: menuWidth, bounds: WorkspaceLayout.menuBounds(width))
      }
      VStack(alignment: .leading, spacing: 10) {
        if let media = info.media {
          if let review = job.activeReview, review.draft.audio == clip.id {
            GeometryReader { area in
              NormalizationPane(job: job, review: review, media: media, width: area.size.width).id(review.draft.id)
            }
          } else {
            pane(active, info, media).id(active)
          }
        }
      }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
  }

  private func select(_ section: ProjectSection) {
    guard job.applyReply() else { return }
    job.activeReview = nil
    if section == .chat {
      folded = false
      files.projectSection = files.lastTranscript
    } else {
      files.projectSection = section
    }
  }

  private func option(_ item: ProjectMaterial, _ active: ProjectSection) -> some View {
    let selected = active == item.id || (folded && item.id == .chat && (active == .transcript || active == .normalized))
    return Button { select(item.id) } label: {
      ProjectMaterialRow(item: item, selected: selected)
    }.buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : []).help(item.description)
  }

  @ViewBuilder private func pane(_ section: ProjectSection, _ info: ProjectSummary, _ media: Media) -> some View {
    switch section {
    case .chat, .transcript, .normalized:
      ProjectText(section: section, info: info, media: media, job: job, files: files)
    case .audio:
      ProjectAudio(clip: clip, media: media, files: files, job: job)
    case .video:
      ProjectVideo(file: clip.id, files: files, clock: files.playhead)
    case .documents:
      LanguageDocuments(job: job, files: files, media: media, preview: true)
    }
  }
}
