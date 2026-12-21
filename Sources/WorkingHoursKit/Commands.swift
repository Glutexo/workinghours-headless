import Foundation

public enum CommandLineTool {
  static let help = """
    whctl — offline WorkingHours for macOS
      snapshot OUTPUT.db
      inspect SOURCE.db [--id ID | --last N] [--catalog]
      plan SOURCE.db --id ID [--description TEXT] [--details TEXT]
      preview SOURCE.db OUTPUT.db --plan FILE
      apply SOURCE.db --plan FILE --preview OUTPUT.db --approve PLAN_SHA256
    Use a single - for private text from stdin. Files live under ~/.workinghours-headless.
    Only apply can write the app database. Quit the app and widgets first.
    """
  public static func main(_ arguments: [String]) -> Int32 {
    if arguments.isEmpty || arguments.contains("--help") || arguments == ["-h"] {
      print(help)
      return 0
    }
    do {
      let tool = Tool(
        home: FileManager.default.homeDirectoryForCurrentUser.resolvingSymlinksInPath())
      print(Value.object(try tool.run(arguments)).json)
      return 0
    } catch {
      var response: Row = ["error": .str(String(describing: error))]
      if arguments.first == "apply" {
        response["warning"] = .str(
          "Read back the target before retrying. Failure can occur after commit.")
      }
      FileHandle.standardError.write(Value.object(response).encoded + Data([10]))
      return 2
    }
  }
}

extension Tool {
  func run(_ args: [String]) throws -> Row {
    guard let command = args.first else { throw Failure("Missing command") }
    var pos = [String]()
    var options = [String: String]()
    var i = 1
    while i < args.count {
      let name = args[i]
      i += 1
      if !name.hasPrefix("--") {
        pos.append(name)
        continue
      }
      try require(options[name] == nil, "Duplicate option")
      if name == "--catalog" {
        options[name] = "yes"
        continue
      }
      try require(i < args.count, "Missing option value")
      options[name] = args[i]
      i += 1
    }
    func valid(_ allowed: Set<String>, _ required: Set<String> = []) throws {
      try require(
        Set(options.keys).isSubset(of: allowed) && required.isSubset(of: Set(options.keys)),
        "Invalid or missing options (see --help)")
    }
    func number(_ key: String) throws -> Int64? {
      guard let text = options[key] else { return nil }
      guard let value = Int64(text), value > 0 else { throw Failure("Invalid positive integer") }
      return value
    }
    func file(_ path: String) throws -> URL {
      try require(!path.isEmpty && !path.split(separator: "/").contains(".."), "Invalid path")
      return URL(fileURLWithPath: path)
    }
    try require(
      pos.count == (command == "preview" ? 2 : 1), "Wrong number of file arguments (see --help)")
    let source = try file(pos[0])
    switch command {
    case "snapshot":
      try valid([])
      return try backup(source)
    case "inspect":
      try valid(["--id", "--last", "--catalog"])
      try require(
        options["--id"] == nil || options["--last"] == nil, "Choose either --id or --last")
      return try inspect(
        source, id: number("--id"), last: number("--last"), catalog: options["--catalog"] != nil)
    case "plan":
      try valid(["--id", "--description", "--details"], ["--id"])
      let info = try inspect(source, id: number("--id"), last: nil, catalog: false)
      let before = try info.obj("before")
      try require(try before.int("End") > 0, "Cannot edit a running timer")
      var fields = Row()
      var readInput = false
      for key in ["Description", "Details"] {
        guard var text = options["--" + key.lowercased()] else { continue }
        if text == "-" {
          try require(!readInput, "Only one field may read stdin")
          text = try input()
          readInput = true
        }
        try require(text.unicodeScalars.count <= 65536, "Text too long")
        if before[key] != .str(text) { fields[key] = .str(text) }
      }
      try require(!fields.isEmpty, "Specify an actual change")
      let start = try before.int("Start")
      let end = try before.int("End")
      try require(
        start > 0 && end > start && before["Duration"] == .int(end - start),
        "Unsupported timer span")
      let op: Row = [
        "before": .object(before), "tags_before": info["tags_before"]!, "set": .object(fields),
      ]
      return [
        "format": .int(1), "source_sha256": info["source_sha256"]!, "updates": .rows([op]),
        "inserts": .array([]), "deletes": .array([]),
      ]
    case "preview":
      try valid(["--plan"], ["--plan"])
      return try preview(Plan(file: file(options["--plan"]!)), source: source, output: file(pos[1]))
    case "apply":
      let mandatory: Set<String> = ["--plan", "--preview", "--approve"]
      try valid(mandatory, mandatory)
      return try apply(
        Plan(file: file(options["--plan"]!)), source: source, preview: file(options["--preview"]!),
        approval: options["--approve"]!)
    default: throw Failure("Unsupported command")
    }
  }
}
