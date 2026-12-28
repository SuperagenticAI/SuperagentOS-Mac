// SPDX-License-Identifier: Apache-2.0
import SwiftUI

struct Mark: View {
  static let logo = Bundle.main.url(forResource: "SuperagentOS", withExtension: "svg").flatMap(
    NSImage.init(contentsOf:))
  let width: CGFloat
  var body: some View {
    Image(nsImage: Self.logo ?? NSApp.applicationIconImage).resizable().interpolation(.high)
      .scaledToFit().frame(width: width, height: width).accessibilityHidden(true)
  }
}

struct ManagerView: View {
  @ObservedObject var workspace: Workspace
  var body: some View {
    NavigationSplitView {
      VStack(spacing: 0) {
        List(selection: $workspace.selection) {
          Section("Machines") {
            ForEach(workspace.items) { item in
              MachineRow(item: item).tag(item.id)
            }
            if workspace.items.isEmpty {
              Text("No machines yet").foregroundStyle(.secondary)
            }
          }
        }
        .listStyle(.sidebar)
        Divider()
        Button {
          workspace.importImage = true
        } label: {
          HStack(spacing: 9) {
            Image(systemName: "opticaldisc").font(.title2)
            VStack(alignment: .leading, spacing: 2) {
              Text("OS Image").fontWeight(.medium)
              Text(workspace.image.map { $0.version + " · ARM64" } ?? "Import or download")
                .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
          }.contentShape(Rectangle()).padding(16)
        }.buttonStyle(.plain).help("Manage the image used for new machines")
        Divider()
        Toggle(isOn: Binding(get: { workspace.controlEnabled }, set: workspace.setControl)) {
          HStack(spacing: 6) {
            Circle().fill(workspace.controlActive ? Color.green : Color.secondary)
              .frame(width: 7, height: 7)
            Text("Local control").font(.callout)
          }
        }
        .toggleStyle(.switch).controlSize(.small).padding(14)
        .help(
          workspace.controlActive
            ? "Active. Apps running as your user can run commands in your machines. Turning off cancels requests and removes disposable machines."
            : workspace.controlEnabled
              ? "Unavailable. Turn off and on to retry." : "Private control socket is off.")
      }.navigationSplitViewColumnWidth(min: 200, ideal: 232, max: 310)
    } detail: {
      Group {
        if let item = workspace.selected {
          MachineDetail(item: item, workspace: workspace).id(item.id)
        } else {
          Welcome(workspace: workspace)
        }
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      .navigationTitle("SuperagentOS")
      .toolbar {
        ToolbarItem(placement: .primaryAction) {
          Button {
            workspace.newMachine = true
          } label: {
            Label("Create Machine", systemImage: "plus")
          }
          .help("Create Machine (⌘N)")
        }
      }
    }
    .disabled(workspace.quitting || workspace.work != nil)
    .sheet(isPresented: $workspace.newMachine) { CreateSheet(workspace: workspace) }
    .sheet(isPresented: $workspace.importImage) { ImageSheet(workspace: workspace) }
    .sheet(isPresented: Binding(get: { workspace.work != nil }, set: { _ in })) {
      ProgressSheet(workspace: workspace).interactiveDismissDisabled()
    }
    .alert(
      "SuperagentOS",
      isPresented: Binding(get: { workspace.error != nil }, set: { _ in workspace.error = nil })
    ) {
      Button("OK") { workspace.error = nil }
    } message: {
      Text(workspace.error ?? "")
    }
    .tint(Color(red: 0.50, green: 0.21, blue: 0.89))
  }
}

struct Welcome: View {
  @ObservedObject var workspace: Workspace
  var body: some View {
    VStack(spacing: 0) {
      Mark(width: 116)
      Text("SuperagentOS").font(.system(size: 32, weight: .bold)).padding(.top, 15)
      Text("The Agent Operating System for Recursive Intelligence.")
        .font(.title3).foregroundStyle(.secondary).padding(.top, 8)
      Text("Bring your own intelligence. Give it a better Agent Experience.")
        .foregroundStyle(.secondary).padding(.top, 5)
      HStack(spacing: 12) {
        Button {
          workspace.newMachine = true
        } label: {
          Label("Create Machine", systemImage: "plus").frame(minWidth: 130)
        }.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
        Button(workspace.image == nil ? "Import Image…" : "Manage Image…") {
          workspace.importImage = true
        }
      }.controlSize(.large).padding(.top, 30)
      if let image = workspace.image {
        Label(
          "SuperagentOS \(image.version) ready for new machines", systemImage: "checkmark.circle"
        )
        .foregroundStyle(.secondary).padding(.top, 18)
      }
    }
    .multilineTextAlignment(.center).padding(24)
  }
}

struct Status: View {
  let state: Power
  var body: some View {
    HStack(spacing: 6) {
      Circle().fill(state == .running ? Color.green : state == .stopped ? .secondary : .orange)
        .frame(width: 7, height: 7)
      Text(state.rawValue)
    }
  }
}

struct MachineRow: View {
  @ObservedObject var item: Runtime
  var body: some View {
    HStack(spacing: 10) {
      Image(systemName: "desktopcomputer").font(.title3)
      VStack(alignment: .leading, spacing: 3) {
        Text(item.machine.name).lineLimit(1).fontWeight(.medium)
        Status(state: item.power).font(.caption).foregroundStyle(.secondary)
      }
    }.padding(.vertical, 5)
  }
}

struct MachineDetail: View {
  @ObservedObject var item: Runtime
  @ObservedObject var workspace: Workspace
  @State private var proposed = ""
  @State private var renaming = false
  @State private var deleting = false
  @State private var confirmingForceStop = false
  var record: Machine { item.machine }

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 22) {
        HStack(spacing: 16) {
          Mark(width: 62)
          VStack(alignment: .leading, spacing: 6) {
            Text(record.name).font(.largeTitle.bold()).lineLimit(2).textSelection(.enabled)
            Status(state: item.power).foregroundStyle(.secondary)
          }
          Spacer()
          Menu {
            Button("Rename…") {
              proposed = record.name
              renaming = true
            }
            Divider()
            Button("Delete Machine…", role: .destructive) { deleting = true }.disabled(
              item.power != .stopped)
          } label: {
            Image(systemName: "ellipsis.circle").font(.title2)
          }
          .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().accessibilityLabel(
            "Machine options")
        }
        HStack(spacing: 10) {
          switch item.power {
          case .running:
            Button {
              item.connect()
            } label: {
              Label("Connect", systemImage: "terminal")
            }
            .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
            Button {
              item.stop(restart: true)
            } label: {
              Label("Restart", systemImage: "arrow.clockwise")
            }
            Button {
              item.stop()
            } label: {
              Label("Stop", systemImage: "stop.fill")
            }
          case .stopped:
            Button {
              item.start()
            } label: {
              Label("Start", systemImage: "play.fill")
            }
            .buttonStyle(.borderedProminent).disabled(item.needsNewClone).keyboardShortcut(
              .defaultAction)
            if item.needsNewClone { Button("Create Machine…") { workspace.newMachine = true } }
          case .starting, .stopping:
            ProgressView().controlSize(.small)
            Text(item.stage)
            Elapsed(start: item.since)
            Spacer()
            if item.power == .starting { Button("Cancel") { item.stop() } }
            if item.canForceStop {
              Button("Force Stop…", role: .destructive) { confirmingForceStop = true }
            }
          }
        }.controlSize(.large)
        if let issue = item.issue {
          Label(issue, systemImage: "exclamationmark.triangle.fill")
            .foregroundStyle(.primary).padding(12).frame(maxWidth: .infinity, alignment: .leading)
            .background(.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
        }
        VStack(alignment: .leading, spacing: 10) {
          Text("Machine details").font(.headline)
          VStack(spacing: 0) {
            row("System", "cpu", "SuperagentOS \(record.version) · ARM64")
            Divider()
            row("Resources", "memorychip", "\(record.cpus) CPUs · \(record.memoryGiB) GiB RAM")
            Divider()
            row(
              "Disk", "internaldrive",
              "\(ByteCountFormatter.string(fromByteCount: record.usedBytes, countStyle: .binary)) allocated · \(record.diskGiB) GiB capacity"
            )
            Divider()
            row(
              "Network", record.online ? "network" : "network.slash",
              record.online ? "Online · Apple NAT" : "Offline · No adapter")
            Divider()
            row(
              "Last started", "clock",
              record.lastStarted?.formatted(date: .abbreviated, time: .shortened) ?? "Never")
          }.padding(.horizontal, 16).background(
            .quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 12))
          Label(
            record.online
              ? "This machine may reach your Mac, local network and the internet."
              : "Terminal access works offline. Downloads require internet access.",
            systemImage: record.online ? "exclamationmark.triangle" : "lock"
          )
          .font(.callout).foregroundStyle(.secondary).padding(.top, 4)
        }
      }.frame(maxWidth: 710).padding(34).frame(maxWidth: .infinity)
    }
    .onChange(of: item.canForceStop) { _, available in
      if !available { confirmingForceStop = false }
    }
    .alert("Force stop “\(record.name)”?", isPresented: $confirmingForceStop) {
      Button("Keep Waiting", role: .cancel) {}
      Button("Force Stop", role: .destructive) { item.forceStop() }
    } message: {
      Text(
        "This cuts power immediately. Unsaved work may be lost and the machine’s disk could be damaged. Any pending restart will be canceled."
      )
    }
    .alert("Rename Machine", isPresented: $renaming) {
      TextField("Machine name", text: $proposed)
      Button("Cancel", role: .cancel) {}
      Button("Rename") {
        do { try item.rename(proposed) } catch { workspace.error = error.localizedDescription }
      }.disabled(!workspace.unique(proposed, except: item.id))
    }
    .alert("Delete “\(record.name)”?", isPresented: $deleting) {
      Button("Cancel", role: .cancel) {}
      Button("Move to Trash", role: .destructive) { workspace.delete(item) }
    } message: {
      Text(
        "The disk, all Agent Spaces, and this machine’s keys will move to the Trash. Other machines will be kept."
      )
    }
  }

  private func row(_ title: String, _ symbol: String, _ value: String) -> some View {
    HStack(spacing: 10) {
      Image(systemName: symbol).frame(width: 20).foregroundStyle(.secondary)
      Text(title)
      Spacer()
      Text(value).foregroundStyle(.secondary).multilineTextAlignment(.trailing)
    }.padding(.vertical, 13)
  }
}

struct Elapsed: View {
  let start: Date
  var body: some View {
    TimelineView(.periodic(from: start, by: 1)) { context in
      Text("\(max(0, Int(context.date.timeIntervalSince(start))))s").monospacedDigit()
        .foregroundStyle(.secondary)
    }
  }
}
