import SwiftUI

struct StorageReport:View {
    @Environment(\.dismiss) var close
    private static let roots = [URL(fileURLWithPath:"/Applications")] + ["Library/Application Support","Library/Containers","Library/Group Containers","Library/Developer",".cache",".npm",".gradle",".cargo","Applications"].map { home.child($0) }
    @State private var results: [Item] = []
    @State private var children: [String:[Item]] = [:]
    @State private var current = ""
    @State private var expanded = Set<String>()
    @State private var skipped = 0
    @State private var token = Cancellation()
    var body: some View {
        VStack(alignment:.leading,spacing:14) {
            Text("App and developer storage").font(.title2.bold())
            Text("Read-only estimates for local apps and their data. Expand a location to see its ten largest visible items.").foregroundStyle(.secondary)
            if !current.isEmpty {
                HStack { ProgressView().controlSize(.small); Text("Measuring " + current).lineLimit(1).truncationMode(.middle) }
            }
            ScrollView {
                VStack(spacing:12) {
                    ForEach(results) { row in
                        DisclosureGroup(isExpanded:Binding(get:{ expanded.contains(row.id) },set:{ yes in
                            if yes { expanded.insert(row.id) } else { expanded.remove(row.id) }
                        })) {
                            ForEach(children[row.id] ?? []) { item in
                                HStack {
                                    Text(item.name).lineLimit(1).truncationMode(.middle)
                                    Spacer()
                                    Text(bytes(item.size)).monospacedDigit()
                                    Button { reveal(item.url) } label:{ Image(systemName:"magnifyingglass") }.buttonStyle(.borderless).help("Reveal in Finder")
                                }.padding(.vertical,4).padding(.leading,18)
                            }
                        } label:{
                            HStack { Text(row.url.short).fontWeight(.medium); Spacer(); Text(bytes(row.size)).bold().monospacedDigit() }
                        }
                        Divider()
                    }
                }.padding(8)
            }
            HStack {
                Text("\(skipped) links, online-only or inaccessible entries skipped.").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button(current.isEmpty ? "Done" : "Stop & Close") { token.cancel(); close() }.keyboardShortcut(.cancelAction)
            }
        }.padding(22).frame(width:620,height:510)
        .onAppear {
            let cancel = token
            DispatchQueue.global(qos:.utility).async {
                for u in Self.roots {
                    if cancel.stopped { return }
                    if !fm.fileExists(atPath:u.path) { continue }
                    DispatchQueue.main.async { current = u.short }
                    let report = Scanner { cancel.stopped }.measure(u)
                    DispatchQueue.main.async {
                        guard !cancel.stopped else { return }
                        skipped += report.skipped
                        if let item = report.locations.first {
                            results.append(item)
                            results.sort { $0.size > $1.size }
                            children[item.id] = Array(report.children.prefix(10))
                        }
                    }
                }
                DispatchQueue.main.async { current = "" }
            }
        }.onDisappear { token.cancel() }
    }
}
