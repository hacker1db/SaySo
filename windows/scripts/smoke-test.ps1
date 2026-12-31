#Requires -Version 7
# Starts the packaged app with an already downloaded model, waits until it is ready, then holds Right Ctrl as a user would. The
# test machine has no microphone, so the app must say so. That proves the DLLs load and the key reaches the microphone code.
param(
    [Parameter(Mandatory)][string]$App,
    [Parameter(Mandatory)][string]$Model
)
$ErrorActionPreference = 'Stop'

$data = Join-Path ([IO.Path]::GetTempPath()) "sayso-smoke-$PID"
New-Item -ItemType Directory "$data/SaySo" | Out-Null
Copy-Item $Model "$data/SaySo/model" -Recurse
$log = "$data/SaySo/SaySo.log"

function Wait-Log([string]$Pattern, [int]$Seconds) {
    $end = (Get-Date).AddSeconds($Seconds)
    while ((Get-Date) -lt $end) {
        if ((Test-Path $log) -and (Select-String -Path $log -Pattern $Pattern -Quiet)) { return }
        if ($process.HasExited) { throw "SaySo quit with code $($process.ExitCode)" }
        Start-Sleep -Milliseconds 200
    }
    throw "SaySo did not log '$Pattern' within $Seconds s"
}

Add-Type -Namespace Win32 -Name Keys -MemberDefinition @'
[DllImport("user32.dll")] public static extern void keybd_event(byte key, byte scan, uint flags, System.UIntPtr extra);
'@
$rightCtrl = 0xA3; $extended = 1; $up = 2

$env:LOCALAPPDATA = $data
$process = Start-Process "$App/SaySo.exe" -PassThru
try {
    Wait-Log 'SaySo is ready' 60
    [Win32.Keys]::keybd_event($rightCtrl, 0x1D, $extended, [UIntPtr]::Zero)
    Start-Sleep -Milliseconds 1000
    [Win32.Keys]::keybd_event($rightCtrl, 0x1D, $extended -bor $up, [UIntPtr]::Zero)
    Wait-Log 'microphone' 15
} finally {
    if (Test-Path $log) { Get-Content $log }
    if (-not $process.HasExited) { Stop-Process $process }
}
