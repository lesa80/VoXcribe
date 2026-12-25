import Foundation

extension LanguagePlan {
  struct Checkpoint: Codable {
    var processed = 0
    var texts = [String]()
    var models = [String]()
    var tokens: Int?
    var seconds = 0.0
    mutating func record(_ answer: LanguageReply) {
      if !answer.model.isEmpty && !models.contains(answer.model) { models.append(answer.model) }
      if let used = answer.tokens { tokens = (tokens ?? 0) + used }
    }
  }
  func checkpoint(in folder: URL) throws -> URL {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    var data = try encoder.encode(blocks.map(\.request))
    data.append(try encoder.encode(origin.instructions))
    data.append(try encoder.encode(origin.glossaries))
    data.append(try encoder.encode(origin.singleTracks.sorted()))
    data.append(try encoder.encode(origin.gap))
    data.append(try encoder.encode(origin.profile))
    data.append(Data((path.path + origin.fingerprint + origin.title).utf8))
    return folder.appendingPathComponent(LanguageLibrary.digest(data) + ".draft")
  }

  mutating func apply(_ saved: Checkpoint) {
    for i in groups.indices {
      let text = reveal(saved.texts[i])
      groups[i].proposal = text
      groups[i].accept = LanguageGroup.risks(groups[i].text,text).isEmpty ? true : nil
    }
    origin.returned = saved.models
    origin.tokens = saved.tokens
    origin.elapsed = saved.seconds
  }

  struct Result {
    var plan: LanguagePlan
    let output: String
    let checkpoint: URL
  }
  func run(in folder: URL, resume: Bool,
    progress: @escaping @Sendable (String) -> Void,
    send: (LanguageRequest) async throws -> LanguageReply) async throws -> Result {
    try validate()
    let file = try checkpoint(in: folder)
    try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
    var saved = Checkpoint()
    if resume, FileManager.default.fileExists(atPath:file.path) {
      saved = try JSONDecoder().decode(Checkpoint.self,from:Data(contentsOf:file))
    }
    guard (0...blocks.count).contains(saved.processed),
      saved.texts.count == (normalize ? blocks.prefix(saved.processed).reduce(0) { $0+$1.ids.count } : saved.processed)
    else { throw Failure("Некорректный черновик. Запустите сначала.") }
    let start = Date(), previous = saved.seconds
    for i in saved.processed..<blocks.count {
      try Task.checkCancellation()
      try validate()
      progress("Блок \(i+1) из \(blocks.count)")
      let block = blocks[i]
      let response = try await send(block.request)
      try Task.checkCancellation()
      if normalize {
        let changes = try Self.changes(response.text, ids:block.ids)
        saved.texts += changes.map(\.text)
      } else { saved.texts.append(response.text) }
      saved.record(response)
      saved.processed += 1
      saved.seconds = previous - start.timeIntervalSinceNow
      try JSONEncoder().encode(saved).write(to:file,options:.atomic)
    }
    var output = "", plan = self
    if normalize {
      plan.apply(saved)
    } else {
      // Reduce long meetings in bounded batches, never silently truncate notes.
      var summaries = saved.texts
      let maxSize = origin.profile.blockBudget
      var round = 0
      while summaries.count > 1 {
        try Task.checkCancellation()
        round += 1
        guard round <= 10 else { throw Failure("Не удалось сократить документ. Выберите модель с большим контекстом.") }
        var batches = [String](), batch = ""
        for summary in summaries {
          if !batch.isEmpty && batch.utf8.count + summary.utf8.count + 2 + origin.instructions[0].utf8.count > maxSize {
            batches.append(batch)
            batch = ""
          }
          batch += summary + "\n\n"
        }
        batches.append(batch)
        guard batches.count < summaries.count else { throw Failure("Вывод модели слишком длинный для объединения. Выберите модель с большим контекстом.") }
        summaries = []
        for (i, input) in batches.enumerated() {
          try Task.checkCancellation()
          try validate()
          progress("Сводка \(i+1) из \(batches.count)")
          let request = LanguageRequest(system:batches.count == 1 ? origin.instructions[0] : origin.instructions.last!,input:input)
          guard request.size <= maxSize else { throw Failure("Недостаточно контекста для сводки.") }
          let answer = try await send(request)
          saved.record(answer)
          summaries.append(answer.text)
        }
      }
      output = reveal(summaries[0])
    }
    try Task.checkCancellation()
    try validate()
    plan.origin.returned = saved.models
    plan.origin.tokens = saved.tokens
    plan.origin.elapsed = previous - start.timeIntervalSinceNow
    plan.origin.date = Date()
    return Result(plan:plan,output:output,checkpoint:file)
  }
}
