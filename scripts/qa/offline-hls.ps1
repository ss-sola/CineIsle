param([string]$Ffmpeg='ffmpeg.exe', [switch]$SkipBuild)
# Generate our own silent video and random fixture key. No third-party media or
# credentials are involved. Run the two phases in separate Windows processes.
$ErrorActionPreference='Stop'
$player=(Resolve-Path (Join-Path $PSScriptRoot '../../apps/player')).Path
$previous=$env:CINE_CHECK_DIR
$root=Join-Path $player ('build\offline-hls-'+[guid]::NewGuid().ToString('N'))
$source=Join-Path $root 'input'
$exe=Join-Path $player 'build\windows\x64\runner\Debug\cineisle.exe'
function Invoke-CineIsleHlsCheck([string]$phase) {
  $probe=Start-Process -FilePath $exe -WorkingDirectory (Split-Path $exe) -WindowStyle Hidden -PassThru -RedirectStandardOutput "$root\$phase-out.log" -RedirectStandardError "$root\$phase-err.log"
  $deadline=[DateTime]::UtcNow.AddSeconds(60)
  $file=Join-Path $root "$phase.json"
  while(!(Test-Path -LiteralPath $file) -and !$probe.HasExited -and [DateTime]::UtcNow -lt $deadline){Start-Sleep -Milliseconds 250}
  if(!$probe.WaitForExit(3500) -and $probe.Path -eq $exe){Stop-Process -Id $probe.Id -ErrorAction SilentlyContinue}
  if(!(Test-Path -LiteralPath $file)){throw "Missing test report for $phase"}
  $result=Get-Content -LiteralPath $file -Raw|ConvertFrom-Json
  $result|ConvertTo-Json -Compress
  if(!$result.ok){throw "Offline HLS check failed during $phase"}
}

$null=New-Item -ItemType Directory -Path $source
$env:CINE_CHECK_DIR=$root
Push-Location $player
try {
  if(!$SkipBuild){
    flutter build windows --debug --no-pub --target=tool/offline_hls_check.dart
    if($LASTEXITCODE){throw 'Build failed'}
  }
  if(!(Select-String -LiteralPath windows/flutter/ephemeral/generated_config.cmake -Pattern 'FLUTTER_TARGET=tool/offline_hls_check.dart')){throw 'Wrong native test target'}
  & $Ffmpeg -nostdin -hide_banner -loglevel error -f lavfi -i 'testsrc2=size=480x270:rate=24' -an -t 12 -c:v libx264 -pix_fmt yuv420p -g 24 -sc_threshold 0 -f hls -hls_time 1 -start_number 41 -hls_list_size 0 -hls_segment_filename "$source\part%04d.ts" "$source\index.m3u8"
  if($LASTEXITCODE){throw 'Could not generate silent fixture'}
  # Test implicit sequence IVs, a clear interval, then a different test key
  # with a fixed IV. Operate only on brand-new synthetic testsrc2 segments.
  $list=[Collections.Generic.List[string]]::new()
  $cipher=[Security.Cryptography.Aes]::Create()
  try {
    $cipher.KeySize=128
    $cipher.Mode=[Security.Cryptography.CipherMode]::CBC
    $cipher.Padding=[Security.Cryptography.PaddingMode]::PKCS7
    $counter=41
    foreach($line in Get-Content "$source\index.m3u8") {
      if($line -like '#EXTINF:*') {
        if($counter -eq 41) {
          $cipher.GenerateKey()
          [IO.File]::WriteAllBytes("$source\fixture.key", $cipher.Key)
          $list.Add('#EXT-X-KEY:METHOD=AES-128,URI="fixture.key"')
        } elseif($counter -eq 45) {
          $list.Add('#EXT-X-KEY:METHOD=NONE')
        } elseif($counter -eq 47) {
          $cipher.GenerateKey()
          $cipher.GenerateIV()
          [IO.File]::WriteAllBytes("$source\fixture2.key", $cipher.Key)
          $iv=([BitConverter]::ToString($cipher.IV)).Replace('-','')
          $list.Add('#EXT-X-KEY:METHOD=AES-128,URI="fixture2.key",IV=0x'+$iv)
        }
      } elseif($line -match '^part([0-9]{4})\.ts$') {
        if([int]$Matches[1] -ne $counter){throw 'Unexpected fixture part'}
        if($counter -lt 45 -or $counter -ge 47) {
          if($counter -lt 45) {
            $iv=New-Object byte[] 16
            $iv[15]=[byte]$counter
            $cipher.IV=$iv
          }
          $bytes=[IO.File]::ReadAllBytes("$source\$line")
          $enc=$cipher.CreateEncryptor()
          try{[IO.File]::WriteAllBytes("$source\$line",$enc.TransformFinalBlock($bytes,0,$bytes.Length))}finally{$enc.Dispose()}
        }
        $counter++
      }
      $list.Add($line)
    }
    if($counter -ne 53){throw 'Unexpected sample duration'}
    [IO.File]::WriteAllLines("$source\index.m3u8",$list,[Text.UTF8Encoding]::new($false))
  }finally{$cipher.Dispose()}
  Invoke-CineIsleHlsCheck 'save'
  if((Resolve-Path -LiteralPath $source).Path -ne "$root\input" -or (Get-Item -LiteralPath $source).LinkType){throw 'Unexpected fixture directory'}
  Rename-Item -LiteralPath $source -NewName 'withheld'
  Invoke-CineIsleHlsCheck 'play'
}finally{
  $env:CINE_CHECK_DIR=$previous
  Pop-Location
}
