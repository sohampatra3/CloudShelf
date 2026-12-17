import SwiftUI
import AppKit

struct LibraryPage: View {
    @EnvironmentObject var m:Model
    @State private var query = ""
    @State private var account = ""
    var accounts:[Drive] {
        var seen = Set<String>()
        return (m.prefs.drives + m.library.map(\.drive)).filter { seen.insert($0.id).inserted }
    }
    var body:some View {
        let records = m.library.filter { $0.matches(query,driveID:account) }
        let selected = m.picked
        let verified = records.filter { $0.state != .uploading }
        VStack(alignment:.leading,spacing:0) {
            VStack(alignment:.leading,spacing:12) {
                HStack {
                    Text("Backup history").font(.title2.bold())
                    Spacer()
                    Button("Export History…") { m.exportHistory(records) }.disabled(records.isEmpty)
                }
                HStack {
                    TextField("Search file, folder, account or path",text:$query).textFieldStyle(.roundedBorder)
                    Picker("Drive",selection:$account) {
                        Text("All drives").tag("")
                        ForEach(accounts) { d in Text(d.display).tag(d.id) }
                    }.labelsHidden().frame(width:225)
                }
                HStack {
                    Button(m.checked.count == records.count && !records.isEmpty ? "Deselect All" : "Select All") {
                        m.checked = m.checked.count == records.count ? [] : Set(records.map(\.id))
                    }.buttonStyle(.link).disabled(records.isEmpty)
                    Text("•  \(records.count) records  •  \(bytes(verified.reduce(0) { $0 + $1.payload.length })) verified").foregroundStyle(.secondary)
                    Spacer()
                    if !selected.isEmpty { Text("\(selected.count) selected").bold() }
                }
            }.padding(16)
            Divider()
            ScrollView {
                LazyVStack(spacing:0) {
                    ForEach(records) { b in
                        HistoryRow(b:b)
                        Divider().padding(.leading,16)
                    }
                }
            }.frame(maxWidth:.infinity,maxHeight:.infinity).overlay {
                if m.library.isEmpty {
                    ContentUnavailableView {
                        Label("No backups yet",systemImage:"cloud")
                    } description:{
                        Text("CloudShelf uploads will appear here with the account, original location and a shortcut to the cloud copy.")
                    } actions:{
                        Button("Choose Local Files") { m.show(.files) }
                    }
                } else if records.isEmpty {
                    ContentUnavailableView("No matching uploads",systemImage:"magnifyingglass",description:Text("Try a different account or search."))
                }
            }
            Divider()
            VStack(alignment:.leading,spacing:10) {
                if records.contains(where: { $0.state == .uploading }) {
                    Text("Pending items are still local. Once uploaded, select them and choose Verify or Free Space.").font(.callout).foregroundStyle(.secondary)
                } else {
                    Text("This history tracks CloudShelf uploads. Moving or deleting a cloud copy outside the app may prevent restore.").font(.callout).foregroundStyle(.secondary)
                }
                HStack {
                    Button("Verify Pending") { m.history(selected,action:"check") }.disabled(!selected.allSatisfy { $0.state == .uploading })
                    Spacer()
                    Button("Free Space…") { m.confirmHistory(false) }.disabled(selected.contains { $0.state == .offloaded })
                    Button("Restore to Original Location…") { m.confirmHistory(true) }.buttonStyle(.borderedProminent)
                }.disabled(m.isLocked || selected.isEmpty)
            }.padding(16)
        }
        .onChange(of:query) { _,_ in m.checked.removeAll() }
        .onChange(of:account) { _,_ in m.checked.removeAll() }
        .onDisappear { m.checked.removeAll() }
    }
}

struct HistoryRow: View {
    @EnvironmentObject var m:Model
    let b: Backup
    @State private var expanded = false
    var body:some View {
        VStack(alignment:.leading,spacing:8) {
            HStack(spacing:12) {
                Mark(id:b.id,name:b.original.lastPathComponent,selection:$m.checked)
                VStack(alignment:.leading,spacing:3) {
                    Text(b.original.lastPathComponent).fontWeight(.semibold)
                    Text(b.original.deletingLastPathComponent().short).font(.callout).foregroundStyle(.secondary)
                    Text((b.verifiedAt ?? b.date).formatted(date:.abbreviated,time:.shortened) + "  •  " + bytes(b.content.length)).font(.caption).foregroundStyle(.secondary)
                }.lineLimit(1).truncationMode(.middle).frame(maxWidth:.infinity,alignment:.leading).help(b.original.short)
                VStack(alignment:.leading,spacing:3) {
                    Label(b.drive.isApple ? "iCloud Drive" : "Google Drive • " + b.drive.label,systemImage:b.drive.isApple ? "icloud" : "externaldrive").fontWeight(.medium)
                    if let email = b.drive.email { Text(email).font(.callout).foregroundStyle(.secondary) }
                    Text(b.state.rawValue).foregroundStyle(b.state == .uploading ? Color.orange : .secondary).font(.caption)
                }.lineLimit(1).truncationMode(.middle).frame(width:200,alignment:.leading).help(b.drive.display)
                HStack {
                if b.drive.isApple {
                    Button("Show in iCloud") { reveal(cloudRoot.child(b.remote)) }.help("Select the exact backup in Finder")
                    Link(destination:b.web!) { Image(systemName:"safari") }.help("Open iCloud Drive in your browser")
                } else if let web = b.web {
                    Link("Open in Drive ↗",destination:web).help("Open this private Google Drive file in your browser")
                } else if b.drive.isDesktop {
                    Button("Show in Drive") { m.showProviderFile(b) }
                } else {
                    Button("Check Upload") { m.history([b],action:"check") }.disabled(m.isLocked || b.state != .uploading)
                }
                }.frame(width:150,alignment:.trailing)
                Button { expanded.toggle() } label:{ Image(systemName:expanded ? "chevron.up" : "chevron.down") }.buttonStyle(.borderless).help("Backup details")
            }
            if expanded {
                VStack(alignment:.leading,spacing:6) {
                    Text("Original  •  " + b.original.short)
                    Text("Destination  •  " + b.drive.display)
                    Text("Cloud path  •  " + b.remote)
                    if b.archive { Text("Folder or extended file stored as a TAR archive.") }
                    Text("SHA-256  •  " + b.payload.sha256).font(.caption.monospaced())
                    HStack {
                        Button("Copy Cloud Path") { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(b.remote,forType:.string) }
                        if b.drive.isDesktop { Button("Show in Finder") { m.showProviderFile(b) } }
                        if b.drive.usesProvider {
                            Button("Remove Download") { m.history([b],action:"evict") }.disabled(b.state == .uploading || m.isLocked)
                        }
                        if fm.fileExists(atPath:b.hold.path) { Button("Reveal Retained Local File") { reveal(b.hold) } }
                    }
                }.font(.callout).textSelection(.enabled).padding(.leading,28).padding(.vertical,6)
            }
        }.padding(.vertical,12).padding(.horizontal,16).background(m.checked.contains(b.id) ? Color.accentColor.opacity(0.11) : .clear)
    }
}
