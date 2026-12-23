using System.ComponentModel;
using System.Runtime.InteropServices;
using System.Security.Principal;

namespace PleaseTweakWindows.Services;

// Tweaks that write per-user settings (HKCU) change the profile of the account the app runs as. When UAC asks for
// another administrator's credentials, that is not the account the person is signed in with.
public static class SessionUserChecker
{
    private const int WtsUserName = 5;
    private const int WtsDomainName = 7;

    public static string? GetMismatchMessage()
    {
        try
        {
            using var identity = WindowsIdentity.GetCurrent();
            var current = identity.Name;
            var interactive = GetInteractiveAccount();
            return AreDifferentAccounts(current, interactive)
                ? $"This app runs as {current}, but {interactive} is signed in. Per-user tweaks (current-user registry settings) change {current}'s profile, not {interactive}'s. Start the app from {interactive}'s own administrator account to tweak that profile."
                : null;
        }
        catch (Exception ex) when (ex is Win32Exception or InvalidOperationException or DllNotFoundException or EntryPointNotFoundException)
        {
            return null;
        }
    }

    internal static bool AreDifferentAccounts(string? current, string? interactive)
    {
        if (string.IsNullOrWhiteSpace(current) || string.IsNullOrWhiteSpace(interactive))
            return false;
        return !string.Equals(current.Trim(), interactive.Trim(), StringComparison.OrdinalIgnoreCase);
    }

    private static string? GetInteractiveAccount()
    {
        using var process = System.Diagnostics.Process.GetCurrentProcess();
        var session = (uint)process.SessionId;
        var user = Query(session, WtsUserName);
        var domain = Query(session, WtsDomainName);
        if (string.IsNullOrEmpty(user))
            return null;
        return string.IsNullOrEmpty(domain) ? user : $"{domain}\\{user}";
    }

    private static string? Query(uint session, int infoClass)
    {
        if (!WTSQuerySessionInformation(IntPtr.Zero, session, infoClass, out var buffer, out _))
            return null;
        try
        {
            return Marshal.PtrToStringUni(buffer);
        }
        finally
        {
            WTSFreeMemory(buffer);
        }
    }

    [DllImport("wtsapi32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    [DefaultDllImportSearchPaths(DllImportSearchPath.System32)]
    private static extern bool WTSQuerySessionInformation(IntPtr server, uint sessionId, int infoClass, out IntPtr buffer, out uint bytes);

    [DllImport("wtsapi32.dll")]
    [DefaultDllImportSearchPaths(DllImportSearchPath.System32)]
    private static extern void WTSFreeMemory(IntPtr memory);
}
