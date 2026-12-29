# Optional helper for hosts without Windows Developer Mode.
# Only ordinary package-cache junctions inside the generated build directory.
param([switch]$Offline)
$ErrorActionPreference='Stop'
$original=$env:FLUTTER_WINDOWS
Push-Location (Join-Path $PSScriptRoot '../apps/player')
try{
 $env:FLUTTER_WINDOWS='false'
 $opts=@('--no-version-check','pub','get')
 if($Offline){$opts+='--offline'}
 & flutter @opts
 if($LASTEXITCODE){throw 'Dependency setup failed'}
$cache=if($env:PUB_CACHE){$env:PUB_CACHE}else{Join-Path $env:LOCALAPPDATA 'Pub\Cache'}
$cache=(Resolve-Path (Join-Path $cache 'hosted\pub.dev')).Path
$plugins=(Get-Content -LiteralPath '.flutter-plugins-dependencies' -Raw|ConvertFrom-Json).plugins.windows
$dir=Join-Path $PWD 'windows\flutter\ephemeral\.plugin_symlinks'
New-Item -Path $dir -ItemType Directory -Force|Out-Null
foreach($plugin in $plugins){
 if($plugin.name -notmatch '^[a-z][a-z0-9_]+$'){throw 'Unsupported plugin name'}
 $target=(Resolve-Path -LiteralPath $plugin.path).Path.TrimEnd('\')
 if((Split-Path $target -Parent) -ne $cache -or !(Split-Path $target -Leaf).StartsWith($plugin.name+'-')){throw "Non-hosted package: $($plugin.name)"}
 $dest=Join-Path $dir $plugin.name
 if(!(Test-Path -LiteralPath $dest)){New-Item -ItemType Junction -Path $dest -Target $target | Out-Null}
}
"$($plugins.Count) generated plugin directories are ready."

 $env:FLUTTER_WINDOWS='true'
 & flutter --no-version-check pub get --offline
 if($LASTEXITCODE){throw 'Flutter plugin registration failed'}
}finally{
 $env:FLUTTER_WINDOWS=$original
 Pop-Location
}
