param([string]$Ffmpeg='ffmpeg.exe',[switch]$SkipBuild)
# Only locally generated silent test inputs. Never start the user's player.
$ErrorActionPreference='Stop'
$player=(Resolve-Path (Join-Path $PSScriptRoot '../../apps/player')).Path
$exe=Join-Path $player 'build\windows\x64\runner\Debug\cineisle.exe'
$prevFolder=$env:CINE_CHECK_DIR
$prevQueue=$env:CINE_FROM_QUEUE
Push-Location $player
try {
  if(!$SkipBuild){
    flutter --no-version-check build windows --debug --no-pub --target=tool/progressive_check.dart
    if($LASTEXITCODE){throw 'Build failed'}
  }
  if(!(Select-String -LiteralPath windows/flutter/ephemeral/generated_config.cmake -Pattern 'FLUTTER_TARGET=tool/progressive_check.dart')){throw 'Wrong diagnostic target'}
  foreach($mode in 'player','queue'){
    $root=Join-Path $player ('build\stream-'+[guid]::NewGuid().ToString('N'))
    $inputDir=Join-Path $root 'input'
    $null=New-Item -ItemType Directory -Path $inputDir
    & $Ffmpeg -nostdin -hide_banner -loglevel error -f lavfi -i 'testsrc2=size=480x270:rate=24' -an -t 24 -c:v libx264 -pix_fmt yuv420p -g 24 -sc_threshold 0 -f hls -hls_time 1 -hls_list_size 0 -hls_segment_filename "$inputDir\part%02d.ts" "$inputDir\index.m3u8"
    if($LASTEXITCODE){throw 'Could not generate test video'}
    $env:CINE_CHECK_DIR=$root
    $env:CINE_FROM_QUEUE=if($mode -eq 'queue'){'1'}else{'0'}
    $probe=Start-Process -FilePath $exe -WorkingDirectory (Split-Path $exe) -WindowStyle Hidden -PassThru -RedirectStandardOutput "$root\out.log" -RedirectStandardError "$root\err.log"
    $deadline=[DateTime]::UtcNow.AddSeconds(52)
    $report=Join-Path $root 'stream-check.json'
    while(!(Test-Path -LiteralPath $report) -and !$probe.HasExited -and [DateTime]::UtcNow -lt $deadline){Start-Sleep -Milliseconds 200}
    if(!$probe.WaitForExit(4500) -and $probe.Path -eq $exe){Stop-Process -Id $probe.Id -ErrorAction SilentlyContinue}
    if(!(Test-Path -LiteralPath $report)){throw "Missing stream report for $mode"}
    $answer=Get-Content -LiteralPath $report -Raw|ConvertFrom-Json
    $answer | ConvertTo-Json -Compress
    if(!$answer.ok -or $answer.partsAtFirstFrame -ne 8 -or $answer.partsTotal -ne 24){throw "Streaming check failed for $mode"}
  }
}finally{
  $env:CINE_CHECK_DIR=$prevFolder
  $env:CINE_FROM_QUEUE=$prevQueue
  Pop-Location
}
