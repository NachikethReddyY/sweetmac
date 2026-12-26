import SwiftUI

enum ShotMode: String, CaseIterable {
  case area = "Select Area"
  case window = "Window"
  case display = "Main Display"
  case scroll = "Scrolling"
  case text = "Text & QR"

  var symbol: String {
    switch self {
    case .area: "viewfinder"
    case .window: "macwindow"
    case .display: "display"
    case .scroll: "arrow.up.and.down.square"
    case .text: "text.viewfinder"
    }
  }

  func arguments(shadow: Bool, cursor: Bool) -> [String] {
    switch self {
    case .scroll: []
    case .text: ["-i","-s"]
    case .area: ["-i"] + (shadow ? [] : ["-o"])
    case .window: ["-i", "-W"] + (shadow ? [] : ["-o"])
    case .display: ["-m"] + (cursor ? ["-C"] : [])
    }
  }
}

struct ScreenshotPage: View {
  @ObservedObject private var shots = ScreenshotController.shared
  @ObservedObject private var history = CaptureArchive.shared
  @AppStorage("shotShadow") private var shadow = true
  @AppStorage("shotCursor") private var cursor = false
  @AppStorage("shotDelay") private var delay = 0
  @AppStorage("shotHideDesktop") private var hide = false
  @AppStorage("shotAfter") private var after = "Quick Access"
  @AppStorage("shotRight") private var right = false
  @AppStorage("shotEditorCloses") private var editorCloses = true
  @AppStorage("shotSaveFolder") private var folder = ""
  @ObservedObject private var shortcuts = ShotShortcuts.shared

  var body: some View {
    VStack(spacing:0) {
      Picker("Screenshot tools",selection:$shots.tab) {
        ForEach(["Capture","Record","History","Optimize","Settings"],id: \.self) { Text($0) }
      }.labelsHidden().pickerStyle(.segmented).padding(.horizontal,24).padding(.bottom,12)
      switch shots.tab {
      case "Record": ShotVideoPage(onRecorded: shots.recorded, onImported: shots.imported)
      case "History": CaptureHistoryView()
      case "Optimize": ShotOptimizeView()
      case "Settings": settings
      default: capture
      }
    }
  }

  private var capture: some View {
    ScrollView {
      VStack(alignment:.leading,spacing:16) {
        HStack(spacing:8) {
          ForEach(ShotCommand.allCases.filter { $0.mode != nil }) { command in
            VStack(spacing:8) {
              Button { if let mode = command.mode { shots.capture(mode, hiding:NSApp.keyWindow) } } label: {
                VStack(spacing:10) {
                  Image(systemName:command.mode?.symbol ?? "").font(.system(size:25,weight:.medium)).foregroundStyle(.pink)
                    .frame(height:30)
                  Text(command.title).font(.callout.weight(.medium)).lineLimit(1).minimumScaleFactor(0.8)
                }.frame(maxWidth:.infinity).padding(.vertical,14).contentShape(Rectangle())
              }.buttonStyle(.bordered).disabled(shots.busy)
              ShotShortcutField(command:command)
            }
          }
        }
        ForEach(ShotCommand.allCases) { command in
          if let problem = shortcuts.problems[command] {
            Text(command.title + ": " + problem).font(.callout).foregroundStyle(.red)
          }
        }
        HStack {
          if shots.busy { Button("Cancel Capture") { shots.cancelCapture() } }
          Spacer()
          Picker("Delay",selection:$delay) {
            Text("None").tag(0)
            ForEach([3,5,10],id: \.self) { Text("\($0) seconds").tag($0) }
          }.fixedSize().disabled(shots.busy)
        }
        Divider()
        HStack {
          Button("Open Image…",systemImage:"photo") { shots.openImage() }
          Button("Read Image or PDF…",systemImage:"text.viewfinder") { shots.chooseDocument() }
          if shots.reading { Button("Cancel") { shots.cancelReading() } }
        }
        VStack(alignment:.leading,spacing:8) {
          HStack {
            Text("Recent captures").font(.headline)
            Spacer()
            ShotShortcutField(command:.history)
            Button("Show History") { CaptureShelf.shared.open() }
          }
          if history.files.isEmpty {
            Text("Captures are saved locally in History. Text & QR copies directly to the clipboard.")
              .font(.callout).foregroundStyle(.secondary)
          } else {
            LazyVGrid(columns:Array(repeating:GridItem(.flexible(),spacing:12),count:3),spacing:12) {
              ForEach(history.files.prefix(3)) { file in
                ShotTile(file:file) { history.trash([file]) }
              }
            }
          }
        }
      }.padding(.horizontal,24).padding(.vertical,10)
    }
  }

  private var settings: some View {
    Form {
      Section {
        ForEach(ShotCommand.allCases) { command in
          LabeledContent {
            ShotShortcutField(command:command)
          } label: {
            Text(command.title)
            if let problem = shortcuts.problems[command] { Text(problem).foregroundStyle(.red) }
          }
        }
      } header: {
        HStack {
          Text("Shortcuts")
          Spacer()
          Button("Reset All") { shortcuts.reset() }.buttonStyle(.link).font(.callout)
        }
      }
      Section("Quick Access buttons") { ShotCardEditor() }
      Section("Capture") {
        Toggle("Include window shadow",isOn:$shadow)
        Toggle("Include pointer on main display",isOn:$cursor)
        Toggle("Hide desktop icons during screenshots",isOn:$hide)
      }
      ShotScrollSection()
      Section("After capture") {
        Picker("Action",selection:$after) {
          ForEach(["Quick Access","Copy","Edit","Pin"],id: \.self) { Text($0) }
        }
        Picker("Save to",selection:Binding(get:{ folder },set:{ $0 == "choose" ? chooseFolder() : (folder = $0) })) {
          Text("Desktop").tag("")
          if !folder.isEmpty && folder != "ask" {
            Text(FileManager.default.displayName(atPath:folder)).tag(folder)
          }
          Text("Ask Each Time").tag("ask")
          Divider()
          Text("Choose Folder…").tag("choose")
        }
        Picker("Quick Access corner",selection:$right) {
          Text("Bottom left").tag(false)
          Text("Bottom right").tag(true)
        }.onChange(of:right) { _,_ in shots.arrange() }
        Toggle("Close the editor after copying",isOn:$editorCloses)
        Text("Choose image and video formats in Optimize. History keeps original files, including details you later redact. Move unwanted originals to Trash in History.")
          .font(.callout).foregroundStyle(.secondary)
      }
    }.formStyle(.grouped)
  }

  private func chooseFolder() {
    let panel = NSOpenPanel()
    panel.canChooseDirectories = true
    panel.canChooseFiles = false
    panel.canCreateDirectories = true
    panel.prompt = "Choose"
    if panel.runModal() == .OK, let url = panel.url { folder = url.path }
  }
}
