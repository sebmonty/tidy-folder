# Tidy Folder for Windows

Standalone WinForms source for Windows 10/11 with the full .NET Framework 4.x
(4.8 recommended). No SDK, NuGet, PowerShell, Swift, installer or administrator
account is needed. Use a trusted local directory.

**Double-click `Start Tidy Folder.cmd`** in the Windows folder. It builds
the app, builds and runs the isolated fixture tests, then opens Tidy Folder
in review-only mode only on success. A failure leaves the console open
with diagnostics. Each launch creates and retains a fresh TEMP fixture.
The launcher never passes the recycle switch.

Alternatively, in Command Prompt from the repository root:

```bat
Windows\build.cmd
Windows\build.cmd test
Windows\bin\TidyFolder.exe
```

The script uses the installed Framework64 or Framework v4.0.30319 csc.exe,
explicit source lists and framework references. A failed build or test returns
a nonzero exit code. No prebuilt binary is supplied.

## Fixture checks

The test command builds the app and a separate console runner,
`Windows\bin\FixtureTests.exe`. It **does not launch the app or link the
shell operation**. Use a local, non-synced, writable NTFS TEMP with a short
canonical path (no junctions or short-name aliases). Tests create a unique
TidyFixture directory there, print its path and leave it intact. Only fixture
files are scanned or modified. The journal used in tests lives in the fixture.

Expect OK lines and a final PASS count. Coverage includes allocation rollups,
scoped metadata scans, independent old-byte rankings, collapse boundaries,
hard links, cloud-name exclusion, stale thresholds, project markers, numbered
PNG frame detection and comparison exclusion, same-size
mismatches, comparison and a no-op verified callback, same-size edits with
restored timestamps, alternate streams, cancellation, protection inheritance,
torn history, and shared, missing and malformed model data. These tests do not
validate WinForms layout, actual cloud placeholders or Windows Shell behavior.

## Review

- Browse or type one local folder or drive (for example `D:\`), then Scan.
  No automatic startup scan. Stop discards the incomplete report. UNC and
  mapped network drives are rejected. Avoid virtual drives and synced mounts
  that present as regular local storage; provider detection is heuristic.
- In Folders or Projects, select a row and choose **Explore folder** or
  double-click it. This scans just that folder with comparison off. **Back**
  restores the prior report, view, ordering and selection without rescanning
  (up to eight levels). It is a snapshot, not live data. A successful new
  top-level scan or a recycle request clears the navigation history.
- **Most old bytes first** ranks allocated bytes not modified in 180 days,
  including small files. Each view independently keeps its top 250 by size
  and by old bytes. **Inside** identifies the immediate child contributing
  the most to that metric. By default, a nonempty parent is hidden when a
  direct child in the same ranking contains at least 99% of its allocation.
  **Show all parents** restores those rows without changing totals.
- Largest files, Folders, Stale & large, Cloud and Projects each retain 250
  ranked entries. Folder totals include descendants. Files with multiple
  hard links contribute once, at the first observed path. Sizes use Windows
  handle metadata, including compression information for compressed/sparse
  data. They are not free-space estimates. Stale means at least 100 MiB
  logical size and no modification in 180 days, not proof of disuse.
- The scan skips links, offline directories, protected system locations such
  as the Recycle Bin, inaccessible entries, paths of 248 characters or more,
  and directories deeper than 96 levels. Skipped shows the first 100 issues.
  Known sync names and cloud flags get separate logical-only reporting where
  available. The app has no provider API, upload, download or sync command.
  Last access may be disabled, delayed or updated by scanners.
- **Likely render frames** are local PNGs with at least four trailing digits
  before the extension, under a folder named `review`, `frames`, `renders`
  or `render` (case-insensitive, including nested shots). Largest files and
  Folders show counts in the details pane; matching files are review-only,
  even with Compare contents enabled. This is a name hint, not an image
  inspection or a savings estimate. Repeated frames may be intentional.
  Keep the originals and full sequence, play back final exports, and verify
  independent backups of both source material and exports.
- Project markers are names only. No Git invocation, scripts or repository
  execution. Nested rows overlap. External drive, Google Drive and GitHub
  suggestions are manual; check privacy and verify backups independently.
- **Ollama...** opens a chooser starting at a usable local `OLLAMA_MODELS`
  directory or `%USERPROFILE%\.ollama\models` when available. Confirm the
  folder containing manifests and blobs to scan with comparison turned off
  and open the Ollama models view. Cancel leaves the current report intact.
  Regular scans also recognize stores inside the selected tree. Local JSON manifests
  are the exception to metadata-only scanning even without Compare contents.
  Reads are bounded to 4,096 manifests per store and 1 MiB each. No blob
  contents or Ollama API are needed. Duplicate references within a tag count
  once. Shared bytes appear in each referring tag but once in the store total,
  which also includes unreferenced observed blobs. Single ref is unknown on
  incomplete data; sizes are not verified content digests or savings.
  Access timestamps include shared blobs and do not indicate last inference.
- Compare contents is optional. Nonempty eligible files of matching length
  are hashed locally with SHA-256 (100,000 candidates, 1,000 pairs). Reading
  contents may update access metadata. Review both full paths. Switch keeper
  affects only the selected pair. Keep and Never Delete both block recycling
  on the marked path and descendants. Never Delete takes precedence. Remove
  protection requires confirmation. Marks do not follow moved files.
- Local history and marks share `%LOCALAPPDATA%\Tidy Folder\history.v1`.
  History displays the latest 500 events. Paths are encoded, **not encrypted**.
  A single writer locks the journal. A missing ledger in an existing directory,
  a failed write, or a broken checksum chain disables changes. Checksums
  detect accidental damage, not tampering or removal of the whole state folder.

## Recycle Bin boundary

Normal launches are review-only for scanned files. The shell adapter is
unverified on Windows. The separate launch switch
`Windows\bin\TidyFolder.exe --enable-recycle` enables single-copy requests.
Keep it off for real data until native behavior is independently validated in
an isolated disposable environment, including disabled/full bins, oversized
items, cancellation, access failures, changed entries and shell callbacks.

Only eligible pairs under the current profile's local Desktop, Documents,
Downloads, Pictures, Videos or Music on fixed NTFS are considered. No bulk
action. A default-No prompt lists both paths. After confirmation the app logs
the request, rechecks policy, pins directories, denies writers and keeper
removal, checks identity, metadata, link count and streams, compares every
byte and verifies the original hash. It asks IFileOperation for recycling and
vetoes callbacks missing the recycle flag or matching a different item.
There is no permanent-delete fallback, retry or empty-bin command.

Shell behavior and restore availability depend on Windows policy. A shell
path operation cannot eliminate a concurrent rename race; the extra must
allow delete sharing for the shell. Do not use on changing or untrusted
trees, virtual filesystems, synced folders or projects. If the result is
unconfirmed, inspect the original folder and Recycle Bin before any further
action. A fresh scan is required after every request.
