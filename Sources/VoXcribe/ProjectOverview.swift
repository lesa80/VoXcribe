import SwiftUI

/// Prefer project metadata, with a fallback for older recordings.
struct ProjectSummary {
  var media: Media?
  var versions = [URL]()
  struct Version {
    let model: String
    let lines: Int
    let date: Date
    let base: String?
    let name: String?
    static func from(_ version: ProjectManifest.Version, in project: ProjectFolder) -> Self {
      let model = version.engine.flatMap(SpeechModel.init(rawValue:))?.title ?? version.engine ?? "Текст"
      return Self(model: model, lines: version.count ?? 0, date: version.date,
                  base: project.version(version.parent)?.path, name: version.name)
    }
    var displayTitle: String {
      [model, name ?? "", date.formatted(date: .abbreviated, time: .standard)]
        .filter { !$0.isEmpty }.joined(separator: " · ")
    }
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
      let project = ProjectFolder.find(file)
      for path in versions.reversed() {
        if let project, let version = project.info.versions.first(where: { project.root.appendingPathComponent($0.file) == path }) {
          info.versionDetails[path] = .from(version, in: project)
          info.versions.append(path)
          if participants.isEmpty && media.isMeeting, let text = try? String(contentsOf: path, encoding: .utf8) {
            let archive = TranscriptArchive.read(path, text: text, duration: media.duration)
            participants = TranscriptDocument(archive: archive, text: text, labels: info.tracks, review: false).voices
          }
          continue
        }
        try Task.checkCancellation()
        guard let text = try? String(contentsOf: path, encoding: .utf8) else { continue }
        let archive = TranscriptArchive.read(path, text: text, duration: media.duration)
        let date = (try? path.resourceValues(forKeys: [.creationDateKey]))?.creationDate ?? .distantPast
        let count = archive.aligned?.count ?? archive.segments.count
        info.versionDetails[path] = Version(model: SpeechModel(rawValue: archive.engine)?.title ?? archive.engine,
          lines: count, date: date, base: archive.parentFile, name: archive.versionName)
        info.versions.append(path)
        if participants.isEmpty && media.isMeeting {
          participants = TranscriptDocument(archive: archive, text: text, labels: info.tracks, review: false).voices
        }
      }
      info.versions.sort { info.versionDetails[$0]!.date > info.versionDetails[$1]!.date }
      for track in media.tracks {
        let voice = participants.first { $0.id == .track(track.id) }
          ?? TranscriptDocument.Voice(id: .track(track.id), name: media.label(for: track))
        if MeetingLabel.isParticipant(track.label) { info.speakers.append(voice) }
      }
      info.speakers.sort { $0.seconds > $1.seconds }
    } catch { info.issue = error.localizedDescription }
    return info
  }
}

struct ProjectOverview: View {
  let clip: Clip
  @ObservedObject var files: Recordings
  @ObservedObject var job: Transcription
  @ViewState private var summary: ProjectSummary?
  @ViewState private var participants = false
  @AppStorage("projectMenuWidth") private var preferred = 0.0
  private var queued: Bool { job.requests.contains { $0.url == clip.id } }
  private var busyElsewhere: Bool { job.locked && job.media?.url != clip.id }

  var body: some View {
    let paths = files.versions(clip.id)
    GeometryReader { area in
      let compact = area.size.height < 580
      VStack(alignment: .leading, spacing: compact ? 8 : 14) {
        heading(width: area.size.width)
        if clip.missing {
          Label("Исходный файл недоступен", systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
        } else {
          ProjectPlayer(clip: clip, files: files, clock: files.playhead)
          if let info = summary {
            if let issue = info.issue { Text(issue).foregroundStyle(.orange).lineLimit(2).help(issue) }
            if !compact && !files.projectFocus { nextStep }
            Divider()
            workspace(info, width: area.size.width).environment(\.projectFocus, files.projectFocus)
          } else {
            ProgressView("Читаем материалы…").frame(maxWidth: .infinity).padding()
          }
        }
      }
      .padding(.vertical, compact ? 8 : 16)
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
    .padding(.horizontal, WorkspaceLayout.projectInset)
    .task(id: paths.map(\.path) + [clip.source]) {
      let file = clip.id
      let load = Task.detached(priority: .userInitiated) { await ProjectSummary.load(file, versions: paths) }
      let value = await withTaskCancellationHandler { await load.value } onCancel: { load.cancel() }
      guard !Task.isCancelled else { return }
      summary = value
      await files.checkVideo(file, count: value.videoCount)
    }
  }

  private func heading(width: CGFloat) -> some View {
    HStack {
      VStack(alignment: .leading, spacing: 6) {
        Text(clip.name).font(.system(size: 26, weight: .bold)).lineLimit(2)
          .truncationMode(.middle).help(clip.id.path)
          .onTapGesture(count:2) { if files.projects[clip.id] != nil { files.renaming = clip } }
        HStack(spacing: 8) {
          if !files.projectFocus, WorkspaceLayout.menuWidth(width, preferred: preferred) == nil, let info = summary {
            let items = info.materials(format: clip.ext)
            let active = files.projectSection ?? .chat
            Menu {
              ForEach(items) { item in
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
        ProjectFileActions(clip:clip,files:files)
        Button("Удалить проект…", role: .destructive) { files.requestTrash([clip.id], job: job) }
      } label: { Image(systemName: "ellipsis.circle").font(.title2) }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().accessibilityLabel("Действия с проектом")
    }
  }

  private func avatar(_ voice: TranscriptDocument.Voice) -> Color {
    guard let media = summary?.media, case .track(let i) = voice.id else { return .indigo }
    return voiceColor(track: i, name: voice.name, media: media)
  }

  @ViewBuilder private var nextStep: some View {
    if job.locked && job.media?.url == clip.id {
      hint(job.phase == .running ? "Распознаём речь" : "Текст готов", "Открыть") { job.revealJob() }
    } else if queued {
      hint("Распознавание в очереди", "Показать") { job.open(clip.id) }
    }
  }

  private func hint(_ title: String, _ button: String, action: @escaping () -> Void) -> some View {
    HStack(spacing: 12) {
      Image(systemName: "waveform").font(.title2).foregroundStyle(.blue)
      Text(title).font(.headline)
      Spacer(minLength: 0)
      Button(button, action: action).actionStyle(.blue).controlSize(.large).fixedSize()
        .disabled(busyElsewhere)
    }.padding(16).background(LinearGradient(colors: [.blue.opacity(0.1), .indigo.opacity(0.11)],
      startPoint: .leading, endPoint: .trailing), in: RoundedRectangle(cornerRadius: 15))
  }

  private func workspace(_ info: ProjectSummary, width: CGFloat) -> some View {
    let items = info.materials(format: clip.ext)
    let active = files.projectSection ?? .chat
    let menuWidth = files.projectFocus ? nil : WorkspaceLayout.menuWidth(width, preferred: preferred)
    return HStack(alignment: .top, spacing: 0) {
      if let menuWidth {
        VStack(alignment: .leading, spacing: 10) {
          Text("Материалы").font(.title3.bold()).frame(height: 34)
          ScrollView {
            VStack(spacing: 3) {
              ForEach(items) { item in option(item, active) }
            }
          }
        }.frame(width: menuWidth)
        ColumnHandle(preferred: $preferred, width: menuWidth, bounds: WorkspaceLayout.menuBounds(width))
      }
      VStack(alignment: .leading, spacing: 10) {
        if let media = info.media {
            pane(active, info, media).id(active)
        }
      }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
  }

  private func select(_ section: ProjectSection) {
    guard job.applyReply() else { return }
    files.projectSection = section
  }

  private func option(_ item: ProjectMaterial, _ active: ProjectSection) -> some View {
    let selected = active == item.id
    return Button { select(item.id) } label: {
      ProjectMaterialRow(item: item, selected: selected)
    }.buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : []).help(item.description)
  }

  @ViewBuilder private func pane(_ section: ProjectSection, _ info: ProjectSummary, _ media: Media) -> some View {
    switch section {
    case .chat:
      ProjectText(info: info, media: media, job: job, files: files)
    case .audio:
      ProjectAudio(clip: clip, media: media, files: files, job: job)
    case .video:
      ProjectVideo(file: clip.id, files: files, clock: files.playhead)
    }
  }
}
