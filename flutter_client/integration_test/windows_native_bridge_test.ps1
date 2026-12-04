param(
    [string]$ApplicationRoot = 'C:\Program Files\p2pRemote',
    [string]$WorkDirectory = 'C:\p2premote-test\native-bridge'
)
$ErrorActionPreference = 'Stop'
New-Item -ItemType Directory -Path $WorkDirectory -Force | Out-Null
foreach ($name in @('p2premote_flutter.dll', 'p2premote-wg.dll', 'wintun.dll')) {
    Copy-Item -LiteralPath (Join-Path $ApplicationRoot $name) -Destination $WorkDirectory -Force
}
$hostExe = Join-Path $WorkDirectory 'bridge-host.exe'
if (Test-Path -LiteralPath $hostExe) { Remove-Item -LiteralPath $hostExe }
$hostSource = @'
using System;
using System.Runtime.InteropServices;
using System.Text;
public static class BridgeHost {
    [DllImport("p2premote_flutter.dll", CallingConvention=CallingConvention.Cdecl)]
    private static extern IntPtr p2premote_command(byte[] request);
    [DllImport("p2premote_flutter.dll", CallingConvention=CallingConvention.Cdecl)]
    private static extern void p2premote_free(IntPtr response);
    public static int Main() {
        Console.InputEncoding = Encoding.UTF8;
        Console.OutputEncoding = new UTF8Encoding(false);
        IntPtr response = p2premote_command(Encoding.UTF8.GetBytes(Console.In.ReadToEnd() + "\0"));
        try {
            int length = 0;
            while (Marshal.ReadByte(response, length) != 0) length++;
            byte[] bytes = new byte[length];
            Marshal.Copy(response, bytes, 0, length);
            Console.Write(Encoding.UTF8.GetString(bytes));
        } finally { p2premote_free(response); }
        return 0;
    }
}
'@
$sourceFile = Join-Path $WorkDirectory 'bridge-host.cs'
Set-Content -LiteralPath $sourceFile -Value $hostSource -Encoding UTF8
& "$env:WINDIR\Microsoft.NET\Framework64\v4.0.30319\csc.exe" /nologo /target:exe /platform:x64 "/out:$hostExe" $sourceFile
if ($LASTEXITCODE -ne 0) { throw 'Cannot compile the native bridge test host' }
$OutputEncoding = New-Object Text.UTF8Encoding($false)
function Invoke-Bridge($name, $content) {
    $request = @{ t = $name }
    if ($null -ne $content) { $request.c = $content }
    $raw = ($request | ConvertTo-Json -Compress -Depth 8) | & $hostExe | Out-String
    try { $envelope = $raw | ConvertFrom-Json -ErrorAction Stop } catch { throw 'Invalid native bridge envelope' }
    if ($envelope.error) { throw $envelope.error }
    try { $reply = $envelope.response | ConvertFrom-Json -ErrorAction Stop } catch { throw 'Invalid native command response' }
    if (!$reply.c.ok) { throw 'Native command failed' }
    return $reply.c.data
}
foreach ($invite in @("设备代码: ABC123`n临时密码: 123456", "Device code: ABC123`nTemporary password: 123456")) {
    $parsed = Invoke-Bridge 'ParseInviteInfo' @{ input = $invite }
    if ($parsed.deviceCode -ne 'ABC123' -or $parsed.temporaryPassword -ne '123456') {
        throw 'Native invitation parsing did not preserve the copied credentials'
    }
}
$registry = [Microsoft.Win32.Registry]::CurrentUser.OpenSubKey('Software\Microsoft\Windows\CurrentVersion\Run', $true)
$previous = @{}
foreach ($name in @('p2premote', 'p2premote-notifier')) { $previous[$name] = $registry.GetValue($name, $null) }
$previous | ConvertTo-Json | Set-Content -LiteralPath (Join-Path $WorkDirectory 'startup-before.json') -Encoding UTF8
$settings = Invoke-Bridge 'GetLoginPreferences' $null
$service = Get-Service p2premote-service
$previousStartType = $service.StartType
$wasRunning = $service.Status -eq 'Running'
try {
    $null = Invoke-Bridge 'SetAutoStart' @{ enabled = $false }
    if ($registry.GetValue('p2premote', $null)) { throw 'Disabled startup entry still exists' }
    if ((Invoke-Bridge 'GetLoginPreferences' $null).auto_start) { throw 'Disabled startup preference was not saved' }
    if ((Invoke-Bridge 'GetBackgroundService' $null).enabled) { throw 'Service startup was not disabled' }
    $null = Invoke-Bridge 'SetAutoStart' @{ enabled = $true }
    if ($registry.GetValue('p2premote', $null) -ne ('"' + $hostExe + '"')) { throw 'Startup entry does not point to its calling executable' }
    if (!(Invoke-Bridge 'GetLoginPreferences' $null).auto_start) { throw 'Enabled startup preference was not saved' }
    $state = Invoke-Bridge 'GetBackgroundService' $null
    if (!$state.enabled -or $state.running -ne $wasRunning) { throw 'Startup change altered the running service state' }
    $env:P2PREMOTE_SERVICE_LOG_DIR = Join-Path $ApplicationRoot 'data\logs'
    $archive = Join-Path $WorkDirectory 'logs.zip'
    $count = Invoke-Bridge 'ExportLogs' @{ destination = $archive }
    if ($count -lt 1 -or !(Test-Path -LiteralPath $archive)) { throw 'Native log export did not produce an archive' }
    $result = [pscustomobject]@{ FfiInvitationParsingPassed = $true; FfiStartupPassed = $true; RunningServicePreserved = $true; ExportedLogs = $count }
} finally {
    try { $null = Invoke-Bridge 'SetAutoStart' @{ enabled = [bool]$settings.auto_start } } finally {
        foreach ($name in $previous.Keys) {
            if ($null -eq $previous[$name]) { $registry.DeleteValue($name, $false) }
            else { $registry.SetValue($name, $previous[$name], [Microsoft.Win32.RegistryValueKind]::String) }
        }
        Set-Service p2premote-service -StartupType $previousStartType
        $registry.Dispose()
    }
}
$result | ConvertTo-Json
