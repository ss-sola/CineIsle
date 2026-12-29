# Windows only. Runs the existing hidden WinForms self-test with a local,
# silent MP4. Does not open an external media source or launch a GUI window.
[CmdletBinding()]
param(
    [string]$VlcHome = $env:VLC_HOME,
    [string]$Ffmpeg = $env:CINE_FFMPEG
)
$ErrorActionPreference = 'Stop'
if ([Environment]::OSVersion.Platform -ne 'Win32NT') {
    throw 'This smoke test requires 64-bit Windows.'
}
if (!$VlcHome) { $VlcHome = 'D:\desk\vlc' }
if (!(Test-Path -LiteralPath (Join-Path $VlcHome 'libvlc.dll') -PathType Leaf)) {
    throw 'Pass -VlcHome pointing to an existing 32-bit VLC 3 installation.'
}
if (!$Ffmpeg) {
    $bin = Get-Command ffmpeg.exe -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($bin) { $Ffmpeg = $bin.Source }
}
if (!$Ffmpeg -or !(Test-Path -LiteralPath $Ffmpeg -PathType Leaf)) {
    throw 'Pass -Ffmpeg pointing to an existing ffmpeg.exe.'
}
$hostPath = Join-Path $env:SystemRoot 'SysWOW64\WindowsPowerShell\v1.0\powershell.exe'
$scriptPath = (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..\direct-play\cinema.ps1')).Path
$artifacts = Join-Path $PSScriptRoot 'build'
New-Item -ItemType Directory -Path $artifacts -Force | Out-Null
$clip = Join-Path $artifacts ('silent-' + [guid]::NewGuid().ToString('N') + '.mp4')
$oldVlc = $env:VLC_HOME
try {
    $env:VLC_HOME = (Resolve-Path -LiteralPath $VlcHome).Path
    & $Ffmpeg -nostdin -hide_banner -loglevel error -f lavfi -i 'color=c=0x193b4a:s=480x270:r=25' -t 12 -an -c:v libx264 -pix_fmt yuv420p -movflags +faststart -n $clip
    if ($LASTEXITCODE -ne 0) { throw 'Failed to generate local silent MP4.' }
    $log = & $hostPath -NoLogo -NoProfile -NonInteractive -File $scriptPath -LocalTestClip $clip
    if ($LASTEXITCODE -ne 0 -or ($log -join ' ') -notmatch 'PASS silent VLC frames') {
        throw 'The local VLC test did not report successful decode and fullscreen episode switching.'
    }
    Write-Output $log
} finally {
    $env:VLC_HOME = $oldVlc
    if (Test-Path -LiteralPath $clip -PathType Leaf) { Remove-Item -LiteralPath $clip }
}
