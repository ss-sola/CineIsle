param([string]$Ffmpeg='ffmpeg.exe',[switch]$SkipBuild,[switch]$VerifyHeadphones,[switch]$VerifyFloating)
# Exercise the real media_kit video texture on Windows, without changing Release.
$ErrorActionPreference='Stop'
$root=(Resolve-Path (Join-Path $PSScriptRoot '../..')).Path
$player=Join-Path $root 'apps/player'
$prior=$env:CINE_CHECK_DIR
$previousRouteCheck=$env:CINE_CHECK_ROUTE
$previousFloatingCheck=$env:CINE_CHECK_FLOAT
if($VerifyHeadphones -and $VerifyFloating){throw 'Choose one diagnostic per launch'}
$env:CINE_CHECK_FLOAT=if($VerifyFloating){'1'}else{'0'}
$env:CINE_CHECK_ROUTE=if($VerifyHeadphones){'1'}else{'0'}
$env:CINE_CHECK_DIR=Join-Path $player ('build\local-frame-'+[Guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $env:CINE_CHECK_DIR|Out-Null
Push-Location $player
try{
 & $Ffmpeg -hide_banner -loglevel error -nostdin -f lavfi -i 'testsrc2=size=640x360:rate=25' -t 10 -pix_fmt yuv420p -c:v libx264 -an -movflags +faststart (Join-Path $env:CINE_CHECK_DIR 'sample.mp4')
 if($LASTEXITCODE){throw 'Unable to generate silent fixture.'}
 if(!$SkipBuild){
  & flutter build windows --debug --no-pub --target=tool/native_frame_check.dart
  if($LASTEXITCODE){throw 'Native test build failed'}
 }
 $exe=Join-Path $player 'build/windows/x64/runner/Debug/cineisle.exe'
 $report=Join-Path $env:CINE_CHECK_DIR 'frame-check.json'
 $proc=Start-Process -FilePath $exe -WindowStyle Hidden -WorkingDirectory (Split-Path $exe) -PassThru -RedirectStandardOutput (Join-Path $env:CINE_CHECK_DIR 'out.log') -RedirectStandardError (Join-Path $env:CINE_CHECK_DIR 'err.log')
 if(!$proc.WaitForExit(45000)){
  if($proc.Path -eq $exe){Stop-Process -Id $proc.Id -ErrorAction SilentlyContinue}
 }
 if(!(Test-Path -LiteralPath $report)){throw "No local playback report in $env:CINE_CHECK_DIR"}
 $result=Get-Content -LiteralPath $report -Raw|ConvertFrom-Json
 $result
 if($result.ok -ne $true){throw 'Native first-frame check failed'}
 if($VerifyFloating -and $result.stage -ne 'floating-playback'){throw 'Floating playback not verified'}
 if($VerifyHeadphones -and $result.stage -ne 'native-frame-and-simulated-loss'){
  throw 'Expected real decoder pause and resume checks'
 }
}finally{
 $env:CINE_CHECK_DIR=$prior
 $env:CINE_CHECK_ROUTE=$previousRouteCheck
 $env:CINE_CHECK_FLOAT=$previousFloatingCheck
 Pop-Location
}
