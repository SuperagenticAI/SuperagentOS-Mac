// SPDX-License-Identifier: Apache-2.0
import AppKit
import SwiftTerm
@preconcurrency import Virtualization

// Use the plain view: SwiftTerm's LocalProcessTerminalView enables OSC 52 via NSPasteboard.
@MainActor
final class ConsoleWindow: NSObject, NSWindowDelegate, TerminalViewDelegate,
  @preconcurrency LocalProcessDelegate
{
  let window: NSWindow
  let view: TerminalView
  var onClose: (() -> Void)?
  private let connection: VZVirtioSocketConnection
  private var process: LocalProcess!
  private var closing = false

  init(_ machine: Machine, channel: VZVirtioSocketConnection) throws {
    let frame = NSRect(x: 0, y: 0, width: 914, height: 556)
    window = NSWindow(
      contentRect: frame, styleMask: [.titled, .closable, .miniaturizable, .resizable],
      backing: .buffered, defer: false)
    connection = channel
    view = TerminalView(frame: frame, font: .monospacedSystemFont(ofSize: 14, weight: .regular))
    super.init()
    window.isReleasedWhenClosed = false
    window.title = machine.name
    window.subtitle = "SuperagentOS  •  \(machine.online ? "Online" : "Offline")"
    window.minSize = NSSize(width: 460, height: 280)
    window.center()
    window.delegate = self
    view.terminalDelegate = self
    view.copyOnSelect = .off
    view.enableRectangularAreaChecksum = false
    view.enableOsc8Hyperlinks = false
    view.resolvesLinksAgainstShellDirectory = false
    view.nativeBackgroundColor = NSColor(
      srgbRed: 11 / 255, green: 9 / 255, blue: 19 / 255, alpha: 1)
    view.nativeForegroundColor = NSColor(srgbRed: 249 / 255, green: 246 / 255, blue: 1, alpha: 1)
    view.caretColor = .systemOrange
    view.autoresizingMask = [.width, .height]
    window.contentView = view
    let relay = try LocalRelay()
    process = LocalProcess(delegate: self, dispatchQueue: .main)
    let args =
      sshArguments(relay.path, interactive: true) + [
        "exec env TERM=xterm-256color COLORTERM=truecolor bash -il"
      ]
    let env = [
      "PATH=/usr/bin:/bin", "HOME=\(machine.dir.path)", "SHELL=/bin/sh", "LC_ALL=en_US.UTF-8",
      "TERM=xterm-256color", "COLORTERM=truecolor",
    ]
    let releaseChannel: @MainActor @Sendable () -> Void = { channel.close() }
    let fd = channel.fileDescriptor
    try process.startProcessChecked(
      executable: "/usr/bin/ssh", args: args, environment: env,
      currentDirectory: machine.dir.path
    ).get()
    DispatchQueue.global(qos: .userInitiated).async {
      relay.bridge(to: fd)
      DispatchQueue.main.async { releaseChannel() }
    }
  }

  func show() {
    window.makeKeyAndOrderFront(nil)
    window.makeFirstResponder(view)
    syncSize()
  }

  func windowWillClose(_ notification: Notification) {
    guard !closing else { return }
    closing = true
    process?.terminate()
    if connection.fileDescriptor >= 0 { shutdown(connection.fileDescriptor, SHUT_RDWR) }
    onClose?()
    onClose = nil
  }

  func processTerminated(_ source: LocalProcess, exitCode: Int32?) {
    if !closing { window.close() }
  }
  func dataReceived(slice: ArraySlice<UInt8>) { if !closing { view.feed(byteArray: slice) } }
  func send(source: TerminalView, data: ArraySlice<UInt8>) {
    if !closing { process?.send(data: data) }
  }

  func getWindowSize() -> winsize {
    let size = view.terminalDimensions
    let pixels = view.convertToBacking(view.bounds)
    return winsize(
      ws_row: UInt16(clamping: max(1, size.rows)), ws_col: UInt16(clamping: max(1, size.cols)),
      ws_xpixel: UInt16(clamping: Int(pixels.width)),
      ws_ypixel: UInt16(clamping: Int(pixels.height)))
  }

  func syncSize() {
    var size = getWindowSize()
    _ = process?.updateWindowSize(&size)
  }

  func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) { syncSize() }
  func windowDidChangeBackingProperties(_ notification: Notification) { syncSize() }
  func clipboardCopy(source: TerminalView, content: Data) {}
  func clipboardRead(source: TerminalView) -> Data? { nil }
  func kittyClipboardCapabilities(source: TerminalView) -> KittyClipboardCapabilities { [] }
  func kittyClipboardRequestPermission(
    source: TerminalView, request: KittyClipboardPermissionRequest
  ) -> KittyClipboardPermissionResult { .deny }
  func requestOpenLink(source: TerminalView, request: TerminalLinkRequest) {}
  func iTermContent(source: TerminalView, content: ArraySlice<UInt8>) {}
  func setTerminalTitle(source: TerminalView, title: String) {}
  func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}
  func scrolled(source: TerminalView, position: Double) {}
  func rangeChanged(source: TerminalView, startY: Int, endY: Int) {}
}
