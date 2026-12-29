param(
 [ValidateRange(1,5000)][int]$Count=28,
 [ValidateRange(1,5000)][int]$Initial=1,
 [string]$DisplayTitle='CineIsle',
 [string]$LocalTestClip
)
$ErrorActionPreference='Stop'
$root=if($env:VLC_HOME){$env:VLC_HOME}else{'D:\desk\vlc'}
if(!(Test-Path -LiteralPath "$root\libvlc.dll")){throw 'Set VLC_HOME to the VLC 3 directory.'}
$env:VLC_PLUGIN_PATH=Join-Path $root plugins
Add-Type -AssemblyName System.Windows.Forms,System.Drawing
$src=Get-Content -LiteralPath (Join-Path $PSScriptRoot 'CinemaWindow.cs') -Raw -Encoding utf8
Add-Type -TypeDefinition $src -ReferencedAssemblies System.Windows.Forms,System.Drawing,System.Core
if($LocalTestClip){
 [CinemaWindow]::SelfTest($root,(Resolve-Path -LiteralPath $LocalTestClip).Path)
}else{
 if($Initial -gt $Count){throw 'Unknown episode'}
 [CinemaWindow]::Run($root,$Count,$DisplayTitle,$Initial)
}
