# Speaks fixed sentences into 16 kHz mono WAV files with the Windows voice, and writes each sentence next to its file, so the benchmark needs no recordings of anyone.
param([Parameter(Mandatory)][string]$Out)
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Speech

$short = 'Please move the budget meeting to Thursday.'
$typical = 'Can you send the project update to the design team today? I also want to review the budget before the meeting on Thursday.'
$clips = [ordered]@{
    short   = $short
    typical = $typical
    medium  = "$typical The new office opens in March, and we still need to order twelve desks and a printer. $short"
    long    = (@("$typical The new office opens in March, and we still need to order twelve desks and a printer.") * 2) -join ' '
}

New-Item -ItemType Directory -Force $Out | Out-Null
$format = New-Object System.Speech.AudioFormat.SpeechAudioFormatInfo(16000, 'Sixteen', 'Mono')
foreach ($name in $clips.Keys) {
    $voice = New-Object System.Speech.Synthesis.SpeechSynthesizer
    $voice.SetOutputToWaveFile("$Out/$name.wav", $format)
    $voice.Speak($clips[$name])
    $voice.Dispose()
    Set-Content "$Out/$name.txt" $clips[$name] -NoNewline -Encoding ascii
}
