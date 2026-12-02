import CryptoKit
import Darwin
import Foundation

struct MacCredentialStore {
  let directory: URL
  private let files = FileManager.default

  init(directory: URL) {
    self.directory = directory
  }

  init() throws {
    let support = try FileManager.default.url(
      for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
    let app = support.appendingPathComponent(
      Bundle.main.bundleIdentifier ?? "io.github.renjiegod.maokai", isDirectory: true)
    self.init(directory: app.appendingPathComponent("credentials", isDirectory: true))
  }

  func read(_ key: String) throws -> String? {
    do {
      return try String(contentsOf: file(for: key), encoding: .utf8)
    } catch CocoaError.fileReadNoSuchFile {
      return nil
    }
  }

  func write(_ key: String, value: String) throws {
    try files.createDirectory(
      at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    // Give the file owner-only permissions before writing any credential.
    let pending = directory.appendingPathComponent(".\(UUID().uuidString)")
    let descriptor = open(pending.path, O_WRONLY | O_CREAT | O_EXCL, 0o600)
    guard descriptor >= 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
    defer { try? files.removeItem(at: pending) }
    let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
    try handle.write(contentsOf: Data(value.utf8))
    try handle.close()

    // Atomically replace only this key, including when two app processes write.
    guard rename(pending.path, file(for: key).path) == 0 else {
      throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
    }
  }

  func delete(_ key: String) throws {
    do {
      try files.removeItem(at: file(for: key))
    } catch CocoaError.fileNoSuchFile {
      // Deleting an absent key is idempotent.
    }
  }

  private func file(for key: String) -> URL {
    let filename = SHA256.hash(data: Data(key.utf8)).map { String(format: "%02x", $0) }.joined()
    return directory.appendingPathComponent(filename, isDirectory: false)
  }
}
