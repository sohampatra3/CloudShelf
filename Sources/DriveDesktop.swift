import AppKit
import CryptoKit
import Foundation
import Darwin

/// A Drive for desktop account is pinned to both its email and the provider's
/// My Drive ID. A similarly named local folder is never a backup destination.
struct DriveDesktop {
    static let bundleID = "com.google.drivefs"
    static let cloudStorage = home.child("Library/CloudStorage")
    static let prefix = "GoogleDrive-"
    static var app: URL? { NSWorkspace.shared.urlForApplication(withBundleIdentifier:bundleID) }
    static var running: Bool {
        NSRunningApplication.runningApplications(withBundleIdentifier:bundleID).contains { !$0.isTerminated }
    }
    struct Connection {
        let drive: Drive
        let warning: String?
    }

    static func accountEmail(_ folder: String) -> String? {
        guard folder.hasPrefix(prefix) else { return nil }
        let email = String(folder.dropFirst(prefix.count))
        guard email.range(of:#"^[^/\s@]+@[^/\s@]+\.[^/\s@]+$"#,options:.regularExpression) != nil else { return nil }
        return email
    }

    /// An optional Google-specific attribute supplies the private browser link.
    /// Never infer upload completion from this attribute or a local file alone.
    static func itemID(_ url: URL) -> String? {
        var bytes = [UInt8](repeating:0,count:256)
        let n = getxattr(url.path,"com.google.drivefs.item-id#S",&bytes,bytes.count,0,XATTR_NOFOLLOW)
        guard n > 0, n <= bytes.count,
              let id = String(bytes:bytes.prefix(n),encoding:.utf8),
              validID(id) else { return nil }
        return id
    }
    static func validID(_ id:String) -> Bool {
        id.range(of:#"^[a-zA-Z0-9_-]{10,200}$"#,options:.regularExpression) != nil
    }
    static func drive(email:String, rootID:String) -> Drive {
        let hash = SHA256.hash(data:Data((email.lowercased()+"\n"+rootID).utf8)).hex
        return Drive(id:"d"+hash,label:"Desktop",enabled:false,email:email,desktopRootID:rootID)
    }
    static func valid(_ d:Drive) -> Bool {
        guard let email = d.email, let id = d.desktopRootID, validID(id),
              accountEmail(prefix+email) == email else { return false }
        return d.id == drive(email:email,rootID:id).id
    }
    static func discover() -> [Connection] {
        let dirs = (try? fm.contentsOfDirectory(at:cloudStorage,includingPropertiesForKeys:nil,options:[.skipsHiddenFiles])) ?? []
        return dirs.compactMap { dir -> Connection? in
            guard let email = accountEmail(dir.lastPathComponent) else { return nil }
            let root = dir.child("My Drive")
            guard (try? info(dir).folder) == true, (try? info(root).folder) == true,
                  root.resolvingSymlinksInPath().path == root.path,
                  Policy.cloud(root), let id = itemID(root) else { return nil }
            let d = drive(email:email,rootID:id)
            do {
                _ = try self.root(for:d)
                return Connection(drive:d,warning:nil)
            } catch { return Connection(drive:d,warning:error.localizedDescription) }
        }.sorted { ($0.drive.email ?? "") < ($1.drive.email ?? "") }
    }

    static func root(for d:Drive) throws -> URL {
        guard valid(d), let email = d.email else { throw Problem("Invalid Google Drive folder identity.") }
        guard running else { throw Problem("Open Google Drive for desktop and sign in.") }
        let root = cloudStorage.child(prefix+email).child("My Drive")
        guard root.resolvingSymlinksInPath().path == root.path, (try? info(root).folder) == true,
              Policy.cloud(root), itemID(root) == d.desktopRootID else {
            throw Problem("The streamed My Drive folder changed or is offline. Check this account in Google Drive.")
        }
        let values = try root.resourceValues(forKeys:[.ubiquitousItemUploadingErrorKey,.ubiquitousItemDownloadingErrorKey])
        guard values.ubiquitousItemUploadingError == nil, values.ubiquitousItemDownloadingError == nil,
              fm.isWritableFile(atPath:root.path) else {
            throw Problem("Drive reported a sync problem. Check this account in Google Drive.")
        }
        return root
    }

    // A disconnected File Provider can leave a writable, dataless My Drive
    // entry behind. Probe only on explicit use, never during background discovery.
    static func checkAccess(to root:URL) throws {
        let unavailable = Problem("Can't open My Drive. Reload this account in Google Drive, wait for sync to start, then retry.")
        guard let stream = opendir(root.path) else { throw unavailable }
        defer { closedir(stream) }
        errno = 0
        if readdir(stream) == nil && errno != 0 { throw unavailable }
        var entry = stat()
        if fstatat(dirfd(stream),"CloudShelf",&entry,AT_SYMLINK_NOFOLLOW) == 0 {
            guard entry.folder else { throw Problem("The CloudShelf location in My Drive must be a folder, not a file or link.") }
        } else if errno != ENOENT { throw unavailable }
    }

    static func checkAccess(for d:Drive) throws {
        let url = try root(for:d)
        try checkAccess(to:url)
        _ = try root(for:d)
    }

    static func target(_ b:Backup) throws -> URL {
        let base = try root(for:b.drive)
        let url = base.child(b.remote)
        guard url.under(base), url.path == url.standardizedFileURL.path,
              url.path == url.resolvingSymlinksInPath().path else { throw Problem("Unsafe path in Google Drive.") }
        return url
    }

    static func confirmedID(provider:Bool?, uploaded:Bool?, uploading:Bool?, conflicts:Bool?,
                            id:String?,previous:String?) throws -> String? {
        if conflicts == true { throw Problem("Google Drive reports a conflict. Original kept.") }
        guard provider == true, uploaded == true, uploading == false, conflicts == false,
              let id, validID(id) else { return nil }
        if let previous, previous != id { throw Problem("Drive file identity changed. Original kept.") }
        return id
    }

    static func serverID(_ url:URL, previous:String?) throws -> String? {
        let fresh = URL(fileURLWithPath:url.path)
        let values = try fresh.resourceValues(forKeys:[.isUbiquitousItemKey,.ubiquitousItemIsUploadedKey,.ubiquitousItemIsUploadingKey,.ubiquitousItemUploadingErrorKey,.ubiquitousItemDownloadingErrorKey,.ubiquitousItemHasUnresolvedConflictsKey])
        if let error = values.ubiquitousItemUploadingError ?? values.ubiquitousItemDownloadingError { throw error }
        return try confirmedID(provider:values.isUbiquitousItem,uploaded:values.ubiquitousItemIsUploaded,
                               uploading:values.ubiquitousItemIsUploading,conflicts:values.ubiquitousItemHasUnresolvedConflicts,
                               id:itemID(fresh),previous:previous)
    }
}
