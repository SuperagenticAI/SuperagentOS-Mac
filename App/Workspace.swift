// SPDX-License-Identifier: Apache-2.0
import SwiftUI

@MainActor
final class Workspace: ObservableObject {
  @Published var items: [Runtime] = []
  @Published var selection: UUID?
  @Published var image: SystemImage?
  @Published var work: Work?
  @Published var error: String?
  @Published var newMachine = false
  @Published var importImage = false
  @Published var quitting = false
  var began = Date()
  private var task: Task<Void, Never>?
  private var job: UUID?
  var selected: Runtime? { items.first { $0.id == selection } }

  init() {
    do {
      try Library.prepare()
      let (records, skipped) = try Library.records()
      items = records.map(Runtime.init)
      selection = items.first?.id
      if skipped > 0 {
        error = "\(skipped) unreadable machine records were preserved. Check the Machines folder."
      }
      image = try Library.current()
    } catch { self.error = error.localizedDescription }
  }

  func unique(_ name: String, except: UUID? = nil) -> Bool {
    let value = name.trimmingCharacters(in: .whitespacesAndNewlines)
    return !value.isEmpty && value.count <= 64 && !value.contains(where: { $0.isNewline })
      && !items.contains {
        $0.id != except && $0.machine.name.localizedCaseInsensitiveCompare(value) == .orderedSame
      }
  }

  var defaultName: String {
    var i = 1
    while !unique("Machine \(i)") { i += 1 }
    return "Machine \(i)"
  }

  func perform(source: ImportSource? = nil, create: NewMachine? = nil) {
    guard task == nil, !quitting else { return }
    let id = UUID()
    job = id
    began = Date()
    work = Work(title: "Preparing storage")
    let current = image
    let report: Report = { [weak self] progress in
      Task { @MainActor [weak self] in
        if self?.job == id { self?.work = progress }
      }
    }
    let operation = Task.detached(priority: .userInitiated) {
      () throws -> (SystemImage, Machine?) in
      let value: SystemImage
      if let source {
        value = try await Images.importImage(source, report: report)
      } else if let current {
        value = current
      } else {
        value = try await Images.importImage(.official, report: report)
      }
      try Task.checkCancellation()
      return (value, try create.map { try Library.create($0, image: value, report: report) })
    }
    task = Task {
      defer {
        job = nil
        work = nil
        task = nil
      }
      do {
        let (system, machine) = try await withTaskCancellationHandler {
          try await operation.value
        } onCancel: {
          operation.cancel()
        }
        image = system
        if let machine {
          let item = Runtime(machine)
          items.append(item)
          selection = item.id
          if !Task.isCancelled && !quitting { item.start() }
        }
      } catch {
        if !Task.isCancelled { self.error = error.localizedDescription }
        image = try? Library.current()
      }
    }
  }

  func cancel() { task?.cancel() }

  func delete(_ item: Runtime) {
    guard item.power == .stopped else { return }
    do {
      try Library.delete(item.machine)
      items.removeAll { $0.id == item.id }
      if selection == item.id { selection = items.first?.id }
    } catch { self.error = error.localizedDescription }
  }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
  let workspace = Workspace()

  func applicationDidFinishLaunching(_ notification: Notification) {
    NSApp.setActivationPolicy(.regular)
    NSApp.activate(ignoringOtherApps: true)
    #if DEBUG
      if CommandLine.arguments.contains("--self-test") {
        Task { await SelfTest.run(workspace) }
      }
    #endif
  }

  func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
    let live = workspace.items.filter { $0.power != .stopped }
    if live.isEmpty && workspace.work == nil { return .terminateNow }
    guard !workspace.quitting else { return .terminateLater }
    let alert = NSAlert()
    alert.messageText = "Shut down and quit?"
    alert.informativeText =
      "Running machines will shut down. Unfinished imports will be canceled. Your disks will be kept."
    alert.addButton(withTitle: "Shut Down and Quit")
    alert.addButton(withTitle: "Cancel")
    guard alert.runModal() == .alertFirstButtonReturn else { return .terminateCancel }
    workspace.quitting = true
    workspace.cancel()
    live.forEach {
      $0.cancelRestart()
      $0.stop()
    }
    Task {
      for _ in 0..<240 {
        if let stalled = live.first(where: \.canForceStop) {
          self.workspace.selection = stalled.id
          self.workspace.quitting = false
          sender.reply(toApplicationShouldTerminate: false)
          return
        }
        if self.workspace.work == nil && live.allSatisfy({ $0.power == .stopped }) {
          sender.reply(toApplicationShouldTerminate: true)
          return
        }
        try? await Task.sleep(for: .milliseconds(250))
      }
      self.workspace.quitting = false
      self.workspace.error =
        "Shutdown is taking longer than expected. The app will stay open to protect your disks."
      sender.reply(toApplicationShouldTerminate: false)
    }
    return .terminateLater
  }
}

@main
struct SuperagentApp: App {
  @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate
  init() {
    umask(0o077)
    signal(SIGPIPE, SIG_IGN)
  }
  var body: some Scene {
    Window("SuperagentOS", id: "machines") {
      ManagerView(workspace: delegate.workspace)
        .frame(minWidth: 780, minHeight: 540)
    }
    .defaultSize(width: 980, height: 650)
    .commands {
      CommandGroup(replacing: .newItem) {
        Button("Create Machine…") { delegate.workspace.newMachine = true }
          .keyboardShortcut("n")
        Button("Import OS Image…") { delegate.workspace.importImage = true }
          .keyboardShortcut("i", modifiers: [.command, .shift])
      }
    }
  }
}
