import Foundation

func check(_ success: Bool, _ name: String) throws {
    guard success else { throw Problem("FAILED • " + name) }
    print("PASS  " + name)
}
func reject(_ name:String, _ action: () throws -> Void) throws {
    do { try action() } catch { print("PASS  " + name + " • " + error.localizedDescription); return }
    throw Problem("FAILED • " + name)
}
@main struct Integration {
    static func main() throws {
        let root = home.child("CloudShelf-Tests-" + UUID().uuidString)
        let local = root.child("Local")
        let remote = root.child("Remote")
        try directory(local)
        defer { try? fm.removeItem(at:root) }
        try directory(remote)
        let v = Vault(root.child("AppSupport"))
        let d = Drive.google("Testing")
        let conf = v.google.config(d)
        try directory(conf.deletingLastPathComponent())
        try directory(v.base.child("Tools"))
        if let rclone = Google(base:support).helper {
            try fm.createSymbolicLink(at:v.base.child("Tools/rclone"), withDestinationURL:rclone)
        }
        try "[shelf]\ntype = alias\nremote = \(remote.path)\n".write(to:conf,atomically:true,encoding:.utf8)
        let raw = local.child("🌊  data #1 + %.dmg")
        let text = Data(repeating: 0x42, count: 77123)
        try text.write(to:raw)
        let folder = local.child("Folder with spaces")
        try directory(folder.child("Empty"))
        try Data("hidden".utf8).write(to:folder.child(".hidden"))
        try text.write(to:folder.child("Ångström.txt"))
        let symlink = local.child("test-link")
        try fm.createSymbolicLink(at:symlink, withDestinationURL:raw)
        let scan = Scanner().run([local])
        try check(scan.failures.isEmpty && scan.children.count == 2 && scan.skipped == 1 && scan.large.count == 1,"scanner excludes symlinks, sees installers")
        try reject("blocks symlink") { try Policy.checkPath(symlink) }
        try reject("blocks home") { try Policy.checkPath(home) }
        try reject("blocks Library") { try Policy.checkPath(home.child("Library/Keychains")) }
        try reject("blocks synced storage") { try Policy.checkPath(cloudRoot.child("example")) }
        let a = Item(raw,try info(raw)), f = Item(folder,try info(folder))
        let nested = folder.child("Ångström.txt")
        let child = Item(nested,try info(nested))
        let assignments = try Routing.plan([a,a,f,child],drives:[.apple,d],quota:[:])
        try check(assignments.count == 2 && Set(assignments.map(\.drive)).count == 2,"balances batch and drops nested or duplicate paths")
        try reject("stops before quota overflow") { _ = try Routing.plan([a],drives:[d],quota:[d.id:Capacity(free:1)]) }
        let b = try v.put(a,on:d,release:true)
        try check(!fm.fileExists(atPath:raw.path) && b.state == .offloaded && v.list().first == b,"verified offload with persistent receipt")
        let object = remote.child(b.remote)
        try Data("truncated".utf8).write(to:object)
        try reject("refuses corrupt restore") { _ = try v.restore(b) }
        try check(!fm.fileExists(atPath:raw.path),"failed restore leaves no partial file")
        try text.write(to:object)
        let restored = try v.restore(b)
        try check(try Data(contentsOf:raw) == text && restored.state == .restored,"restores exact path and bytes")
        try reject("will not overwrite") { _ = try v.restore(b) }
        let reused = try v.finish(restored,release:true)
        try check(reused.id == b.id && !fm.fileExists(atPath:raw.path),"releases a restored file using its existing backup")
        _ = try v.restore(reused)
        let measured = Scanner().measure(local)
        try check(measured.locations.first?.size == scan.locations.first?.size && measured.large.isEmpty,"read-only report excludes bulk cleanup targets")
        let folderBackup = try v.put(f,on:d,release:true)
        _ = try v.restore(folderBackup)
        try check(try Digest.tree(folder) == folderBackup.content,"folder round trip, hidden files and empty directories")
        let draft = try v.put(Item(raw, try info(raw)),on:d,release:false)
        try text.prefix(40).write(to:raw)
        try reject("prevents release of changed source") { _ = try v.finish(draft,release:true) }
        let again = try v.put(Item(raw,try info(raw)),on:d,release:false)
        try Data("bad".utf8).write(to:remote.child(again.remote))
        try reject("prevents release if remote is corrupt") { _ = try v.finish(again,release:true) }
        try check(try Data(contentsOf:raw) == text.prefix(40),"failed release keeps local")
        try reject("failed upload retains original") { _ = try v.put(Item(raw, try info(raw)),on:Drive.google("missing"),release:true) }
        try check(fm.fileExists(atPath:raw.path),"failed upload is non-destructive")
        try check(Disk.read().free > 0 && Memory.read().used > 0,"live disk and RAM stats")
        var one = Drive.google("Home")
        one.email = "sample+home@example.com"; one.accountID = "100"
        var two = Drive.google("Work")
        two.email = "sample-work@example.com"; two.accountID = "200"
        var duplicate = one
        duplicate.label = "Second label"
        try check(one.isSameAccount(as:duplicate) && !one.isSameAccount(as:two),"account identity distinct from custom label")
        let journal = Vault(root.child("History"))
        for drive in [one,two,.apple] {
            var example = Backup(id:UUID(),source:"Downloads/same-name.mov",drive:drive,date:Date(),name:"same-name.mov",archive:false,content:b.content,payload:b.payload,modified:Date(),mode:0o600,fingerprint:"fixture",wantsRelease:false)
            example.state = .offloaded
            example.verifiedAt = Date()
            if !drive.isApple { example.remoteID = "test_" + drive.id }
            try journal.save(example)
        }
        let history = Vault(journal.base).list()
        let homeRow = history.first { $0.drive.id == one.id }!
        try check(history.count == 3 && Set(history.map(\.id)).count == 3 && history.allSatisfy { $0.verifiedAt != nil },"reopened history keeps same-name backups on three accounts")
        try check(history.filter { $0.matches("same-name",driveID:two.id) }.count == 1 && history.filter { $0.matches("Google Drive",driveID:"") }.count == 2 && history.filter { $0.matches("sample+home@",driveID:"") }.count == 1,"history searches by account, provider and path")
        try check(homeRow.web?.host == "drive.google.com" && homeRow.web?.path == "/file/d/test_" + one.id + "/view" && URLComponents(url:homeRow.web!, resolvingAgainstBaseURL:false)?.queryItems?.first?.value == one.email,"Google link uses exact file and account")
        try check(history.first { $0.drive.isApple }?.web?.host == "www.icloud.com","iCloud web link stays private")
        var invalid = homeRow
        invalid.remoteID = "../../other"
        try check(invalid.web == nil,"invalid remote IDs never produce links")
        try reject("refuses invalid Google client config") { _ = try Google.ClientFile.read(Data("{}".utf8)) }
        let dropped = local.child("No release.dat")
        try text.write(to:dropped)
        try reject("cancel before local removal") {
            _ = try v.put(Item(dropped,try info(dropped)),on:d,release:true,cancelled:{true})
        }
        try check(try Data(contentsOf:dropped) == text,"cancelled operation retains local bytes")
        try reject("interrupted transfer must not replace a held item") { try exclusiveMove(dropped,raw) }
        let desktop = DriveDesktop.drive(email:"fixture@example.invalid",rootID:"example_Root00")
        let probe = root.child("My Drive")
        try reject("unreachable My Drive is rejected before staging") { try DriveDesktop.checkAccess(to:probe) }
        try directory(probe)
        try DriveDesktop.checkAccess(to:probe)
        try check(!fm.fileExists(atPath:probe.child("CloudShelf").path),"connection check works on an empty drive without writing to it")
        try fm.createSymbolicLink(at:probe.child("CloudShelf"),withDestinationURL:remote)
        try reject("CloudShelf folder cannot redirect to another drive") { try DriveDesktop.checkAccess(to:probe) }
        try check(!desktop.enabled && DriveDesktop.valid(desktop),"streamed folders start disabled and are bound to an account")
        var forged = desktop
        forged.email = "changed@example.invalid"
        try check(!DriveDesktop.valid(forged) && DriveDesktop.accountEmail("GoogleDrive-../../other@site.org") == nil,"rejects replaced or invalid account paths")
        let record = Backup(id:UUID(),source:"Downloads/Example.dat",drive:desktop,date:Date(),name:"Example.dat",archive:false,content:b.content,payload:b.payload,modified:Date(),mode:0o600,fingerprint:"sample",wantsRelease:false,remoteID:"example_id123")
        try journal.save(record)
        let loaded = journal.list().first { $0.id == record.id }
        try check(loaded?.drive == desktop && loaded?.web?.path == "/file/d/example_id123/view","desktop history retains account and exact web link")
        try check(try DriveDesktop.serverID(dropped,previous:nil) == nil,"ordinary local file never counts as remote")
        for status in [(true,false,true),(false,true,false),(true,true,true)] {
            try check(try DriveDesktop.confirmedID(provider:status.0,uploaded:status.1,uploading:status.2,conflicts:false,id:"example_id123",previous:nil) == nil,"requires positive sync status before release")
        }
        try check(try DriveDesktop.confirmedID(provider:true,uploaded:true,uploading:false,conflicts:false,id:nil,previous:nil) == nil,"no removal without Google Drive file identifier")
        try reject("rejects sync conflicts") {
            _ = try DriveDesktop.confirmedID(provider:true,uploaded:true,uploading:false,conflicts:true,id:"example_id123",previous:nil)
        }
        try reject("rejects replaced Drive files") {
            _ = try DriveDesktop.confirmedID(provider:true,uploaded:true,uploading:false,conflicts:false,id:"example_id123",previous:"other_file456")
        }
        try check(try DriveDesktop.confirmedID(provider:true,uploaded:true,uploading:false,conflicts:false,id:"example_id123",previous:"example_id123") == "example_id123","complete provider status yields the expected ID")
        try reject("disconnected desktop destinations fail safely") {
            _ = try v.put(Item(dropped,try info(dropped)),on:desktop,release:true)
        }
        try check(try Data(contentsOf:dropped) == text,"disconnected desktop drive preserves local content")
        print("All checks passed.")
    }
}
