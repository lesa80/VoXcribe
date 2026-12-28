// Run with the macOS Swift command line tools. No signing key is written to a file.
import Foundation
import Security
import CryptoKit

func fail(_ text: String) -> Never {
  FileHandle.standardError.write(Data((text + "\n").utf8))
  exit(1)
}

func check(_ status: OSStatus) {
  if status != errSecSuccess {
    fail((SecCopyErrorMessageString(status, nil) as String?) ?? "Ошибка Связки ключей \(status)")
  }
}

let name = "VoXcribe Local Signing"
var keychain: SecKeychain?
check(SecKeychainCopyDefault(&keychain))
guard let keychain else { fail("Нет Связки ключей пользователя.") }
let folder = URL.applicationSupportDirectory.appendingPathComponent("VoXcribe/LocalSigning")
let pin = folder.appendingPathComponent("identity")
let fm = FileManager.default
try fm.createDirectory(at: folder, withIntermediateDirectories: true,
                       attributes: [.posixPermissions: 0o700])
guard !fm.fileExists(atPath: pin.path) else {
  fail("Локальная подпись уже настроена. Для проверки используйте Tools/test-signing.sh.")
}

// Refuse to silently replace an existing identity, including after a preferences reset.
let query: [String: Any] = [kSecClass as String: kSecClassCertificate,
  kSecAttrLabel as String: name, kSecMatchSearchList as String: [keychain]]
let lookup = SecItemCopyMatching(query as CFDictionary, nil)
if lookup == errSecSuccess { fail("Сертификат VoXcribe уже существует. Восстановите файл identity из резервной копии.") }
if lookup != errSecItemNotFound { check(lookup) }

let temp = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
try fm.createDirectory(at: temp, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
defer { try? fm.removeItem(at: temp) }
let config = temp.appendingPathComponent("openssl.cnf")
let cert = temp.appendingPathComponent("certificate.crt")
try """
[req]
prompt = no
distinguished_name = subject
x509_extensions = signing
[subject]
CN = \(name)
[signing]
basicConstraints = critical,CA:FALSE
keyUsage = critical,digitalSignature
extendedKeyUsage = critical,codeSigning
subjectKeyIdentifier = hash
""".write(to: config, atomically: true, encoding: .utf8)

var codesign: SecTrustedApplication?
check(SecTrustedApplicationCreateFromPath("/usr/bin/codesign", &codesign))
var access: SecAccess?
check(SecAccessCreate(name as CFString, [codesign!] as CFArray, &access))
let attributes = [kSecAttrIsPermanent, kSecAttrIsSensitive] as CFArray
let usage = [kSecAttrCanSign] as CFArray
var params = SecItemImportExportKeyParameters()
params.accessRef = .passUnretained(access!)
params.keyUsage = .passUnretained(usage)
params.keyAttributes = .passUnretained(attributes)

let process = Process()
process.executableURL = URL(fileURLWithPath: "/usr/bin/openssl")
let duration = Calendar(identifier: .gregorian).date(byAdding: .year, value: 10, to: Date())!
let days = Int((duration.timeIntervalSinceNow / 86400).rounded())
process.arguments = ["req", "-x509", "-newkey", "rsa:3072", "-nodes", "-sha256",
                     "-config", config.path, "-days", String(days), "-keyout", "/dev/stdout", "-out", cert.path]
let pipe = Pipe()
process.standardOutput = pipe
process.standardError = FileHandle.nullDevice
try process.run()
var key = pipe.fileHandleForReading.readDataToEndOfFile()
defer { key.resetBytes(in: 0..<key.count) }
process.waitUntilExit()
guard process.terminationStatus == 0, !key.isEmpty else { fail("Не удалось создать ключ для подписи.") }
let pem = try String(contentsOf: cert, encoding: .utf8)
let base64 = pem.split(separator: "\n").filter { !$0.hasPrefix("-") }.joined()
guard let der = Data(base64Encoded: base64), let certificate = SecCertificateCreateWithData(nil, der as CFData),
      SecCertificateCopySubjectSummary(certificate) as String? == name else { fail("Некорректный сертификат.") }
var format = SecExternalFormat.formatUnknown
var kind = SecExternalItemType.itemTypePrivateKey
let status = withExtendedLifetime((attributes, usage, access)) {
  SecItemImport(key as CFData, nil, &format, &kind, [], &params, keychain, nil)
}
check(status)
check(SecCertificateAddToKeychain(certificate, keychain))
var identity: SecIdentity?
check(SecIdentityCreateWithCertificate(keychain, certificate, &identity))
// codesign selects an identity by its 40-hex certificate fingerprint.
let id = Insecure.SHA1.hash(data: der).map { String(format: "%02X", $0) }.joined()
try Data((id + "\n").utf8).write(to: pin, options: .withoutOverwriting)
print("Создан сертификат VoXcribe Local Signing на 10 лет.")
