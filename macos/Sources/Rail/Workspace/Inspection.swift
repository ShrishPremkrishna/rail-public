import Foundation

/// A request for local RAIL work, without giving a model a writable shell.
struct Inspection: Decodable {
  let frames: [String]?
  let speech: [String]?
  let voice: [String]?
  let cuts: [String]?
  let checks: [String]?
  let samples: [Sample]?

  struct Sample: Decodable {
    let clip: String
    let title: String
    let at: Double?
    let text: String?
    let zoom: Double?
    let y: Double?
    let size: Double?
    let color: String?
  }
  let music: [String]?
  let sfx: [String]?

  static func parse(_ reply: String) throws -> Inspection? {
    let ticks = String(repeating: "\u{60}", count: 3)
    guard let start = reply.range(of: ticks + "rail-inspect\n") else { return nil }
    let tail = reply[start.upperBound...]
    guard let end = tail.range(of: "\n" + ticks),
      let request = try? JSONDecoder().decode(
        Inspection.self, from: Data(tail[..<end.lowerBound].utf8))
    else {
      throw StudioError("The inspection request was incomplete.")
    }
    return request
  }

  struct Result {
    let report: String
    let cards: String?
    let samplesOnly: Bool
  }

  func renderSamples(
    _ project: Project, in space: Workspace,
    status: @escaping @MainActor (String) -> Void
  ) async throws -> String? {
    guard let samples, !samples.isEmpty else { return nil }
    guard samples.count <= 6 else { throw StudioError("Choose up to six previews.") }
    let destination = project.folder.appending(path: "samples/styles/\(UUID().uuidString)")
    guard project.folder.containsFile(destination) else {
      throw StudioError("Invalid sample folder.")
    }
    let fm = FileManager.default
    try fm.createDirectory(at: destination, withIntermediateDirectories: true)
    var keep = false
    defer { if !keep { try? fm.removeItem(at: destination) } }
    var cards = [[String: String]]()
    for (index, sample) in samples.enumerated() {
      try Task.checkCancellation()
      guard
        let clip = project.clips.first(where: { "clips/" + $0.lastPathComponent == sample.clip }),
        project.folder.containsFile(clip),
        (sample.text?.count ?? 0) <= 180, sample.title.count <= 100,
        (1...3).contains(sample.zoom ?? 1), (0...1).contains(sample.y ?? 0.5),
        (0.01...0.3).contains(sample.size ?? 0.058), (sample.at ?? 0) >= 0
      else {
        throw StudioError("Choose an existing clip, a valid timestamp and a zoom between 1 and 3.")
      }
      await status("Making preview \(index+1) of \(samples.count)")
      let output = destination.appending(path: "option-\(index+1).png")
      var args = ["sample", project.folder.path, "--clip", sample.clip, "--output", output.path]
      var settings = [String]()
      for (flag, value) in [
        ("at", sample.at), ("zoom", sample.zoom), ("y", sample.y), ("size", sample.size),
      ] {
        if let value {
          args += ["--" + flag, String(value)]
          settings.append("\(flag) \(value)")
        }
      }
      if let text = sample.text { args += ["--text=" + text] }
      if let color = sample.color {
        args += ["--color", color]
        settings.append(color)
      }
      try await space.run("studio", args)
      guard output.exists else { throw StudioError("The preview did not render.") }
      cards.append([
        "path": space.relative(output), "title": sample.title,
        "note": settings.joined(separator: " · "),
      ])
    }
    let ticks = String(repeating: "\u{60}", count: 3)
    let data = try JSONSerialization.data(
      withJSONObject: cards, options: [.withoutEscapingSlashes, .sortedKeys])
    keep = true
    return ticks + "rail-card\n" + String(decoding: data, as: UTF8.self) + "\n" + ticks
  }

  func perform(
    _ project: Project, in space: Workspace, status: @escaping @MainActor (String) -> Void
  ) async throws -> Result {
    var report = [String]()
    for (name, files) in [("look", frames), ("words", speech), ("voice", voice), ("cut", cuts)] {
      for rel in files ?? [] {
        try Task.checkCancellation()
        guard let src = project.clips.first(where: { "clips/" + $0.lastPathComponent == rel }),
          project.folder.containsFile(src)
        else {
          throw StudioError("Inspection needs a clip from the open project.")
        }
        let stem = src.deletingPathExtension().lastPathComponent
        let transcript = project.folder.appending(path: "transcripts/\(stem).json")
        let cleaned = project.folder.appending(path: "work/\(stem)-voice.wav")
        var flags = [String]()
        let out: URL
        let step: String
        var dependencies = [src]
        switch name {
        case "look":
          out = project.folder.appending(path: "work/\(stem)-sheet.jpg")
          step = "Sampling "
        case "words":
          out = transcript
          step = "Transcribing "
        case "voice":
          out = cleaned
          step = "Cleaning voice in "
        default:
          step = "Planning cuts for "
          for (option, url) in [("--words", transcript), ("--voice", cleaned)]
          where url.exists && project.folder.containsFile(url) {
            flags += [option, url.path]
            dependencies.append(url)
          }
          out = project.folder.appending(path: "work/rail-plans/\(stem)-keep.json")
        }
        guard project.folder.containsFile(out) else {
          throw StudioError("Invalid inspection destination.")
        }
        if !out.exists
          || (name == "cut" && dependencies.contains(where: { $0.modified > out.modified }))
        {
          await status(step + src.lastPathComponent)
          try FileManager.default.createDirectory(
            at: out.deletingLastPathComponent(), withIntermediateDirectories: true)
          let tmp = out.deletingLastPathComponent().appending(
            path: ".\(UUID().uuidString).\(out.pathExtension)")
          defer { if tmp.exists { try? FileManager.default.removeItem(at: tmp) } }
          do {
            let args =
              name == "cut" ? ["plan", src.path, "-o", tmp.path] + flags : [src.path, tmp.path]
            try await space.run(name, args)
            try Task.checkCancellation()
            if name == "cut" && out.exists {
              _ = try FileManager.default.replaceItemAt(out, withItemAt: tmp)
            } else {
              try FileManager.default.moveItem(at: tmp, to: out)
            }
          } catch {
            try Task.checkCancellation()
            report.append("Could not process \(rel): \(error.localizedDescription.suffix(250))")
            continue
          }
        }
        report.append(space.relative(out))
        if name == "cut", let raw = try? Data(contentsOf: out),
          let ranges = try? JSONSerialization.jsonObject(with: raw) as? [[String: Any]]
        {
          let keeps = ranges.prefix(80).compactMap { row -> String? in
            guard let start = row["in"] as? NSNumber, let end = row["out"] as? NSNumber else {
              return nil
            }
            return "\(start)-\(end) \((row["text"] as? String ?? "").prefix(80))"
          }
          report.append("Suggested source ranges for \(rel): " + keeps.joined(separator: " | "))
        }
        if name == "words", let raw = try? Data(contentsOf: out),
          let json = try? JSONSerialization.jsonObject(with: raw) as? [String: Any],
          let segments = json["segments"] as? [[String: Any]]
        {
          let lines = segments.compactMap { s -> String? in
            guard let start = s["start"] as? NSNumber, let text = s["text"] as? String else {
              return nil
            }
            return "\(start)s \(text)"
          }.joined(separator: "\n")
          report.append(String(lines.prefix(3200)))
        }
      }
    }
    for (kind, files) in [("music", music), ("sfx", sfx)] {
      for path in files ?? [] {
        let src = project.folder.appending(path: path)
        guard src.isSound, src.exists, project.folder.containsFile(src),
          ["clips", "broll", "audio"].contains(
            path.split(separator: "/").first.map(String.init) ?? ""),
          !path.split(separator: "/").contains("..")
        else { throw StudioError("Choose a local audio file in this project.") }
        let folder = space.root.appending(path: kind + "/imports")
        guard space.root.containsFile(folder) else {
          throw StudioError("Invalid sound library folder.")
        }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let target = folder.appending(path: src.lastPathComponent)
        try FileManager.default.copyItem(at: src, to: target)
        report.append("Imported " + space.relative(target))
      }
    }
    for name in checks ?? [] {
      guard
        let file = project.folder.appending(path: "renders").children.first(where: {
          $0.lastPathComponent == name && $0.isMovie
        }),
        project.folder.containsFile(file)
      else { throw StudioError("Choose an exported movie in this project.") }
      await status("Checking " + name)
      let platform = ["tiktok", "youtube"].first { name.contains("-" + $0) } ?? "instagram"
      let result = try await space.checkExport(file, in: project, preset: platform)
      report.append(result)
    }
    let cards = try await renderSamples(project, in: space, status: status)
    return Result(
      report: String(report.joined(separator: "\n").prefix(9000)), cards: cards,
      samplesOnly: report.isEmpty && cards != nil)
  }
}

extension Workspace {
  /// The real RAIL checker returns a nonzero status for a completed report containing failures.
  func checkExport(_ file: URL, in project: Project, preset: String) async throws -> String {
    let reports = project.folder.appending(path: "work/checks")
    guard project.folder.containsFile(reports) else { throw StudioError("Invalid report folder.") }
    let directory = reports.appending(path: UUID().uuidString)
    let report = directory.appending(path: "report.json")
    do {
      try await run("check", [file.path, "-o", directory.path, "--no-words", "--platform", preset])
    } catch {
      try Task.checkCancellation()
      guard report.exists else { throw error }
    }
    let data = try Data(contentsOf: report)
    guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
      let lines = json["lines"] as? [[String: Any]]
    else { throw StudioError("Unreadable check report.") }
    let issues = lines.filter { ["FAIL", "WARN"].contains($0["level"] as? String ?? "") }
      .prefix(8).compactMap { $0["message"] as? String }
    return relative(report) + " (technical checks only, speech not checked) "
      + (issues.isEmpty ? "No technical issues reported." : issues.joined(separator: " • "))
  }
}
