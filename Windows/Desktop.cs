using System;
using System.Collections.Generic;
using System.Drawing;
using System.IO;
using System.Linq;
using System.Threading;
using System.Windows.Forms;

namespace TidyFolder
{
    internal sealed class Desktop : Form
    {
        [STAThread]
        static void Main(string[] args)
        {
            Application.EnableVisualStyles();
            Application.SetCompatibleTextRenderingDefault(false);
            using (var icon = System.Drawing.Icon.ExtractAssociatedIcon(Application.ExecutablePath))
                Application.Run(new Desktop(args.Length == 1 && args[0] == "--enable-recycle") { Icon = icon });
        }

        readonly string statePath = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "Tidy Folder");
        readonly TextBox path = new TextBox { Dock = DockStyle.Fill };
        readonly CheckBox compare = new CheckBox { Text = "Compare contents", AutoSize = true };
        readonly ListBox pages = new ListBox { Dock = DockStyle.Fill, IntegralHeight = false };
        readonly Label summary = new Label { Dock = DockStyle.Fill, AutoEllipsis = true, TextAlign = ContentAlignment.MiddleLeft };
        readonly Label warning = new Label { AutoSize = true, ForeColor = Color.Firebrick, MaximumSize = new Size(820, 0) };
        readonly ListView list = new ListView { Dock = DockStyle.Fill, View = View.Details, FullRowSelect = true,
            HideSelection = false, MultiSelect = false, HeaderStyle = ColumnHeaderStyle.Nonclickable, ShowItemToolTips = true };
        readonly TextBox detail = new TextBox { Dock = DockStyle.Fill, ReadOnly = true, Multiline = true,
            ScrollBars = ScrollBars.Vertical, BackColor = SystemColors.Window };
        readonly Button browse, ollama, scanButton, stop, keep, never, remove, swap, recycle;
        readonly Button back, explore;
        readonly ComboBox order = new ComboBox { DropDownStyle = ComboBoxStyle.DropDownList, Width = 155 };
        readonly CheckBox showAll = new CheckBox { Text = "Show all parents", AutoSize = true };
        readonly Label collapsed = new Label { AutoSize = true, Padding = new Padding(0, 4, 0, 0) };
        readonly List<Frame> trail = new List<Frame>();
        readonly System.Windows.Forms.Timer timer = new System.Windows.Forms.Timer { Interval = 200 };
        CancellationTokenSource cancel;
        volatile string progress;
        bool busy;
        readonly bool shellEnabled;
        Journal journal;
        Dictionary<string, string> marks = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
        Scan scan;

        const string Access = "Recorded access can be disabled, delayed or caused by software. It is not proof of use.";
        const string FrameAdvice = "Keep originals and the full sequence, including repeats. Play back final exports and verify backups of both originals and exports.";
        const string Archive = "For cold storage, verify a second copy on an external drive. For Google Drive, check privacy, quota and sync before making anything online-only.";
        const string CloudAdvice = "Cloud or placeholder: logical size only. Check sync and another copy in the provider first. Use Free up space or online-only there; deleting can propagate to other devices.";
        const string ProjectAdvice = "Review dependencies and build products separately. Check uncommitted, ignored and untracked files. A private GitHub remote can preserve reviewed source, not secrets, datasets or a full backup. Verify an external archive.";
        const string ModelAdvice = "Shared blobs count in each model, once in the store. Single-reference bytes are not guaranteed savings. Check Ollama's model list and dependencies manually. Never remove blobs by hand. Access includes manifests and shared layers; it cannot establish last inference.";
        static readonly string[] Pages = { "Largest files", "Folders", "Stale & large", "Cloud", "Duplicates", "Projects", "Ollama models", "Protected", "History", "Skipped" };
        static readonly string[] Hints = {
            "Select a local folder or drive. Largest files are ranked by allocated size. " + Access,
            "Parents include descendants. Old bytes are allocated bytes last modified at least 180 days ago, including small files. They are not guaranteed savings.",
            "At least 100 MiB logical size and not modified for 180 days. " + Access,
            CloudAdvice,
            "Compare contents reads eligible equal-size files and may update access times. SHA-256 matches are verified byte-for-byte before recycling. No automatic removal.",
            "Detected by project markers. Nested projects overlap. " + ProjectAdvice,
            "Scan a models folder containing manifests and blobs. " + ModelAdvice,
            "Keep and Never Delete block recycling at this path and below. Marks stay with the path, not a moved file.",
            "Local activity, newest first. A request without a result is uncertain. Check the original folder and Recycle Bin.",
            "First 100 skipped entries. Unreadable, offline, linked and excluded paths make coverage partial."
        };

        sealed class Selection
        {
            internal string Path, Text;
            internal Pair Pair;
        }

        sealed class Frame
        {
            internal Scan Report;
            internal int Page, Order;
            internal bool ShowAll, Compare;
            internal string SelectedPath;
        }

        static Button Command(string text, EventHandler action)
        {
            var b = new Button { Text = text, AutoSize = true, AutoSizeMode = AutoSizeMode.GrowAndShrink,
                Padding = new Padding(6, 2, 6, 2), UseVisualStyleBackColor = true };
            b.Click += action;
            return b;
        }

        Desktop(bool enableRecycle)
        {
            shellEnabled = enableRecycle;
            Text = "Tidy Folder";
            Font = SystemFonts.MessageBoxFont;
            AutoScaleMode = AutoScaleMode.Dpi;
            MinimumSize = new Size(820, 540);
            ClientSize = new Size(1100, 700);
            StartPosition = FormStartPosition.CenterScreen;
            browse = Command("Browse...", delegate {
                using (var dialog = new FolderBrowserDialog { ShowNewFolderButton = false, Description = "Choose a local folder or drive" })
                    if (dialog.ShowDialog(this) == DialogResult.OK) path.Text = dialog.SelectedPath;
            });
            ollama = Command("Ollama...", ChooseModels);
            scanButton = Command("Scan", StartScan);
            stop = Command("Stop", delegate { if (cancel != null) cancel.Cancel(); });
            keep = Command("Keep", delegate { Mark("Keep"); });
            never = Command("Never Delete", delegate { Mark("Never Delete"); });
            remove = Command("Remove protection", delegate { Mark("Unprotect"); });
            swap = Command("Switch keeper", delegate {
                Selection s = Selected;
                if (s == null || s.Pair == null) return;
                int index = scan.Pairs.IndexOf(s.Pair);
                scan.Pairs[index] = s.Pair.Reverse();
                Render();
                list.Items[index].Selected = true;
                list.Items[index].EnsureVisible();
            });
            recycle = Command("Recycle extra...", RecycleSelected);
            back = Command("Back", GoBack);
            explore = Command("Explore folder", Explore);
            order.Items.AddRange(new string[] { "Largest first", "Most old bytes first" });
            order.SelectedIndex = 0;
            order.SelectedIndexChanged += delegate { Render(); };
            showAll.CheckedChanged += delegate { Render(); };
            list.DoubleClick += Explore;

            var layout = new TableLayoutPanel { Dock = DockStyle.Fill, ColumnCount = 2, RowCount = 7, Padding = new Padding(10) };
            layout.ColumnStyles.Add(new ColumnStyle(SizeType.Absolute, 150));
            layout.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 100));
            layout.RowStyles.Add(new RowStyle(SizeType.Absolute, 40));
            layout.RowStyles.Add(new RowStyle(SizeType.AutoSize));
            layout.RowStyles.Add(new RowStyle(SizeType.Absolute, 38));
            layout.RowStyles.Add(new RowStyle(SizeType.AutoSize));
            layout.RowStyles.Add(new RowStyle(SizeType.Percent, 100));
            layout.RowStyles.Add(new RowStyle(SizeType.Absolute, 140));
            layout.RowStyles.Add(new RowStyle(SizeType.AutoSize));
            Controls.Add(layout);
            var top = new TableLayoutPanel { Dock = DockStyle.Fill, ColumnCount = 6, RowCount = 1, AutoSize = true };
            top.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 100));
            for (int i = 0; i < 5; i++) top.ColumnStyles.Add(new ColumnStyle(SizeType.AutoSize));
            top.Controls.Add(path, 0, 0);
            top.Controls.Add(browse, 1, 0);
            top.Controls.Add(ollama, 2, 0);
            top.Controls.Add(compare, 3, 0);
            top.Controls.Add(scanButton, 4, 0);
            top.Controls.Add(stop, 5, 0);
            layout.Controls.Add(new Label { Text = "Local folder or drive", Dock = DockStyle.Fill, TextAlign = ContentAlignment.MiddleLeft }, 0, 0);
            layout.Controls.Add(top, 1, 0);
            layout.Controls.Add(warning, 0, 1);
            layout.SetColumnSpan(warning, 2);
            layout.Controls.Add(summary, 0, 2);
            layout.SetColumnSpan(summary, 2);
            var nav = new FlowLayoutPanel { AutoSize = true, Dock = DockStyle.Fill };
            nav.Controls.AddRange(new Control[] { back, explore, order, showAll, collapsed });
            layout.Controls.Add(nav, 0, 3);
            layout.SetColumnSpan(nav, 2);
            layout.Controls.Add(pages, 0, 4);
            layout.SetRowSpan(pages, 2);
            layout.Controls.Add(list, 1, 4);
            layout.Controls.Add(detail, 1, 5);
            var actions = new FlowLayoutPanel { AutoSize = true, Dock = DockStyle.Fill };
            actions.Controls.AddRange(new Control[] { keep, never, remove, swap, recycle });
            layout.Controls.Add(actions, 1, 6);
            pages.Items.AddRange(Pages);
            pages.SelectedIndexChanged += delegate { Render(); };
            list.SelectedIndexChanged += delegate { UpdateActions(); };
            path.TextChanged += delegate {
                // Explore and Back install the matching report before updating the path.
                if (scan == null || String.Equals(path.Text, scan.Root, StringComparison.Ordinal)) return;
                scan = null;
                trail.Clear();
                summary.Text = "Folder changed. No scan results for this path.";
                Render();
            };
            timer.Tick += delegate { summary.Text = progress; };
            FormClosing += delegate(object sender, FormClosingEventArgs e) {
                if (busy) { e.Cancel = true; if (cancel != null) cancel.Cancel(); }
            };
            FormClosed += delegate { timer.Dispose(); if (journal != null) journal.Dispose(); };
            try { journal = new Journal(statePath); marks = journal.Snapshot(); }
            catch (Exception ex) { DisableActions(ex); }
            summary.Text = (shellEnabled ? "Recycle requests enabled. " : "Review only. ") +
                "Local files only. No uploads. Compare contents is optional.";
            pages.SelectedIndex = 0;
            SetBusy(false);
        }

        void DisableActions(Exception ex)
        {
            if (journal != null) journal.Dispose();
            journal = null;
            warning.Text = "History unavailable. Protection changes and recycling disabled. " + ex.Message;
        }

        bool Log(string action, string target, string info)
        {
            if (journal == null) return false;
            try { journal.Write(action, target, info); marks = journal.Snapshot(); return true; }
            catch (Exception ex) { DisableActions(ex); UpdateActions(); return false; }
        }

        void SetBusy(bool value)
        {
            busy = value;
            pages.Enabled = list.Enabled = path.Enabled = compare.Enabled = browse.Enabled = ollama.Enabled = scanButton.Enabled = !busy;
            stop.Enabled = busy && cancel != null;
            timer.Enabled = busy;
            UpdateActions();
        }

        void Run(Action work, Action<Exception> finish)
        {
            SetBusy(true);
            summary.Text = progress;
            var thread = new Thread(new ThreadStart(delegate {
                Exception failure = null;
                try { work(); }
                catch (Exception ex) { failure = ex; }
                BeginInvoke(new Action(delegate {
                    if (cancel != null) { cancel.Dispose(); cancel = null; }
                    SetBusy(false);
                    finish(failure);
                }));
            }));
            thread.SetApartmentState(ApartmentState.STA);
            thread.Start();
        }

        void ChooseModels(object sender, EventArgs args)
        {
            string standard = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.UserProfile),
                ".ollama", "models");
            using (var dialog = new FolderBrowserDialog {
                Description = "Select the local Ollama store containing manifests and blobs to scan.",
                ShowNewFolderButton = false })
            {
                foreach (string candidate in new string[] { Environment.GetEnvironmentVariable("OLLAMA_MODELS"), standard })
                {
                    if (String.IsNullOrWhiteSpace(candidate) || Disk.CloudName(candidate)) continue;
                    try
                    {
                        string local = Disk.Local(candidate);
                        Disk.CheckDirectory(local);
                        dialog.SelectedPath = local;
                        break;
                    }
                    catch (Exception ex) { if (!Disk.Expected(ex)) throw; }
                }
                if (dialog.ShowDialog(this) != DialogResult.OK) return;
                path.Text = dialog.SelectedPath;
            }
            compare.Checked = false;
            StartScan(ollama, EventArgs.Empty);
        }

        void StartScan(object sender, EventArgs args)
        {
            ReadScope(path.Text, sender == ollama ? 6 : 0, null);
        }

        void Explore(object sender, EventArgs args)
        {
            Selection selected = Selected;
            if (busy || selected == null || scan == null || (pages.SelectedIndex != 1 && pages.SelectedIndex != 5)) return;
            if (!Disk.Under(selected.Path, scan.Root)) return;
            var frame = new Frame { Report = scan, Page = pages.SelectedIndex, Order = order.SelectedIndex,
                ShowAll = showAll.Checked, Compare = compare.Checked, SelectedPath = selected.Path };
            ReadScope(selected.Path, 1, frame);
        }

        void GoBack(object sender, EventArgs args)
        {
            if (busy || trail.Count == 0) return;
            Frame frame = trail[trail.Count - 1];
            trail.RemoveAt(trail.Count - 1);
            scan = frame.Report;
            path.Text = scan.Root;
            compare.Checked = frame.Compare;
            pages.SelectedIndex = frame.Page;
            order.SelectedIndex = frame.Order;
            showAll.Checked = frame.ShowAll;
            summary.Text = "Previous scan | " + Totals();
            Render();
            foreach (ListViewItem item in list.Items)
            {
                if (((Selection)item.Tag).Path != frame.SelectedPath) continue;
                item.Selected = item.Focused = true;
                item.EnsureVisible();
                list.Focus();
                break;
            }
        }

        string Totals()
        {
            return Bytes(scan.Total.Bytes) + " allocated | " + Bytes(scan.Total.StaleBytes) + " old | " +
                scan.Total.Files.ToString("N0") + " local files | " + scan.CloudCount + " cloud | " +
                scan.HardLinks + " repeated links | " + scan.Skipped + " skipped | " + scan.Pairs.Count +
                " pairs" + (scan.Limited ? " (comparison capped)" : "");
        }

        void ReadScope(string root, int page, Frame parent)
        {
            cancel = new CancellationTokenSource();
            var next = new Scan(statePath, parent == null && compare.Checked, cancel.Token, s => progress = s);
            progress = "Inspecting " + root;
            Run(delegate { next.Run(root); }, delegate(Exception error) {
                if (error != null)
                {
                    if (scan != null) path.Text = scan.Root;
                    summary.Text = error is OperationCanceledException ? "Scan stopped." : "Scan failed: " + error.Message;
                    return;
                }
                if (parent == null) trail.Clear();
                else
                {
                    // A subtree may not contain the marker that made its parent review-only.
                    if (parent.Report.IsReviewRoot(next.Root)) next.ReviewRoots.Add(next.Root);
                    if (trail.Count == 8) trail.RemoveAt(0);
                    trail.Add(parent);
                    compare.Checked = false;
                    if (next.Folders.Count == 0) page = next.Largest.Count == 0 && next.CloudCount > 0 ? 3 : 0;
                }
                scan = next;
                path.Text = scan.Root;
                pages.SelectedIndex = page;
                summary.Text = Totals();
                Log(parent == null ? "Scanned" : "Explored", scan.Root, summary.Text);
                Render();
            });
        }

        Selection Selected { get { return list.SelectedItems.Count == 1 ? list.SelectedItems[0].Tag as Selection : null; } }
        static string Date(DateTime t) { return t.Year <= 1601 ? "Unknown" : t.ToLocalTime().ToString("yyyy-MM-dd"); }
        static string Bytes(long n)
        {
            int i = 0;
            double d = n;
            while (d >= 1024 && i < 5) { i++; d /= 1024; }
            return d.ToString(i == 0 ? "N0" : "N2") + " " + new string[] { "B", "KiB", "MiB", "GiB", "TiB", "PiB" }[i];
        }

        void Columns(params string[] headings)
        {
            foreach (string s in headings)
                list.Columns.Add(s, s == "Path" || s == "Issue" ? 600 :
                    s == "Name" || s == "Model" || s == "Extra" || s == "Keeper" ? 210 : 115);
        }

        void Row(string target, string info, Pair pair, params string[] cells)
        {
            var item = new ListViewItem(cells);
            item.Tag = new Selection { Path = target, Text = info, Pair = pair };
            item.ToolTipText = target ?? info;
            list.Items.Add(item);
        }

        string MarkFor(string target)
        {
            return journal == null ? "Unknown" : Journal.Protection(marks, target) ?? "";
        }

        string Inside(Folder folder)
        {
            bool old = order.SelectedIndex == 1;
            string child = old ? folder.OldestByBytes : folder.LargestChild;
            long amount = old ? folder.OldChildBytes : folder.LargestChildBytes;
            if (child != null) return Path.GetFileName(child) + ": " + Bytes(amount) + (old ? " old" : " allocated");
            if (old && folder.StaleBytes == 0) return "No old bytes observed";
            if (folder.Bytes == 0) return "No local allocation observed";
            return old ? "Old files directly inside" : "Files directly inside";
        }

        static string FrameSummary(Folder folder)
        {
            return folder.RenderFrames == 0 ? "" :
                "Likely PNG render frames: " + folder.RenderFrames.ToString("N0") + ". " + FrameAdvice + "\r\n";
        }

        string FolderAdvice(Folder folder)
        {
            if (Disk.CloudName(folder.Path)) return CloudAdvice;
            if (folder.Project != null) return "Marker: " + folder.Project + ". " + ProjectAdvice;
            string name = Path.GetFileName(folder.Path).ToLowerInvariant();
            if (name == ".git") return "Repository history and local changes may exist only here. Preserve the entire project.";
            if (name == "node_modules" || name == ".venv")
                return "Dependencies may include local edits. Verify lockfiles, installers and an independent rebuild first.";
            if (name == "blobs" || name == "manifests" || name == ".ollama")
                return "Check the owning application. For Ollama, inspect the complete models store for shared layers.";
            if (Disk.SystemName(folder.Path)) return "Managed folder. Review in its owning application.";
            if (scan.IsReviewRoot(folder.Path))
            {
                if (name == "build" || name == "dist" || name == "target" || name == ".build")
                    return "Possible build output. Check for unique exports, signing files and unreleased artifacts before rebuilding.";
                return "Part of a project or managed store. Check local changes and dependencies with its owner.";
            }
            return folder.RenderFrames > 0 ? "" : Archive;
        }

        void Render()
        {
            list.BeginUpdate();
            try
            {
                list.Clear();
                int page = pages.SelectedIndex;
                if (page == 7)
                {
                    Columns("Protection", "Path");
                    foreach (var mark in marks.OrderBy(m => m.Key))
                        Row(mark.Key, Hints[page], null, mark.Value, mark.Key);
                }
                else if (page == 8)
                {
                    Columns("Date", "Action", "Path");
                    if (journal != null)
                        foreach (var r in journal.Records.AsEnumerable().Reverse().Take(500))
                            Row(null, r.Time.ToLocalTime() + "  " + r.Action + "\r\n" + r.Path + "\r\n" + r.Detail,
                                null, r.Time.ToLocalTime().ToString("g"), r.Action, r.Path);
                }
                else if (scan == null) Columns("Name", "Allocated", "Path");
                else if (page == 0 || page == 2 || page == 3)
                {
                    Columns("Name", "Allocated", "Logical", "Modified", "Access", "Protection", "Path");
                    foreach (Entry file in page == 0 ? scan.Largest : page == 2 ? scan.Stale : scan.Cloud)
                    {
                        string advice = file.Cloud ? CloudAdvice :
                            file.RenderFrame ? "Likely numbered PNG render frame. " + FrameAdvice :
                            file.ReviewOnly || Disk.SystemName(file.Path) || scan.IsReviewRoot(file.Path) ?
                            "Managed or special file. Review with its owning application." : Archive;
                        Row(file.Path, advice + "\r\n" + Access, null, Path.GetFileName(file.Path),
                            file.Cloud ? "Unknown" : Bytes(file.Allocated), Bytes(file.Length), Date(file.Written),
                            Date(file.Accessed), MarkFor(file.Path), file.Path);
                    }
                }
                else if (page == 1 || page == 5)
                {
                    Columns("Name", "Allocated", "Old (180d+)", "Inside", "Modified", "Access", "Protection", "Path");
                    list.Columns[3].Width = 235;
                    List<Folder> rows = scan.FolderRows(page == 5, order.SelectedIndex == 1, showAll.Checked);
                    int hidden = (page == 5 ? scan.Projects.Count : scan.Folders.Count) - rows.Count;
                    collapsed.Text = hidden == 0 ? "" : hidden + " collapsed (child >=99%)";
                    foreach (Folder f in rows)
                    {
                        string note = FrameSummary(f) + FolderAdvice(f);
                        string inside = Inside(f);
                        string evidence = f.Files.ToString("N0") + " files. " + Bytes(f.StaleBytes) +
                            " not modified for 180+ days. Inside: " + inside + ".";
                        Row(f.Path, evidence + "\r\n" + note.TrimEnd() + "\r\n" + Access, null,
                            Path.GetFileName(f.Path), Bytes(f.Bytes), Bytes(f.StaleBytes), inside, Date(f.Written),
                            Date(f.Accessed), MarkFor(f.Path), f.Path);
                    }
                }
                else if (page == 4)
                {
                    Columns("Extra", "Allocated", "Protection", "Keeper", "Path");
                    foreach (Pair pair in scan.Pairs)
                        Row(pair.Extra.Path, "Keep: " + pair.Keeper.Path + "  " + MarkFor(pair.Keeper.Path) +
                            "\r\nSHA-256: " + pair.Digest, pair, Path.GetFileName(pair.Extra.Path), Bytes(pair.Extra.Allocated),
                            MarkFor(pair.Extra.Path), Path.GetFileName(pair.Keeper.Path), pair.Extra.Path);
                }
                else if (page == 6)
                {
                    Columns("Model", "Allocated", "Shared", "Single ref", "Modified", "Access", "Path");
                    foreach (Model model in scan.Models)
                        Row(model.Path, model.Note + (model.Complete ? "" : "Partial store. Sharing may be understated. ") +
                            model.Count + " blobs. " + ModelAdvice, null, model.Name, Bytes(model.Bytes),
                            Bytes(model.Shared), model.Complete ? Bytes(model.Unique) : "Unknown",
                            Date(model.Written), Date(model.Accessed), model.Path);
                }
                else
                {
                    Columns("Issue");
                    foreach (string issue in scan.Issues) Row(null, issue, null, issue);
                }
            }
            finally { list.EndUpdate(); UpdateActions(); }
        }

        void UpdateActions()
        {
            Selection s = Selected;
            int page = pages.SelectedIndex;
            bool folders = (page == 1 || page == 5) && scan != null;
            back.Visible = trail.Count != 0;
            back.Enabled = !busy && trail.Count != 0;
            explore.Visible = order.Visible = showAll.Visible = collapsed.Visible = folders;
            explore.Enabled = folders && !busy && s != null;
            order.Enabled = showAll.Enabled = folders && !busy;
            bool writable = !busy && journal != null && s != null && s.Path != null;
            keep.Enabled = writable && MarkFor(s.Path) == "";
            never.Enabled = writable && MarkFor(s.Path) != "Never Delete";
            remove.Enabled = writable && marks.ContainsKey(s.Path);
            swap.Visible = recycle.Visible = page == 4;
            swap.Enabled = !busy && scan != null && s != null && s.Pair != null;
            string reason = swap.Enabled ? Duplicates.BlockReason(s.Pair, marks, scan.Root) : null;
            if (swap.Enabled && !shellEnabled && reason == null) reason = "Review-only session. Recycle Bin actions are disabled.";
            recycle.Enabled = writable && swap.Enabled && reason == null;
            if (page < 0) return;
            string scope = scan == null || page == 7 || page == 8 ? "" :
                scan.Root + "   |   " + list.Items.Count + " rows shown" +
                (page == 4 ? "   |   " + scan.Hashed + " hashed, " + scan.HashSkipped + " skipped comparisons" : "") + "\r\n";
            string guidance = folders ? "Inside: " + Inside(scan.Total) + ". " : "";
            if (scan != null && (page == 0 || page == 1)) guidance += FrameSummary(scan.Total);
            detail.Text = s == null ? scope + guidance + Hints[page] :
                (s.Path == null ? "" : (s.Pair == null ? "" : "Extra: ") + s.Path + "\r\n") + s.Text +
                (reason == null ? "" : "\r\n" + reason);
        }

        bool Confirm(string text)
        {
            return MessageBox.Show(this, text, "Tidy Folder", MessageBoxButtons.YesNo,
                MessageBoxIcon.Warning, MessageBoxDefaultButton.Button2) == DialogResult.Yes;
        }

        void Mark(string action)
        {
            Selection s = Selected;
            if (s == null || s.Path == null || busy || journal == null) return;
            if (action == "Unprotect" && !Confirm("Remove this protection?\r\n" + s.Path)) return;
            if (Log(action, s.Path, "")) Render();
        }

        void RecycleSelected(object sender, EventArgs args)
        {
            Selection s = Selected;
            if (!shellEnabled || busy || scan == null || s == null || s.Pair == null || journal == null) return;
            Pair pair = s.Pair;
            string root = scan.Root;
            if (Duplicates.BlockReason(pair, marks, root) != null) return;
            if (!Confirm("Recheck and send ONLY this extra to the Windows Recycle Bin?\r\n\r\n" +
                pair.Extra.Path + "\r\n\r\nKeep this original:\r\n" + pair.Keeper.Path +
                "\r\n\r\nCancel if either file is synced, managed or needed in place. Recovery is not guaranteed.")) return;
            if (!Log("Requested", pair.Extra.Path, "Keeper: " + pair.Keeper.Path)) return;
            IntPtr window = Handle;
            progress = "Rechecking both files and requesting recycling...";
            Run(delegate {
                string reason = Duplicates.BlockReason(pair, marks, root);
                if (reason != null) throw new IOException(reason);
                Duplicates.WithVerifiedPair(pair, CancellationToken.None, delegate { Recycle.One(pair, window); });
            }, delegate(Exception error) {
                trail.Clear();
                scan = null;
                string result = error == null ? "Recycle confirmed. Scan again for updated results." :
                    "Not confirmed. Inspect the original path and Recycle Bin before proceeding. " + error.Message;
                Log(error == null ? "Recycled" : "Unconfirmed", pair.Extra.Path, result);
                summary.Text = result;
                Render();
                if (error != null) MessageBox.Show(this, result, "Tidy Folder");
            });
        }
    }
}
