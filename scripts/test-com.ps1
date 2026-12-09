#Requires -Version 5.1
<#
.SYNOPSIS
    Activates the Breyta Shell class factory through COM.

.DESCRIPTION
    Calls CoCreateInstance for IID_IUnknown on the registered CLSID. Success
    proves that DllGetClassObject and IClassFactory::CreateInstance work and that
    the DLL can be loaded by a COM client.

    Requires the per-user registration from dev-register.ps1, or the sparse MSIX
    installation (which registers the same CLSID).
#>
[CmdletBinding()]
param()

$ErrorActionPreference = "Stop"
Set-StrictMode -Version Latest

Add-Type -TypeDefinition @"
using System;
using System.Runtime.InteropServices;

public static class BreytaComProbe
{
    [DllImport("ole32.dll")]
    private static extern int CoInitializeEx(IntPtr reserved, uint apartment);

    [DllImport("ole32.dll")]
    private static extern void CoUninitialize();

    [DllImport("ole32.dll")]
    private static extern int CoCreateInstance(
        ref Guid clsid, IntPtr outer, uint clsContext, ref Guid iid, out IntPtr instance);

    public static int Activate(Guid clsid)
    {
        Guid iidUnknown = new Guid("00000000-0000-0000-C000-000000000046");
        IntPtr instance = IntPtr.Zero;

        // COINIT_APARTMENTTHREADED = 0x2; S_OK = 0, S_FALSE = 1.
        int hr = CoInitializeEx(IntPtr.Zero, 0x2);
        bool uninitialize = hr >= 0;

        try
        {
            // CLSCTX_INPROC_SERVER = 0x1
            hr = CoCreateInstance(ref clsid, IntPtr.Zero, 0x1, ref iidUnknown, out instance);
            return hr;
        }
        finally
        {
            if (instance != IntPtr.Zero)
            {
                Marshal.Release(instance);
            }
            if (uninitialize)
            {
                CoUninitialize();
            }
        }
    }
}
"@

$clsid = [Guid]"48342635-2425-407A-A39E-0D6D13B5FFD8"
$hr = [BreytaComProbe]::Activate($clsid)

if ($hr -eq 0) {
    Write-Host "PASS: the class factory created an object for $clsid."
    exit 0
}

Write-Host ("FAIL: CoCreateInstance returned 0x{0:X8}." -f $hr)
Write-Host "Check that dev-register.ps1 ran, that the DLL path is correct, and that the build matches this machine's architecture."
exit 1
