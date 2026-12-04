param(
    [string]$Executable = 'C:\Program Files\p2pRemote\p2premote.exe',
    [int]$Rounds = 5,
    [string]$Results = "$env:TEMP\p2premote-relaunch-results.json"
)
$ErrorActionPreference = 'Stop'
if ([Diagnostics.Process]::GetCurrentProcess().SessionId -eq 0) {
    throw 'Run this test in the signed-in Windows desktop session.'
}
Add-Type @'
using System;
using System.Runtime.InteropServices;
public class RelaunchWindow {
    [DllImport("user32.dll")] public static extern bool IsWindow(IntPtr window);
    [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr window);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern IntPtr GetProp(IntPtr window, string name);
    [DllImport("user32.dll")] public static extern IntPtr SendMessageTimeout(IntPtr window, uint message, UIntPtr wparam, IntPtr lparam, uint flags, uint timeout, out UIntPtr result);
}
'@
$serviceIds = @((Get-Process p2premote-service).Id)
$measurements = @()
for ($round = 1; $round -le $Rounds; $round++) {
    if (!(Get-Process p2premote -ErrorAction SilentlyContinue)) { Start-Process $Executable }
    # Leave the event subscription idle before shutting down the engine.
    Start-Sleep -Seconds 8
    $clients = @(Get-Process p2premote -ErrorAction SilentlyContinue)
    if ($clients.Count -ne 1) { throw "Expected one interface, found $($clients.Count)" }
    $old = $clients[0]
    $window = $old.MainWindowHandle
    $watch = [Diagnostics.Stopwatch]::StartNew()
    Start-Process $Executable -ArgumentList '--quit'
    while (!$old.HasExited -and [RelaunchWindow]::IsWindow($window) -and
        [RelaunchWindow]::GetProp($window, 'p2pRemote.Closing') -eq [IntPtr]::Zero) {
        if ($watch.Elapsed.TotalSeconds -gt 3) { throw 'Quit did not begin within three seconds' }
        Start-Sleep -Milliseconds 5
    }
    # Launch while the previous engine may still be releasing its instance lock.
    Start-Process $Executable
    if (!$old.WaitForExit(5000)) { throw 'Old interface remained alive after quit' }
    $exitMs = [Math]::Round($watch.Elapsed.TotalMilliseconds)
    $visibleMs = $null
    while ($watch.Elapsed.TotalSeconds -lt 10) {
        $clients = @(Get-Process p2premote -ErrorAction SilentlyContinue)
        if ($clients.Count -eq 1 -and $clients[0].Id -ne $old.Id) {
            $window = $clients[0].MainWindowHandle
            $reply = [UIntPtr]::Zero
            if ($window -ne 0 -and [RelaunchWindow]::IsWindowVisible($window) -and
                [RelaunchWindow]::SendMessageTimeout($window, 0, [UIntPtr]::Zero, [IntPtr]::Zero, 2, 200, [ref]$reply) -ne [IntPtr]::Zero) {
                $visibleMs = [Math]::Round($watch.Elapsed.TotalMilliseconds)
                break
            }
        }
        Start-Sleep -Milliseconds 25
    }
    if ($null -eq $visibleMs) { throw 'Replacement interface did not show a responsive window' }
    1..5 | ForEach-Object { Start-Process $Executable }
    Start-Sleep -Seconds 1
    $clients = @(Get-Process p2premote -ErrorAction SilentlyContinue)
    if ($clients.Count -ne 1) { throw "Repeated launches left $($clients.Count) interface processes" }
    $currentServiceIds = @((Get-Process p2premote-service).Id)
    if (Compare-Object $serviceIds $currentServiceIds) { throw 'Quitting the interface changed the background service process' }
    $measurements += [pscustomobject]@{Round=$round;OldProcessExitMs=$exitMs;ResponsiveWindowMs=$visibleMs;InterfaceProcesses=$clients.Count;ServiceUnchanged=$true}
    $measurements | ConvertTo-Json | Set-Content -LiteralPath $Results
}
$measurements | Format-Table
