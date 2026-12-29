param(
 [ValidateSet('yhdmtv','mutedm','cycani')][string]$Source='yhdmtv',
 [ValidateRange(1,28)][int]$Episode=1,
 [ValidateSet(1,2)][int]$Line=1,
 [switch]$Probe
)
$ErrorActionPreference='Stop'
$index=@{yhdmtv=1;mutedm=2;cycani=0}[$Source]
if($Line -eq 2 -and $Source -ne 'mutedm'){throw 'Only mutedm has two lines'}
$dist=Join-Path $env:USERPROFILE '.agents\skills\browse\dist'
$node=(Get-Command node.exe -CommandType Application | Select-Object -First 1).Source
$env:CINE_BROWSE=Join-Path $dist 'browse.exe'
$env:PLAYWRIGHT_BROWSERS_PATH=Join-Path $env:LOCALAPPDATA 'ms-playwright'
$env:CINE_PLAY=if($Probe){'0'}else{'1'}
$jobPath=Join-Path $env:TEMP ('cineisle-'+[Guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $jobPath | Out-Null
$env:BROWSE_STATE_FILE=Join-Path $jobPath 'session.json'
$serverProcess=Start-Process -FilePath $node -ArgumentList ('"'+(Join-Path $dist 'server-node.mjs')+'"') -WindowStyle Hidden -PassThru
try{
 Start-Sleep -Milliseconds 1600
 & $node (Join-Path $PSScriptRoot 'runner.mjs') "$index$(':')$($Line-1)$(':')$Episode"
 $code=$LASTEXITCODE
}finally{
 if(!$serverProcess.HasExited){Stop-Process -Id $serverProcess.Id -ErrorAction SilentlyContinue}
}
exit $code


