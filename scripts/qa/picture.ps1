param([string]$Ffmpeg='ffmpeg.exe',[switch]$SkipBuild,[int]$Width=512)
# Use a fixed frame and fixed quantizer to compare the same decoded content.
$ErrorActionPreference = 'Stop'
$root = (Resolve-Path (Join-Path $PSScriptRoot '../..')).Path
$player = Join-Path $root 'apps/player'
$prior = $env:CINE_PICTURE_DIR
$folder = Join-Path $player ('build/picture-'+[Guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $folder | Out-Null
$env:CINE_PICTURE_DIR = $folder
Push-Location $player
try {
  if ($Width -notin @(512,768,1024)) {throw 'Use 512, 768 or 1024 input width.'}
  $source = Join-Path $root 'packages/ui/assets/isle.webp'
  $reference = Join-Path $folder 'reference.png'
  & $Ffmpeg -hide_banner -loglevel error -nostdin -i $source -vf 'crop=1280:720:892:2,scale=1024:576:flags=lanczos' -frames:v 1 $reference
  if ($LASTEXITCODE) {throw 'Reference generation failed.'}
  & $Ffmpeg -hide_banner -loglevel error -nostdin -loop 1 -framerate 24 -i $reference -vf "scale=${Width}:-2:flags=bicubic" -t 15 -c:v libx264 -preset veryfast -qp 26 -g 1 -pix_fmt yuv420p -an -movflags +faststart (Join-Path $folder 'sample.mp4')
  if ($LASTEXITCODE) {throw 'Fixture generation failed.'}
  if (!$SkipBuild) {
    & flutter build windows --debug --no-pub --target=tool/picture_check.dart
    if ($LASTEXITCODE) {throw 'Native test build failed.'}
  }
  $exe = Join-Path $player 'build/windows/x64/runner/Debug/cineisle.exe'
  $proc = Start-Process -FilePath $exe -WorkingDirectory (Split-Path $exe) -WindowStyle Hidden -PassThru -RedirectStandardOutput (Join-Path $folder 'out.log') -RedirectStandardError (Join-Path $folder 'err.log')
  if (!$proc.WaitForExit(55000)) {
    if ($proc.Path -eq $exe) {Stop-Process -Id $proc.Id -ErrorAction SilentlyContinue}
    throw "Test timed out in $folder"
  }
  $folder
  if ($proc.ExitCode -ne 0) {throw "Playback check exited with $($proc.ExitCode)"}
  $result = Get-Content -LiteralPath (Join-Path $folder 'run.json') -Raw | ConvertFrom-Json
  $result | ConvertTo-Json
  if ($result.ok -ne $true) {throw 'Failed to validate player output.'}
  function Get-FrameSimilarity([string]$first,[string]$second) {
    # Windows PowerShell 5.1 wraps native stderr in error records.
    $ErrorActionPreference = 'Continue'
    $metric = & $Ffmpeg -nostdin -hide_banner -i (Join-Path $folder "$first.png") -i (Join-Path $folder "$second.png") -filter_complex '[0:v]format=yuv444p[a];[1:v]format=yuv444p[b];[a][b]ssim' -f null - 2>&1 | Select-String -Pattern 'SSIM Y:'
    if ($LASTEXITCODE -or $metric.Line -notmatch 'All:([0-9.]+)') {throw 'SSIM calculation failed.'}
    [double]::Parse($Matches[1], [Globalization.CultureInfo]::InvariantCulture)
  }
  $metrics = [ordered]@{
    width = $Width
    originalSSIM = Get-FrameSimilarity 'reference' 'original'
    enhancedSSIM = Get-FrameSimilarity 'reference' 'enhanced'
    restorationSSIM = Get-FrameSimilarity 'original' 'restored'
    effectSSIM = Get-FrameSimilarity 'original' 'enhanced'
  }
  $metrics | ConvertTo-Json
  if ($metrics.effectSSIM -ge .99999 -or $metrics.effectSSIM -lt .9 -or
      $metrics.restorationSSIM -lt .999 -or $metrics.originalSSIM -lt .5) {
    throw 'Blank, unchanged, or unrestored frame.'
  }
} finally {
  $env:CINE_PICTURE_DIR = $prior
  Pop-Location
}
