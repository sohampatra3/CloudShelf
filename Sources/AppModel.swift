import AppKit
import SwiftUI
import UniformTypeIdentifiers
import UserNotifications
import ServiceManagement

enum Page: String, CaseIterable, Identifiable {
    case overview = "Overview", files = "Local files", junk = "Cleanup", ram = "Memory", backups = "Backups", drives = "Drives", settings = "Monitoring"
    var id: Self { self }
    var icon: String {
        switch self {
        case .overview: return "square.grid.2x2"
        case .files: return "folder"
        case .junk: return "trash"
        case .ram: return "memorychip"
        case .backups: return "clock.arrow.circlepath"
        case .drives: return "cloud"
        case .settings: return "bell"
        }
    }
}
struct Preferences: Codable {
    var drives = [Drive.apple]
    var folders = ["Downloads","Movies","Pictures","Music"].map { home.child($0).path }
    var minMB = 100
    var warningGB = 25
    var notifications = false
    var interval = 6
    var routing = "pool"
    var rotation = 0
    var autoFolder: String?
    var autoTarget: String?
    var autoDays = 30
    var autoEnabled = false
    var threshold: Int64 { Int64(minMB) * MiB }
    var roots: [URL] { folders.map { URL(fileURLWithPath:$0) } + Policy.junkRoots.filter { fm.fileExists(atPath:$0.path) } }
    static var saved: Preferences {
        guard let data = UserDefaults.standard.data(forKey:"preferences"), let p = try? JSONDecoder().decode(Preferences.self,from:data) else { return Preferences() }
        return p
    }
}
enum Intent {
    case send([Assignment],Bool)
    case remove([Item],Bool)
    case release([Backup])
    case restore([Backup])
    case quit([Running])
    case automate
    case disconnect(Drive)
}
struct Review: Identifiable {
    let id = UUID()
    let title: String
    let detail: String
    let lines: [String]
    let action: String
    let intent: Intent
    var danger = false
    var typed = false
}
struct Job {
    let lane: String
    let label: String
    let run: (@escaping (String) -> Void, Cancellation) throws -> Void
}
final class Cancellation: @unchecked Sendable {
    private let lock = NSLock()
    private var flag = false
    var stopped: Bool { lock.lock(); defer { lock.unlock() }; return flag }
    func cancel() { lock.lock(); flag = true; lock.unlock() }
}

@MainActor final class Model: ObservableObject {
    @Published var page = Page.overview
    @Published var prefs = Preferences.saved {
        didSet {
            if let data = try? JSONEncoder().encode(prefs) { UserDefaults.standard.set(data,forKey:"preferences") }
        }
    }
    @Published var stats = Disk.read()
    @Published var memory = Memory.read()
    @Published var running: [Running] = []
    @Published var scan = Scan()
    @Published var scanned: Date?
    @Published var scanning = false
    @Published var browsing = false
    @Published var path: URL?
    @Published var listed: [Item] = []
    @Published var mode = "Large files"
    @Published var selection = Set<String>()
    @Published var search = ""
    @Published var library: [Backup] = []
    @Published var checked = Set<UUID>()
    @Published var active = Set<pid_t>()
    @Published var quotas: [String:Capacity] = [:]
    @Published var apple = Drive.appleReady
    @Published var connecting = false
    @Published var desktopConnections: [DriveDesktop.Connection] = []
    @Published var checkingDesktop = false
    @Published var checkingAccess = Set<String>()
    @Published var accessErrors: [String:String] = [:]
    private var desktopRefresh = Date.distantPast
    private var loginTask: Task<Void,Never>?
    @Published var review: Review?
    @Published var note = ""
    @Published var errors: [String] = []
    @Published var showingErrors = false
    @Published var progress: [String:String] = [:]
    @Published var total = 0
    @Published var completed = 0
    @Published var pendingAuto: Date?
    @Published var login = SMAppService.mainApp.status == .enabled
    let vault = Vault()
    private var scanToken = Cancellation()
    private var browseToken = Cancellation()
    private var stopJobs = Cancellation()
    private var timer: Timer?
    private var lastWarning: Date = .distantPast
    private var lastPressure: Date = .distantPast
    private var lastAutoAttempt: Date = .distantPast
    private var busyActivity: NSObjectProtocol?
    var busy: Bool { total > 0 }
    var isLocked: Bool { busy || connecting }
    var large: [Item] { scan.large.filter { $0.size >= prefs.threshold } }
    var pool: [Drive] { prefs.drives.filter { $0.enabled && ready($0) } }
    var cache: [Item] { scan.children.filter { $0.isJunk } }
    var low: Bool { stats.free < Int64(prefs.warningGB) * GiB }
    var picked: [Backup] { library.filter { checked.contains($0.id) } }
    var currentItems: [Item] {
        let all: [Item]
        if path != nil { all = listed }
        else if page == .junk { all = mode == "Installers" ? scan.large.filter(\.installer) : cache }
        else { all = mode == "Large files" ? large : scan.children.filter { !$0.isJunk } }
        return search.isEmpty ? all : all.filter { $0.url.short.localizedCaseInsensitiveContains(search) }
    }
    var selected: [Item] { currentItems.filter { selection.contains($0.id) } }
    func ready(_ d: Drive) -> Bool {
        if d.isApple { return apple }
        if d.isDesktop {
            return !checkingAccess.contains(d.id) && (!d.enabled || accessErrors[d.id] == nil) &&
                desktopConnections.contains { $0.drive.id == d.id && $0.warning == nil }
        }
        return vault.google.connected(d)
    }
    func refreshDesktop() {
        guard !checkingDesktop else { return }
        checkingDesktop = true
        DispatchQueue.global(qos:.utility).async {
            let connections = DriveDesktop.discover()
            DispatchQueue.main.async {
                self.desktopConnections = connections
                self.desktopRefresh = Date()
                self.checkingDesktop = false
                for c in connections where !self.prefs.drives.contains(where: { $0.id == c.drive.id }) {
                    self.prefs.drives.append(c.drive)
                }
            }
        }
    }
    func setEnabled(_ value:Bool, for d:Drive) {
        guard let idx = prefs.drives.firstIndex(where:{$0.id == d.id}) else { return }
        guard d.isDesktop && value else {
            prefs.drives[idx].enabled = value
            if !value && prefs.routing == d.id { prefs.routing = "pool" }
            if !value && prefs.autoTarget == d.id { prefs.autoEnabled = false; pendingAuto = nil }
            return
        }
        checkDesktopAccess(d,enable:true)
    }
    private func checkDesktopAccess(_ d:Drive,enable:Bool) {
        guard checkingAccess.insert(d.id).inserted else { return }
        accessErrors[d.id] = nil
        DispatchQueue.global(qos:.userInitiated).async {
            let result = Result { try DriveDesktop.checkAccess(for:d) }
            DispatchQueue.main.async {
                self.checkingAccess.remove(d.id)
                switch result {
                case .success:
                    if enable, self.ready(d), let index = self.prefs.drives.firstIndex(where:{$0.id == d.id}) {
                        self.prefs.drives[index].enabled = true
                    }
                case .failure(let error):
                    self.accessErrors[d.id] = error.localizedDescription
                }
            }
        }
    }
    func openDesktop() {
        guard let app = DriveDesktop.app else {
            NSWorkspace.shared.open(URL(string:"https://www.google.com/drive/download/")!)
            return
        }
        NSWorkspace.shared.openApplication(at:app,configuration:.init()) { _,error in
            DispatchQueue.main.async {
                if let error { self.note = error.localizedDescription }
                else { self.note = "Use the Google Drive icon in the menu bar to sign in or add an account. Choose Stream files, then refresh here." }
                self.refreshDesktop()
            }
        }
    }
    func revealDesktop(_ drive:Drive) {
        do { NSWorkspace.shared.open(try DriveDesktop.root(for:drive)) }
        catch { note = error.localizedDescription; refreshDesktop() }
    }
    func showProviderFile(_ b:Backup) {
        do { reveal(try vault.providerFile(b)) }
        catch { note = error.localizedDescription }
    }
    func show(_ p: Page, mode newMode: String? = nil, folder: URL? = nil) {
        page = p
        path = nil
        search = ""
        selection.removeAll()
        browseToken.cancel()
        browsing = false
        mode = newMode ?? (p == .junk ? "Caches & logs" : "Large files")
        if let folder { browse(folder) }
        if p == .ram { running = Running.read() }
        if p == .backups { reload() }
        if p == .drives { refreshDrives() }
    }
    func reload() {
        library = vault.list()
        checked = checked.intersection(Set(library.map(\.id)))
    }
    func start() {
        guard timer == nil else { return }
        reload()
        rescan()
        refreshDrives()
        timer = Timer.scheduledTimer(withTimeInterval:5,repeats:true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
        timer?.tolerance = 1
    }
    func tick() {
        stats = Disk.read()
        memory = Memory.read()
        if page == .ram { running = Running.read() }
        if !isLocked && Date().timeIntervalSince(desktopRefresh) > (page == .drives ? 15 : 300) {
            refreshDesktop()
        }
        if !isLocked && !scanning && prefs.interval > 0 && Date().timeIntervalSince(scanned ?? Date()) > Double(prefs.interval * 3600) { rescan() }
        if memory.pressure == "Critical" && Date().timeIntervalSince(lastPressure) > 3600 {
            lastPressure = Date()
            notify("High memory pressure","Review running apps under Memory and save your work before quitting any.")
        }
        if low && Date().timeIntervalSince(lastWarning) > 21600 {
            lastWarning = Date()
            notify("Low disk space","\(bytes(stats.free)) free. Review large files in CloudShelf.")
        }
    }
    func notify(_ title:String, _ text:String) {
        guard prefs.notifications else { return }
        let message = UNMutableNotificationContent()
        message.title = title
        message.body = text
        message.sound = .default
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier:UUID().uuidString,content:message,trigger:nil))
    }
    func allowAlerts() {
        Task {
            do {
                prefs.notifications = try await UNUserNotificationCenter.current().requestAuthorization(options:[.alert,.sound])
                if prefs.notifications { lastWarning = .distantPast; tick(); note = "Storage alerts are on." }
                else { note = "Allow notifications for CloudShelf in System Settings." }
            } catch { note = error.localizedDescription }
        }
    }
    func loginItem(_ enabled: Bool) {
        do {
            if enabled { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            login = SMAppService.mainApp.status == .enabled
            if enabled && !login { SMAppService.openSystemSettingsLoginItems() }
        } catch { note = error.localizedDescription }
    }
    func rescan() {
        scanToken.cancel()
        scanToken = Cancellation()
        let cancel = scanToken, roots = prefs.roots
        scanning = true
        DispatchQueue.global(qos:.utility).async {
            let result = Scanner { cancel.stopped }.run(roots)
            DispatchQueue.main.async {
                guard !cancel.stopped else { return }
                self.scan = result
                self.scanned = Date()
                self.scanning = false
                self.stats = Disk.read()
                self.selection.removeAll()
                if let path = self.path { self.browse(path) }
                if !self.large.isEmpty && self.prefs.notifications && !self.low {
                    self.notify("Scan complete","Found \(self.large.count) large files using \(bytes(self.large.reduce(0) { $0 + $1.size })).")
                }
                self.scheduleCopy()
            }
        }
    }
    func cancelScan() { scanToken.cancel(); scanning = false }
    func browse(_ u: URL) {
        browseToken.cancel()
        browseToken = Cancellation()
        let c = browseToken
        browsing = true; listed = []; selection.removeAll(); search = ""; path = u
        DispatchQueue.global(qos:.utility).async {
            let result = Scanner { c.stopped }.run([u])
            DispatchQueue.main.async {
                guard !c.stopped else { return }
                self.listed = result.children
                self.browsing = false
                if let reason = result.failures.first { self.note = reason }
            }
        }
    }
    func chooseFolder(auto: Bool = false) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false; panel.canChooseDirectories = true; panel.allowsMultipleSelection = false
        panel.prompt = auto ? "Watch Folder" : "Scan Folder"
        guard panel.runModal() == .OK, let u = panel.url else { return }
        do {
            try Policy.checkPath(u,root:true)
            if !prefs.roots.contains(where:{ u.under($0) }) {
                prefs.folders.removeAll { URL(fileURLWithPath:$0).under(u) }
                prefs.folders.append(u.path)
            }
            if auto { prefs.autoFolder = u.path; prefs.autoEnabled = false }
            else { show(.files,mode:"By folder",folder:u) }
            rescan()
        } catch { note = error.localizedDescription }
    }
    func refreshDrives() {
        apple = Drive.appleReady
        refreshDesktop()
        for d in prefs.drives where d.isDesktop && d.enabled {
            checkDesktopAccess(d,enable:false)
        }
        let g = vault.google
        for d in prefs.drives where !d.usesProvider && g.connected(d) {
            DispatchQueue.global(qos:.utility).async {
                let info = try? g.quota(d)
                DispatchQueue.main.async { self.quotas[d.id] = info }
            }
        }
    }
    func connect(_ drive: Drive) {
        guard !isLocked else { return }
        connecting = true
        note = "Choose your Google account in Brave. CloudShelf will connect the drive when you finish."
        let g = vault.google, existing = prefs.drives.filter { !$0.isDesktop }
        loginTask = Task {
            defer { connecting = false; loginTask = nil }
            do {
                let (verified,quota) = try await g.signIn(drive,existing:existing)
                if let index = prefs.drives.firstIndex(where:{ $0.id == drive.id }) { prefs.drives[index] = verified }
                else { prefs.drives.append(verified) }
                quotas[drive.id] = quota
                note = verified.display + " connected."
                show(.drives)
                NSApp.activate(ignoringOtherApps:true)
                NSApp.windows.first(where:{ $0.canBecomeMain })?.makeKeyAndOrderFront(nil)
            } catch {
                note = Task.isCancelled ? "Google sign-in canceled." : error.localizedDescription
            }
        }
    }
    func cancelLogin() { loginTask?.cancel() }
    func chooseClient() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.prompt = "Import Desktop Client"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { try vault.google.importClient(url); note = "Google desktop client saved for new sign-ins." }
        catch { note = error.localizedDescription }
    }
    func exportHistory(_ records:[Backup]) {
        let dialog = NSSavePanel()
        dialog.nameFieldStringValue = "CloudShelf Backups.json"
        dialog.allowedContentTypes = [.json]
        guard dialog.runModal() == .OK, let url = dialog.url else { return }
        do {
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            encoder.outputFormatting = [.prettyPrinted,.sortedKeys,.withoutEscapingSlashes]
            try encoder.encode(records).write(to:url,options:.atomic)
            note = "Exported \(records.count) backup records."
        } catch { note = error.localizedDescription }
    }
    func plan(_ items:[Item], to route:String) throws -> [Assignment] {
        let choices = route == "pool" ? pool : pool.filter { $0.id == route }
        return try Routing.plan(items,drives:choices,quota:quotas,offset:prefs.rotation)
    }
    func confirmSend(_ release:Bool) {
        do {
            let jobs = try plan(selected,to:prefs.routing)
            let detail = release ? "After verification, each local original will be permanently removed. Your cloud copy will be the only copy. Restore it here from Backups." : "The originals will stay on your Mac. You can free their space later in Backups."
            review = Review(title:release ? "Back up and free space?" : "Back up selected items?",detail:detail + (release ? " Removing files from a synced folder can also remove them from its other synced copies." : "") + " Folders are archived with their hidden files. Use only closed, inactive files.",lines:jobs.map { "\($0.item.url.short)  →  \($0.drive.display)" },action:release ? "Back Up & Free Space" : "Back Up",intent:.send(jobs,release),danger:release)
        } catch { note = error.localizedDescription }
    }
    func confirmRemove(_ permanent:Bool) {
        let items = Policy.unique(selected)
        review = Review(title:permanent ? "Permanently delete \(items.count) items?" : "Move \(items.count) items to Trash?", detail:(permanent ? "This cannot be undone. No backup will be made." : "Space is reclaimed after you empty Trash in Finder.") + " Deletions can propagate to synced folders. Selected folders include everything inside. Close affected apps first. Estimated size is \(bytes(items.reduce(0) { $0 + $1.size })).", lines:items.map { $0.url.short },action:permanent ? "Delete Permanently" : "Move to Trash",intent:.remove(items,permanent),danger:true,typed:permanent)
    }
    func confirmHistory(_ restore:Bool) {
        review = Review(title:restore ? "Restore to original paths?" : "Free local space?",detail:restore ? "Existing items will be skipped. Copies in the cloud will stay there." : "After checking the remote copy, CloudShelf will permanently remove unchanged originals. Changed or missing items will be skipped. Deletions can also affect other synced copies.",lines:picked.map { "\($0.original.short)  •  \($0.drive.display)" },action:restore ? "Restore" : "Verify & Free Space",intent:restore ? .restore(picked) : .release(picked),danger:!restore)
    }
    func perform(_ intent:Intent) {
        review = nil
        guard !isLocked else { return }
        switch intent {
        case .send(let jobs,let release): send(jobs,release:release)
        case .remove(let items,let permanent):
            let opened = Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
            run(items.map { item in Job(lane:"local",label:item.name) { _,_ in
                try Policy.current(item,allowJunk:true)
                if item.isJunk && item.url.pathComponents.contains(where:{ opened.contains($0) }) {
                    throw Problem("App still open. Quit it before clearing its cache.")
                }
                if permanent { try fm.removeItem(at:item.url) }
                else { try fm.trashItem(at:item.url,resultingItemURL:nil) }
            } })
        case .release(let items): history(items,action:"release")
        case .restore(let items): history(items,action:"restore")
        case .quit(let apps):
            var refused = [String]()
            for app in apps where !app.app.isTerminated && app.id != getpid() {
                if !app.app.terminate() { refused.append(app.name) }
            }
            note = refused.isEmpty ? "Quit requested. Save work if prompted." : "Unable to quit " + refused.joined(separator:", ")
            active = []
        case .automate: prefs.autoEnabled = true; lastAutoAttempt = .distantPast; rescan()
        case .disconnect(let d):
            do {
                if fm.fileExists(atPath:vault.google.config(d).path) { try fm.removeItem(at:vault.google.config(d)) }
                if !library.contains(where: { $0.drive.id == d.id }) { prefs.drives.removeAll { $0.id == d.id } }
                if prefs.routing == d.id { prefs.routing = "pool" }
                if prefs.autoTarget == d.id { prefs.autoEnabled = false }
                quotas[d.id] = nil
                note = "Disconnected locally. Backups remain in Google Drive."
            } catch { note = error.localizedDescription }
        }
    }
    func send(_ assignments:[Assignment], release:Bool) {
        let v = vault
        prefs.rotation += assignments.count
        run(assignments.map { a in Job(lane:a.drive.id,label:a.item.name) { update,cancel in
            _ = try v.put(a.item,on:a.drive,release:release,cancelled:{cancel.stopped},progress:update)
        } })
    }
    func history(_ backups:[Backup], action:String) {
        let v = vault
        run(backups.map { b in Job(lane:b.drive.id,label:b.original.lastPathComponent) { update,cancel in
            switch action {
            case "restore": _ = try v.restore(b,progress:update)
            case "evict": try v.evict(b)
            default: _ = try v.finish(b,release:action == "release",cancelled:{cancel.stopped})
            }
        } })
    }
    func run(_ jobs: [Job]) {
        guard !jobs.isEmpty, !isLocked else { return }
        stopJobs = Cancellation()
        let cancel = stopJobs
        pendingAuto = nil; errors = []; note = ""; total = jobs.count; completed = 0; progress = [:]
        busyActivity = ProcessInfo.processInfo.beginActivity(options:[.userInitiated,.idleSystemSleepDisabled], reason:"Verify storage operations")
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 2
        queue.qualityOfService = .utility
        // Serialize each provider while allowing two different accounts to transfer concurrently.
        var previous = [String:Operation]()
        for job in jobs {
            let task = BlockOperation {
                guard !cancel.stopped else { return }
                let report: (String)->Void = { stage in
                    DispatchQueue.main.async { self.progress[job.lane] = stage + "  •  " + job.label }
                }
                report("Working")
                let result = Result { try job.run(report,cancel) }
                DispatchQueue.main.async {
                    if case let .failure(error) = result { self.errors.append(job.label + " — " + error.localizedDescription) }
                    self.completed += 1
                    self.progress[job.lane] = nil
                }
            }
            if let prior = previous[job.lane] { task.addDependency(prior) }
            previous[job.lane] = task
            queue.addOperation(task)
        }
        queue.addBarrierBlock {
            DispatchQueue.main.async {
                if let activity = self.busyActivity { ProcessInfo.processInfo.endActivity(activity); self.busyActivity = nil }
                let result = "\(self.completed - self.errors.count) of \(jobs.count) completed" + (self.errors.isEmpty ? "." : " • \(self.errors.count) need attention.")
                self.note = result
                self.notify("CloudShelf",result)
                self.total = 0; self.checked.removeAll(); self.reload(); self.refreshDrives(); self.rescan()
            }
        }
    }
    func stop() { stopJobs.cancel(); note = "Stopping after current operations finish." }

    func confirmAuto() {
        guard let folder = prefs.autoFolder, let id = prefs.autoTarget, let target = pool.first(where: { $0.id == id }) else {
            note = "Choose a folder and a connected drive first."; return
        }
        review = Review(title:"Allow automatic backups?",detail:"After a one-minute warning, CloudShelf will upload up to 10 eligible files per scan, including files in subfolders. Local originals will stay in place. You can turn this off at any time.",lines:[folder,"Destination • \(target.display)","At least \(prefs.minMB) MiB, unchanged for \(prefs.autoDays) days"],action:"Enable Backups",intent:.automate)
    }
    func scheduleCopy() {
        guard prefs.autoEnabled && prefs.notifications && pendingAuto == nil && !isLocked,
              let path = prefs.autoFolder,let target = prefs.autoTarget, let d = pool.first(where:{ $0.id == target }),
              Date().timeIntervalSince(lastAutoAttempt) > 3600 else { return }
        let source = URL(fileURLWithPath:path)
        let files = large.filter { item in
            item.url.under(source) && item.modified.timeIntervalSinceNow < -Double(prefs.autoDays)*86400 &&
            !library.contains { $0.original.path == item.id && $0.fingerprint == item.fingerprint }
        }.prefix(10)
        guard !files.isEmpty else { return }
        let due = Date().addingTimeInterval(60)
        let days = prefs.autoDays, threshold = prefs.minMB
        pendingAuto = due
        notify("Automatic backup in one minute","\(files.count) files to \(d.label). Open CloudShelf to cancel. Originals will stay local.")
        DispatchQueue.main.asyncAfter(deadline:.now()+60) {
            guard self.pendingAuto == due else { return }
            self.pendingAuto = nil
            guard self.prefs.autoEnabled && self.prefs.notifications && !self.isLocked && self.review == nil,
                  self.prefs.autoFolder == path, self.prefs.autoTarget == target,
                  days == self.prefs.autoDays, threshold == self.prefs.minMB else { return }
            self.lastAutoAttempt = Date()
            do { self.send(try self.plan(Array(files),to:target),release:false) }
            catch { self.note = error.localizedDescription }
        }
    }
}
