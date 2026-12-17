import SwiftUI
import AppKit

// Render the production views in memory, without starting the monitor or scanner.
@main struct LayoutSmokeTest {
    @MainActor static func main() throws {
        let app = NSApplication.shared
        app.appearance = NSAppearance(named: .aqua)
        let model = Model()
        let stamp = Date(timeIntervalSince1970: 1788780300)
        let gb: Int64 = 1_000_000_000
        model.stats = Disk(total: 245 * gb, free: 38 * gb)
        model.memory = Memory(total: 8 * GiB, used: 5620 * MiB, pressure: "Normal")
        model.scanned = stamp
        model.apple = true
        func sample(_ path: String, _ size: Int64, folder: Bool = false) -> Item {
            var entry = stat()
            entry.st_mode = folder ? S_IFDIR : S_IFREG
            entry.st_mtimespec.tv_sec = Int(stamp.timeIntervalSince1970)
            var item = Item(home.child(path),entry)
            item.size = size
            return item
        }
        model.scan.locations = [
            sample("Movies", 48 * gb, folder:true), sample("Downloads", 34 * gb, folder:true),
            sample("Pictures", 21 * gb, folder:true), sample("Library/Caches", 7300_000_000, folder:true),
            sample("Music", 4800_000_000, folder:true), sample("Library/Logs", 260_000_000, folder:true)
        ]
        model.scan.large = [
            sample("Movies/Coastal walk.mov", 9400_000_000), sample("Downloads/Field recordings.zip", 6500_000_000),
            sample("Pictures/Contact sheets.tif", 2300_000_000), sample("Downloads/Design tools.dmg", 1850_000_000),
            sample("Movies/Studio tour.mp4", 1250_000_000), sample("Music/Piano session.wav", 760_000_000),
            sample("Downloads/Reference photos.zip", 530_000_000)
        ]
        model.selection = Set(model.scan.large.prefix(2).map(\.id))
        var work = DriveDesktop.drive(email:"studio@example.org",rootID:"exampleStudio01")
        var personal = DriveDesktop.drive(email:"home@example.org",rootID:"exampleHome001")
        work.enabled = true
        personal.enabled = true
        model.desktopConnections = [work,personal].map { DriveDesktop.Connection(drive:$0,warning:nil) }
        let records: [(String,Drive,Int64,Backup.State)] = [
            ("Movies/Coastal walk.mov",personal,9400_000_000,.offloaded),
            ("Downloads/Field recordings.zip",work,6500_000_000,.offloaded),
            ("Pictures/Contact sheets.tif",.apple,2300_000_000,.copied),
            ("Music/Piano session.wav",personal,760_000_000,.restored),
            ("Downloads/Type specimens.pdf",work,216_000_000,.copied)
        ]
        for (index,row) in records.enumerated() {
            let (path,drive,size,state) = row
            let hash = Digest(sha256:String(repeating:"a",count:64),length:size)
            let date = stamp.addingTimeInterval(-Double(index)*90_000)
            var backup = Backup(id:UUID(),source:path,drive:drive,date:date,name:home.child(path).lastPathComponent,
                archive:false,content:hash,payload:hash,modified:date,mode:0o600,fingerprint:"sample",wantsRelease:false)
            backup.remoteID = drive.isApple ? nil : "exampleFileID\(index)"
            backup.state = state
            model.library.append(backup)
        }
        model.checked = [model.library[0].id]
        try render(model,.overview,"overview")
        try render(model,.files,"files")
        try render(model,.backups,"history")
    }

    @MainActor static func render(_ model:Model,_ page:Page,_ name:String) throws {
        model.page = page
        let size = NSSize(width:1020,height:page == .overview ? 660 : 626)
        let preview = Shell().environmentObject(model).frame(width:size.width,height:size.height)
            .background(Color(nsColor:.windowBackgroundColor)).environment(\.colorScheme,.light)
        let hosting = NSHostingView(rootView:preview)
        hosting.frame = NSRect(origin:.zero,size:size)
        let window = NSWindow(contentRect:hosting.frame,styleMask:.borderless,backing:.buffered,defer:false)
        window.contentView = hosting
        hosting.layoutSubtreeIfNeeded()
        RunLoop.current.run(until:Date().addingTimeInterval(0.25))
        guard let image = hosting.bitmapImageRepForCachingDisplay(in:hosting.bounds) else { throw Problem("Preview failed") }
        hosting.cacheDisplay(in:hosting.bounds,to:image)
        guard let png = image.representation(using:.png,properties:[:]) else { throw Problem("PNG encoding failed") }
        try png.write(to:URL(fileURLWithPath:".build/\(name)-layout.png"))
        print("Rendered \(page.rawValue) with sample data.")
    }
}
