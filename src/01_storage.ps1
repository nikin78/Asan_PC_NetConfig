function Initialize-AsanStorageProbe {
    param([string]$CompilerDirectory)
    if (-not ('AsanStorageBus' -as [type])) {
        $compiler = New-Object System.CodeDom.Compiler.CompilerParameters
        $compiler.CompilerOptions = '/langversion:5'
        $compiler.GenerateInMemory = $true
        if ($CompilerDirectory) { $compiler.TempFiles = [CodeDom.Compiler.TempFileCollection]::new($CompilerDirectory) }
        $source = @'
using System;
using System.Runtime.InteropServices;
using Microsoft.Win32.SafeHandles;

public static class AsanStorageBus
{
    [DllImport("kernel32.dll", CharSet = CharSet.Unicode)]
    private static extern SafeFileHandle CreateFile(string path, uint access, uint share,
        IntPtr security, uint disposition, uint flags, IntPtr template);

    [DllImport("kernel32.dll")]
    private static extern bool DeviceIoControl(SafeFileHandle device, uint control,
        byte[] input, int inputLength, [Out] byte[] output, int outputLength,
        out int transferred, IntPtr overlapped);

    public static SafeFileHandle PinDirectory(string path)
    {
        const uint readAttributes = 0x80;
        const uint shareReadWrite = 3;
        const uint openExisting = 3;
        const uint openDirectoryWithoutFollowingLinks = 0x02200000;
        return CreateFile(path, readAttributes, shareReadWrite, IntPtr.Zero, openExisting,
            openDirectoryWithoutFollowingLinks, IntPtr.Zero);
    }

    public static int Read(string volume)
    {
        const uint queryStorageProperty = 0x002D1400;
        const int busTypeOffset = 28;
        // A zeroed StorageDeviceProperty query requests the standard descriptor.
        byte[] query = new byte[12];
        byte[] descriptor = new byte[4096];
        using (SafeFileHandle handle = CreateFile(volume, 0, 7, IntPtr.Zero, 3, 0, IntPtr.Zero))
        {
            int returned;
            if (handle.IsInvalid || !DeviceIoControl(handle, queryStorageProperty, query, query.Length,
                descriptor, descriptor.Length, out returned, IntPtr.Zero) || returned < busTypeOffset + 4)
                return 0;
            return BitConverter.ToInt32(descriptor, busTypeOffset);
        }
    }
}
'@
        $provider = [Microsoft.CSharp.CSharpCodeProvider]::new()
        try {
            $result = $provider.CompileAssemblyFromSource($compiler, $source)
            if ($result.Errors.HasErrors) { throw ($result.Errors -join [Environment]::NewLine) }
            # Force the in-memory assembly to load before releasing compiler scratch files.
            [void]$result.CompiledAssembly
        } finally {
            $provider.Dispose()
            $compiler.TempFiles.Dispose()
        }
    }
}

function Get-AsanStorageBus {
    param([string]$Root)
    Initialize-AsanStorageProbe
    [AsanStorageBus]::Read(('\\.\' + $Root.TrimEnd('\')))
}
