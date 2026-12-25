import Foundation

enum LanguageTest {
  static func dialogPreferences(in folder: URL) throws {
    let suite = "test.dialogs." + UUID().uuidString
    let prefs = UserDefaults(suiteName: suite)!
    defer { prefs.removePersistentDomain(forName: suite) }
    var library = LanguageLibrary()
    let alternate = LanguageProfile(name: "Alternate", model: "first")
    library.profiles.append(alternate)
    let chosen = library.prompts[2]
    let terms = LanguageDictionary(name: "Terms", entries: [])
    library.dictionaries.append(terms)
    let fields = TranscriptExport(format: .vtt, times: true, people: false, tracks: true)
    let export = TranscriptExport(format: .markdown, times: false, people: true, tracks: false)
    export.rememberExport(in: prefs)
    let document = LanguageDialogOptions(profile: alternate.id, prompt: chosen.id,
      dictionaries: Set(library.dictionaries.map(\.id)), priority: terms.id, anonymous: false,
      wholeDictionary: true, transcript: fields)
    document.save(normalize: false, to: prefs)
    let normal = LanguageDialogOptions(gap: 2.75, firstOnly: true)
    normal.save(normalize: true, to: prefs)
    precondition(TranscriptExport.lastExport(in: prefs) == export)
    precondition(LanguageDialogOptions.load(normalize: true, from: prefs) == normal)
    let saved = LanguageDialogOptions.load(normalize: false, from: prefs)
    precondition(saved == document)
    library.profiles[1].model = "updated"
    let origin = saved.resolve(in: library, normalize: false, source: "current", tracks: [])
    precondition(origin.profile.model == "updated" && origin.prompt.id == chosen.id)
    precondition(origin.glossaries.first?.id == terms.id && origin.transcript == fields)
    library.profiles.removeLast()
    library.prompts[2].archived = true
    library.dictionaries.removeLast()
    let fallback = saved.resolve(in: library, normalize: false, source: "new", tracks: [1])
    precondition(fallback.profile == library.preferred && fallback.prompt.id != chosen.id && fallback.source == "new")
    precondition(fallback.glossaries.isEmpty)
    let recording = LanguageRecordingOptions(fileNumber: 12, openedFrom: "one", source: "two", tracks: [1, 4])
    recording.save(folder, normalize: true, to: prefs)
    precondition(LanguageRecordingOptions.load(folder, number: 12, normalize: true, from: prefs) == recording)
    precondition(LanguageRecordingOptions.load(folder, number: 12, normalize: false, from: prefs) == nil)
    precondition(LanguageRecordingOptions.load(folder, number: 13, normalize: true, from: prefs) == nil)
    LanguageRecordingOptions.remove(folder, from: prefs)
    precondition(LanguageRecordingOptions.load(folder, number: 12, normalize: true, from: prefs) == nil)
    let invalid = Data(#"{"data":[{"id":" "}]}"#.utf8)
    do { _ = try LanguageAPI.parse(invalid, status: 200, models: true); preconditionFailure("Empty catalogue") }
    catch is Failure {}
    print("PASS separate dialog settings, updated library, deleted items and recording isolation")
  }

  static func run(in folder: URL) async throws {
    try dialogPreferences(in: folder)
    let dir = folder.appendingPathComponent("Language")
    try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true)
    let source = dir.appendingPathComponent("Source.txt")
    let chunk = Chunk(time:1,end:2,track:0,label:"Мария",text:"запустим джит си",words:[
      .init(time:1,end:1.4,text:"запустим"),.init(time:1.45,end:1.7,text:"джит"),.init(time:1.7,end:2,text:"си")])
    let next = Chunk(time:3,end:4,track:0,label:"Мария",text:"завтра",words:[.init(time:3,end:4,text:"завтра")])
    let other = Chunk(time:3.4,end:4.2,track:1,label:"Алексей",text:"не в 15")
    let archive = TranscriptArchive(engine:"test",duration:9,segments:[chunk,next,other,
      Chunk(time:6,end:6.3,track:0,label:"Мария",text:"удалено")])
    let text = Chunk.render([chunk,next,other])
    try archive.save(text,to:source)
    let lib = LanguageLibrary()
    var options = LanguageOrigin(source:"",fingerprint:"",profile:LanguageProfile(model:"fake"),
      prompt:lib.prompts[0],glossaries:[LanguageDictionary(name:"Тест",entries:try LanguageDictionary.parse("Jitsi;джит си;платформа\nCMS;цмс;сайт"))],
      anonymous:true,gap:1.5,wholeDictionary:false,singleTracks:[0,1])
    let labels = ["Мария","Алексей"]
    func make() throws -> LanguagePlan { try LanguagePlan(path:source,labels:labels,duration:9,origin:options) }
    let plan = try make()
    let preview = plan.blocks[0].request.input
    precondition(plan.groups.count == 2 && plan.groups[0].rows.count == 2)
    precondition(!preview.contains("Мария") && !preview.contains("удалено") && !preview.contains("CMS") && preview.contains("Jitsi"))
    options.singleTracks = []
    let split = try make()
    precondition(split.groups.count == 3)
    let reply = #"[{"id":"R1","text":"Запустим Jitsi завтра."},{"id":"R3","text":"В 16."}]"#
    do {
      _ = try LanguagePlan.changes(reply,ids:["R3","R1"])
      preconditionFailure("Неверный порядок")
    } catch is Failure {}
    let result = try await plan.run(in:dir,resume:false,progress:{_ in}) { _ in
      LanguageReply(text:reply,model:"example",tokens:42)
    }
    // Restore a full checkpoint offline. A flagged number must not block bulk acceptance.
    guard let ready = try plan.completed(in:dir) else { preconditionFailure("Нет готового ответа") }
    let audio = dir.appendingPathComponent("Meeting.m4a")
    var draft = try LanguageDraft(audio:audio,plan:ready.plan)
    try draft.store(in:dir)
    let whole = dir.appendingPathComponent("All.txt")
    try draft.accepting(ready.plan).save(whole)
    let allText = try String(contentsOf:whole,encoding:.utf8)
    precondition(allText.contains("Запустим Jitsi завтра.") && allText.contains("В 16."))
    let diff = TranscriptDocument(archive:TranscriptArchive(engine:"",duration:0,segments:[],original:"не в 15"),
      text:"В 16.",labels:[],review:true)
    precondition(diff.changes.contains { $0.removed } && diff.changes.contains { !$0.removed })
    draft.originals.insert("R3")
    draft.edits["R1"] = "Проверим Jitsi завтра."
    try draft.store(in:dir)
    let list = try LanguageDraft.list(audio,in:dir)
    precondition(list.count == 1)
    let restored = try list[0].restore(path:source,labels:labels,duration:9)
    let custom = dir.appendingPathComponent("Changes.txt")
    try list[0].accepting(restored).save(custom)
    let customText = try String(contentsOf:custom,encoding:.utf8)
    precondition(customText.contains("Проверим Jitsi завтра.") && customText.contains("не в 15"))
    let otherDrafts = try LanguageDraft.list(whole,in:dir)
    precondition(otherDrafts.isEmpty)
    var reviewed = result.plan
    precondition(reviewed.groups[1].accept == nil)
    reviewed.groups[0].accept = true
    reviewed.groups[1].accept = false
    let output = dir.appendingPathComponent("Version.txt")
    try reviewed.save(output)
    let saved = try String(contentsOf:output,encoding:.utf8)
    let old = try String(contentsOf:source,encoding:.utf8)
    precondition(old == text && saved.contains("Запустим Jitsi завтра.") && saved.contains("не в 15") && !saved.contains("В 16."))
    let updated = TranscriptArchive.read(output,text:saved,duration:9)
    precondition(updated.revisedText() == saved && updated.original == archive.original)
    let doc = TranscriptDocument(archive:updated,text:saved,labels:labels,review:false)
    precondition(doc.rows.count == 2 && doc.active(at:3.5).count == 2)
    let range = doc.active(at:1.8).first!.word!
    precondition((doc.display as NSString).substring(with:range) == "Jitsi")
    precondition(doc.active(at:2.7).first?.word == nil)
    let row = doc.rows[0]
    let words = row.cues.flatMap(\.words).map {
      TranscriptDocument.Word(start:$0.start,end:$0.end,range:NSRange(location:$0.range.location-row.body.location,length:$0.range.length))
    }
    let line = MovieCaptions.Line(start:1000,end:4000,track:0,speaker:row.label,text:row.clean,words:words)
    let mark = line.highlight(1800,mode:"Слово",names:true)!
    precondition((line.display(names:true) as NSString).substring(with:mark) == "Jitsi")
    precondition(line.highlight(2700,mode:"Слово") == nil && line.highlight(1600,mode:"Выкл.") == nil)
    options.glossaries.append(.init(name:"Другой",entries:try LanguageDictionary.parse(
      "Другое;джит си|прочее;пример\nJITSI;джитси|джит си;звонки")))
    let sources = options.glossaries
    let merged = try make()
    precondition(merged.blocks[0].request.input.contains("Jitsi;джит си|джитси;платформа · звонки"))
    precondition(!merged.blocks[0].request.input.contains("Другое;") && merged.origin.glossaries.count == 2)
    precondition(options.glossaries == sources)
    let replay = try LanguagePlan(path:source,labels:labels,duration:9,origin:merged.origin)
    precondition(replay.blocks[0].request.input == merged.blocks[0].request.input)
    options.glossaries.reverse()
    let reversed = try make()
    precondition(reversed.blocks[0].request.input.contains("Другое;джит си|прочее;пример"))
    precondition(!reversed.blocks[0].request.input.contains("JITSI;"))
    let firstCheckpoint = try merged.checkpoint(in:dir), secondCheckpoint = try reversed.checkpoint(in:dir)
    precondition(firstCheckpoint != secondCheckpoint)
    let a = LanguageDictionary(name:"А",entries:try LanguageDictionary.parse(
      "воркфлоу;ворк флоу|workflow;процесс\nтаймкод;тайм-код;время"))
    let b = LanguageDictionary(name:"Б",entries:try LanguageDictionary.parse(
      "workflow;воркфлоу|ворк-флоу;задача\nтайм-код;таймкод;время"))
    let c = LanguageDictionary(name:"В",entries:try LanguageDictionary.parse("Workflow;воркфлоу;задача"))
    options.glossaries = [a,b,c]
    options.wholeDictionary = true
    let wholePlan = try make()
    let combinedTerms = wholePlan.origin.glossaries.flatMap(\.entries)
    precondition(combinedTerms.map(\.spelling) == ["воркфлоу","таймкод"])
    precondition(combinedTerms[0].note == "процесс · задача" && combinedTerms[1].note == "время")
    precondition(Set(combinedTerms.flatMap(\.forms)) == Set([a,b,c].flatMap(\.entries).flatMap(\.forms)))
    precondition(LanguageDictionary.merged([b,a]).flatMap(\.entries).map(\.spelling) == ["workflow","тайм-код"])
    options.wholeDictionary = false
    options.glossaries = []
    options.prompt = lib.prompts[1]
    let document = try make()
    let value = try await document.run(in:dir,resume:false,progress:{_ in}) { _ in
      LanguageReply(text:"[Участник 1] [R1]",model:"real-name",tokens:10)
    }
    precondition(value.output == "Мария [R1]")
    let paths = try value.plan.origin.publish(value.output,beside:source)
    let metadata = try LanguageOrigin.read(paths[1])
    precondition(metadata.prompt == options.prompt && metadata.returned == ["real-name"] && metadata.references["R1"] == 1)
    let retry = try await document.run(in:dir,resume:true,progress:{_ in}) { _ in
      preconditionFailure("Повторная отправка обработанного блока")
    }
    precondition(retry.output == value.output)
    precondition(metadata.transcript == nil && document.blocks[0].request.input.contains("\"id\":\"R1\""))
    let exportDoc = TranscriptDocument(archive:archive,text:text,labels:labels,review:false)
    for format in TranscriptExport.Format.allCases {
      let fields = TranscriptExport(format:format,times:false,people:false,tracks:true)
      options.transcript = fields
      let prepared = try make()
      let request = prepared.blocks[0].request
      let exported = try fields.render(exportDoc,labels:["Дорожка 1","Дорожка 2"])
      precondition(request.input == exported)
      precondition(!request.system.contains("[R1]") && prepared.origin.references.isEmpty && prepared.aliases.isEmpty)
      precondition(!request.input.contains("Мария") && !request.input.contains("Алексей"))
      if format == .plain { precondition(!request.input.contains("Дорожка") && !request.input.contains("00:00")) }
      let sent = try await prepared.run(in:dir,resume:false,progress:{_ in}) { actual in
        precondition(actual.input == request.input && actual.system == request.system)
        return LanguageReply(text:"Готово",model:"test")
      }
      let data = try JSONEncoder().encode(sent.plan.origin)
      let receipt = try JSONDecoder().decode(LanguageOrigin.self,from:data)
      precondition(receipt.transcript == fields)
      let repeated = try LanguagePlan(path:source,labels:labels,duration:9,origin:receipt)
      precondition(repeated.blocks[0].request.input == request.input)
    }
    options.transcript = TranscriptExport(format:.markdown,tracks:true)
    let redacted = try make()
    let marked = redacted.blocks[0].request.input
    precondition(marked.contains("[00:00:01] **[Участник 1] · Дорожка 1**") && !marked.contains("Мария"))
    precondition(redacted.reveal("[Участник 1]") == "Мария")
    options.anonymous = false
    let named = try make()
    precondition(named.blocks[0].request.input.contains("**Мария · Дорожка 1**"))
    options.anonymous = true
    options.glossaries = plan.origin.glossaries
    let glossaryInput = try make().blocks[0].request.input
    precondition(glossaryInput.hasPrefix("Термины\nJitsi;") && glossaryInput.contains("\nРеплики\n[00:00:01]"))
    options.glossaries = []
    options.transcript = nil
    let large = dir.appendingPathComponent("Большая встреча.txt")
    let lines = (0..<60).map { i in
      Chunk(time:Double(i)*2,end:Double(i)*2+0.4,track:0,label:"Мария",
        text:"Предлагаю проверить расчёт и подтвердить срок следующего обсуждения.")
    }
    let largeArchive = TranscriptArchive(engine:"test",duration:121,segments:lines)
    try largeArchive.save(largeArchive.original,to:large)
    let catalogue = Data("""
      {"data":[
        {"id":"demo","context_length":1048576,"max_context_length":695808,"native_context_length":1048576},
        {"id":"fake","max_model_len":"4096"},
        {"id":"fake"},
        {"id":"missing","context_length":null,"n_ctx":false,"max_context_length":-1},
        {"id":"active","context_length":8192,"max_context_length":131072}
      ]}
      """.utf8)
    let listed = try LanguageAPI.parse(catalogue,status:200,models:true).models
    precondition(listed.map(\.id) == ["active","demo","fake","missing"])
    precondition(listed.map(\.context) == [8192,1048576,4096,nil])
    options.profile.context = 262144
    options.useModelContext(listed.first { $0.id == "demo" }?.context)
    precondition(options.profile.blockBudget == 524288 && options.estimatedContext == false)
    let single = try LanguagePlan(path:large,labels:labels,duration:121,origin:options)
    precondition(single.blocks.count == 1)
    options.useModelContext(nil)
    precondition(options.profile.context == LanguageProfile.fallbackContext && options.estimatedContext == true)
    options.useModelContext(listed.first { $0.id == options.profile.model }?.context)
    precondition(options.profile.context == 4096 && options.estimatedContext == false)
    let many = try LanguagePlan(path:large,labels:labels,duration:121,origin:options)
    precondition(many.blocks.count > 2 && many.blocks.flatMap(\.ids).count == 60)
    var sent = [String]()
    do {
      _ = try await many.run(in:dir,resume:false,progress:{_ in}) { request in
        if !sent.isEmpty { throw CancellationError() }
        sent.append(request.input)
        return LanguageReply(text:"Срок [R1]",model:"demo")
      }
      preconditionFailure("Ожидалась отмена")
    } catch is CancellationError {}
    let combined = try await many.run(in:dir,resume:true,progress:{_ in}) { request in
      precondition(!sent.contains(request.input))
      sent.append(request.input)
      return LanguageReply(text:"Срок [R1]",model:"demo")
    }
    precondition(combined.output == "Срок [R1]" && sent.count == many.blocks.count+1)
    let plain = dir.appendingPathComponent("Без меток.txt")
    try Data("План работы".utf8).write(to:plain)
    options.transcript = TranscriptExport(format:.vtt)
    let subtitles = try LanguagePlan(path:large,labels:labels,duration:121,origin:options)
    precondition(subtitles.blocks.count > 1 && subtitles.blocks.flatMap(\.ids) == many.blocks.flatMap(\.ids))
    precondition(subtitles.blocks.allSatisfy { $0.request.size <= 2048 && $0.request.input.hasPrefix("WEBVTT\n\n") })
    precondition(subtitles.origin.instructions.allSatisfy { !$0.contains("[R1]") })
    do {
      _ = try LanguagePlan(path:plain,labels:[],duration:10,origin:options)
      preconditionFailure("Нет интервалов для субтитров")
    } catch is Failure {}
    options.transcript = nil
    options.prompt = lib.prompts[0]
    var untimed = try LanguagePlan(path:plain,labels:[],duration:10,origin:options)
    untimed.groups[0].proposal = "План работы."
    untimed.groups[0].accept = true
    let fixed = dir.appendingPathComponent("После.txt")
    try untimed.save(fixed)
    let bare = try String(contentsOf:fixed,encoding:.utf8)
    let plainArchive = TranscriptArchive.read(fixed,text:bare,duration:10)
    let raw = TranscriptDocument(archive:plainArchive,text:bare,labels:[],review:false)
    precondition(bare == "План работы." && raw.cues.isEmpty)
    let recording = dir.appendingPathComponent("Audio.m4a")
    try Data("audio".utf8).write(to:recording)
    let trash = try RecordingTrash([recording],history:[recording.path:paths.map(\.path)])
    precondition(Set(trash.artifacts.map(\.id)) == Set(paths))
    var profile = LanguageProfile(address:"http://example.org/v1")
    do { _ = try profile.endpoint("models"); preconditionFailure("Открытый внешний сервер") } catch is Failure {}
    profile.address = "https://example.org/v1?key=foo"
    do { _ = try profile.endpoint("models"); preconditionFailure("Ключ в URL") } catch is Failure {}
    let response = Data(#"{"model":"ok","choices":[{"message":{"content":"OK"},"finish_reason":"stop"}]}"#.utf8)
    let parsed = try LanguageAPI.parse(response,status:200,models:false)
    precondition(parsed.text == "OK")
    for status in [302,401,403,404,429,500] {
      do { _ = try LanguageAPI.parse(response,status:status,models:false); preconditionFailure("HTTP \(status)") } catch is Failure {}
    }
    try Data("изменено".utf8).write(to:source,options:.atomic)
    do {
      _ = try draft.restore(path:source,labels:labels,duration:9)
      preconditionFailure("Изменённый исходник")
    } catch is Failure {}
    do { try plan.validate(); preconditionFailure("Смена исходника") } catch {}
    print("PASS LLM dictionary merge, model context, normalization, alignment, version history, glossary, redaction, API errors, documents and resume")
  }
}
