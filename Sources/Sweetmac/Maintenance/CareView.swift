import SwiftUI

struct CareOrb: View {
  let page: CarePage
  let scanning: Bool
  @Environment(\.colorScheme) private var scheme
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  var body: some View {
    TimelineView(.animation(minimumInterval: 1 / 30, paused: reduceMotion || !scanning)) {
      timeline in
      let time = reduceMotion || !scanning ? 0 : timeline.date.timeIntervalSinceReferenceDate
      Canvas { context, size in
        let radius = min(size.width, size.height) / 2
        context.translateBy(x: size.width / 2, y: size.height / 2)
        let colors = [page.tint, Color.purple, Color.cyan, page.tint]
        context.fill(
          Path(ellipseIn: CGRect(x: -radius, y: -radius, width: radius * 2, height: radius * 2)),
          with: .radialGradient(
            Gradient(colors: [page.tint.opacity(0.66), page.tint.opacity(0)]), center: .zero,
            startRadius: 0, endRadius: radius))
        context.blendMode = scheme == .dark ? .plusLighter : .normal
        for layer in 0..<38 {
          var path = Path()
          let offset = Double(layer) / 37
          let phase = time * 1.6 + offset * 3.8
          for point in 0...100 {
            let angle = Double(point) * Double.pi / 50
            let wave = sin(angle * 3 + phase) * 0.095 + cos(angle * 2 - phase * 0.5) * 0.12
            let r = radius * (0.68 + wave + 0.04 * sin(phase))
            let p = CGPoint(x: r * cos(angle), y: r * sin(angle))
            if point == 0 { path.move(to: p) } else { path.addLine(to: p) }
          }
          context.opacity = 0.28 + 0.26 * cos(offset * 6.28)
          context.stroke(
            path,
            with: .linearGradient(
              Gradient(colors: colors), startPoint: CGPoint(x: -radius, y: -radius),
              endPoint: CGPoint(x: radius, y: radius)), lineWidth: 1.2)
        }
      }
    }.overlay {
      Image(systemName: page.symbol).font(.system(size: 40, weight: .medium))
        .contentTransition(.symbolEffect(.replace)).foregroundStyle(
          scheme == .dark ? Color.white : Color(red: 0.34, green: 0.16, blue: 0.70))
    }.accessibilityHidden(true)
  }
}

struct CareView: View {
  @ObservedObject var model: CareModel
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @AppStorage("careScanFolder") private var savedFolder = ""
  private enum Location { case folder, map, disk }
  @State private var location = Location.folder
  private var wholeDisk: Bool { location == .disk }
  @State private var confirmTrash = false
  @State private var pending: AvailableUpdate?
  @State private var restore = false
  private var page: CarePage { model.page }
  private var active: CarePage { model.working ?? page }

  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      if page != .overview || !model.receipts.isEmpty {
        HStack {
          if page != .overview {
            Button {
              model.page = .overview
            } label: {
              Label("Mac Care", systemImage: "chevron.backward")
            }.buttonStyle(.borderless).keyboardShortcut("[", modifiers: .command)
            Text(page.rawValue).font(.headline)
          }
          Spacer()
          if !model.receipts.isEmpty {
            Button("Restore \(model.receipts.count) from Trash…") { restore = true }.disabled(
              model.busy)
          }
          if page != .overview && hasResult && !model.busy && !(page == .storage && location != .folder) {
            Button("Scan Again") { model.scan(page) }
          }
        }
      }
      if page == .overview {
        overview
      } else {
        if model.busy {
          HStack {
            ProgressView().controlSize(.small)
            Text(model.activity).foregroundStyle(.secondary)
            Spacer()
            if model.cancellable { Button("Stop") { model.stop() } }
          }
        }
        switch page {
        case .storage:
          Picker("Location", selection: $location) {
            Text("Folder").tag(Location.folder)
            Text("Map").tag(Location.map)
            Text("Startup Disk").tag(Location.disk)
          }.pickerStyle(.segmented).labelsHidden().frame(width: 300).disabled(model.busy)
          switch location {
          case .folder: filePage
          case .map:
            HStack {
              Spacer()
              Button("Choose Folder…") { chooseDefaultFolder() }.disabled(model.busy)
            }
            DiskMapView(folder: model.folder)
          case .disk: StartupDiskView(model: model)
          }
        case .cleanup, .duplicates: filePage
        case .updates: updatePage
        case .protection: securityPage
        default: EmptyView()
        }
      }
    }
    .padding(.horizontal, 26).padding(.vertical, 18)
    .onAppear {
      guard !model.busy, !savedFolder.isEmpty, model.storage == nil, model.duplicates == nil else {
        return
      }
      let url = URL(fileURLWithPath: savedFolder, isDirectory: true)
      if (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
        model.folder = url
      }
    }
    .onChange(of: model.folder) { _, folder in savedFolder = folder.path }
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    .animation(reduceMotion ? nil : .easeInOut(duration: 0.22), value: active)
    .sheet(isPresented: $confirmTrash) {
      let files = model.chosen
      VStack(alignment: .leading, spacing: 14) {
        Text(
          "Review \(files.count) selected · \(files.reduce(Int64(0)) { $0 + $1.bytes }.fileSize)"
        )
        .font(.title2.bold())
        Text(
          "Only these files will move to Trash. Restore them from Mac Care before quitting, or use Finder afterward."
        )
        .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        List(files) { file in
          HStack {
            VStack(alignment: .leading) {
              Text(file.url.lastPathComponent).lineLimit(1).truncationMode(.middle)
              Text(file.url.deletingLastPathComponent().path).font(.caption).foregroundStyle(
                .secondary
              )
              .textSelection(.enabled)
            }
            Spacer()
            Text(file.bytes.fileSize).monospacedDigit()
            Button {
              model.selection.remove(file.url)
            } label: {
              Image(systemName: "minus.circle")
            }
            .buttonStyle(.borderless).accessibilityLabel(
              "Remove \(file.url.lastPathComponent) from selection"
            ).help("Remove from selection")
          }.padding(.vertical, 4)
        }
        HStack {
          Spacer()
          Button("Cancel") { confirmTrash = false }.keyboardShortcut(.cancelAction)
          Button("Move to Trash", role: .destructive) {
            confirmTrash = false
            model.trash()
          }
          .disabled(files.isEmpty || model.busy)
        }
      }.frame(width: 600, height: 440).padding(24)
    }
    .alert("Restore moved files?", isPresented: $restore) {
      Button("Cancel", role: .cancel) {}
      Button("Restore") { model.undo() }
    } message: {
      Text("Sweetmac skips conflicting names and changed files.")
    }
    .alert(
      "Install update?",
      isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil } }),
      presenting: pending
    ) { item in
      Button("Cancel", role: .cancel) {}
      Button("Update") { model.upgrade(item) }
    } message: { item in
      Text(
        "\(item.name) · \(item.versions)\n\(item.channel.rawValue) may update dependencies. Save your work and quit the app first."
      )
    }
    .alert(
      "Mac Care",
      isPresented: Binding(get: { model.message != nil }, set: { if !$0 { model.message = nil } })
    ) {
      Button("OK") { model.message = nil }
    } message: {
      Text(model.message ?? "")
    }
  }

  private var hasResult: Bool {
    switch page {
    case .cleanup: return model.junk != nil
    case .storage: return model.storage != nil
    case .duplicates: return model.duplicates != nil
    case .protection: return model.security != nil
    case .updates: return model.updates != nil
    case .overview: return false
    }
  }

  private var overview: some View {
    let (total, free) = model.used
    return ScrollView {
      VStack(alignment: .leading, spacing: 20) {
        HStack(spacing: 16) {
          CareOrb(page: active, scanning: model.busy).frame(width: 118, height: 118)
          VStack(alignment: .leading, spacing: 6) {
            Text(
              model.busy
                ? model.activity
                : model.completedOverview ? "Review scan results" : "Check your Mac"
            )
            .font(.title2.bold())
            Text(
              "Scan storage, check app trust and find updates. Review each change before it runs."
            )
            .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
          }
          Spacer()
          Button(
            model.busy
              ? (model.cancellable ? "Stop Scan" : "Working…")
              : model.completedOverview ? "Scan Again" : "Scan Mac"
          ) {
            if model.busy { model.stop() } else { model.scan(.overview) }
          }.primaryAction().controlSize(.large).disabled(
            model.busy && !model.cancellable)
        }
        VStack(spacing: 7) {
          HStack {
            Text("Storage").font(.headline)
            Spacer()
            Text("\(free.fileSize) available of \(total.fileSize)").foregroundStyle(.secondary)
          }
          ProgressView(value: Double(total - free), total: Double(max(total, 1)))
            .accessibilityLabel("Used storage")
        }
        HStack(spacing: 10) {
          Image(systemName: "folder.fill").foregroundStyle(.blue)
          VStack(alignment: .leading, spacing: 3) {
            Text("Folder for Storage and Duplicates").font(.headline)
            Text(model.folder.path).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
              .help(model.folder.path)
          }
          Spacer()
          Button("Choose Folder…") { chooseDefaultFolder() }.disabled(model.busy)
        }
        VStack(spacing: 0) {
          ForEach(CarePage.allCases.dropFirst()) { item in
            Button {
              model.page = item
            } label: {
              HStack(spacing: 12) {
                Image(systemName: item.symbol).font(.title3).foregroundStyle(item.tint).frame(
                  width: 26)
                Text(item.rawValue).fontWeight(.medium)
                Spacer()
                if model.working == item { ProgressView().controlSize(.small) }
                Text(model.summary(item)).foregroundStyle(.secondary)
                Image(systemName: "chevron.forward").foregroundStyle(.tertiary)
              }.padding(.horizontal, 14).frame(minHeight: 50).contentShape(Rectangle())
            }.buttonStyle(.plain)
            if item != CarePage.allCases.last { Divider().padding(.leading, 52) }
          }
        }.background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 12))
      }
    }
  }

  private func chooseDefaultFolder() {
    let panel = NSOpenPanel()
    panel.canChooseDirectories = true
    panel.canChooseFiles = false
    panel.prompt = "Choose"
    panel.directoryURL = model.folder
    guard panel.runModal() == .OK, let folder = panel.url?.resolvingSymlinksInPath(),
      folder != model.folder
    else { return }
    model.folder = folder
    model.resetSelection()
    model.storage = nil
    model.duplicates = nil
    model.completedOverview = false
  }

  @ViewBuilder private var filePage: some View {
    if page == .cleanup {
      Text(
        "Review cache files, logs and Xcode build files older than 30 days, and npm cache files older than 60 days. Close affected apps before cleanup."
      ).foregroundStyle(.secondary)
    } else {
      HStack {
        Text(model.folder.path).lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary)
        Spacer()
        Button("Choose Folder…") { if let url = model.chooseFolder() { model.scan(page, at: url) } }
          .disabled(model.busy)
      }
    }
    if hasResult {
      FileReview(model: model)
      HStack {
        Text(
          "\(model.selection.count) selected · \(model.chosen.reduce(Int64(0)) { $0 + $1.bytes }.fileSize)"
        ).monospacedDigit()
        Spacer()
        Button("Review Selection…") { confirmTrash = true }.disabled(
          model.busy || model.selection.isEmpty)
      }
    } else {
      empty(
        page == .duplicates
          ? "Compare files by size and SHA-256. One copy stays protected in each group."
          : "Inspect file sizes before deciding what to move to Trash.")
    }
  }

  func empty(_ description: String) -> some View {
    VStack(spacing: 14) {
      if model.busy {
        CareOrb(page: active, scanning: true).frame(width: 120, height: 120)
      } else {
        Image(systemName: page.symbol).font(.system(size: 52)).foregroundStyle(page.tint)
      }
      Text(description).foregroundStyle(.secondary).frame(maxWidth: 440).multilineTextAlignment(
        .center)
      Button(
        page == .updates
          ? "Check for Updates" : page == .protection ? "Check App Trust" : "Start Scan"
      ) {
        model.scan(page)
      }.controlSize(.large).primaryAction().disabled(model.busy)
    }.frame(maxWidth: .infinity, maxHeight: .infinity)
  }

  private var updatePage: some View {
    VStack(alignment: .leading, spacing: 12) {
      HStack {
        Button("App Store") { open("macappstore://showUpdatesPage") }
        Button("Software Update") {
          open("x-apple.systempreferences:com.apple.Software-Update-Settings.extension")
        }
      }
      if let result = model.updates {
        ForEach(result.notes, id: \.self) {
          Text($0).foregroundStyle(.secondary).textSelection(.enabled)
        }
        if result.items.isEmpty {
          ContentUnavailableView("No updates reported", systemImage: "arrow.triangle.2.circlepath")
        } else {
          List(result.items) { item in
            HStack {
              VStack(alignment: .leading, spacing: 4) {
                Text(item.name).font(.headline)
                Text(item.channel.rawValue + " · " + item.versions).foregroundStyle(.secondary)
              }
              Spacer()
              Button(item.channel == .system ? "Open Settings" : "Update…") {
                if item.channel == .system {
                  open("x-apple.systempreferences:com.apple.Software-Update-Settings.extension")
                } else {
                  pending = item
                }
              }.disabled(model.busy)
            }.padding(.vertical, 6)
          }.scrollContentBackground(.hidden)
        }
      } else {
        empty(
          "Check Homebrew, macOS and App Store updates. Inline App Store checks require mas. Updates run only when you approve them."
        )
      }
    }
  }

  private var securityPage: some View {
    VStack(alignment: .leading, spacing: 12) {
      Text(
        "Gatekeeper checks apps in Applications and ~/Applications. A rejection can mean an unsigned app or a failed check. It does not establish malware."
      ).foregroundStyle(.secondary)
      if MacTools.executable("clamscan") != nil {
        Button("Scan Folder with ClamAV…") {
          if let url = model.chooseFolder() { model.scan(.protection, at: url) }
        }.disabled(model.busy)
      } else {
        Text("For file malware scans, install ClamAV and initialize its signature database.").font(
          .callout)
      }
      if let report = model.security {
        if report.count > 0 {
          Text("\(report.count) apps assessed · \(report.findings.count) to review").font(.headline)
        }
        ForEach(report.notes, id: \.self) { Text($0).textSelection(.enabled) }
        List(report.findings) { finding in
          HStack {
            VStack(alignment: .leading) {
              Text(finding.url.lastPathComponent).font(.headline)
              Text(finding.reason).foregroundStyle(.secondary).textSelection(.enabled)
            }
            Spacer()
            Button("Reveal") { NSWorkspace.shared.activateFileViewerSelecting([finding.url]) }
          }.padding(.vertical, 6)
        }.scrollContentBackground(.hidden)
      } else {
        empty("Review apps that macOS can’t verify. Sweetmac won’t run, modify or remove them.")
      }
    }
  }

  private func open(_ string: String) {
    if let url = URL(string: string) { NSWorkspace.shared.open(url) }
  }
}
