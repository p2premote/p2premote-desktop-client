param([string]$ApplicationDirectory = 'C:\Program Files\p2pRemote')
$ErrorActionPreference='Stop'
$ProgressPreference='SilentlyContinue'
$source = @'
using System;
using System.Text;
using System.Threading;
using System.Runtime.InteropServices;
using System.Collections.Concurrent;
public static class NativeEvents {
  const string Dll = @"__BRIDGE_DLL__";
  [DllImport(Dll, CallingConvention=CallingConvention.Cdecl)] static extern IntPtr p2premote_events_start(IntPtr directory);
  [DllImport(Dll, CallingConvention=CallingConvention.Cdecl)] static extern IntPtr p2premote_events_next();
  [DllImport(Dll, CallingConvention=CallingConvention.Cdecl)] static extern void p2premote_events_stop();
  [DllImport(Dll, CallingConvention=CallingConvention.Cdecl)] static extern void p2premote_free(IntPtr value);
  public static BlockingCollection<string> Events;
  static Thread reader;
  static string Copy(IntPtr value) {
    int length=0; while (Marshal.ReadByte(value,length)!=0) length++;
    byte[] bytes=new byte[length]; Marshal.Copy(value,bytes,0,length);
    try { return Encoding.UTF8.GetString(bytes); } finally { p2premote_free(value); }
  }
  public static string Start(string directory) {
    Events=new BlockingCollection<string>();
    IntPtr input=Marshal.StringToHGlobalAnsi(directory);
    string result; try { result=Copy(p2premote_events_start(input)); } finally { Marshal.FreeHGlobal(input); }
    reader=new Thread(() => {
      try { while(true) { IntPtr value=p2premote_events_next(); if(value==IntPtr.Zero)break; Events.Add(Copy(value)); } }
      finally { Events.CompleteAdding(); }
    });
    reader.IsBackground=true; reader.Start(); return result;
  }
  public static bool Stop() { p2premote_events_stop(); return reader.Join(3000); }
}
'@
Add-Type -TypeDefinition ($source.Replace('__BRIDGE_DLL__', (Join-Path $ApplicationDirectory 'p2premote_flutter.dll').Replace('"','""')))
function Wait-Frame([scriptblock]$match) {
  $deadline=[DateTime]::UtcNow.AddSeconds(35)
  while ([DateTime]::UtcNow -lt $deadline) {
    $raw=''
    if ([NativeEvents]::Events.TryTake([ref]$raw,1000)) {
      $frame=$raw | ConvertFrom-Json
      if ($frame.kind -eq 'startup_error') { throw "Startup failed: $($frame.data.message)" }
      if (& $match $frame) { return $frame }
    }
  }
  throw 'Timed out waiting for native event'
}
function Start-Events([string]$directory) {
  $result=[NativeEvents]::Start($directory) | ConvertFrom-Json
  if (!$result.ok) { throw $result.error }
}
$folder=$ApplicationDirectory
$wasRunning=(Get-Service p2premote-service).Status -eq 'Running'
try {
  Start-Events $folder
  $initial=Wait-Frame { param($frame) $frame.kind -eq 'status' }
  if (@($initial.data.wgvpn_sessions).Count -gt 0) { throw 'VM has active sessions; lifecycle test must wait' }
  $device=$initial.data.device_id
  $session=$initial.data.service_session_id
  Write-Output 'PASS packaged startup and initial status'
  Stop-Service p2premote-service
  $lost=Wait-Frame { param($frame) $frame.kind -eq 'connection' -and !$frame.data.connected }
  Start-Sleep -Seconds 3
  if ((Get-Service p2premote-service).Status -ne 'Stopped') { throw 'Warm reconnect restarted the stopped service' }
  Write-Output 'PASS disconnect event and warm reconnect preserves stopped service'
  Start-Service p2premote-service
  $connected=Wait-Frame { param($frame) $frame.kind -eq 'connection' -and $frame.data.connected }
  $restored=Wait-Frame { param($frame) $frame.kind -eq 'status' -and $frame.data.device_id -eq $device }
  if ($restored.data.service_session_id -eq $session) { throw 'Service session did not change' }
  Write-Output 'PASS reconnect snapshot and device identity preserved'
  if (![NativeEvents]::Stop()) { throw 'Cancelling events left a blocked reader' }
  Write-Output 'PASS cancellation wakes blocked event reader'
  Stop-Service p2premote-service
  Start-Events $folder
  $cold=Wait-Frame { param($frame) $frame.kind -eq 'status' }
  if ((Get-Service p2premote-service).Status -ne 'Running') { throw 'Cold startup did not start the service' }
  Write-Output 'PASS cold startup starts installed service'
} finally {
  [void][NativeEvents]::Stop()
  if ($wasRunning -and (Get-Service p2premote-service).Status -ne 'Running') { Start-Service p2premote-service }
  if (!$wasRunning -and (Get-Service p2premote-service).Status -eq 'Running') { Stop-Service p2premote-service }
}
