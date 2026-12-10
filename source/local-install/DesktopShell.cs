using System;
using System.Runtime.InteropServices;
using System.Runtime.InteropServices.ComTypes;
using System.Text;

namespace CodexDreamSkin
{
    [StructLayout(LayoutKind.Sequential)]
    internal struct PropertyKey
    {
        public Guid Format;
        public uint Id;
    }

    [StructLayout(LayoutKind.Explicit, Size = 24)]
    internal struct PropertyValue
    {
        [FieldOffset(0)] public ushort Type;
        [FieldOffset(8)] public IntPtr Pointer;
    }

    [ComImport, Guid("886D8EEB-8CF2-4446-8D02-CDBA1DBDCF99")]
    [InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    internal interface IPropertyStore
    {
        void GetCount(out uint count);
        void GetAt(uint index, out PropertyKey key);
        void GetValue(ref PropertyKey key, out PropertyValue value);
        void SetValue(ref PropertyKey key, ref PropertyValue value);
        void Commit();
    }

    [ComImport, Guid("00021401-0000-0000-C000-000000000046")]
    internal class ShellLink { }

    public static class DesktopShell
    {
        private static readonly Guid AppProperties = new Guid("9F4C2855-9F79-4B39-A8D0-E1D42DE1D5F3");

        [DllImport("shell32.dll")]
        private static extern int SHGetPropertyStoreForWindow(IntPtr window, ref Guid type, out IPropertyStore store);

        [DllImport("ole32.dll")]
        private static extern int PropVariantClear(ref PropertyValue value);

        [DllImport("user32.dll")]
        private static extern bool IsIconic(IntPtr window);

        [DllImport("user32.dll")]
        private static extern bool IsWindowVisible(IntPtr window);

        [DllImport("user32.dll")]
        private static extern bool ShowWindowAsync(IntPtr window, int command);

        [DllImport("user32.dll")]
        private static extern bool SetForegroundWindow(IntPtr window);

        [DllImport("user32.dll")]
        private static extern IntPtr GetForegroundWindow();

        [DllImport("user32.dll")]
        private static extern bool BringWindowToTop(IntPtr window);

        [DllImport("user32.dll")]
        private static extern IntPtr SetActiveWindow(IntPtr window);

        [DllImport("user32.dll")]
        private static extern bool AttachThreadInput(uint attach, uint attachTo, bool attachState);

        private delegate bool EnumWindow(IntPtr window, IntPtr state);

        [DllImport("user32.dll")]
        private static extern bool EnumWindows(EnumWindow callback, IntPtr state);

        [DllImport("user32.dll")]
        private static extern uint GetWindowThreadProcessId(IntPtr window, out uint processId);

        [DllImport("user32.dll", CharSet = CharSet.Unicode)]
        private static extern int GetWindowText(IntPtr window, StringBuilder text, int capacity);

        public static IntPtr FindWindow(int processId)
        {
            var window = IntPtr.Zero;
            EnumWindows(delegate(IntPtr candidate, IntPtr state)
            {
                uint owner;
                GetWindowThreadProcessId(candidate, out owner);
                if (owner != processId) return true;
                var title = new StringBuilder(64);
                GetWindowText(candidate, title, title.Capacity);
                if (title.ToString() != "ChatGPT" && title.ToString() != "Codex") return true;
                window = candidate;
                return false;
            }, IntPtr.Zero);
            return window;
        }

        private static void Set(IPropertyStore store, uint id, string text)
        {
            var key = new PropertyKey { Format = AppProperties, Id = id };
            var value = new PropertyValue { Type = 31, Pointer = Marshal.StringToCoTaskMemUni(text) };
            try { store.SetValue(ref key, ref value); }
            finally { PropVariantClear(ref value); }
        }

        private static string GetId(IPropertyStore store)
        {
            var key = new PropertyKey { Format = AppProperties, Id = 5 };
            PropertyValue value;
            store.GetValue(ref key, out value);
            try { return value.Type == 31 ? Marshal.PtrToStringUni(value.Pointer) : null; }
            finally { PropVariantClear(ref value); }
        }

        public static string SetShortcutId(string path, string id)
        {
            var link = new ShellLink();
            try
            {
                var file = (IPersistFile)link;
                var store = (IPropertyStore)link;
                file.Load(path, 2);
                Set(store, 5, id);
                store.Commit();
                file.Save(path, true);
                file.Load(path, 0);
                return GetId(store);
            }
            finally { Marshal.ReleaseComObject(link); }
        }

        public static string SetWindowId(IntPtr window, string id, string launchCommand, string icon, string displayResource)
        {
            var type = typeof(IPropertyStore).GUID;
            IPropertyStore store;
            Marshal.ThrowExceptionForHR(SHGetPropertyStoreForWindow(window, ref type, out store));
            try
            {
                Set(store, 2, launchCommand);
                Set(store, 3, icon);
                if (!string.IsNullOrEmpty(displayResource)) Set(store, 4, displayResource);
                Set(store, 5, id);
                return GetId(store);
            }
            finally { Marshal.ReleaseComObject(store); }
        }

        // Both Store windows advertise the same native notification icon. Each
        // managed desktop has its own icon before we remove the native one.
        [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
        private struct NotificationIconData
        {
            public uint Size;
            public IntPtr Window;
            public uint Id, Flags, Callback;
            public IntPtr Icon;
            [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 128)]
            public string Tooltip;
            public uint State, StateMask;
            [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 256)]
            public string Info;
            public uint Version;
            [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 64)]
            public string InfoTitle;
            public uint InfoFlags;
            public Guid Guid;
            public IntPtr BalloonIcon;
        }

        [DllImport("shell32.dll", CharSet = CharSet.Unicode)]
        private static extern bool Shell_NotifyIcon(uint message, ref NotificationIconData data);

        [DllImport("user32.dll", CharSet = CharSet.Unicode)]
        private static extern int GetClassName(IntPtr window, StringBuilder text, int capacity);

        private static readonly Guid NativeCodexTrayId = new Guid("e5768d8b-6936-4f45-b1ad-4c5fb414cb35");

        public static void RemoveNativeTrayIcon(int processId)
        {
            EnumWindows(delegate(IntPtr candidate, IntPtr state)
            {
                uint owner;
                GetWindowThreadProcessId(candidate, out owner);
                if (owner != processId) return true;
                var name = new StringBuilder(80);
                GetClassName(candidate, name, name.Capacity);
                if (name.ToString() != "OwlElectron_NotifyIconHostWindow") return true;

                var data = new NotificationIconData
                {
                    Size = (uint)Marshal.SizeOf(typeof(NotificationIconData)),
                    Window = candidate,
                    Flags = 0x20, // NIF_GUID
                    Guid = NativeCodexTrayId
                };
                Shell_NotifyIcon(2, ref data); // NIM_DELETE
                return false;
            }, IntPtr.Zero);
        }

        public static void Focus(IntPtr window)
        {
            if (IsIconic(window)) ShowWindowAsync(window, 9);
            else ShowWindowAsync(window, 5);
            // A hidden Electron window belongs to another thread. Attach to the
            // foreground thread so the restore is allowed to take focus.
            uint owner;
            uint foreground = GetWindowThreadProcessId(GetForegroundWindow(), out owner);
            uint target = GetWindowThreadProcessId(window, out owner);
            bool attached = false;
            if (foreground != 0 && foreground != target)
            {
                attached = AttachThreadInput(foreground, target, true);
            }
            try
            {
                BringWindowToTop(window);
                SetForegroundWindow(window);
                SetActiveWindow(window);
            }
            finally
            {
                if (attached) AttachThreadInput(foreground, target, false);
            }
        }

        public static bool IsIconicState(IntPtr window) { return IsIconic(window); }

        public static bool IsVisible(IntPtr window) { return IsWindowVisible(window); }
    }
}
