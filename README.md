# <img src="Branding/TidyFolder.png" width="48" alt=""> Tidy Folder

Find large folders, compare duplicate files and review what to keep, archive or move to Trash. Scans run locally. Start with **Find Largest Files** for a read-only view of disk usage.

Native macOS app and a separate [Windows preview](Windows/README.md). The preview is WinForms source with an on-device build and fixture launcher, not a signed executable or feature-equivalent port. Windows starts in review-only mode for scanned files.

## Where to start on Mac

**Choose Folder** defaults to including subfolders. **Large** filters the last completed review to items of at least 100 MiB. Changing the checkbox alone does not change the results. Use **Scan Including Subfolders** after a top-level scan. File review skips hidden items, keeps projects and packages together, and skips Library, Applications and node_modules directly under the home folder.

**Find Largest Files** runs a read-only disk usage scan of the selected folder, including hidden items and project contents within macOS permissions. It opens the top 50 by allocated space, not logical size, and remains available if file review exceeds 100,000 items. It does not hash files or enable cleanup actions.

1. **Full Drive Scan > Explore Folder…** opens just the folder you care about, such as Documents. Alternatively, run a whole drive scan, then click **Explore** in any folder row. Back restores the previous report and tab. **Largest Folders** normally hides a parent when a direct child accounts for at least 99% of its measured allocation, unless the parent has project markers or advice. Show similar parents to undo that display filter.
2. **At This Level** ranks direct subfolders by allocated bytes unchanged for 180 days, including small files. Turn off **Most older data first** to rank by size. Each ranking keeps its own top 200. **Older Files** independently ranks the 50 largest older files, including those directly in the chosen folder. Age refers to modification, not disuse.
3. **Cleanup Candidates** identifies likely build output, dependencies and caches with verification steps. **Projects** looks for Git and project markers, distinguishes dependencies and builds from work changes, and sorts the 200 largest projects by size, oldest work, or generated data. It checks limited local Git metadata only, not remote state. Use the checklist before publishing reviewed source privately. A GitHub URL is not a backup. The app never pushes, runs a project, or deletes a project tree.
4. **Local Models** scans Ollama stores and GGUF files separately. Totals count shared files once. Recorded access is a weak filesystem signal. Optional **Observe loaded models** samples the local Ollama server once per minute while the sheet is open. Only matching model names and days observed are kept in local preferences for a 90-day window. This is not prompt history, inference frequency or a complete record of past use. No model is removed.
5. **Scan Folder > Duplicates > Review Copies…** checks the currently visible extra copies, keeping a representative even if filtered out. Review both paths and select verified copies. Keep, Valuable and Never Delete are persistent. Large files have no default hashing cutoff. Known managed paths, hard links, placeholders and opaque packages are not cleanup targets. Folder scans are bounded at 100,000 records; use Explore to narrow larger trees.
6. **Archive** after a folder scan filters visible eligible files by size or modification age. Choose an external folder or Google Drive for Desktop and approve the selection. A local SHA-256 check verifies content, not metadata or cloud upload. This is not a full backup. Synced-location detection is heuristic. Verify privacy, remote sync and a working restore separately. Originals stay in place.
7. **History** searches local receipts. Restore is offered only when the recorded Trash item and original parent can still be verified and no destination would be overwritten. Missing final receipts are uncertain. Moving files to Trash is not recovered space. Empty Trash records a Finder-level outcome and observed startup-disk free-space change, not proof of deletion of individual files or exact savings.

## Build on macOS

Requires macOS 14 or later and Xcode with Swift 6. From the downloaded repository folder, run:

```bash
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
xcrun swift test
bash scripts/package_app.sh
open "build/0.5.5/Tidy Folder.app"
```

Scans run locally. A chosen archive destination may sync via its own provider. Folder cleanup moves files to Finder Trash. Only the separate, confirmed **Empty Trash** command requests permanent deletion. Protection and action history (including paths, not encrypted by the app) are stored under:

```text
~/Library/Application Support/Tidy Folder/
```

## MVP Features

**Scan Folder > Cleanup Review** lists eligible extra copies, installers and archives with the checks to make first. **Small Clutter** is restricted to those candidates below 10 MiB. Neither age nor size alone qualifies a file. Totals are allocated bytes, not predicted savings. Extra copies still require duplicate review.

**Never Delete** shows saved locks; **Auto-protected** separates safeguards such as code, skills, managed files and packages. **Clear My Choices** removes only the selected verified file's saved choices after confirmation and rescans, without overriding built-in protections. **Inspect Project** opens a read-only breakdown of builds and dependencies. An ordinary home folder scan treats the account root as a container even with a project manifest, skipping its top-level Library, Applications and node_modules directories; use Full Drive Scan to measure those.

**Full Drive Scan:** From the sidebar or the welcome screen, choose **Full Drive Scan**, select the startup disk or a mounted volume, and click **Start Scan**. This read-only scan measures regular-file allocation from filesystem metadata; it does not open files for hashing, compress them, or send folders to Trash.

**Render Frames** appears when the scan finds PNGs with four or more trailing digits in eligible review, render, renders or frames trees. Explore a result to compare version folders. This filename pattern does not guarantee anything is a draft or can be regenerated. Preserve source assets and final exports. Allocation and file lengths count each hard-linked file at the first path seen; another version may still rely on it. A folder rescan can attribute links differently. The circular arrow rechecks just the open folder; Back returns to the previous timestamped snapshot.

| Report | What to use it for |
| --- | --- |
| Largest Folders | Find the biggest directories anywhere in the scan. Ancestors include their descendants; don't sum the rows. |
| Cleanup Candidates | Start here after a scan. Select a row for the evidence, recommended check, and how you might recover the files. Recognizes old download packages, individual app caches, dependencies, build output and personal folders worth archiving. Explicitly valuable and Never Delete paths, their ancestors and descendants, are omitted here. |
| At This Level | Compare immediate child folders. The row menu can scan just that folder, reveal it in Finder, or switch to ordinary file review. **Review Files** selects the folder; **Scan Folder** then analyzes its contents. |
| Largest Files | Inspect up to 50 individual files across the whole scan, including files outside candidate folders. Compare sizes and timestamps or reveal a file in Finder. Being on this list is not a deletion recommendation. |

Each list keeps its largest 200 entries. The startup scan visits System and Data as distinct mounts, without descending into a mount a second time via another path. A directory reached via overlapping roots or an alias is counted once. Hidden folders are included, symlinks are not followed, and hard-linked file data is counted once per scan. The OS-reported free and total capacity are separate from the sum of scanned file allocations: APFS clones may reference the same blocks, and deleting a file need not release its reported size. Parent rows already include their children. Unreadable and depth-limited entries are reported as skipped. You can stop the scan. A completed report remains available when you reopen the panel in the same window.

The review total counts overlapping candidate folders once, including candidates outside the displayed top 200. It is the size of folders worth inspecting, **not** a savings estimate. Select a folder to see the newest modification and recorded access among its observed files, plus bytes not modified in 180 days. Filesystem access can be stale or caused by software; it does not establish when you personally opened something. Use **Review Files** for individual decisions. Click the info button next to a partial report to see why entries were skipped. The first scan shows elapsed time and processing rate; a comparable prior scan can supply a rough percentage and ETA.

### Saved scans and reports

- **Save Scan** (Command-S) keeps the completed report for the current drive or folder in **Saved Scans**. Reports include ranked results, full paths and scan times, not file contents or a full inventory. They are private local files in the app's Application Support directory, not encrypted by Tidy Folder. Use **Saved Scans > Open** after restarting, even if the drive is disconnected. **Back to Scan** leaves the read-only snapshot. Removing a saved report never removes scanned files.

- **Export Report…** after a scan saves a compact JSON report with the scan scope, coverage, ranked folders, dates and recovery guidance. Home-path masking is on by default, but names can still identify people and projects. Inspect the report before sharing. Nothing is uploaded by Tidy Folder.
- For a file-by-file inventory, open the options menu beside **Start Scan** and choose **Scan and Save Full Inventory…** before starting. Choose a new filename on a local disk with space to spare. The JSON Lines file records metadata as entries are visited, not file contents. Full paths are **not redacted**, and on a large drive the inventory can take gigabytes. Filter it locally and share a small relevant excerpt, not the whole file. Cancelling the scan discards the unfinished inventory.
- A completed summary cannot be expanded into a full inventory without rescanning. Do not commit scan reports, inventories or screenshots containing personal data.

For optional macOS GUI QA, `bash scripts/test_full_drive_ui.sh` builds an isolated, fixture-only executable and uses a temporary read-only disk image. The harness requires Accessibility access and rejects the production app.

- **Search Drives** (Shift-Command-F): search file and folder names on one mounted drive or all listed drives. This reads directory entries, not file contents, and does not rely on Spotlight. Results appear during the search; cancel at any time and reveal a match in Finder. Searches include hidden and nonindexed names within macOS permissions, skip symlink traversal, and show up to 500 matches plus counts of matches and skipped entries.
- **Disk Space**: click the sidebar footer for free and total capacity per mounted volume. Use the refresh arrow for an immediate reading. While the app runs, readings also refresh hourly, after wake, and on mount, rename, or eject. APFS volumes can share space, so their capacities are not added together.
- **Empty Trash**: Preview file and folder counts (including descendants) and allocated space in the current user's readable Trash on mounted drives. Links and other special entries are counted separately, not followed. Unreadable locations make the preview partial, not empty. Confirming separately asks Finder to empty all of your Trash, including items from other apps and connected drives, not just the items measured. Cancel is the default. This is ordinary Empty Trash, not a secure overwrite; separate backups are unaffected.
- **Finder permission**: Use the info button in the Trash preview, or the help screen shown after a denial. **Open Automation Settings** takes you to System Settings; under **Privacy & Security > Automation**, expand **Tidy Folder** and enable **Finder**. If it is not listed, **Request Access…** asks macOS for permission without sending an Empty Trash command. Nothing is retried automatically. You can disable the Finder switch later. This permission is distinct from Full Disk Access.

- Choose a folder and scan it.
- Include or exclude subfolders.
- Find exact duplicates by SHA-256, grouped safely by file size first.
- Bulk cleanup checks the keeper and extra copy again before moving anything; mismatches, missing keepers, hardlinks, and unverifiable metadata are skipped.
- Break results down by duplicates, large files, small clutter, valuable, protected, screenshots, and downloads.
- Mark files as valuable.
- Mark files as never delete.
- Move files to Trash.
- Rename files, with screenshot-focused suggestions.
- Keep an action ledger for protects, renames, and trash moves.
