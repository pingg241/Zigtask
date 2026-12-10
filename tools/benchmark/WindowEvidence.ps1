# The observer never focuses, resizes, sends input or reads window titles.
if ('ZigtaskBenchmark.WindowProbe' -as [type]) { return }
Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;

namespace ZigtaskBenchmark {
    public static class TokenProbe {
        private const uint ProcessQueryLimitedInformation = 0x1000;
        private const uint TokenQuery = 0x0008;
        private const int TokenElevation = 20;

        [DllImport("kernel32.dll")]
        private static extern IntPtr OpenProcess(uint access, bool inherit, uint processId);
        [DllImport("kernel32.dll")]
        [return: MarshalAs(UnmanagedType.Bool)]
        private static extern bool CloseHandle(IntPtr handle);
        [DllImport("advapi32.dll")]
        [return: MarshalAs(UnmanagedType.Bool)]
        private static extern bool OpenProcessToken(IntPtr process, uint access, out IntPtr token);
        [DllImport("advapi32.dll")]
        [return: MarshalAs(UnmanagedType.Bool)]
        private static extern bool GetTokenInformation(IntPtr token, int kind, out uint value, uint size, out uint written);

        // This reads an elevation flag only and never requests additional privileges.
        public static int ReadElevation(uint processId) {
            var process = OpenProcess(ProcessQueryLimitedInformation, false, processId);
            if (process == IntPtr.Zero) return -1;
            try {
                if (!OpenProcessToken(process, TokenQuery, out IntPtr token)) return -1;
                try {
                    if (!GetTokenInformation(token, TokenElevation, out uint value, sizeof(uint), out uint written) ||
                        written != sizeof(uint)) return -1;
                    return value == 0 ? 0 : 1;
                } finally { CloseHandle(token); }
            } finally { CloseHandle(process); }
        }
    }

    public static class WindowProbe {
        [StructLayout(LayoutKind.Sequential)]
        private struct Rect { public int Left, Top, Right, Bottom; }

        [DllImport("user32.dll")]
        private static extern IntPtr GetForegroundWindow();
        [DllImport("user32.dll")]
        private static extern uint GetWindowThreadProcessId(IntPtr hwnd, out uint pid);
        [DllImport("user32.dll")]
        [return: MarshalAs(UnmanagedType.Bool)]
        private static extern bool GetClientRect(IntPtr hwnd, out Rect rect);
        [DllImport("user32.dll")]
        [return: MarshalAs(UnmanagedType.Bool)]
        private static extern bool IsIconic(IntPtr hwnd);
        [DllImport("user32.dll")]
        private static extern uint GetDpiForWindow(IntPtr hwnd);

        public sealed class Sample {
            public readonly IntPtr Handle;
            public readonly int Width, Height;
            public readonly uint Dpi;
            internal Sample(IntPtr handle, int width, int height, uint dpi) {
                Handle = handle; Width = width; Height = height; Dpi = dpi;
            }
        }

        public static Sample ReadForeground(uint wantedPid) {
            if (wantedPid == 0) return null;
            var window = GetForegroundWindow();
            if (window == IntPtr.Zero || IsIconic(window)) return null;
            if (GetWindowThreadProcessId(window, out uint pid) == 0 || pid != wantedPid) return null;
            if (!GetClientRect(window, out Rect bounds)) return null;
            uint dpi = GetDpiForWindow(window);
            int width = bounds.Right - bounds.Left, height = bounds.Bottom - bounds.Top;
            if (width <= 0 || height <= 0 || dpi == 0 || GetForegroundWindow() != window) return null;
            return new Sample(window, width, height, dpi);
        }
    }
}
'@
