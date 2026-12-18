// Win32 operations that Erlang's portable file interface does not expose.
using System;
using System.Globalization;
using System.IO;
using System.Runtime.InteropServices;
using System.Security.AccessControl;
using System.Security.Principal;
using Microsoft.Win32.SafeHandles;

internal static class Storage
{
    private const int Exists = 11, Missing = 12, Denied = 13, IoError = 14;

    private static int Main(string[] args)
    {
        try
        {
            if (args.Length != 2 && args.Length != 3) return IoError;
            string path = NormalPath(args[1]);
            switch (args[0])
            {
                case "directory": AssertPrivate(path, true); return 0;
                case "file": AssertPrivate(path, false); return 0;
                case "mkdir": return MakeDirectory(path);
                case "id": return Identity(path);
                case "publish":
                case "replace":
                case "publish-dir":
                    if (args.Length != 3) return IoError;
                    return Publish(path, NormalPath(args[2]), args[0]);
                default: return IoError;
            }
        }
        catch (FileNotFoundException) { return Missing; }
        catch (DirectoryNotFoundException) { return Missing; }
        catch (UnauthorizedAccessException) { return Denied; }
        catch { return IoError; }
    }

    private static string NormalPath(string path)
    {
        path = Path.GetFullPath(path);
        if (path.Length < 3 || path[1] != ':' || path[2] != '\\' || path.IndexOf(':', 2) >= 0)
            throw new UnauthorizedAccessException();
        string root = Path.GetPathRoot(path);
        var volume = new DriveInfo(root);
        if (volume.DriveType != DriveType.Fixed || !volume.DriveFormat.Equals("NTFS", StringComparison.OrdinalIgnoreCase))
            throw new UnauthorizedAccessException();
        for (string part = path; !string.IsNullOrEmpty(part); part = Path.GetDirectoryName(part))
        {
            FileAttributes? attributes = Attributes(part);
            if (attributes.HasValue && (attributes.Value & FileAttributes.ReparsePoint) != 0)
                throw new UnauthorizedAccessException();
        }
        return path;
    }

    private static FileAttributes? Attributes(string path)
    {
        try { return File.GetAttributes(path); }
        catch (FileNotFoundException) { return null; }
        catch (DirectoryNotFoundException) { return null; }
    }

    private static void AssertPrivate(string path, bool directory)
    {
        if (((File.GetAttributes(path) & FileAttributes.Directory) != 0) != directory)
            throw new UnauthorizedAccessException();
        using (WindowsIdentity identity = WindowsIdentity.GetCurrent())
        {
            FileSystemSecurity acl = directory
                ? (FileSystemSecurity)new DirectoryInfo(path).GetAccessControl()
                : new FileInfo(path).GetAccessControl();
            string sid = identity.User.Value;
            if (acl.GetOwner(typeof(SecurityIdentifier)).Value != sid) throw new UnauthorizedAccessException();
            foreach (FileSystemAccessRule ace in acl.GetAccessRules(true, true, typeof(SecurityIdentifier)))
                if (ace.AccessControlType == AccessControlType.Allow &&
                    ace.IdentityReference.Value != sid &&
                    ace.IdentityReference.Value != "S-1-5-18" &&
                    ace.IdentityReference.Value != "S-1-5-32-544") throw new UnauthorizedAccessException();
        }
    }

    private static int MakeDirectory(string path)
    {
        if (Attributes(path).HasValue) return Exists;
        string parent = Path.GetDirectoryName(path);
        if (parent == null || !Directory.Exists(parent)) return Missing;
        AssertPrivate(parent, true);
        using (WindowsIdentity identity = WindowsIdentity.GetCurrent())
        {
            var acl = new DirectorySecurity();
            acl.SetOwner(identity.User);
            acl.SetAccessRuleProtection(true, false);
            foreach (SecurityIdentifier sid in new[] { identity.User, new SecurityIdentifier("S-1-5-18") })
                acl.AddAccessRule(new FileSystemAccessRule(sid, FileSystemRights.FullControl,
                    InheritanceFlags.ContainerInherit | InheritanceFlags.ObjectInherit,
                    PropagationFlags.None, AccessControlType.Allow));
            new DirectoryInfo(path).Create(acl);
        }
        AssertPrivate(path, true);
        return 0;
    }

    private static int Identity(string path)
    {
        using (var stream = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete))
        {
            ByHandle info;
            if (!GetFileInformationByHandle(stream.SafeFileHandle, out info)) return IoError;
            Console.WriteLine(string.Format(CultureInfo.InvariantCulture, "{0:x8}{1:x8}{2:x8}",
                info.VolumeSerial, info.IndexHigh, info.IndexLow));
            return 0;
        }
    }

    private static int Publish(string source, string target, string operation)
    {
        if (String.Equals(source, target, StringComparison.OrdinalIgnoreCase) ||
            !String.Equals(Path.GetDirectoryName(source), Path.GetDirectoryName(target), StringComparison.OrdinalIgnoreCase))
            return Denied;
        bool directory = operation == "publish-dir";
        AssertPrivate(source, directory);
        if (operation == "replace" && Attributes(target).HasValue)
            AssertPrivate(target, false);
        uint flags = 0x8; // MOVEFILE_WRITE_THROUGH, never MOVEFILE_COPY_ALLOWED.
        if (operation == "replace") flags |= 0x1; // MOVEFILE_REPLACE_EXISTING.
        if (MoveFileEx(source, target, flags)) return 0;
        int code = Marshal.GetLastWin32Error();
        if (code == 80 || code == 183) return Exists;
        if (code == 2 || code == 3) return Missing;
        if (code == 5 || code == 32 || code == 33) return Denied;
        return IoError;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct ByHandle
    {
        public uint Attributes;
        public System.Runtime.InteropServices.ComTypes.FILETIME Creation, LastAccess, LastWrite;
        public uint VolumeSerial, SizeHigh, SizeLow, Links, IndexHigh, IndexLow;
    }
    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern bool GetFileInformationByHandle(SafeFileHandle file, out ByHandle info);
    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    private static extern bool MoveFileEx(string oldPath, string newPath, uint flags);
}
