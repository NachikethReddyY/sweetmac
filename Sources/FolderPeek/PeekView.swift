import SwiftUI

/// The whole preview: the items, where they are, their total size and how to show them.
public struct PeekView: View {
  @ObservedObject var model: PeekModel
  @ObservedObject var options: PeekOptions

  public init(model: PeekModel) {
    self.model = model
    options = model.options
  }

  public var body: some View {
    VStack(spacing: 0) {
      content
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(nsColor: .textBackgroundColor))
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.primary.opacity(0.08)))
      if let warning = model.warning {
        Label(warning, systemImage: "exclamationmark.triangle").font(.callout).foregroundStyle(.secondary)
          .lineLimit(2).frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 6).padding(.top, 7)
      }
      if options.showsPath { PeekPath(model: model).padding(.top, 7) }
      footer.padding(.top, 7)
    }
    .padding(8)
    .frame(minWidth: 320, minHeight: 220)
  }

  @ViewBuilder private var content: some View {
    if let problem = model.problem {
      ContentUnavailableView {
        Label(problem.title, systemImage: problem.symbol)
      } description: {
        Text(problem.detail)
      }
    } else if model.isLoading && model.folder.shown.isEmpty {
      ProgressView().controlSize(.small).accessibilityLabel("Loading")
    } else if model.folder.shown.isEmpty && model.folder.state == .ready {
      ContentUnavailableView {
        Label(model.isArchive && model.folder === model.root ? "Empty Archive" : "Empty Folder", systemImage: "folder")
      } description: {
        Text(model.folder.children.isEmpty ? "There’s nothing in here." : "Everything in here is hidden.")
      }
    } else if options.mode == .grid {
      PeekGrid(model: model, iconSize: options.iconSize)
    } else {
      PeekList(model: model, columns: options.columns, sort: options.sort, ascending: options.ascending)
    }
  }

  private var footer: some View {
    ZStack {
      Text(model.status).font(.callout).monospacedDigit().foregroundStyle(.secondary).lineLimit(1)
        .accessibilityLabel("Total: \(model.status)")
        .padding(.horizontal, 100)
      HStack(spacing: 12) {
        settings
        Spacer()
        if options.mode == .grid {
          ViewThatFits(in: .horizontal) {
            Slider(value: $options.iconSize, in: PeekOptions.iconSizes) { Text("Icon size") }
              .labelsHidden().controlSize(.mini).frame(width: 84)
            Color.clear.frame(width: 0, height: 1)
          }.frame(maxWidth: 84)
        }
        Picker("View", selection: $options.mode) {
          Image(systemName: "list.bullet").accessibilityLabel("List").help("List").tag(PeekMode.list)
          Image(systemName: "square.grid.2x2").accessibilityLabel("Icons").help("Icons").tag(PeekMode.grid)
        }
        .pickerStyle(.segmented).labelsHidden().fixedSize()
      }
    }.frame(height: 26).padding(.horizontal, 2)
  }

  private var settings: some View {
    Menu {
      Picker("Sort By", selection: Binding(get: { options.sort }, set: { if $0 != options.sort { options.order(by: $0) } })) {
        ForEach(columns) { Text($0.title).tag($0) }
      }.pickerStyle(.menu)
      Picker("Order", selection: $options.ascending) {
        Text("Ascending").tag(true)
        Text("Descending").tag(false)
      }.pickerStyle(.menu)
      Toggle("Folders First", isOn: $options.foldersFirst)
      if options.mode == .list {
        Divider()
        Menu("Columns") {
          ForEach(columns.filter { $0 != .name }) { column in
            Toggle(column.title, isOn: Binding(get: { options.columns.contains(column) }, set: { _ in options.toggle(column) }))
          }
        }
      }
      Divider()
      Toggle("Show Hidden Files", isOn: $options.showsHidden)
      Toggle("Show Path Bar", isOn: $options.showsPath)
    } label: {
      Label("View Options", systemImage: "gearshape").labelStyle(.iconOnly)
    }
    .menuStyle(.button).fixedSize().help("View options")
  }

  private var columns: [PeekColumn] { PeekColumn.allCases.filter { !model.isArchive || $0.inArchives } }
}

/// The way from the disk to the folder showing. Folders above the preview are only names, since a
/// Quick Look extension may not read them.
struct PeekPath: View {
  @ObservedObject var model: PeekModel

  var body: some View {
    let inside = model.folder.trail
    let above = model.source.deletingLastPathComponent().pathComponents.filter { $0 != "/" }.suffix(max(0, 3 - inside.count))
    let middle = inside.count > 4 ? Array(inside.suffix(3)) : Array(inside.dropFirst())
    HStack(spacing: 5) {
      ForEach(Array(above.enumerated()), id: \.offset) { _, name in
        step(PeekName.clean(name, onDisk: true), icon: NSWorkspace.shared.icon(for: .folder))
        arrow
      }
      crumb(model.root)
      if inside.count > 4 {
        arrow
        Text("…").foregroundStyle(.tertiary).accessibilityLabel("More folders")
      }
      ForEach(middle.map(Crumb.init)) { crumbItem in
        arrow
        crumb(crumbItem.item)
      }
      Spacer(minLength: 0)
    }
    .font(.callout).foregroundStyle(.secondary)
    .padding(.horizontal, 6).frame(height: 18)
    .accessibilityElement(children: .contain).accessibilityLabel("Path")
  }

  private struct Crumb: Identifiable {
    let item: PeekItem
    var id: ObjectIdentifier { ObjectIdentifier(item) }
  }

  private var arrow: some View {
    Image(systemName: "chevron.compact.right").imageScale(.small).foregroundStyle(.tertiary).accessibilityHidden(true)
  }

  private func step(_ name: String, icon: NSImage) -> some View {
    HStack(spacing: 4) {
      Image(nsImage: icon).resizable().frame(width: 14, height: 14)
      Text(name).lineLimit(1).truncationMode(.middle)
    }
  }

  @ViewBuilder private func crumb(_ item: PeekItem) -> some View {
    let label = step(item.name, icon: PeekPictures.shared.icon(item))
    if item === model.folder { label.foregroundStyle(.primary) } else {
      Button { model.open(item) } label: { label }.buttonStyle(.plain).help("Go to \(item.name)")
    }
  }
}
