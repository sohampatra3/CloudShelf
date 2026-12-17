import SwiftUI
import AppKit
import UserNotifications

@MainActor final class AppDelegate: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate {
    weak var model: Model?
    func applicationDidFinishLaunching(_ notification: Notification) {
        UNUserNotificationCenter.current().delegate = self
        NSApp.activate(ignoringOtherApps:true)
    }
    func applicationShouldTerminate(_ sender:NSApplication) -> NSApplication.TerminateReply {
        model?.cancelLogin()
        guard model?.busy == true else { return .terminateNow }
        model?.stop()
        showWindow()
        return .terminateCancel
    }
    func showWindow() {
        NSApp.activate(ignoringOtherApps:true)
        if let w = NSApp.windows.first(where: { $0.canBecomeMain }) { w.makeKeyAndOrderFront(nil) }
        else { NSWorkspace.shared.open(Bundle.main.bundleURL) }
    }
    nonisolated func userNotificationCenter(_ center:UNUserNotificationCenter,willPresent notification:UNNotification) async -> UNNotificationPresentationOptions {
        [.banner,.sound]
    }
    nonisolated func userNotificationCenter(_ center:UNUserNotificationCenter,didReceive response:UNNotificationResponse) async {
        await MainActor.run { self.showWindow() }
    }
}

#if !LAYOUT_TEST
@main struct CloudShelfApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate
    @StateObject private var model = Model()
    var body: some Scene {
        Window("CloudShelf",id:"main") {
            GeometryReader { bounds in
                Shell().environmentObject(model).frame(width:bounds.size.width,height:bounds.size.height)
            }
                .frame(minWidth:910,minHeight:595)
                .onAppear { delegate.model = model; model.start() }
        }
        .defaultSize(width:1080,height:720)
        .windowResizability(.contentMinSize)
        .commands {
            CommandMenu("Storage") {
                Button("Scan Now") { model.rescan() }.keyboardShortcut("r")
                Button("Add Scan Folder…") { model.chooseFolder() }.keyboardShortcut("o")
                Divider()
                ForEach(Page.allCases) { page in
                    Button(page.rawValue) { model.show(page); delegate.showWindow() }
                }
            }
        }
        MenuBarExtra("CloudShelf",systemImage:model.low ? "externaldrive.badge.exclamationmark" : "externaldrive") {
            StatusMenu().environmentObject(model)
        }
    }
}
#endif
struct StatusMenu:View {
    @EnvironmentObject var m: Model
    @Environment(\.openWindow) var open
    var body:some View {
        Text("\(bytes(m.stats.free)) free on disk")
        Text("RAM • \(ramSize(m.memory.used)) used")
        if m.busy { Text("Completed \(m.completed) of \(m.total)") }
        Divider()
        Button("Open CloudShelf") { open(id:"main"); NSApp.activate(ignoringOtherApps:true) }
        Button("Scan Now") { m.rescan() }.disabled(m.scanning)
        Divider()
        Button("Quit CloudShelf") { NSApp.terminate(nil) }.disabled(m.isLocked)
    }
}

func ramSize(_ value:Int64) -> String {
    String(format: "%.1f GB", Double(value)/Double(GiB))
}
struct Shell: View {
    @EnvironmentObject var m: Model
    var body: some View {
        HStack(spacing:0) {
            VStack(alignment:.leading,spacing:0) {
                VStack(alignment:.leading,spacing:5) {
                    ForEach(Page.allCases) { p in
                        if p == .overview || p == .backups {
                            Text(p == .overview ? "This Mac" : "Cloud").font(.caption.bold())
                                .foregroundStyle(.secondary).padding(.leading,10).padding(.top,14).padding(.bottom,4)
                        }
                        if p == .settings { Divider().padding(.vertical,7) }
                        Button { m.show(p) } label:{
                            HStack(spacing:10) {
                                Image(systemName:p.icon).frame(width:20).foregroundStyle(p == m.page ? Color.primary : Color.accentColor)
                                Text(p.rawValue).font(.system(size:14,weight:p == m.page ? .semibold : .regular))
                                Spacer()
                            }.padding(.horizontal,10).frame(height:34).contentShape(Rectangle())
                                .background(p == m.page ? Color.accentColor.opacity(0.18) : Color.clear,in:RoundedRectangle(cornerRadius:8))
                        }.buttonStyle(.plain)
                    }
                }.padding(.horizontal,12)
                Spacer()
                VStack(alignment:.leading,spacing:7) {
                    Label("Macintosh HD",systemImage:"internaldrive").font(.headline)
                    Meter(fraction:Double(m.stats.used)/Double(max(1,m.stats.total)),color:m.low ? .orange : .accentColor)
                    Text("\(bytes(m.stats.free)) free").font(.callout).foregroundStyle(.secondary)
                }.padding(18)
            }.frame(width:185).frame(maxHeight:.infinity).background(.bar)
            Divider()

            VStack(alignment:.leading,spacing:0) {
                notices
                Group {
                    switch m.page {
                    case .overview: Overview()
                    case .files,.junk: Browser()
                    case .ram: RAMPage()
                    case .backups: LibraryPage()
                    case .drives: DrivesPage()
                    case .settings: MonitorPage()
                    }
                }.frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.topLeading)
            }
            .frame(maxWidth:.infinity,maxHeight:.infinity)
            .navigationTitle(m.page.rawValue)
            .toolbar {
                ToolbarItemGroup(placement:.primaryAction) {
                    if m.scanning { ProgressView().controlSize(.small); Button("Stop Scan") { m.cancelScan() } }
                    else {
                        if let date = m.scanned { Text("Scanned " + date.formatted(date:.omitted,time:.shortened)).foregroundStyle(.secondary).font(.callout) }
                        Button { m.rescan() } label:{ Label("Rescan",systemImage:"arrow.clockwise") }.help("Rescan (⌘R)")
                    }
                    Button { m.chooseFolder() } label:{ Label("Add folder",systemImage:"folder.badge.plus") }.help("Add scan folder (⌘O)")
                }
            }
        }
        .sheet(item:$m.review) { r in ReviewSheet(review:r).environmentObject(m) }
        .sheet(isPresented:$m.showingErrors) {
            VStack(alignment:.leading,spacing:16) {
                Text("Activity details").font(.title2.bold())
                ScrollView {
                    VStack(alignment:.leading,spacing:12) {
                        ForEach(Array((m.errors + m.scan.failures).enumerated()), id:\.offset) { _, line in Text(line).textSelection(.enabled) }
                    }.frame(maxWidth:.infinity,alignment:.leading)
                }
                HStack { Spacer(); Button("Done") { m.showingErrors = false }.keyboardShortcut(.defaultAction) }
            }.padding(24).frame(width:540,height:340)
        }
    }
    @ViewBuilder var notices: some View {
        if m.busy {
            VStack(alignment:.leading,spacing:6) {
                HStack {
                    Text("\(m.completed) of \(m.total) complete").bold()
                    Spacer()
                    Button("Stop After Current") { m.stop() }
                }
                ProgressView(value:Double(m.completed),total:Double(max(1,m.total)))
                ForEach(m.progress.keys.sorted(),id:\.self) { key in Text(m.progress[key] ?? "").font(.callout).lineLimit(1).truncationMode(.middle) }
            }.padding(14).background(Color.accentColor.opacity(0.08))
        }
        if let due = m.pendingAuto {
            HStack {
                Image(systemName:"clock"); Text("Automatic backup starts at \(due.formatted(date:.omitted,time:.standard)).")
                Spacer()
                Button("Cancel & Disable") { m.pendingAuto = nil; m.prefs.autoEnabled = false }
            }.padding(12).background(Color.orange.opacity(0.12))
        }
        if !m.note.isEmpty {
            HStack {
                Image(systemName:m.errors.isEmpty ? "info.circle" : "exclamationmark.triangle")
                Text(m.note).fixedSize(horizontal:false,vertical:true)
                Spacer()
                if !m.errors.isEmpty { Button("Details") { m.showingErrors = true } }
                if m.connecting { Button("Cancel Sign-In") { m.cancelLogin() } }
                else { Button { m.note = "" } label:{ Image(systemName:"xmark") }.buttonStyle(.plain) }
            }.padding(12).background(Color.secondary.opacity(0.09))
        }
    }
}

struct ReviewSheet: View {
    let review: Review
    @EnvironmentObject var m:Model
    @State private var typed = ""
    var body:some View {
        VStack(alignment:.leading,spacing:16) {
            Text(review.title).font(.title2.bold())
            Text(review.detail).fixedSize(horizontal:false,vertical:true)
            ScrollView {
                VStack(alignment:.leading,spacing:8) {
                    ForEach(Array(review.lines.enumerated()), id:\.offset) { _,line in Text(line).textSelection(.enabled) }
                }.frame(maxWidth:.infinity,alignment:.leading).padding(10)
            }.frame(maxHeight:220).background(Color.secondary.opacity(0.07),in:RoundedRectangle(cornerRadius:10))
            if review.typed { TextField("Type DELETE to confirm",text:$typed).textFieldStyle(.roundedBorder) }
            HStack {
                Spacer()
                Button("Cancel") { m.review = nil }.keyboardShortcut(.cancelAction)
                Button(review.action,role:review.danger ? .destructive : nil) { m.perform(review.intent) }
                    .buttonStyle(.borderedProminent).tint(review.danger ? .red : .accentColor)
                    .disabled((review.typed && typed != "DELETE") || m.isLocked)
            }
        }.padding(24).frame(width:530)
    }
}

struct Meter:View {
    let fraction:Double
    let color:Color
    var body:some View {
        GeometryReader { g in
            ZStack(alignment:.leading) {
                Capsule().fill(Color.secondary.opacity(0.15))
                Capsule().fill(color).frame(width:g.size.width * min(1,max(0,fraction)))
            }
        }.frame(height:7)
    }
}
struct Card<Content: View>: View {
    @ViewBuilder var content:Content
    var body:some View {
        VStack(alignment:.leading,spacing:12) { content }
            .frame(maxWidth:.infinity,alignment:.leading).padding(18)
            .background(.background,in:RoundedRectangle(cornerRadius:14))
            .overlay(RoundedRectangle(cornerRadius:14).strokeBorder(.quaternary))
    }
}
struct Metric:View {
    let title:String, icon:String, value:String, sub:String
    let color:Color
    let action:()->Void
    var body:some View {
        Button(action:action) {
            Card {
                HStack { Image(systemName:icon).foregroundStyle(color); Text(title).font(.headline); Spacer(); Image(systemName:"chevron.right").font(.caption).foregroundStyle(.secondary) }
                Text(value).font(.system(size:26,weight:.semibold,design:.rounded)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.75)
                Text(sub).foregroundStyle(.secondary).font(.callout).lineLimit(1).minimumScaleFactor(0.75)
            }.contentShape(Rectangle())
        }.buttonStyle(.plain)
    }
}
struct Overview: View {
    @State private var moreStorage = false
    @EnvironmentObject var m:Model
    var body: some View {
        ScrollView {
            VStack(alignment:.leading,spacing:18) {
                Card {
                    HStack {
                        Label("Internal storage",systemImage:"internaldrive").font(.headline)
                        Spacer()
                        if m.low { Label("Low space",systemImage:"exclamationmark.triangle.fill").foregroundStyle(.orange).font(.callout.weight(.medium)) }
                    }
                    HStack(alignment:.firstTextBaseline,spacing:8) {
                        Text(bytes(m.stats.free)).font(.system(size:34,weight:.semibold,design:.rounded)).monospacedDigit()
                        Text("free of \(bytes(m.stats.total))").font(.title3).foregroundStyle(.secondary)
                        Spacer()
                        Button("Review Large Files") { m.show(.files) }.buttonStyle(.borderedProminent).controlSize(.large)
                    }
                    Meter(fraction:Double(m.stats.used)/Double(max(1,m.stats.total)),color:m.low ? .orange : .accentColor)
                    Text("\(bytes(m.stats.used)) used across apps, files and macOS").foregroundStyle(.secondary)
                }
                HStack(spacing:12) {
                    Metric(title:"Large files",icon:"doc.on.doc",value:m.scanned == nil ? "—" : bytes(m.large.reduce(0){$0+$1.size}),sub:"\(m.large.count) files ≥ \(m.prefs.minMB) MiB",color:.blue) { m.show(.files) }
                    Metric(title:"Caches & logs",icon:"archivebox",value:m.scanned == nil ? "—" : bytes(m.scan.cacheSize),sub:"User Library on disk",color:.orange) { m.show(.junk) }
                    Metric(title:"RAM in use",icon:"memorychip",value:ramSize(m.memory.used),sub:"\(m.memory.pressure) pressure",color:.teal) { m.show(.ram) }
                }
                Card {
                    HStack {
                        Text("Scanned folders").font(.title3.bold())
                        Spacer()
                        Button("Inspect App Storage…") { moreStorage = true }.buttonStyle(.link)
                        Divider().frame(height:13)
                        Button("Manage") { m.show(.settings) }.buttonStyle(.link)
                    }
                    if m.scanned == nil {
                        HStack { if m.scanning { ProgressView().controlSize(.small) }; Text(m.scanning ? "Measuring local files…" : "Start a scan to see folder sizes.").foregroundStyle(.secondary) }.padding(.vertical,18)
                    }
                    ForEach(m.scan.locations) { i in
                        Button { m.show(i.isJunk ? .junk : .files,mode:i.isJunk ? "Caches & logs" : "By folder",folder:i.url) } label:{
                            HStack(spacing:14) {
                                Image(systemName:i.isJunk ? "archivebox.fill" : "folder.fill").foregroundStyle(i.isJunk ? Color.orange : .blue)
                                Text(i.name).lineLimit(1).truncationMode(.middle).frame(width:130,alignment:.leading)
                                Meter(fraction:Double(i.size)/Double(max(1,m.scan.locations.first?.size ?? 1)),color:i.isJunk ? .orange : .blue)
                                Text(bytes(i.size)).monospacedDigit().frame(width:94,alignment:.trailing)
                                Image(systemName:"chevron.right").font(.caption).foregroundStyle(.secondary)
                            }.padding(.vertical,3).contentShape(Rectangle())
                        }.buttonStyle(.plain).help(i.url.short)
                    }
                    Divider()
                    HStack {
                        Text("Estimates exclude online-only items and unreadable files. \(m.scan.skipped) skipped.").font(.caption).foregroundStyle(.secondary)
                        Spacer()
                        if !m.scan.failures.isEmpty { Button("\(m.scan.failures.count) unavailable") { m.showingErrors = true }.buttonStyle(.link) }
                    }
                }
            }.padding(22)
        }.sheet(isPresented:$moreStorage) { StorageReport() }
    }
}
