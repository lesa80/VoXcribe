import Accelerate
import CoreML
import Foundation

/// Local smkrv GigaAM v4 E2E, one 30 s window at a time.
final class GigaAM {
  let tokens: [String]
  let enc: MLModel
  let dec: MLModel
  let joint: MLModel
  let setup: vDSP_DFT_Setup
  init(folder: URL) throws {
    tokens = try JSONDecoder().decode(
      [String].self, from: Data(contentsOf: folder.appendingPathComponent("tokens.json")))
    guard tokens.count == 1024, let transform = vDSP_DFT_zop_CreateSetup(nil, 320, .FORWARD) else {
      throw Failure("Повреждена модель GigaAM.")
    }
    func load(_ name: String, _ units: MLComputeUnits) throws -> MLModel {
      let cfg = MLModelConfiguration()
      cfg.computeUnits = units
      return try MLModel(
        contentsOf: folder.appendingPathComponent(name + ".mlmodelc"), configuration: cfg)
    }
    enc = try load("Encoder", .all)
    dec = try load("DecoderStep", .cpuOnly)
    joint = try load("JointStep", .cpuOnly)
    setup = transform
    for m in 0..<64 {
      for k in 0...160 {
        let x = Double(k) * 50
        let v = min((x - hz[m]) / (hz[m + 1] - hz[m]), (hz[m + 2] - x) / (hz[m + 2] - hz[m + 1]))
        if v > 0 { bank[m].append((k, Float(v))) }
      }
    }
  }
  deinit { vDSP_DFT_DestroySetup(setup) }
  func transcribe(_ pcm: [Float]) throws -> String {
    try phrases(pcm).map(\.text).joined(separator: " ")
  }
  func phrases(_ pcm: [Float]) throws -> [Phrase] {
    guard pcm.count >= 320 else { return [] }
    let (features, length) = try features(pcm)
    return try decode(predict(enc, ["features": features, "length": length]))
  }
  func floats(_ x: MLMultiArray) -> UnsafeMutablePointer<Float> {
    precondition(x.dataType == .float32)
    return x.dataPointer.assumingMemoryBound(to: Float.self)
  }
  func array(_ shape: [NSNumber], _ type: MLMultiArrayDataType = .float32) throws -> MLMultiArray {
    let a = try MLMultiArray(shape: shape, dataType: type)
    memset(a.dataPointer, 0, a.count * 4)
    return a
  }
  let hann = (0..<320).map { Float(0.5 - 0.5 * cos(2 * Double.pi * Double($0) / 320)) }
  let hz = (0...65).map { 700 * (pow(1 + 8000.0 / 700, Double($0) / 65) - 1) }
  var bank = [[(Int, Float)]](repeating: [], count: 64)
  func features(_ pcm: [Float]) throws -> (MLMultiArray, MLMultiArray) {
    let n = pcm.count / 160 - 1
    precondition(n > 0 && n <= 2999)
    let a = try array([1, 64, 2999])
    let l = try array([1], .int32)
    l[0] = NSNumber(value: n)
    let mel = floats(a)
    let zero = [Float](repeating: 0, count: 320)
    var x = zero
    var re = zero
    var im = zero
    var power = zero
    for j in 0..<n {
      for i in 0..<320 { x[i] = pcm[160 * j + i] * hann[i] }
      vDSP_DFT_Execute(setup, x, zero, &re, &im)
      for k in 0...160 { power[k] = re[k] * re[k] + im[k] * im[k] }
      for m in 0..<64 {
        var sum: Float = 0
        for (k, w) in bank[m] { sum += power[k] * w }
        mel[m * 2999 + j] = log(min(1e9, max(1e-9, sum)))
      }
    }
    return (a, l)
  }
  func predict(_ model: MLModel, _ inputs: [String: MLMultiArray]) throws -> MLFeatureProvider {
    try model.prediction(from: MLDictionaryFeatureProvider(dictionary: inputs))
  }
  func value(_ p: MLFeatureProvider, _ key: String) -> MLMultiArray {
    p.featureValue(for: key)!.multiArrayValue!
  }
  func decode(_ result: MLFeatureProvider) throws -> [Phrase] {
    let seq = value(result, "encoded")
    let n = value(result, "encoded_len")[0].intValue
    let stride = seq.strides.map { $0.intValue }
    let t = try array([1, 1], .int32)
    let frame = try array([1, 768])
    var h = try array([1, 1, 320])
    var c = try array([1, 1, 320])
    func step(_ i: Int) throws -> MLMultiArray {
      t[0] = NSNumber(value: i)
      let p = try predict(dec, ["token": t, "h_in": h, "c_in": c])
      h = value(p, "h_out")
      c = value(p, "c_out")
      return value(p, "dec_out")
    }
    var context = try step(1024)
    var pieces = [Piece]()
    for j in 0..<n {
      try autoreleasepool {
        let f = floats(frame)
        let a = seq.dataPointer.assumingMemoryBound(to: Float16.self)
        guard seq.dataType == .float16, n <= 750 else {
          throw Failure("Неожиданный формат GigaAM.")
        }
        for k in 0..<768 { f[k] = Float(a[stride[1] * k + j * stride[2]]) }
        for _ in 0..<10 {
          let out = try predict(joint, ["enc_t": frame, "dec_t": context])
          let logits = value(out, "logits")
          let v = floats(logits)
          var best = 0
          for k in 1...1024 { if v[k] > v[best] { best = k } }
          if best == 1024 { break }
          pieces.append(Piece(frame: j, token: tokens[best]))
          context = try step(best)
        }
      }
    }
    return Self.group(pieces)
  }

  struct Piece {
    let frame: Int
    let token: String
  }
  struct Phrase {
    var start: Double
    var end: Double
    var text: String
    var words: [Word]
  }
  struct Word {
    var start: Double
    var end: Double
    var text: String
  }
  // A token's RNNT emission frame is an estimate, not a forced alignment.
  static func group(_ pieces: [Piece]) -> [Phrase] {
    var phrases = [Phrase]()
    var body = ""
    var first = 0
    var last = 0
    var words = [Word]()
    func emit() {
      let text = body.trimmingCharacters(in: .whitespacesAndNewlines)
      if !text.isEmpty {
        phrases.append(
          Phrase(start: Double(first) * 0.04, end: Double(last + 1) * 0.04, text: text, words: words))
      }
      body = ""
      words.removeAll(keepingCapacity: true)
    }
    for piece in pieces {
      if piece.token.hasPrefix("▁"), !body.isEmpty {
        let newSentence = body.last.map { ".!?…".contains($0) } ?? false
        if newSentence || piece.frame - last >= 22 || piece.frame - first >= 300 { emit() }
      }
      if body.isEmpty { first = piece.frame }
      let token = piece.token.replacingOccurrences(of: "▁", with: " ")
      if words.isEmpty || piece.token.hasPrefix("▁") {
        let t = Double(piece.frame) * 0.04
        if !words.isEmpty { words[words.count - 1].end = max(words.last!.end, t) }
        words.append(Word(start: t, end: t + 0.04, text: ""))
      }
      words[words.count - 1].text += token.trimmingCharacters(in: .whitespaces)
      words[words.count - 1].end = Double(piece.frame + 1) * 0.04
      body += token
      last = piece.frame
    }
    emit()
    return phrases
  }
}
