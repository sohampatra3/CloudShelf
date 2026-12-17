import Foundation

struct Drive: Identifiable, Codable, Hashable {
    let id: String
    var label: String
    var enabled = true
    var email: String?
    var accountID: String?
    var desktopRootID: String?
    var isDesktop: Bool { desktopRootID != nil }
    var usesProvider: Bool { isApple || isDesktop }
    var display: String {
        guard let email, label != email else { return label }
        return label + " • " + email
    }
    func isSameAccount(as d: Drive) -> Bool {
        if let a = accountID, let b = d.accountID { return a == b }
        if let a = email, let b = d.email { return a.caseInsensitiveCompare(b) == .orderedSame }
        return id == d.id
    }
    var isApple: Bool { id == "icloud" }
    static let apple = Drive(id: "icloud", label: "iCloud Drive")
    static func google(_ label: String) -> Drive {
        Drive(id: "g" + UUID().uuidString.replacingOccurrences(of: "-", with: ""), label: label)
    }
    static var appleReady: Bool {
        Policy.cloud(cloudRoot) && fm.isWritableFile(atPath: cloudRoot.path)
    }
}
struct Capacity: Decodable {
    var total: Int64?
    var used: Int64?
    var free: Int64?
}
enum Command {
    static func run(_ executable: URL, _ args: [String], timeout: Double = 21600, message: String) throws -> Data {
        let task = Process()
        task.executableURL = executable
        task.arguments = args
        var env = ProcessInfo.processInfo.environment.filter { !$0.key.hasPrefix("RCLONE_") }
        env["PATH"] = "/usr/bin:/bin:/usr/sbin:/sbin"
        env.removeValue(forKey:"COPYFILE_DISABLE")
        task.environment = env
        let stdout = Pipe()
        task.standardOutput = stdout
        task.standardInput = FileHandle.nullDevice
        // OAuth responses and errors may include secrets. Never show or log raw output.
        task.standardError = FileHandle.nullDevice
        let watchdog = DispatchWorkItem { if task.isRunning { task.terminate() } }
        try task.run()
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: watchdog)
        defer { watchdog.cancel() }
        let data = stdout.fileHandleForReading.readDataToEndOfFile()
        task.waitUntilExit()
        guard task.terminationStatus == 0 else { throw Problem(message) }
        return data
    }
}

struct Google {
    let base: URL
    var helper: URL? {
        [base.child("Tools/rclone"),URL(fileURLWithPath:"/opt/homebrew/bin/rclone"),URL(fileURLWithPath:"/usr/local/bin/rclone")]
            .first { fm.isExecutableFile(atPath: $0.path) }
    }
    func config(_ drive: Drive) -> URL { base.child("Accounts/\(drive.id).conf") }
    func connected(_ drive: Drive) -> Bool { helper != nil && fm.fileExists(atPath: config(drive).path) }
    func run(_ d: Drive, _ args: [String], timeout: Double = 21600, error: String = "Google Drive didn't respond. Check your connection, quota and sign-in.") throws -> Data {
        guard let helper else { throw Problem("Install rclone for Google Drive. See the Drives tab.") }
        let conf = config(d)
        try directory(conf.deletingLastPathComponent())
        return try Command.run(helper, ["--config",conf.path,"--ask-password=false","--retries","2","--log-level","ERROR"] + args, timeout:timeout, message:error)
    }
    var client: URL { base.child("Accounts/GoogleClient.json") }
    struct ClientFile: Decodable {
        struct Installed: Decodable { let client_id: String; let client_secret: String }
        let installed: Installed
        static func read(_ data: Data) throws -> Installed {
            guard let value = try? JSONDecoder().decode(ClientFile.self,from:data).installed,
                  value.client_id.hasSuffix(".apps.googleusercontent.com"),
                  !value.client_secret.isEmpty,
                  [value.client_id,value.client_secret].allSatisfy({ $0.range(of:"^[A-Za-z0-9_.-]+$",options:.regularExpression) != nil })
            else { throw Problem("Choose a Google OAuth client JSON for a Desktop app.") }
            return value
        }
    }
    func importClient(_ url: URL) throws {
        let data = try Data(contentsOf:url)
        _ = try ClientFile.read(data)
        try directory(client.deletingLastPathComponent())
        try data.write(to:client,options:.atomic)
        try fm.setAttributes([.posixPermissions:0o600],ofItemAtPath:client.path)
    }
    // Sign in to a temporary configuration first. An incorrect account cannot replace an existing connection.
    func signIn(_ d: Drive, existing:[Drive]) async throws -> (Drive,Capacity) {
        guard let helper else { throw Problem("Install rclone for Google Drive.") }
        let tmp = Drive.google("Pending")
        let conf = config(tmp)
        try directory(conf.deletingLastPathComponent())
        defer { try? fm.removeItem(at:conf) }
        var initial = "[shelf]\ntype = drive\nscope = drive.file\nconfig_auth_no_browser = true\nauth_url = \(BraveLogin.authEndpoint)\n"
        guard fm.fileExists(atPath:client.path) else {
            throw Problem("Use Google Drive for desktop, or import your own Google OAuth client. Shared sign-in is disabled.")
        }
        let keys = try ClientFile.read(Data(contentsOf:client))
        initial += "client_id = \(keys.client_id)\nclient_secret = \(keys.client_secret)\n"
        guard fm.createFile(atPath:conf.path,contents:Data(initial.utf8),attributes:[.posixPermissions:0o600]) else {
            throw Problem("Couldn't create the private sign-in file.")
        }
        try await BraveLogin.authorize(helper:helper,config:conf)
        try Task.checkCancellation()
        let storage = try quota(tmp)
        let identity = try await account(tmp)
        try Task.checkCancellation()
        var connected = d
        if connected.label.isEmpty { connected.label = identity.emailAddress }
        connected.email = identity.emailAddress
        connected.accountID = identity.permissionId
        guard d.email == nil || d.isSameAccount(as:connected) else { throw Problem("Wrong Google account. Reconnect using " + d.display + ".") }
        if let duplicate = existing.first(where:{ $0.id != d.id && $0.isSameAccount(as:connected) }) {
            throw Problem("This account is already listed as " + duplicate.display + ". Use its menu to reconnect.")
        }
        try fm.setAttributes([.posixPermissions:0o600], ofItemAtPath:conf.path)
        guard rename(conf.path,config(d).path) == 0 else { throw Problem("Couldn't save the new connection.") }
        return (connected,storage)
    }
    struct Identity:Decodable { let emailAddress:String; let permissionId:String }
    private func account(_ d:Drive) async throws -> Identity {
        struct Token:Decodable { let access_token:String }
        struct About:Decodable { let user:Identity }
        let failure = Problem("Could not verify the signed-in Google account. Please reconnect.")
        let conf = try String(contentsOf:config(d),encoding:.utf8)
        guard let line = conf.split(separator:"\n").first(where:{ $0.hasPrefix("token = ") }),
              let token = try? JSONDecoder().decode(Token.self,from:Data(line.dropFirst(8).utf8)) else { throw failure }
        var request = URLRequest(url:URL(string:"https://www.googleapis.com/drive/v3/about?fields=user(emailAddress,permissionId)")!,timeoutInterval:30)
        request.setValue("Bearer " + token.access_token,forHTTPHeaderField:"Authorization")
        let session = URLSession(configuration:.ephemeral)
        defer { session.invalidateAndCancel() }
        let (data,response) = try await session.data(for:request)
        guard (response as? HTTPURLResponse)?.statusCode == 200,
              let identity = try? JSONDecoder().decode(About.self,from:data).user,
              !identity.emailAddress.isEmpty && !identity.permissionId.isEmpty else { throw failure }
        return identity
    }
    func quota(_ d: Drive) throws -> Capacity {
        try JSONDecoder().decode(Capacity.self,from:run(d,["about","shelf:","--json"],timeout:60))
    }
    func upload(_ d: Drive, _ source: URL, _ path: String) throws {
        _ = try run(d, ["copyto",source.path,"shelf:" + path,"--immutable","--transfers","1","--buffer-size","4M"])
    }
    func verify(_ d: Drive, _ path: String, _ expected: Digest) throws -> String? {
        struct Remote: Decodable { let Hashes: [String:String]?; let Size: Int64; let ID: String? }
        let data = try run(d,["lsjson","--stat","--hash","--hash-type","SHA-256","shelf:" + path],timeout:90)
        let item = try JSONDecoder().decode(Remote.self,from:data)
        guard item.Size == expected.length, item.Hashes?["sha256"]?.lowercased() == expected.sha256 else {
            throw Problem("Google Drive hasn't confirmed the expected SHA-256 and size. Original kept.")
        }
        return item.ID
    }
    func download(_ d: Drive, _ path: String, _ destination: URL) throws {
        _ = try run(d, ["copyto","shelf:" + path,destination.path,"--immutable","--transfers","1","--buffer-size","4M"])
    }
}

struct Backup: Identifiable, Codable, Hashable {
    enum State: String, Codable {
        case uploading = "Awaiting verification", copied = "Backed up", offloaded = "Cloud only", restored = "Restored"
    }
    var id: UUID
    let source: String
    let drive: Drive
    let date: Date
    let name: String
    let archive: Bool
    let content: Digest
    let payload: Digest
    let modified: Date
    let mode: UInt16
    var fingerprint: String
    var state = State.uploading
    var wantsRelease: Bool
    var remoteID: String?
    var verifiedAt: Date?
    var web: URL? {
        if drive.isApple { return URL(string:"https://www.icloud.com/iclouddrive/") }
        guard let id = remoteID, id.range(of:"^[A-Za-z0-9_-]+$",options:.regularExpression) != nil else { return nil }
        var components = URLComponents()
        components.scheme = "https"
        components.host = "drive.google.com"
        components.path = "/file/d/\(id)/view"
        if let email = drive.email {
            components.queryItems = [URLQueryItem(name:"authuser",value:email)]
            components.percentEncodedQuery = components.percentEncodedQuery?.replacingOccurrences(of:"+",with:"%2B")
        }
        return components.url
    }
    func matches(_ term:String, driveID:String) -> Bool {
        guard driveID.isEmpty || driveID == drive.id else { return false }
        return term.isEmpty || [source,drive.display,remote,state.rawValue,drive.isApple ? "iCloud" : "Google Drive"].contains { $0.localizedCaseInsensitiveContains(term) }
    }
    var original: URL { home.child(source) }
    var remote: String { "CloudShelf/\(id.uuidString)/\(name)" }
    var hold: URL { original.deletingLastPathComponent().child(".CloudShelf-\(id.uuidString)-hold") }
}

struct Vault {
    let base: URL
    init(_ base: URL = support) { self.base = base }
    var google: Google { Google(base:base) }
    var records: URL { base.child("Library") }
    func file(_ b: Backup) -> URL { records.child(b.id.uuidString + ".json") }
    func save(_ b: Backup) throws {
        try directory(records)
        try JSONEncoder().encode(b).write(to:file(b),options:.atomic)
    }
    func list() -> [Backup] {
        ((try? fm.contentsOfDirectory(at:records,includingPropertiesForKeys:nil)) ?? [])
            .filter { $0.pathExtension == "json" }
            .compactMap { try? JSONDecoder().decode(Backup.self, from:Data(contentsOf:$0)) }
            .sorted { $0.date > $1.date }
    }
    private func validate(_ b: Backup) throws {
        guard b.original.lastPathComponent == b.name || b.archive && b.name == "Folder.tar",
              b.source == String(b.original.path.dropFirst(home.path.count+1)),
              b.drive.isDesktop ? DriveDesktop.valid(b.drive) : (b.drive.isApple || b.drive.id.range(of:"^g[A-F0-9]{32}$",options:.regularExpression) != nil) else {
            throw Problem("Invalid backup metadata.")
        }
        try Policy.checkPath(b.original)
    }
    func pack(_ source: URL, _ out: URL) throws {
        guard Disk.read(base).free > 512 * MiB else { throw Problem("Free more space before archiving a folder.") }
        _ = try Command.run(URL(fileURLWithPath:"/usr/bin/tar"),["-cf",out.path,"-C",source.deletingLastPathComponent().path,"--",source.lastPathComponent],message:"Can't create a complete archive. Check free space and file permissions.")
    }
    func unpack(_ archive: URL, _ dir: URL) throws {
        _ = try Command.run(URL(fileURLWithPath:"/usr/bin/tar"),["-xf",archive.path,"-C",dir.path],message:"Unable to extract the archive. Check free space.")
    }
    func providerFile(_ b:Backup) throws -> URL {
        if b.drive.isDesktop { return try DriveDesktop.target(b) }
        guard b.drive.isApple else { throw Problem("Expected a Finder storage provider.") }
        guard Drive.appleReady else { throw Problem("Enable iCloud Drive in System Settings and allow CloudShelf access.") }
        let url = cloudRoot.child(b.remote)
        guard url.resolvingSymlinksInPath().path == url.path else { throw Problem("Unexpected link in iCloud destination.") }
        return url
    }
    private func uploaded(_ url: URL) throws -> Bool {
        let v = try url.resourceValues(forKeys:[.isUbiquitousItemKey,.ubiquitousItemIsUploadedKey,.ubiquitousItemIsUploadingKey,.ubiquitousItemUploadingErrorKey,.ubiquitousItemHasUnresolvedConflictsKey])
        if let e = v.ubiquitousItemUploadingError { throw e }
        return v.isUbiquitousItem == true && v.ubiquitousItemIsUploaded == true && v.ubiquitousItemIsUploading != true && v.ubiquitousItemHasUnresolvedConflicts != true
    }
    func materialize(_ url: URL) throws {
        let v = try url.resourceValues(forKeys:[.ubiquitousItemDownloadingStatusKey])
        if v.ubiquitousItemDownloadingStatus == .current { return }
        try fm.startDownloadingUbiquitousItem(at:url)
        for _ in 0..<1800 {
            let value = try URL(fileURLWithPath:url.path).resourceValues(forKeys:[.ubiquitousItemDownloadingStatusKey,.ubiquitousItemDownloadingErrorKey])
            if let error = value.ubiquitousItemDownloadingError { throw error }
            if value.ubiquitousItemDownloadingStatus == .current { return }
            Thread.sleep(forTimeInterval:1)
        }
        throw Problem("Cloud download is still pending. Try Restore again later.")
    }
    // On every destructive transition re-check the remote, even for a previously verified backup.
    func verify(_ b: Backup) throws -> String? {
        try validate(b)
        if b.drive.isDesktop {
            let u = try providerFile(b)
            guard let id = try DriveDesktop.serverID(u,previous:b.remoteID) else {
                throw Problem("Upload unconfirmed by Google Drive. Original kept. Check sync and retry in Backups.")
            }
            try materialize(u)
            guard try Digest.file(u) == b.payload,
                  try DriveDesktop.serverID(providerFile(b),previous:id) == id else {
                throw Problem("Google Drive did not confirm the exact file. Original kept.")
            }
            return id
        } else if b.drive.isApple {
            let u = try providerFile(b)
            guard try uploaded(u) else { throw Problem("Waiting for iCloud to finish. Check again in Backups. Your original is still in place.") }
            try materialize(u)
            guard try Digest.file(u) == b.payload, try uploaded(URL(fileURLWithPath:u.path)) else {
                throw Problem("iCloud contents changed. Original kept.")
            }
            return nil
        } else {
            let id = try google.verify(b.drive,b.remote,b.payload)
            if let previous = b.remoteID, previous != id { throw Problem("The remote file was replaced. Original kept.") }
            if b.drive.accountID != nil && id == nil { throw Problem("Missing Google Drive file ID. Original kept.") }
            return id
        }
    }
    func evict(_ b: Backup) throws {
        guard b.drive.usesProvider else { return }
        let u = try providerFile(b)
        if b.drive.isDesktop {
            guard let id = b.remoteID, try DriveDesktop.serverID(u,previous:id) == id else {
                throw Problem("Google Drive upload still pending.")
            }
        } else if try !uploaded(u) { throw Problem("iCloud upload still pending.") }
        if try !info(u).placeholder {
            do { try fm.evictUbiquitousItem(at:u) }
            catch { throw Problem("Backup saved. macOS kept the cached download. Retry Remove Download in Backups or Finder.") }
        }
    }
    func put(_ item: Item, on drive: Drive, release: Bool, cancelled: () -> Bool = { false }, progress: (String) -> Void = { _ in }) throws -> Backup {
        try Policy.current(item)
        guard !item.isJunk else { throw Problem("Caches can be cleaned from Cleanup.") }
        if drive.isDesktop {
            progress("Checking Google Drive connection")
            try DriveDesktop.checkAccess(for:drive)
            if cancelled() { throw Problem("Stopped before upload. Original retained.") }
        }
        let id = UUID()
        try directory(base)
        let temp = base.child("Staging/" + id.uuidString)
        try directory(temp)
        defer { try? fm.removeItem(at:temp) }
        let archive = item.isFolder || Digest.hasFork(item.url)
        progress("Checking contents")
        let original = try archive ? Digest.tree(item.url) : Digest.file(item.url)
        let data: URL
        if archive {
            progress("Packing folder")
            guard Disk.read(base).free > 2 * original.length + 512 * MiB else {
                throw Problem("Need \(bytes(2 * original.length + 512 * MiB)) free to package this item. Try individual large files.")
            }
            data = temp.child("Folder.tar")
            try pack(item.url,data)
            // Verify extraction before the archive can ever authorize local removal.
            let test = temp.child("check")
            try directory(test)
            try unpack(data,test)
            guard try Digest.tree(test.child(item.name)) == original else { throw Problem("Archive didn't round-trip. Original kept.") }
            try fm.removeItem(at:test)
        } else { data = item.url }
        try Policy.current(item)
        let payload = try archive ? Digest.file(data) : original
        let source = String(item.url.path.dropFirst(home.path.count + 1))
        let b = Backup(id:id,source:source,drive:drive,date:Date(),name:archive ? "Folder.tar" : item.name,archive:archive,content:original,payload:payload,modified:item.modified,mode:try info(item.url).st_mode & 0o777,fingerprint:item.fingerprint,wantsRelease:release)
        try validate(b)
        let receipt = temp.child("CloudShelf-\(id.uuidString).json")
        try JSONEncoder().encode(b).write(to:receipt)
        progress("Sending to \(drive.label)")
        if drive.usesProvider {
            let target = try providerFile(b)
            try directory(target.deletingLastPathComponent())
            _ = try providerFile(b)
            try fm.copyItem(at:data,to:target)
            try save(b)
            try fm.copyItem(at:receipt,to:target.deletingLastPathComponent().child(receipt.lastPathComponent))
            progress(drive.isDesktop ? "Waiting for Google Drive to sync" : "Waiting for iCloud upload")
            for _ in 0..<3600 {
                if cancelled() { throw Problem("Stopped. Check pending upload in Backups. Original retained.") }
                if drive.isDesktop {
                    guard DriveDesktop.running else { throw Problem("Google Drive closed. Original kept. Retry in Backups.") }
                    if try DriveDesktop.serverID(target,previous:nil) != nil { break }
                } else if try uploaded(URL(fileURLWithPath:target.path)) { break }
                Thread.sleep(forTimeInterval:1)
            }
        } else {
            try google.upload(drive,data,b.remote)
            try save(b)
            try google.upload(drive,receipt,"CloudShelf/\(id.uuidString)/" + receipt.lastPathComponent)
        }
        progress("Verifying backup")
        return try finish(b, release:release,cancelled:cancelled)
    }

    func finish(_ input: Backup, release: Bool, cancelled: () -> Bool = { false }) throws -> Backup {
        var b = input
        b.remoteID = try verify(b)
        if b.verifiedAt == nil { b.verifiedAt = Date() }
        b.state = .copied
        b.wantsRelease = false
        try save(b)
        if release {
            guard !cancelled() else { throw Problem("Stopped before removal. Original retained.") }
            let s = try info(b.original)
            guard s.identity == b.fingerprint, !s.placeholder else { throw Problem("Source changed since backup. Kept the local version.") }
            // An exclusive rename isolates the reviewed item. If checking fails, put it back.
            try exclusiveMove(b.original,b.hold)
            do {
                let changed = try info(b.hold).identity != b.fingerprint
                guard !changed, try (b.archive ? Digest.tree(b.hold) : Digest.file(b.hold)) == b.content else {
                    throw Problem("The source changed. Local copy retained.")
                }
                guard !cancelled(), try info(b.hold).identity == b.fingerprint else { throw Problem("Source changed during removal.") }
                try fm.removeItem(at:b.hold)
            } catch {
                if fm.fileExists(atPath:b.hold.path) {
                    do { try exclusiveMove(b.hold,b.original) }
                    catch { throw Problem("Local item retained at \(b.hold.short). Use Reveal in Backups.") }
                }
                throw error
            }
            b.state = .offloaded
            try save(b)
        }
        if b.drive.usesProvider { try evict(b) }
        return b
    }

    func restore(_ input: Backup, progress: (String) -> Void = { _ in }) throws -> Backup {
        var b = input
        try validate(b)
        if b.state == .uploading { b.remoteID = try verify(b); b.verifiedAt = Date() }
        let target = b.original
        guard (try? info(target)) == nil else { throw Problem("An item already exists at \(target.short). Move it aside first. Nothing overwritten.") }
        let parent = target.deletingLastPathComponent()
        try directory(parent)
        try validate(b)
        let temp = parent.child(".CloudShelf-" + UUID().uuidString)
        try directory(temp)
        defer { try? fm.removeItem(at:temp) }
        progress("Downloading")
        guard Disk.read(parent).free > b.payload.length + (b.archive ? b.content.length : 0) + 128 * MiB else {
            throw Problem("Not enough local space to safely restore this item.")
        }
        let data = temp.child("payload")
        if b.drive.usesProvider {
            let u = try providerFile(b)
            if b.drive.isDesktop {
                guard let id = b.remoteID, try DriveDesktop.serverID(u,previous:id) == id else {
                    throw Problem("Unable to confirm the original Drive file. Check the desktop app and retry.")
                }
            }
            try materialize(u)
            try fm.copyItem(at:u,to:data)
        } else { try google.download(b.drive,b.remote,data) }
        progress("Checking downloaded file")
        guard try Digest.file(data) == b.payload else { throw Problem("Downloaded checksum mismatch. Restore stopped.") }
        let result: URL
        if b.archive {
            let extract = temp.child("contents")
            try directory(extract)
            try unpack(data,extract)
            result = extract.child(target.lastPathComponent)
            guard try Digest.tree(result) == b.content else { throw Problem("Folder contents didn't match the original.") }
        } else {
            result = data
            try fm.setAttributes([.posixPermissions:b.mode,.modificationDate:b.modified],ofItemAtPath:data.path)
        }
        try validate(b)
        try exclusiveMove(result,target)
        b.fingerprint = try info(target).identity
        b.state = .restored
        b.wantsRelease = false
        try save(b)
        if b.drive.usesProvider { try? evict(b) }
        return b
    }
}

struct Assignment {
    let item: Item
    let drive: Drive
}
enum Routing {
    static func plan(_ items: [Item], drives: [Drive], quota: [String:Capacity], offset: Int = 0) throws -> [Assignment] {
        guard !drives.isEmpty else { throw Problem("Connect a drive and enable it in Drives first.") }
        let start = offset % drives.count
        let order = Array(drives[start...]) + Array(drives[..<start])
        var load: [String:Int64] = [:]
        return try Policy.unique(items).sorted { $0.size > $1.size }.map { item in
            let choices = order.filter { d in
                guard let free = quota[d.id]?.free else { return true }
                return free - load[d.id,default:0] >= item.size
            }
            guard let best = choices.min(by: { load[$0.id,default:0] < load[$1.id,default:0] }) else {
                throw Problem("No selected drive has enough reported space for \(item.name). Refresh Drives or choose another account.")
            }
            load[best.id,default:0] += max(1,item.size)
            return Assignment(item:item,drive:best)
        }
    }
}
