import Darwin
import Foundation

struct Identity: Equatable {
  let device: dev_t
  let inode: ino_t
  let size: off_t
  let seconds: Int
  let nanos: Int
  func sameFile(_ other: Self) -> Bool { device == other.device && inode == other.inode }
}

/// Check every directory component, including dangling links, before SQLite
/// resolves a pathname. Data and temporary files remain on the same volume.
struct Paths {
  let home: URL
  var root: URL { home.appendingPathComponent(".workinghours-headless") }
  var live: URL {
    home.appendingPathComponent("Library/Containers/mac.partl.workinghours/Data/data.db")
  }
  func absent(_ url: URL) -> Bool {
    var info = stat()
    return lstat(url.path, &info) != 0 && errno == ENOENT
  }
  func noSidecars(_ url: URL) throws {
    for suffix in ["-wal", "-shm", "-journal"] {
      try require(
        absent(URL(fileURLWithPath: url.path + suffix)), "SQLite sidecars present or unreadable")
    }
  }
  func directories(_ dir: URL) throws {
    var current = dir
    while current.path != "/" {
      var info = stat()
      try require(
        lstat(current.path, &info) == 0 && (info.st_mode & S_IFMT) == S_IFDIR,
        "Expected directories without links")
      current.deleteLastPathComponent()
    }
  }
  @discardableResult func regular(_ url: URL) throws -> Identity {
    try directories(url.deletingLastPathComponent())
    var info = stat()
    try require(
      lstat(url.path, &info) == 0 && (info.st_mode & S_IFMT) == S_IFREG && info.st_nlink == 1
        && info.st_uid == getuid(), "Expected an owned regular file without links")
    try noSidecars(url)
    return Identity(
      device: info.st_dev, inode: info.st_ino, size: info.st_size,
      seconds: info.st_mtimespec.tv_sec, nanos: info.st_mtimespec.tv_nsec)
  }
  func workspace(_ file: URL, new: Bool = false, create: Bool = false) throws {
    if create && absent(root) {
      try require(mkdir(root.path, 0o700) == 0, "Cannot create workspace")
    }
    var info = stat()
    try require(
      lstat(root.path, &info) == 0 && info.st_uid == getuid() && info.st_mode & 0o077 == 0,
      "Workspace must be private (0700)")
    try require(
      file.path.hasPrefix(root.path + "/") && file.pathExtension == "db"
        && !file.pathComponents.contains(".."), "Expected workspace .db file")
    try directories(file.deletingLastPathComponent())
    if new {
      try require(absent(file), "Output already exists")
      try noSidecars(file)
    } else {
      try regular(file)
    }
  }
  func stage<T>(for destination: URL, _ body: (URL) throws -> T) throws -> T {
    let folder = destination.deletingLastPathComponent().appendingPathComponent(
      ".wh-" + UUID().uuidString)
    try require(mkdir(folder.path, 0o700) == 0, "Cannot create private staging directory")
    defer { try? FileManager.default.removeItem(at: folder) }
    let tmp = folder.appendingPathComponent("stage.db")
    let fd = open(tmp.path, O_CREAT | O_EXCL | O_WRONLY | O_NOFOLLOW, 0o600)
    try require(fd >= 0, "Cannot stage database")
    close(fd)
    return try body(tmp)
  }
  func publish(_ tmp: URL, to output: URL) throws {
    try regular(tmp)
    let handle = try FileHandle(forReadingFrom: tmp)
    defer { try? handle.close() }
    try handle.synchronize()
    try workspace(output, new: true)
    try require(link(tmp.path, output.path) == 0, "Cannot publish without overwriting")
    try require(unlink(tmp.path) == 0, "Cannot detach staged file")
    try regular(output)
  }
  func read(_ file: URL) throws -> State {
    let id = try regular(file)
    let db = try DB(file)
    defer { db.close() }
    let state = try db.snapshot()
    try require(try regular(file) == id, "Database changed during read")
    return state
  }
}

enum ProcessGuard {
  static func run(_ path: String, _ args: [String], timeout: TimeInterval = 10) throws -> (
    Int32, String
  ) {
    let task = Process()
    task.executableURL = URL(fileURLWithPath: path)
    task.arguments = args
    let pipe = Pipe()
    task.standardOutput = pipe
    task.standardError = pipe
    try task.run()
    let deadline = DispatchTime.now() + timeout
    let watchdog = DispatchWorkItem {
      if task.isRunning { task.terminate() }
    }
    DispatchQueue.global().asyncAfter(deadline: deadline, execute: watchdog)
    defer { watchdog.cancel() }
    let output = pipe.fileHandleForReading.readDataToEndOfFile()
    task.waitUntilExit()
    try require(DispatchTime.now() < deadline, "Process check timed out")
    try require(task.terminationReason == .exit, "Process check failed")
    return (task.terminationStatus, String(decoding: output, as: UTF8.self))
  }
  static func validateHandles(_ status: Int32, _ text: String, locked: Bool) throws {
    let holders = Set(text.split(whereSeparator: { $0.isWhitespace }).map(String.init))
    if locked {
      try require(
        status == 0 && holders == [String(getpid())],
        "Cannot confirm sole ownership of database handle")
    } else {
      try require(status == 1 && holders.isEmpty, "Database is open or handle check failed")
    }
  }
  static func stopped(_ url: URL, _ locked: Bool) throws {
    let (rc, processes) = try run("/bin/ps", ["-axo", "pid=,comm="])
    try require(
      rc == 0 && !processes.isEmpty && !processes.contains("/WorkingHours.app/"),
      "WorkingHours is running or cannot be checked")
    let (status, handles) = try run("/usr/sbin/lsof", ["-n", "-t", url.path])
    try validateHandles(status, handles, locked: locked)
  }
}
