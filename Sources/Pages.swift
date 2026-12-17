import SwiftUI
import AppKit

func reveal(_ url: URL) {
    NSWorkspace.shared.activateFileViewerSelecting([url])
}
struct Mark<ID:Hashable>: View {
    let id:ID
    let name:String
    @Binding var selection:Set<ID>
    var body:some View {
        Toggle(name,isOn:Binding(get:{ selection.contains(id) },set:{ yes in
            if yes { selection.insert(id) } else { selection.remove(id) }
        })).toggleStyle(.checkbox).labelsHidden().accessibilityLabel(name)
    }
}
struct Browser:View {
    @EnvironmentObject var m: Model
    var junk: Bool { m.page == .junk }
    var body:some View {
        let items = m.currentItems
        let selected = items.filter { m.selection.contains($0.id) }
        VStack(alignment:.leading,spacing:0) {
            VStack(alignment:.leading,spacing:12) {
                HStack {
                    if let path = m.path {
                        Button { m.show(m.page,mode:m.mode) } label: { Image(systemName:"chevron.left") }.help("All locations")
                        Text(path.short).lineLimit(1).truncationMode(.middle).font(.headline)
                    } else {
                        Picker("",selection:Binding(get:{m.mode},set:{m.show(m.page,mode:$0)})) {
                            ForEach(junk ? ["Caches & logs","Installers"] : ["Large files","By folder"],id:\.self) { Text($0).tag($0) }
                        }.labelsHidden().pickerStyle(.segmented).frame(width:245)
                        if !junk && m.mode == "Large files" { SizePicker().frame(width:106) }
                    }
                    Spacer()
                    TextField("Filter by name or path",text:$m.search).textFieldStyle(.roundedBorder).frame(width:190)
                }
                HStack {
                    Button(m.selection.count == items.count && !items.isEmpty ? "Deselect All" : "Select All") {
                        m.selection = m.selection.count == items.count ? [] : Set(items.map(\.id))
                    }.buttonStyle(.link)
                    Text("•  \(items.count) items").foregroundStyle(.secondary)
                    Spacer()
                    Text(junk ? "Close affected apps before cleaning." : "Click a folder arrow to explore.").font(.callout).foregroundStyle(.secondary)
                }
            }.padding(16)
            Divider()
            HStack {
                Text("Name & location")
                Spacer()
                Text("Modified").frame(width:110)
                Text("On disk ↓").frame(width:92,alignment:.trailing)
                Color.clear.frame(width:28,height:1)
            }.font(.caption.bold()).foregroundStyle(.secondary).padding(.horizontal,18).padding(.vertical,8)
            ScrollView {
                LazyVStack(spacing:0) {
                    ForEach(items) { i in
                        HStack(spacing:9) {
                            Mark(id:i.id,name:i.name,selection:$m.selection)
                            Image(systemName:i.isFolder ? "folder.fill" : i.installer ? "shippingbox" : "doc").foregroundStyle(i.isFolder ? Color.blue : .secondary).frame(width:18)
                            Button {
                                if i.isFolder { m.browse(i.url) }
                                else if m.selection.contains(i.id) { m.selection.remove(i.id) } else { m.selection.insert(i.id) }
                            } label: {
                                VStack(alignment:.leading,spacing:2) {
                                    Text(i.name).font(.body.weight(.medium)).lineLimit(1).truncationMode(.middle)
                                    Text(i.url.deletingLastPathComponent().short).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                                }.frame(maxWidth:.infinity,alignment:.leading).contentShape(Rectangle())
                            }.buttonStyle(.plain).help(i.url.short)
                            if i.isFolder { Button { m.browse(i.url) } label: { Image(systemName:"chevron.right.circle") }.buttonStyle(.borderless).help("Browse folder") }
                            Text(i.modified.formatted(date:.abbreviated,time:.omitted)).foregroundStyle(.secondary).frame(width:110)
                            Text(bytes(i.size)).monospacedDigit().frame(width:92,alignment:.trailing)
                            Button { reveal(i.url) } label:{ Image(systemName:"magnifyingglass") }.buttonStyle(.borderless).help("Reveal in Finder").frame(width:28)
                        }.padding(.horizontal,18).padding(.vertical,8).background(m.selection.contains(i.id) ? Color.accentColor.opacity(0.11) : .clear)
                        Divider().padding(.leading,18)
                    }
                }
            }.frame(maxWidth:.infinity,maxHeight:.infinity).id(m.path?.path ?? m.mode)
            .overlay {
                if m.browsing || (m.scanning && m.scanned == nil) { ProgressView("Measuring files…") }
                else if items.isEmpty { ContentUnavailableView("No matching items",systemImage:"folder",description:Text("Try another folder, size or search.")) }
            }
            Divider()
            VStack(spacing:10) {
                HStack {
                    Text("\(selected.count) selected  •  \(bytes(selected.reduce(0){$0+$1.size}))").font(.headline).monospacedDigit()
                    Spacer()
                    Button("Move to Trash…") { m.confirmRemove(false) }.disabled(selected.isEmpty || m.isLocked)
                    Menu {
                        Button("Delete Permanently…",role:.destructive) { m.confirmRemove(true) }.disabled(selected.isEmpty || m.isLocked)
                        Button("Open Trash in Finder") { NSWorkspace.shared.open(home.child(".Trash")) }
                    } label:{ Image(systemName:"ellipsis") }.fixedSize()
                }
                if !junk {
                    HStack {
                        Picker("Send to",selection:$m.prefs.routing) {
                            Text("All enabled drives").tag("pool")
                            ForEach(m.pool) { d in Text(d.display).tag(d.id) }
                        }.frame(maxWidth:250)
                        Spacer()
                        Button("Back Up…") { m.confirmSend(false) }.disabled(selected.isEmpty || m.isLocked)
                        Button("Back Up & Free Space…") { m.confirmSend(true) }.buttonStyle(.borderedProminent).disabled(selected.isEmpty || m.isLocked)
                    }
                } else {
                    Text("Trash still takes up disk space. Empty it in Finder after reviewing its contents.").font(.caption).foregroundStyle(.secondary).frame(maxWidth:.infinity,alignment:.leading)
                }
            }.padding(16)
        }.onChange(of:m.search) { _,_ in m.selection.removeAll() }
    }
}
struct SizePicker:View {
    @EnvironmentObject var m:Model
    var body:some View {
        Picker("Large files",selection:$m.prefs.minMB) {
            ForEach([10,50,100,250,500,1024,2048,5120],id:\.self) { i in
                Text(i >= 1024 ? "≥ \(i/1024) GiB" : "≥ \(i) MiB").tag(i)
            }
        }.labelsHidden().disabled(m.prefs.autoEnabled)
            .onChange(of:m.prefs.minMB) { _,_ in m.selection.removeAll() }
    }
}

struct RAMPage: View {
    @EnvironmentObject var m:Model
    var body:some View {
        let selected = m.running.filter { m.active.contains($0.id) && $0.id != getpid() }
        VStack(alignment:.leading,spacing:14) {
            Card {
                HStack {
                    Text("\(ramSize(m.memory.used)) of \(ramSize(m.memory.total)) in use").font(.title2.bold())
                    Spacer()
                    Label("\(m.memory.pressure) pressure",systemImage:"waveform.path.ecg").foregroundStyle(m.memory.pressure == "Normal" ? Color.green : .orange)
                }
                Meter(fraction:Double(m.memory.used)/Double(m.memory.total),color:.teal)
                HStack {
                    stat("Wired",m.memory.wired); Divider(); stat("Compressed",m.memory.compressed); Divider()
                    stat("File cache",m.memory.cached); Divider(); stat("Swap on disk",m.memory.swap)
                }.frame(height:44)
            }
            Text("Open apps").font(.headline)
            ScrollView {
                LazyVStack(spacing:0) {
                    ForEach(m.running) { a in
                        HStack(spacing:12) {
                            Mark(id:a.id,name:a.name,selection:$m.active).disabled(a.id == getpid())
                            if let icon = a.app.icon { Image(nsImage:icon).resizable().frame(width:26,height:26) }
                            Text(a.name)
                            if a.id == getpid() { Text("This app").foregroundStyle(.secondary) }
                            Spacer()
                            Text(a.size > 0 ? bytes(a.size) : "Unavailable").monospacedDigit()
                        }.padding(.vertical,9).padding(.horizontal,12).background(m.active.contains(a.id) ? Color.accentColor.opacity(0.11) : .clear)
                        Divider()
                    }
                }
            }.frame(maxWidth:.infinity,maxHeight:.infinity)
            HStack {
                Text("Quitting apps releases memory. macOS manages the RAM cache automatically. Helpers are excluded from app totals.").foregroundStyle(.secondary).font(.callout).lineLimit(3)
                Spacer()
                Button("Quit Selected…") {
                    m.review = Review(title:"Ask selected apps to quit?",detail:"Save changes when prompted. CloudShelf won't force quit unresponsive apps.",lines:selected.map(\.name),action:"Request Quit",intent:.quit(selected))
                }.disabled(selected.isEmpty || m.isLocked)
            }
        }.padding(20)
    }
    func stat(_ label:String,_ value:Int64) -> some View {
        VStack(alignment:.leading,spacing:4) { Text(label).foregroundStyle(.secondary); Text(ramSize(value)).font(.headline).monospacedDigit() }.frame(maxWidth:.infinity,alignment:.leading)
    }
}
