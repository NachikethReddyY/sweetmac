import SwiftUI

struct FileReview: View {
  @ObservedObject var model: CareModel

  var body: some View {
    let report = model.report ?? StorageReport()
    let duplicateMode = model.page == .duplicates
    let buckets = report.buckets.sorted { $0.value > $1.value }
    let filtered = model.files.filter {
      (model.bucket == nil || model.bucket == $0.category)
        && (model.query.isEmpty || $0.url.path.localizedCaseInsensitiveContains(model.query))
    }
    VStack(alignment: .leading, spacing: 10) {
      if !duplicateMode {
        HStack {
          Text("\(report.total.fileSize) · \(report.files.count) files").font(.headline)
          Spacer()
          if report.skipped > 0 {
            Text("\(report.skipped) excluded or unreadable").foregroundStyle(.secondary)
          }
        }
        if !buckets.isEmpty {
          GeometryReader { geometry in
            HStack(spacing: 0) {
              ForEach(Array(buckets.prefix(12).enumerated()), id: \.element.key) { index, bucket in
                Button {
                  model.bucket = model.bucket == bucket.key ? nil : bucket.key
                } label: {
                  Rectangle().fill(
                    Color(hue: Double(index) * 0.117, saturation: 0.58, brightness: 0.94)
                  )
                  .frame(
                    width: geometry.size.width * Double(bucket.value) / Double(max(report.total, 1))
                  )
                  .opacity(model.bucket == nil || model.bucket == bucket.key ? 1 : 0.45)
                }.buttonStyle(.plain)
                  .accessibilityLabel("Filter by " + bucket.key + ", " + bucket.value.fileSize)
                  .help(bucket.key + " · " + bucket.value.fileSize)
              }
              Rectangle().fill(.gray)
            }.clipShape(Capsule())
          }.frame(height: 14)
        }
      } else {
        Text("Identical files are grouped below. The first copy stays in place.").foregroundStyle(
          .secondary)
      }
      HStack {
        TextField("Filter by file name or path", text: $model.query).textFieldStyle(.roundedBorder)
        if !duplicateMode {
          Picker("Folder", selection: $model.bucket) {
            Text("All groups").tag(nil as String?)
            ForEach(buckets, id: \.key) { bucket in
              Text(bucket.key + " · " + bucket.value.fileSize).tag(Optional(bucket.key))
            }
          }.labelsHidden().frame(maxWidth: 210)
        }
        Button(model.selection.isEmpty ? "Select Shown" : "Deselect All") {
          model.selection = model.selection.isEmpty ? Set(filtered.map(\.url)) : []
        }.disabled(filtered.isEmpty)
      }
      if filtered.isEmpty {
        if !model.query.isEmpty || model.bucket != nil {
          ContentUnavailableView {
            Label("No matching files", systemImage: "doc.text.magnifyingglass")
          } actions: {
            Button("Clear Filters") {
              model.query = ""
              model.bucket = nil
            }
          }
        } else {
          ContentUnavailableView(
            duplicateMode ? "No duplicates found" : "No files to review",
            systemImage: "doc.text.magnifyingglass")
        }
      } else if duplicateMode {
        List {
          ForEach(model.duplicates ?? [], id: \.first?.id) { group in
            let copies = group.dropFirst().filter {
              model.query.isEmpty || $0.url.path.localizedCaseInsensitiveContains(model.query)
            }
            if let first = group.first, !copies.isEmpty {
              Section {
                ForEach(copies) { file in row(file) }
              } header: {
                Button {
                  reveal(first.url)
                } label: {
                  Label("Keeping " + first.url.path, systemImage: "lock.fill").lineLimit(1)
                    .truncationMode(.middle)
                }.buttonStyle(.plain).help(first.url.path)
              }
            }
          }
        }.scrollContentBackground(.hidden)
      } else {
        List(filtered) { file in row(file) }.scrollContentBackground(.hidden)
      }
    }.disabled(model.busy)
      .onChange(of: model.query) { _, _ in model.selection.removeAll() }
      .onChange(of: model.bucket) { _, _ in model.selection.removeAll() }
  }

  private func reveal(_ url: URL) { NSWorkspace.shared.activateFileViewerSelecting([url]) }

  private func row(_ file: DiskItem) -> some View {
    HStack(spacing: 12) {
      Toggle(
        isOn: Binding(
          get: { model.selection.contains(file.url) },
          set: { selected in
            if selected {
              model.selection.insert(file.url)
            } else {
              model.selection.remove(file.url)
            }
          })
      ) { Text(file.url.lastPathComponent) }.labelsHidden().toggleStyle(.checkbox)
      VStack(alignment: .leading, spacing: 3) {
        Text(file.url.lastPathComponent).lineLimit(1).truncationMode(.middle)
        Text(file.url.deletingLastPathComponent().path).font(.caption).foregroundStyle(.secondary)
          .lineLimit(1).truncationMode(.middle)
      }.help(file.url.path)
      Spacer()
      Text(file.bytes.fileSize).monospacedDigit()
      Button {
        reveal(file.url)
      } label: {
        Image(systemName: "magnifyingglass")
      }.accessibilityLabel("Reveal \(file.url.lastPathComponent) in Finder").help(
        "Reveal in Finder")
    }.padding(.vertical, 4)
  }
}
