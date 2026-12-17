import AppKit
import SwiftUI
import ServiceManagement

struct DrivesPage: View {
    @EnvironmentObject var m:Model
    @State private var label = ""
    @State private var advanced = false
    private var trimmed: String { label.trimmingCharacters(in:.whitespacesAndNewlines) }
    var body:some View {
        ScrollView {
            VStack(alignment:.leading,spacing:16) {
                HStack {
                    Text("Connected storage").font(.title2.bold())
                    Spacer()
                    if m.checkingDesktop { ProgressView().controlSize(.small) }
                    Button("Refresh") { m.refreshDrives() }
                }
                Text("All enabled drives share a single backup list. A batch is balanced by size, with one copy per item. Choose a specific drive in Local files to keep a batch together.").foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
                Card {
                    HStack {
                        Label("Google Drive for desktop",systemImage:"externaldrive.badge.checkmark").font(.headline)
                        Spacer()
                        Button(DriveDesktop.app == nil ? "Download Google Drive" : "Open Google Drive") { m.openDesktop() }
                            .buttonStyle(.borderedProminent)
                    }
                    Text("Sign in from the Google Drive menu bar icon and choose Stream files. Use Add account for another drive. Refresh here and enable only the accounts you want to use.")
                        .foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
                    Text("Detected folders may include older accounts. Check the account in Google Drive before enabling. Files stay local until macOS confirms the upload and CloudShelf verifies the contents.").font(.callout).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
                }
                ForEach(m.prefs.drives) { d in
                    Card {
                        HStack(spacing:14) {
                            Image(systemName:d.isApple ? "icloud.fill" : "externaldrive.fill").font(.title).foregroundStyle(d.isApple ? Color.blue : .green)
                            VStack(alignment:.leading,spacing:3) {
                                Text(d.isDesktop ? "Google Drive for desktop" : d.label).font(.headline)
                                if let email = d.email { Text(email).textSelection(.enabled) }
                                Text(status(d)).foregroundStyle(.secondary).font(.callout)
                            }
                            Spacer()
                            if m.checkingAccess.contains(d.id) {
                                ProgressView().controlSize(.small)
                            } else if m.ready(d) || (d.isDesktop && d.enabled) {
                                Toggle("Enabled",isOn:Binding(get:{d.enabled},set:{m.setEnabled($0,for:d)}))
                                    .toggleStyle(.switch).controlSize(.small)
                            }
                            if d.isApple {
                                Button(m.apple ? "Open Drive" : "iCloud Settings") {
                                    if m.apple { NSWorkspace.shared.open(cloudRoot) }
                                    else { NSWorkspace.shared.open(URL(string:"x-apple.systempreferences:com.apple.systempreferences.AppleIDSettings")!) }
                                }
                            } else if d.isDesktop {
                                Button("My Drive") { m.revealDesktop(d) }.disabled(!m.ready(d))
                            } else {
                                Menu {
                                    Button("Sign In Again…") { m.connect(d) }
                                    Button("Disconnect…") {
                                        m.review = Review(title:"Disconnect \(d.label)?",detail:"This removes local sign-in data. Sign in again with the same Google account to restore existing backups. To revoke access completely, remove rclone in your Google Account settings.",lines:[d.label],action:"Disconnect",intent:.disconnect(d),danger:true)
                                    }
                                } label: { Image(systemName:"ellipsis") }.fixedSize()
                            }
                        }
                        if let quota = m.quotas[d.id], let total = quota.total, let used = quota.used, total > 0 { Meter(fraction:Double(used)/Double(total),color:.green) }
                    }
                }
                Card {
                    DisclosureGroup("Advanced • Connect with your own Google OAuth client",isExpanded:$advanced) {
                        VStack(alignment:.leading,spacing:10) {
                            Text("Use this optional route for direct API access. The shared login can hit Google’s sign-in limit, so new API connections require your own desktop client.").foregroundStyle(.secondary)
                            if m.vault.google.helper == nil {
                                Text("Install rclone for direct API access.").font(.callout)
                            } else {
                                HStack {
                                    Link("Client setup guide",destination:URL(string:"https://rclone.org/drive/#making-your-own-client-id")!)
                                    Spacer()
                                    Button("Import Client JSON…") { m.chooseClient() }
                                }
                                if fm.fileExists(atPath:m.vault.google.client.path) {
                                    HStack {
                                        TextField("Account name (optional)",text:$label).textFieldStyle(.roundedBorder)
                                        if m.connecting { ProgressView().controlSize(.small) }
                                        Button("Sign in with Google in Brave") { m.connect(Drive.google(trimmed)); label = "" }
                                            .disabled(trimmed.count > 50 || m.prefs.drives.contains { $0.label.caseInsensitiveCompare(trimmed) == .orderedSame })
                                    }
                                }
                            }
                        }.padding(.top,8)
                    }
                }
                Text("Drive for desktop manages Google sign-in. CloudShelf keeps a local backup index. Check available cloud space in the Google Drive app.").font(.callout).foregroundStyle(.secondary)
            }.onReceive(NotificationCenter.default.publisher(for:NSApplication.didBecomeActiveNotification)) { _ in
                m.refreshDesktop()
            }.padding(22).disabled(m.isLocked)
        }
    }
    func status(_ d:Drive) -> String {
        if d.isApple { return m.apple ? "Ready  •  Managed by macOS" : "Enable iCloud Drive on this Mac" }
        if d.isDesktop {
            guard let c = m.desktopConnections.first(where: { $0.drive.id == d.id }) else {
                return "Folder unavailable • Open Drive, sign in and refresh"
            }
            if let warning = c.warning { return warning }
            if m.checkingAccess.contains(d.id) { return "Checking access to My Drive…" }
            if let error = m.accessErrors[d.id] { return error }
            return d.enabled ? "Enabled • Google manages sync" : "Streamed folder detected • Not enabled"
        }
        if !m.ready(d) { return "Disconnected  •  Sign in again to restore" }
        if let q = m.quotas[d.id], let free = q.free { return "Google Drive  •  \(bytes(free)) available" }
        return "Google Drive  •  Quota unavailable"
    }
}

struct MonitorPage: View {
    @EnvironmentObject var m: Model
    var body:some View {
        Form {
            Section("Space alerts") {
                Toggle("Notify me about low space and scan results",isOn:Binding(get:{m.prefs.notifications},set:{ value in
                    if value { m.allowAlerts() }
                    else { m.prefs.notifications = false; m.prefs.autoEnabled = false; m.pendingAuto = nil }
                }))
                Picker("Warn below",selection:$m.prefs.warningGB) {
                    ForEach([5,10,15,20,25,30,50],id:\.self) { Text("\($0) GiB free").tag($0) }
                }
                Picker("Scan at launch and repeat",selection:$m.prefs.interval) {
                    Text("At launch only").tag(0)
                    ForEach([1,3,6,12,24],id:\.self) { Text($0 == 1 ? "Hourly" : "Every \($0) hours").tag($0) }
                }
                LabeledContent("Large file threshold") { SizePicker().frame(width:130) }
                Toggle("Open CloudShelf at login",isOn:Binding(get:{ m.login },set:{ m.loginItem($0) }))
                Text("Monitoring continues from the menu bar while CloudShelf is open. Quit to stop scans and alerts.").font(.callout).foregroundStyle(.secondary)
            }
            Section("Folders to scan") {
                ForEach(m.prefs.folders,id:\.self) { folder in
                    HStack {
                        Image(systemName:"folder.fill").foregroundStyle(.blue)
                        Text((folder as NSString).abbreviatingWithTildeInPath).lineLimit(1).truncationMode(.middle)
                        Spacer()
                        Button {
                            m.prefs.folders.removeAll { $0 == folder }
                            if let a = m.prefs.autoFolder,URL(fileURLWithPath:a).under(URL(fileURLWithPath:folder)) {
                                m.prefs.autoEnabled = false; m.prefs.autoFolder = nil; m.pendingAuto = nil
                            }
                            m.rescan()
                        } label:{ Image(systemName:"minus.circle") }.buttonStyle(.borderless).help("Stop scanning this folder")
                    }
                }
                Button("Add Local Folder…") { m.chooseFolder() }
                Text("User caches and logs are included separately. iCloud Drive and synced locations are excluded from local cleanup.").font(.callout).foregroundStyle(.secondary)
            }
            Section("Automatic backups") {
                Text("Copy large files from one local folder after a one-minute warning. Review them in Backups before freeing local space. Requires notifications.").font(.callout).foregroundStyle(.secondary)
                HStack {
                    Text(m.prefs.autoFolder.map { ($0 as NSString).abbreviatingWithTildeInPath } ?? "No folder chosen").lineLimit(1).truncationMode(.middle)
                    Spacer()
                    Button("Choose Folder…") { m.chooseFolder(auto:true) }
                }.disabled(m.prefs.autoEnabled)
                Picker("Destination",selection:$m.prefs.autoTarget) {
                    Text("Choose a drive").tag(String?.none)
                    ForEach(m.pool) { d in Text(d.display).tag(Optional(d.id)) }
                }.disabled(m.prefs.autoEnabled)
                Picker("Last modified",selection:$m.prefs.autoDays) {
                    ForEach([1,7,14,30,60,90],id:\.self) { Text("\($0)+ days ago").tag($0) }
                }.disabled(m.prefs.autoEnabled)
                Toggle("Automatically back up eligible files",isOn:Binding(get:{ m.prefs.autoEnabled },set:{ value in
                    if value { m.confirmAuto() } else { m.prefs.autoEnabled = false; m.pendingAuto = nil }
                })).disabled(!m.prefs.notifications || m.isLocked)
            }
        }.formStyle(.grouped)
    }
}
