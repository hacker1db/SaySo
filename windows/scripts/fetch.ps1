# Downloads ONNX Runtime and one Phonon-2 encoder into -Out, checking every file against its pinned SHA-256.
# Files that are already there and match are kept. Usage: fetch.ps1 -Bench <sayso-bench.exe> -Out <folder> -Encoder int8
param(
    [Parameter(Mandatory)][string]$Bench,
    [Parameter(Mandatory)][string]$Out,
    [ValidateSet('int8', 'exact')][string]$Encoder = 'int8'
)
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'   # the progress bar makes Invoke-WebRequest many times slower

$RuntimeVersion = '1.32.0'
$RuntimeSha256 = 'aaa1d04fcf86bd31e84b90bc0cbde80e632bd0720dcc5d8ba05c4fe45c09d127'

function Get-Pinned([string]$Url, [string]$Path, [string]$Sha256) {
    if ((Test-Path $Path) -and (Get-FileHash $Path -Algorithm SHA256).Hash -eq $Sha256) { return }
    $partial = "$Path.partial"
    Invoke-WebRequest $Url -OutFile $partial -MaximumRetryCount 3 -RetryIntervalSec 5
    $actual = (Get-FileHash $partial -Algorithm SHA256).Hash
    if ($actual -ne $Sha256) { Remove-Item $partial; throw "$Url failed its checksum: got $actual" }
    Move-Item $partial $Path -Force
}

New-Item -ItemType Directory -Force "$Out/model" | Out-Null

$zip = "$Out/onnxruntime.zip"
Get-Pinned "https://github.com/microsoft/onnxruntime/releases/download/v$RuntimeVersion/onnxruntime-win-x64-$RuntimeVersion.zip" $zip $RuntimeSha256
Expand-Archive $zip "$Out/runtime" -Force
Copy-Item "$Out/runtime/onnxruntime-win-x64-$RuntimeVersion/lib/onnxruntime.dll" "$Out/onnxruntime.dll" -Force

$files = & $Bench files $Encoder
if ($LASTEXITCODE -ne 0) { throw 'sayso-bench could not list the model files' }
foreach ($line in $files) {
    $sha, $bytes, $name, $url = $line -split ' '
    Get-Pinned $url "$Out/model/$name" $sha
}
