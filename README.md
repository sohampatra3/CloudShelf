<p align="center">
  <img src="Resources/CloudShelf.png" width="96" height="96" alt="Yellow CloudShelf app icon">
</p>

<h1 align="center">CloudShelf</h1>

<p align="center">
  Find large files, back them up to iCloud or Google Drive, and restore them to their original folders.
</p>
<p align="center">
  <strong>macOS 14+</strong> · Apple silicon · SwiftUI · Local backup history
</p>

![Overview showing 38 GB free on a 245 GB disk, separate cache and RAM readings, and scanned folders by size](Resources/OverviewPreview.png)

*All three previews use the app’s SwiftUI views with fictional files, accounts and storage figures.*

[Install](#install) · [Connect drives](#connect-drives) · [Back up files](#back-up-files) · [Restore](#find-and-restore-a-backup) · [Run checks](#run-checks)

## Install

Use an Apple silicon Mac with macOS 14 or later, Apple Command Line Tools and a Swift compiler. Run `xcode-select --install` if the developer tools are missing. You need access to this repository to clone it.

```sh
git clone https://github.com/sohampatra3/CloudShelf.git
cd CloudShelf
./Scripts/build.sh --install
open "$HOME/Applications/CloudShelf.app"
```

The script compiles an ARM64 app, signs it locally and installs it in `~/Applications`. Quit the running copy before installing an update. To build without installing, run `./Scripts/build.sh` and open `.build/CloudShelf.app`.

On first launch, grant access to the folders you want to measure. **Overview** separates disk usage, caches and logs, and RAM. Click a folder to browse its contents. **Inspect App Storage** shows read-only estimates for apps and development tools. The menu bar monitor keeps running when you close the window. Press **⌘Q** to quit.

## Connect drives

| Destination | How to connect | Where to check space |
| --- | --- | --- |
| iCloud Drive | Enable iCloud Drive under **System Settings → Apple Account → iCloud**. Check its status in **Drives**. | Apple Account settings |
| Google Drive for desktop | Install [Google Drive](https://www.google.com/drive/download/), sign in from the menu bar and select **Stream files**. In CloudShelf, click **Drives → Refresh** and enable each account you want to use. | Google Drive menu bar app |
| Google Drive API, optional | Under **Drives → Advanced**, import your own Google Desktop OAuth client and sign in through Brave. See [API setup](#optional-google-drive-api-setup). | Quota displayed in **Drives** when available |

[Drive for desktop](https://support.google.com/drive/answer/10838124) supports up to four accounts. Use **Add account** in Google Drive for each additional address. Google manages the browser and sign-in for this connection. CloudShelf uses the [streamed My Drive folder on macOS](https://support.google.com/drive/answer/12178485) and checks the account email and Google folder ID.

A Finder location can outlive a login. Check that Google Drive has finished loading and that **My Drive** opens for the intended account. CloudShelf checks folder access when you enable a drive and before staging an upload. If it times out, keep the original, check the [Drive troubleshooting guide](https://support.google.com/drive/answer/2565956) and refresh once sync resumes.

> [!WARNING]
> Check whether Google Drive already syncs Downloads, Desktop or another source folder under **Computers**. Removing a local file there can also remove its synced copy. Review [Drive Trash](https://drive.google.com/drive/trash) before emptying it. Keep an independent backup of anything irreplaceable.

## Back up files

1. Open **Local files**. Filter by size, name or path, or browse by folder. Select one or more items.
2. Choose an account under **Send to**, or use **All enabled drives** to balance the batch by size. Each item goes to one destination. Two accounts can transfer in parallel. Review the exact destination for every item before confirming.
3. Try **Back Up** with a small disposable file first. The original stays on the Mac. Check the account and file in **Backups** and test restoring it before relying on that destination.

![Local files view with a 9.4 GB movie and a 6.5 GB archive selected for backup](Resources/FilesPreview.png)

| Action | What happens to the original |
| --- | --- |
| **Back Up** | CloudShelf keeps the local file and records the backup. |
| **Back Up & Free Space** | After verification and a final check that the original is unchanged, CloudShelf permanently removes it. This can leave a single cloud copy. |
| **Verify Pending** | Checks the upload again and keeps the original. |
| **Free Space** in Backups | Rechecks the cloud copy and the original before removing the unchanged original. |
| **Remove Download** | Asks macOS to release the cached cloud copy. The provider controls when space becomes available. |

CloudShelf compares SHA-256 checksums. For iCloud it also requires macOS to report the upload complete. For Google Drive for desktop it checks the provider’s upload and conflict status, the Google file ID and the locally accessible payload. Direct API mode uses Google’s reported checksum and size. If verification fails, keep the original and retry from **Backups**. Deleting a file from My Drive or iCloud Drive deletes the backup.

## Find and restore a backup

Search **Backups** by filename, path, provider or email address. Filter by account or expand a row to inspect the destination and checksum. **Open in Drive** opens the private Google file in the browser when its ID is available. **Show in iCloud** selects the file in Finder. The compass opens the iCloud Drive website.

![Backup history showing a movie in a home Google account, a ZIP in a studio account and a TIFF in iCloud, with restore controls](Resources/HistoryPreview.png)

Select one or more records and choose **Restore to Original Location**. CloudShelf downloads into a temporary folder, verifies the contents and restores each item to its original path. It skips existing paths. If an operation was interrupted, check the expanded row for **Reveal Retained Local File** before restoring.

### History and privacy

- The local index in `~/Library/Application Support/CloudShelf/Library` tracks uploads made through CloudShelf. Each record shows its last verified state. Moving or deleting a remote file can prevent a future restore.
- A JSON receipt accompanies each payload in `CloudShelf/<backup UUID>/` on the chosen drive. Receipts and exported history contain paths, dates, checksums and account details. Keep them private.
- Preserve the local index when migrating Macs. **Export History** saves the filtered list as JSON. CloudShelf currently has no automatic index rebuild from receipts.
- Plain files retain their content, modification time and basic permissions. Finder tags and ACLs can differ. Folders include hidden files and need temporary space for a TAR archive and test extraction, roughly twice their size. Avoid live databases, open projects and system files. Links, special files and known app packages are excluded.

## Cleanup and monitoring

| Screen | What you can do |
| --- | --- |
| **Cleanup** | Review user caches, logs and installers. Quit affected apps first. Move selected items to Trash or type `DELETE` to confirm permanent removal. Trash consumes space until emptied. |
| **Memory** | Check used, wired, compressed and reclaimable RAM, swap and memory pressure. Save work before asking apps to quit. macOS manages RAM purging. |
| **Monitoring** | Choose folders, size thresholds, low-space warnings, scan frequency and optional launch at login. The default scan checks Downloads, Pictures, Movies, Music, user caches and logs every six hours while running. |

Scans skip inaccessible entries, symbolic links and online-only placeholders. The large-file list shows up to 3,000 matches. Use the folder browser for smaller items.

**Automatic backups are opt-in and leave originals in place.** Enable notifications, choose a local folder, a destination, a size threshold and a minimum age. CloudShelf gives a one-minute warning before copying up to ten eligible files, including files in subfolders. It schedules at most one batch per hour while running. Cancel from the warning banner.

## Optional Google Drive API setup

For direct API access, install Brave and [rclone](https://rclone.org/install/) and follow the [personal Google client guide](https://rclone.org/drive/#making-your-own-client-id). Enable the Drive API and import the **Desktop app** client JSON in **Drives → Advanced**. New API connections require a personal client because shared apps can hit [Google’s sign-in limits](https://support.google.com/cloud/answer/9028764). This route uses the `drive.file` scope.

CloudShelf stores the client configuration and tokens in owner-only files under `~/Library/Application Support/CloudShelf/Accounts`. It does not encrypt these files separately. Keep them out of version control. Disconnecting removes local account credentials. You can also revoke access in your Google account. Retain the original account and client for existing API backups.

## Run checks

The integration and sign-in checks require Brave and rclone. Install rclone with `brew install rclone` if needed. The layout test requires a macOS graphical session.

```sh
./Scripts/test.sh
./Scripts/test-layout.sh
```

The [integration tests](Tests/Integration.swift) use temporary files and an rclone local alias. The [login checks](Tests/GoogleLoginChecks.swift) intercept the browser handoff before authorization. The [layout test](Tests/HistoryLayout.swift) renders the three example screens in `.build/` without starting a scan. These checks use no live cloud credentials. Test a small file end to end on each account before using **Free Space**.

### Source guide

| Files | Responsibility |
| --- | --- |
| [CloudShelf.swift](Sources/CloudShelf.swift) and [AppModel.swift](Sources/AppModel.swift) | App window, menu bar, settings, notifications and job scheduling |
| [Files.swift](Sources/Files.swift) and [Stats.swift](Sources/Stats.swift) | Scanning, path checks, content digests and system metrics |
| [Cloud.swift](Sources/Cloud.swift) | Destination selection, receipts, verification, offload and restore |
| [DriveDesktop.swift](Sources/DriveDesktop.swift) and [BraveLogin.swift](Sources/BraveLogin.swift) | Streamed Google account discovery and optional API sign-in |
| [History.swift](Sources/History.swift), [Pages.swift](Sources/Pages.swift), [Report.swift](Sources/Report.swift) and [Settings.swift](Sources/Settings.swift) | Backup history, local files, memory, storage report and preferences |
