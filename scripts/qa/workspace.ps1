param([switch]$Preview,[switch]$ContinueAfterFailure)
$ErrorActionPreference='Stop'
$repo=(Resolve-Path (Join-Path $PSScriptRoot '../..')).Path
$results=[System.Collections.Generic.List[string]]::new()
$env:FLUTTER_SUPPRESS_ANALYTICS='true'
$env:DART_SUPPRESS_ANALYTICS='true'
$configuration=Join-Path $repo '.dart_tool/package_config.json'
if(!(Test-Path $configuration)){throw 'Run flutter pub get in apps/player first'}
$packages=(Get-Content $configuration -Raw|ConvertFrom-Json).packages
$testRoot=[Uri](($packages|Where-Object {$_.name -eq 'test'}).rootUri)
$testMain=Join-Path $testRoot.LocalPath 'bin/test.dart'
$dart=(Get-Command dart -ErrorAction Stop | Select-Object -First 1).Source
$flutter=(Get-Command flutter -ErrorAction Stop | Select-Object -First 1).Source
if(Test-Path (Join-Path (Split-Path $flutter) 'cache/dart-sdk/bin/dart.exe')){
  $dart=Join-Path (Split-Path $flutter) 'cache/dart-sdk/bin/dart.exe'
}
function Invoke-CineTest([string]$module,[string]$binary,[string[]]$options){
 Push-Location (Join-Path $repo $module)
 try{
  Write-Host "===== $module $binary ====="
  & $binary @options
  if($LASTEXITCODE){
   $results.Add("$module $binary")
   if(!$ContinueAfterFailure){throw "Failed $module $binary"}
  }
 }finally{Pop-Location}
}
Invoke-CineTest '.' $dart @('analyze')
foreach($name in 'core','plugin_engine','database','downloads'){
 Invoke-CineTest "packages/$name" $dart @("--packages=$configuration",$testMain,'-r','expanded')
}
foreach($module in 'packages/ui','packages/player','apps/player'){
 $options=@('--no-version-check','test','--no-pub','-r','expanded')
 if($module -eq 'packages/ui' -and $Preview){$options+=@('test/shell_test.dart','test/render_preview.dart')}
 if($module -eq 'apps/player' -and $Preview){$options+=@('test','test/render_player.dart')}
 Invoke-CineTest $module $flutter $options
}
if($results.Count -gt 0){throw ($results -join ', ')}
Write-Host 'All workspace checks passed.'
