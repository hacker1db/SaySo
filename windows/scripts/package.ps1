# Puts everything SaySo needs into one folder that runs without an installer or administrator rights.
# Usage: package.ps1 -Exe <sayso.exe> -Fetched <folder made by fetch.ps1> -Out <new folder>
param(
    [Parameter(Mandatory)][string]$Exe,
    [Parameter(Mandatory)][string]$Fetched,
    [Parameter(Mandatory)][string]$Out
)
$ErrorActionPreference = 'Stop'

New-Item -ItemType Directory $Out | Out-Null
Copy-Item $Exe "$Out/SaySo.exe"
Copy-Item "$Fetched/onnxruntime.dll" $Out
$runtime = Get-ChildItem "$Fetched/runtime" -Directory | Select-Object -First 1
Copy-Item "$runtime/LICENSE" "$Out/ONNX-Runtime-LICENSE.txt"
Copy-Item "$runtime/ThirdPartyNotices.txt" "$Out/ONNX-Runtime-ThirdPartyNotices.txt"
Copy-Item "$Fetched/model/NOTICE" "$Out/Phonon-2-NOTICE.txt"

# SaySo and ONNX Runtime need Microsoft's C++ runtime, which a new PC may not have. Microsoft allows shipping these files with
# an app.
$vs = & "${env:ProgramFiles(x86)}/Microsoft Visual Studio/Installer/vswhere.exe" -latest -products * -property installationPath
$crt = Get-ChildItem "$vs/VC/Redist/MSVC/*/x64/Microsoft.VC*.CRT" -Directory | Sort-Object FullName | Select-Object -Last 1
if (-not $crt) { throw 'The Visual C++ runtime files were not found' }
Copy-Item "$crt/msvcp140.dll", "$crt/msvcp140_1.dll", "$crt/vcruntime140.dll", "$crt/vcruntime140_1.dll" $Out

@'
SaySo for Windows (test build)

1. Unzip the whole folder, for example to Documents\SaySo, and start SaySo.exe.
2. Windows may warn that the app is not recognized, because this build is not signed.
3. SaySo asks once to download its speech model: 690 MB from huggingface.co. After that it works offline.
   Each start takes 2 to 10 seconds, depending on the PC. SaySo then says it is ready.
4. Put the cursor where you want the text.
   - Hold Right Ctrl, talk, and let go. Or:
   - Double-tap Right Ctrl, talk, and tap it once to finish.
   Click the dark bar at the bottom of the screen to cancel.

The SaySo icon near the clock has the settings: another key, custom words, and starting with Windows.

SaySo turns the microphone on when you press Right Ctrl, so that it does not miss your first word. If the press was not a
dictation, it throws the recording away. On a Bluetooth headset this can interrupt your music. The Right Shift setting waits
until you have held the key for 0.4 seconds, so start talking when the bar appears.

It needs a 64-bit Intel or AMD PC with Windows 10 or 11 and about 1.5 GB of free memory. English only.

To remove SaySo: turn off "Start with Windows" in its menu, quit it, then delete this folder and %LOCALAPPDATA%\SaySo.
If something goes wrong, %LOCALAPPDATA%\SaySo\SaySo.log has timings and errors. It never contains what you said.

Speech model: Phonon-2 by Fermion Research, from Parakeet TDT 0.6B v3 by NVIDIA, converted to ONNX by Tiyuvta (CC-BY-4.0).
'@ | Set-Content "$Out/README.txt" -Encoding utf8
