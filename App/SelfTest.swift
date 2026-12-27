// SPDX-License-Identifier: Apache-2.0
#if DEBUG
  import SwiftUI

  // Integration test on a public or local Apple RAW release. Uses a fresh private directory,
  // never the user's application support data, and never configures a NIC.
  @MainActor
  enum SelfTest {
    // Render only isolated test views. Never sample the desktop or a user's windows.
    static func render(
      _ view: some View, _ name: String, width: CGFloat, height: CGFloat, dark: Bool = false
    ) async throws {
      guard CommandLine.arguments.contains("--render-layouts") else { return }
      let output = URL(fileURLWithPath: ".build/screenshots", isDirectory: true)
      try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
      for scheme in [ColorScheme.light, .dark] {
        let variant = scheme == .dark ? "dark" : "light"
        let png = try await snapshot(view, width: width, height: height, scheme: scheme)
        try png.write(to: output.appending(path: "\(name)-\(variant).png"), options: .atomic)
        if dark == (scheme == .dark) {
          try png.write(to: URL(fileURLWithPath: ".build/\(name).png"), options: .atomic)
        }
      }
    }

    static func snapshot(
      _ view: some View, width: CGFloat, height: CGFloat, scheme: ColorScheme
    ) async throws -> Data {
      let hosting = NSHostingView(
        rootView: view.frame(width: width, height: height)
          .background(Color(nsColor: .windowBackgroundColor))
          .environment(\.colorScheme, scheme))
      // A backing window lets AppKit lay out lists and text at the display's native scale.
      let frame = CGRect(x: 0, y: 0, width: width, height: height)
      let surface = NSWindow(
        contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
      surface.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
      surface.contentView = hosting
      defer { surface.contentView = nil }
      hosting.frame = frame
      hosting.layoutSubtreeIfNeeded()
      try await Task.sleep(for: .milliseconds(150))
      surface.displayIfNeeded()
      return try png(hosting)
    }

    private static func png(_ view: NSView, background: NSColor? = nil) throws -> Data {
      guard var bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else {
        throw Failure("Layout failed")
      }
      view.cacheDisplay(in: view.bounds, to: bitmap)
      // SwiftTerm draws glyphs on a transparent layer over its native background.
      if let background {
        let inset = 16 * (view.window?.backingScaleFactor ?? 1)
        let frame = NSRect(
          x: inset, y: inset, width: CGFloat(bitmap.pixelsWide), height: CGFloat(bitmap.pixelsHigh))
        let bounds = frame.insetBy(dx: -inset, dy: -inset)
        guard let layer = bitmap.cgImage, let rgb = CGColorSpace(name: CGColorSpace.sRGB),
          let canvas = CGContext(
            data: nil, width: Int(bounds.width), height: Int(bounds.height),
            bitsPerComponent: 8, bytesPerRow: 0, space: rgb,
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        else { throw Failure("Missing terminal canvas") }
        canvas.setFillColor(background.cgColor)
        canvas.fill(bounds)
        canvas.draw(layer, in: frame)
        guard let image = canvas.makeImage() else { throw Failure("Missing terminal image") }
        bitmap = NSBitmapImageRep(cgImage: image)
      }
      guard let png = bitmap.representation(using: .png, properties: [:]) else {
        throw Failure("Could not encode the layout as PNG")
      }
      return png
    }
    static func wait(_ reason: String, seconds: Int = 25, _ done: () -> Bool) async throws {
      for _ in 0..<(10 * seconds) {
        if done() { return }
        try await Task.sleep(for: .milliseconds(100))
      }
      throw Failure("Timed out checking \(reason)")
    }

    static func run(_ workspace: Workspace) async {
      setbuf(stdout, nil)
      do {
        try check(
          workspace.items.isEmpty && Library.home.lastPathComponent.hasPrefix("saos-ui-"),
          "Expected isolated storage")
        if CommandLine.arguments.contains("--test-import") {
          try await ImportFixture.run()
          try FileManager.default.removeItem(at: Library.home)
          exit(0)
        }
        print("Testing private offline clone")
        try await render(Welcome(workspace: workspace), "welcome", width: 710, height: 540)
        try await render(
          CreateSheet(workspace: workspace), "create", width: 468, height: 600, dark: true)
        try await render(ImageSheet(workspace: workspace), "images", width: 480, height: 500)
        let official = CommandLine.arguments.contains("--official")
        let source: ImportSource?
        if let index = CommandLine.arguments.firstIndex(of: "--apple-image") {
          try check(!official, "Choose either --official or --apple-image.")
          guard let path = CommandLine.arguments.dropFirst(index + 1).first else {
            throw Failure("Expected .raw.gz path")
          }
          let file = URL(fileURLWithPath: path)
          let manifest = try AppleManifest(
            file: file.deletingLastPathComponent().appending(path: Images.manifestName))
          source = .local(file, manifest)
        } else {
          try check(official, "Specify --official to download or --apple-image with a local path.")
          try check(
            workspace.image == nil && workspace.error == nil, "Expected an empty image cache")
          // Match Create & Start with no cached base. Workspace must select .official itself.
          source = nil
          print("Downloading \(Images.version) from the public release in a fresh library")
        }
        workspace.perform(source: source, create: NewMachine(name: workspace.defaultName))
        try await wait("import", seconds: official ? 600 : 60) { workspace.work == nil }
        guard let item = workspace.selected, let image = workspace.image else {
          throw Failure(workspace.error ?? "No machine created")
        }
        if official {
          let info = try metadata(image.file)
          let allocated = info.st_blocks * 512
          try check(
            image.version == Images.version && image.digest == Images.diskSHA256
              && image.compressedDigest == Images.archiveSHA256, "Unexpected release image")
          try check(
            info.st_size == Images.maxSize && allocated > 0 && allocated < info.st_size
              && info.st_mode & 0o222 == 0, "Expected a sparse read-only base")
          print(
            "PASS public download, both pinned SHA-256 digests, \(info.st_size) bytes logical, \(allocated) allocated"
          )
        }
        try await wait("trusted console and SSH") { item.power == .running || item.issue != nil }
        try check(
          item.power == .running && !item.machine.online, item.issue ?? "Machine unavailable")
        print("PASS image import, creation, EFI boot and VSOCK authentication")
        try await render(ManagerView(workspace: workspace), "manager", width: 960, height: 570)
        var moved = false
        do { try Library.delete(item.machine) { _ in moved = true } } catch is Failure {}
        try check(!moved, "Running disk was eligible for deletion")
        try await render(
          MachineDetail(item: item, workspace: workspace), "machine", width: 680, height: 540,
          dark: true)
        try item.rename("Verified machine")
        try check(try Library.records().0.first?.name == "Verified machine", "Rename was not saved")
        item.connect()
        try await wait("terminal window") { item.terminal != nil }
        guard let terminal = item.terminal else { throw Failure("No terminal") }
        let view = terminal.view
        func shows(_ marker: String) -> Bool {
          view.visibleRowsText(0..<view.terminalDimensions.rows).contains { $0.contains(marker) }
        }
        func send(_ line: String) {
          terminal.send(source: view, data: Array((line + "\r").utf8)[...])
        }
        func checkRGB(_ context: String) async throws {
          send("printf '\\033[38;2;18;127;213mQ\\033[0m\\n'")
          try await wait("\(context) 24-bit foreground", seconds: 4) {
            view.terminalContentSnapshot(region: .viewport)?.rows.contains { row in
              row.cells.contains {
                $0.text == "Q" && $0.attribute.fg == .trueColor(red: 18, green: 127, blue: 213)
              }
            } == true
          }
        }
        try await Task.sleep(for: .seconds(1))
        send("saos setup")
        try await wait("saos setup menu") { shows("Leave setup without changes") }
        // Only capture the first login on a disposable guest with the pinned official digest.
        if official, CommandLine.arguments.contains("--render-layouts"),
          CommandLine.arguments.contains("--render-setup")
        {
          try await Task.sleep(for: .milliseconds(250))
          try png(view, background: view.nativeBackgroundColor).write(
            to: URL(fileURLWithPath: ".build/screenshots/setup.png"), options: .atomic)
        }
        send("skip")
        try await wait("saos setup exit") { shows("Setup skipped.") }
        print("PASS interactive saos setup and skip")
        send("printf 'CHECK_%s_%s\\n' \"$TERM\" \"$COLORTERM\"; stty size")
        try await wait("terminal truecolor environment") { shows("CHECK_xterm-256color_truecolor") }
        let before = terminal.getWindowSize()
        terminal.window.setContentSize(NSSize(width: 720, height: 432))
        try await wait("SwiftTerm grid resize") { terminal.getWindowSize().ws_col != before.ws_col }
        try await Task.sleep(for: .milliseconds(400))
        let size = terminal.getWindowSize()
        send("printf 'GRID_%s\\n' \"$(stty size)\"")
        try await wait("SSH PTY window size") { shows("GRID_\(size.ws_row) \(size.ws_col)") }
        try await checkRGB("SwiftTerm")
        print(
          "PASS SwiftTerm input, truecolor and SSH resize \(before.ws_col) → \(size.ws_col) columns"
        )
        let example = "python3 /work/demo/total.py"
        send("saos space create demo && printf 'print(sum(range(101)))\\n' > /work/demo/total.py")
        send(example)
        try await wait("Agent Space example") { shows("5050") }
        send("tmux -T RGB -L saos-test new-session -s smoke")
        try await wait("tmux session") {
          view.terminalInputStateSnapshot()?.isAlternateBuffer == true
        }
        terminal.window.setContentSize(NSSize(width: 890, height: 510))
        try await wait("tmux resize") { terminal.getWindowSize().ws_col != size.ws_col }
        try await Task.sleep(for: .milliseconds(400))
        let resized = terminal.getWindowSize()
        send("printf 'PANE_%s\\n' \"$(stty size)\"")
        // The default tmux status line occupies one row.
        try await wait("tmux PTY size") { shows("PANE_\(resized.ws_row - 1) \(resized.ws_col)") }
        try await checkRGB("tmux -T RGB")
        send("exit")
        try await wait("return from tmux") {
          view.terminalInputStateSnapshot()?.isAlternateBuffer == false
        }
        print(
          "PASS tmux -T RGB resize \(size.ws_col) → \(resized.ws_col) columns and exact 24-bit RGB")
        let count = NSPasteboard.general.changeCount
        view.feed(text: "\u{1b}]52;c;")
        view.feed(text: "dGVzdA==\u{7}\u{1b}]52;c;?\u{1b}\\")
        try await Task.sleep(for: .milliseconds(400))
        try check(
          NSPasteboard.general.changeCount == count && terminal.clipboardRead(source: view) == nil
            && terminal.kittyClipboardCapabilities(source: view).isEmpty,
          "Unexpected clipboard access")
        terminal.window.close()
        try check(
          item.power == .running && item.terminal == nil, "Terminal close affected machine state")
        print("PASS clipboard denial and detached terminal")
        let previous = item.machine.lastStarted
        item.stop(restart: true)
        try await wait("restart") { item.power == .running && item.machine.lastStarted != previous }
        item.connect()
        try await wait("reconnect") { item.terminal != nil }
        guard let reconnected = item.terminal else {
          throw Failure("Missing terminal after restart")
        }
        reconnected.send(source: reconnected.view, data: Array((example + "\r").utf8)[...])
        try await wait("persistent Agent Space example") {
          let screen = reconnected.view
          return screen.visibleRowsText(0..<screen.terminalDimensions.rows).contains {
            $0.trimmingCharacters(in: .whitespaces) == "5050"
          }
        }
        print("PASS documented Agent Space example before and after restart")
        reconnected.window.close()
        item.stop()
        try await wait("stop") { item.power == .stopped }
        let saved = try Library.records().0
        try check(
          saved.count == 1 && saved[0].provisioning == .ready && saved[0].id == item.id,
          "State lost")
        print("PASS persistent rename, seedless restart and clean shutdown")
        if official {
          try ImportFixture.verifyEFI(base: image.file, machine: item.machine.disk)
          print("PASS EFI system partition unchanged across both boots")
        }
        if CommandLine.arguments.contains("--test-stall") {
          item.start()
          try await wait("disposable recovery boot") { item.power == .running }
          // Simulate a guest ignoring ACPI by entering the ordinary wait without sending it.
          // Only this disposable test library ever exercises a forced power cut.
          item.awaitShutdown()
          item.forceStop()
          try check(item.power == .stopping && !item.canForceStop, "Early Force Stop allowed")
          print("Waiting for the 45-second graceful shutdown deadline")
          try await wait("Force Stop availability", seconds: 50) { item.canForceStop }
          try await render(
            MachineDetail(item: item, workspace: workspace), "stalled", width: 590, height: 540)
          item.forceStop()
          item.forceStop()
          try await wait("VZ forced shutdown") { item.power == .stopped }
          try check(!item.canForceStop && item.issue == nil, "Stale Force Stop state")
          print("PASS stalled shutdown, forced power off and recovery")
        }
        let fixtureTrash = Library.home.appending(path: "TestTrash")
        try Library.delete(item.machine) {
          try FileManager.default.moveItem(at: $0, to: fixtureTrash)
        }
        try check(
          try Library.records().0.isEmpty && Library.current() != nil, "Unexpected deletion scope")
        _ = try metadata(fixtureTrash.appending(path: "disk.raw"))
        print("PASS active lock and stopped-machine removal using isolated Trash")
        // Remove only the temporary, randomized fixture of this invocation.
        try FileManager.default.removeItem(at: Library.home)
        print("PASS app smoke test")
        exit(0)
      } catch {
        print("FAIL: \(error.localizedDescription)")
        for item in workspace.items {
          if let issue = item.issue { print(issue) }
          print("Last state: \(item.power) \(item.stage)")
          item.cancelRestart()
          item.stop()
        }
        try? await wait("shutdown", seconds: 45) {
          workspace.items.allSatisfy { $0.power == .stopped }
        }
        if workspace.items.allSatisfy({ $0.power == .stopped }) { exit(1) }
      }
    }
  }
#endif
