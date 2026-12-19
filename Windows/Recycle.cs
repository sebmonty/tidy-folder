using System;
using System.IO;
using System.Runtime.InteropServices;

namespace TidyFolder
{
    // Native COM vtable order. Unused slots are never invoked.
    [ComImport, Guid("947AAB5F-0A5C-4C13-B4D6-4BF7836FC9F8"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface IFileOperation
    {
        void Advise(IntPtr sink, out uint cookie);
        void Unadvise(uint cookie);
        void SetOperationFlags(uint flags);
        void SetProgressMessage(IntPtr message);
        void SetProgressDialog(IntPtr dialog);
        void SetProperties(IntPtr props);
        void SetOwnerWindow(IntPtr window);
        void ApplyPropertiesToItem(IntPtr item);
        void ApplyPropertiesToItems(IntPtr items);
        void RenameItem(IntPtr item, IntPtr name, IntPtr sink);
        void RenameItems(IntPtr items, IntPtr name);
        void MoveItem(IntPtr item, IntPtr folder, IntPtr name, IntPtr sink);
        void MoveItems(IntPtr items, IntPtr folder);
        void CopyItem(IntPtr item, IntPtr folder, IntPtr name, IntPtr sink);
        void CopyItems(IntPtr items, IntPtr folder);
        void DeleteItem(IShellItem item, IProgressSink sink);
        void DeleteItems(IntPtr items);
        void NewItem(IntPtr folder, uint flags, IntPtr name, IntPtr template, IntPtr sink);
        void PerformOperations();
        void GetAnyOperationsAborted([MarshalAs(UnmanagedType.Bool)] out bool aborted);
    }

    [ComImport, Guid("43826D1E-E718-42EE-BC55-A1E261C37BFE"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    public interface IShellItem
    {
        void BindToHandler(IntPtr ctx, IntPtr handler, IntPtr iid, IntPtr result);
        void GetParent(out IShellItem parent);
        void GetDisplayName(uint kind, [MarshalAs(UnmanagedType.LPWStr)] out string name);
    }

    [ComVisible(true), Guid("04B0F1A7-9490-44BC-96E1-4296A31252E2"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    public interface IProgressSink
    {
        [PreserveSig] int StartOperations();
        [PreserveSig] int FinishOperations(int result);
        [PreserveSig] int PreRenameItem(uint f, IntPtr i, IntPtr n);
        [PreserveSig] int PostRenameItem(uint f, IntPtr i, IntPtr n, int r, IntPtr created);
        [PreserveSig] int PreMoveItem(uint f, IntPtr i, IntPtr d, IntPtr n);
        [PreserveSig] int PostMoveItem(uint f, IntPtr i, IntPtr d, IntPtr n, int r, IntPtr created);
        [PreserveSig] int PreCopyItem(uint f, IntPtr i, IntPtr d, IntPtr n);
        [PreserveSig] int PostCopyItem(uint f, IntPtr i, IntPtr d, IntPtr n, int r, IntPtr created);
        [PreserveSig] int PreDeleteItem(uint flags, IShellItem item);
        [PreserveSig] int PostDeleteItem(uint flags, IShellItem item, int result, IntPtr created);
        [PreserveSig] int PreNewItem(uint f, IntPtr d, IntPtr n);
        [PreserveSig] int PostNewItem(uint f, IntPtr d, IntPtr n, IntPtr t, uint a, int r, IntPtr created);
        [PreserveSig] int UpdateProgress(uint total, uint done);
        [PreserveSig] int ResetTimer();
        [PreserveSig] int PauseTimer();
        [PreserveSig] int ResumeTimer();
    }

    [ComVisible(true), ClassInterface(ClassInterfaceType.None)]
    public sealed class Recycle : IProgressSink
    {
        const int Abort = unchecked((int)0x80004004);
        const uint RecyclePossible = 0x80;
        const uint RecycleOnDelete = 0x80000, EarlyFailure = 0x100000, NoErrorUI = 0x400,
            AllowUndo = 0x40, Silent = 4, WantNukeWarning = 0x4000;
        readonly Pair pair;
        bool attempted, allowed, completed;

        Recycle(Pair selected) { pair = selected; }

        [DllImport("shell32.dll", CharSet = CharSet.Unicode, PreserveSig = false, ExactSpelling = true)]
        static extern void SHCreateItemFromParsingName(string path, IntPtr context, ref Guid iid, out IShellItem item);

        internal static void One(Pair pair, IntPtr window)
        {
            var sink = new Recycle(pair);
            Guid iid = typeof(IShellItem).GUID;
            IShellItem item;
            SHCreateItemFromParsingName(pair.Extra.Path, IntPtr.Zero, ref iid, out item);
            try
            {
                var type = Type.GetTypeFromCLSID(new Guid("3AD05575-8857-4850-9277-11B85BDB8E09"), true);
                var op = (IFileOperation)Activator.CreateInstance(type);
                try
                {
                    op.SetOwnerWindow(window);
                    op.SetOperationFlags(RecycleOnDelete | AllowUndo | EarlyFailure | NoErrorUI | Silent | WantNukeWarning);
                    op.DeleteItem(item, sink);
                    op.PerformOperations();
                    bool aborted;
                    op.GetAnyOperationsAborted(out aborted);
                    if (aborted || !sink.completed) throw new IOException("Windows did not confirm recycling.");
                }
                finally { Marshal.ReleaseComObject(op); }
            }
            finally { Marshal.ReleaseComObject(item); }
        }

        // Veto any retry, different item or shell proposal without the recycle flag.
        public int PreDeleteItem(uint flags, IShellItem item)
        {
            if (attempted || (flags & RecyclePossible) == 0) return Abort;
            attempted = true;
            try
            {
                string path;
                item.GetDisplayName(0x80058000, out path);
                if (!String.Equals(path, pair.Extra.Path, StringComparison.Ordinal) ||
                    !pair.Extra.Matches(Disk.Inspect(path, true)) ||
                    !pair.Keeper.Matches(Disk.Inspect(pair.Keeper.Path, true))) return Abort;
                Disk.NoExtraStreams(path);
                allowed = true;
                return 0;
            }
            catch { return Abort; }
        }

        public int PostDeleteItem(uint flags, IShellItem item, int result, IntPtr created)
        {
            completed = allowed && result == 0 && (flags & RecyclePossible) != 0 && created != IntPtr.Zero;
            return 0;
        }

        public int StartOperations() { return 0; }
        public int FinishOperations(int result) { return 0; }
        public int PreRenameItem(uint f, IntPtr i, IntPtr n) { return Abort; }
        public int PostRenameItem(uint f, IntPtr i, IntPtr n, int r, IntPtr c) { return 0; }
        public int PreMoveItem(uint f, IntPtr i, IntPtr d, IntPtr n) { return Abort; }
        public int PostMoveItem(uint f, IntPtr i, IntPtr d, IntPtr n, int r, IntPtr c) { return 0; }
        public int PreCopyItem(uint f, IntPtr i, IntPtr d, IntPtr n) { return Abort; }
        public int PostCopyItem(uint f, IntPtr i, IntPtr d, IntPtr n, int r, IntPtr c) { return 0; }
        public int PreNewItem(uint f, IntPtr d, IntPtr n) { return Abort; }
        public int PostNewItem(uint f, IntPtr d, IntPtr n, IntPtr t, uint a, int r, IntPtr c) { return 0; }
        public int UpdateProgress(uint total, uint done) { return 0; }
        public int ResetTimer() { return 0; }
        public int PauseTimer() { return 0; }
        public int ResumeTimer() { return 0; }
    }
}
