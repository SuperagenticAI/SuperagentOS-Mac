// SPDX-License-Identifier: Apache-2.0
import SwiftUI
import UniformTypeIdentifiers

struct CreateSheet: View {
  @ObservedObject var workspace: Workspace
  @State private var spec = NewMachine()
  #if DEBUG
    @State private var usePreview = false
    private var showPreview: Bool {
      workspace.image == nil && FileManager.default.fileExists(atPath: base.path)
    }
  #endif
  @Environment(\.dismiss) var dismiss
  private var source: ImportSource? {
    #if DEBUG
      if showPreview && usePreview { return .preview }
    #endif
    return nil
  }

  @ViewBuilder private var imageChoice: some View {
    #if DEBUG
      if showPreview {
        Picker("System", selection: $usePreview) {
          Text("Local v0.6.0 preview · ARM64").tag(true)
          Text("Download v\(Images.version) · ARM64").tag(false)
        }
      } else {
        imageLabel
      }
    #else
      imageLabel
    #endif
  }

  private var imageLabel: some View {
    LabeledContent("System") {
      Text(
        workspace.image.map { "SuperagentOS \($0.version) · ARM64" }
          ?? "Download v\(Images.version) · ARM64")
    }
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      Text("Create Machine").font(.title2.bold())
      Form {
        Section {
          TextField("Name", text: $spec.name)
          imageChoice
        }
        Section("Resources") {
          Stepper(value: $spec.cpus, in: 1...NewMachine.cpuLimit) {
            HStack {
              Text("Virtual CPUs")
              Spacer()
              Text("\(spec.cpus)").monospacedDigit().foregroundStyle(.secondary)
            }
          }
          .accessibilityLabel("Virtual CPUs").accessibilityValue("\(spec.cpus)")
          Stepper(value: $spec.memoryGiB, in: 2...NewMachine.memoryLimit, step: 2) {
            HStack {
              Text("Memory")
              Spacer()
              Text("\(spec.memoryGiB) GiB").monospacedDigit().foregroundStyle(.secondary)
            }
          }
          .accessibilityLabel("Memory").accessibilityValue("\(spec.memoryGiB) GiB")
          Picker("Disk capacity", selection: $spec.diskGiB) {
            ForEach([40, 64, 128, 256], id: \.self) { Text("\($0) GiB").tag($0) }
          }
          Text("The sparse disk grows as you write files.").font(.callout).foregroundStyle(
            .secondary)
        }
        Section("Networking") {
          Picker("Mode", selection: $spec.online) {
            Text("Offline").tag(false)
            Text("Online · NAT").tag(true)
          }.pickerStyle(.segmented).labelsHidden()
          Text(
            spec.online
              ? "Apple NAT allows internet access and may expose services on your Mac and local network."
              : "No network adapter. The terminal works offline, but packages and cloud providers need internet access."
          )
          .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
      }.formStyle(.grouped).scrollContentBackground(.hidden)
      HStack {
        if !workspace.unique(spec.name) {
          Text("Choose a unique name up to 64 characters.").font(.caption)
        }
        Spacer()
        Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
        Button("Create & Start") {
          dismiss()
          workspace.perform(source: source, create: spec)
        }.keyboardShortcut(.defaultAction).disabled(!workspace.unique(spec.name))
      }
    }.padding(22).frame(width: 468, height: 600).onAppear {
      spec.name = workspace.defaultName
      spec.memoryGiB = min(4, NewMachine.memoryLimit)
      spec.cpus = min(4, NewMachine.cpuLimit)
      #if DEBUG
        usePreview = showPreview
      #endif
    }
  }
}

struct ImageSheet: View {
  @ObservedObject var workspace: Workspace
  @State private var local: URL?
  @State private var expected: AppleManifest?
  @State private var checksumError: String?
  @State private var choosingChecksum = false
  @State private var choosing = false
  @Environment(\.dismiss) var dismiss

  func use(_ source: ImportSource) {
    dismiss()
    workspace.perform(source: source)
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      HStack(spacing: 12) {
        Mark(width: 46)
        VStack(alignment: .leading, spacing: 4) {
          Text("OS Image").font(.title2.bold())
          Text(workspace.image.map { "SuperagentOS \($0.version) · ARM64" } ?? "No image installed")
            .foregroundStyle(.secondary)
        }
      }
      Text("The selected image applies to new machines. Existing disks and keys stay unchanged.")
        .fixedSize(horizontal: false, vertical: true)
      Divider()
      HStack {
        Text("SuperagentOS \(Images.version) for Apple Silicon").fontWeight(.medium)
        Spacer()
        Button("Download") { use(.official) }
      }
      Text(
        "Or choose the Apple .raw.gz and its matching .sha256 file from a trusted release. Both the archive and expanded disk will be verified."
      )
      .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
      HStack {
        Button("Choose Image…") {
          choosingChecksum = false
          choosing = true
        }
        Text(local?.lastPathComponent ?? "No file selected").lineLimit(1).truncationMode(.middle)
      }
      if local != nil {
        HStack {
          Button("Choose Checksums…") {
            choosingChecksum = true
            choosing = true
          }
          if expected != nil {
            Label("Both checksums loaded", systemImage: "checkmark.circle")
          }
        }
        if let checksumError {
          Text(checksumError).foregroundStyle(.secondary).fixedSize(
            horizontal: false, vertical: true)
        }
      }
      #if DEBUG
        if FileManager.default.fileExists(atPath: base.path) {
          Divider()
          Label("Development preview", systemImage: "hammer").font(.headline)
          Text(
            "Use the verified local v0.6.0 test image with the Stage 1 compatibility changes. No download required."
          )
          .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
          Button("Use Stage 1 Image") { use(.preview) }
        }
      #endif
      Divider()
      HStack {
        Spacer()
        Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
        if let local, let expected {
          Button("Verify & Import") { use(.local(local, expected)) }.keyboardShortcut(
            .defaultAction)
        }
      }
    }
    .frame(width: 430).padding(24)
    .fileImporter(isPresented: $choosing, allowedContentTypes: choosingChecksum ? [.data] : [.gzip])
    { result in
      guard let file = try? result.get() else { return }
      if !choosingChecksum { local = file }
      let manifest =
        choosingChecksum
        ? file : file.deletingLastPathComponent().appending(path: Images.manifestName)
      expected = nil
      checksumError = nil
      do { expected = try AppleManifest(file: manifest) } catch {
        checksumError = error.localizedDescription
      }
    }
  }
}

struct ProgressSheet: View {
  @ObservedObject var workspace: Workspace
  @State private var canceled = false
  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      if let work = workspace.work {
        HStack {
          Text(canceled ? "Canceling…" : work.title).font(.headline)
          Spacer()
          Elapsed(start: workspace.began)
        }
        if work.total > 0 {
          ProgressView(value: Double(work.done), total: Double(work.total))
          HStack {
            Text("\(format(work.done)) of \(format(work.total))")
            Spacer()
            Text(
              Double(work.done) / Double(work.total), format: .percent.precision(.fractionLength(0))
            )
          }.foregroundStyle(.secondary).monospacedDigit()
        } else {
          HStack {
            ProgressView().controlSize(.small)
            if work.done > 0 { Text(format(work.done)) }
          }
        }
        HStack {
          Spacer()
          Button("Cancel") {
            canceled = true
            workspace.cancel()
          }.disabled(canceled)
        }
      }
    }.padding(24).frame(width: 450, height: 175)
  }
  private func format(_ bytes: UInt64) -> String {
    ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .binary)
  }
}
