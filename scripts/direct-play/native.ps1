param([switch]$Probe)
$ErrorActionPreference='Stop'
$root=if($env:VLC_HOME){$env:VLC_HOME}else{'D:\desk\vlc'}
if(!(Test-Path -LiteralPath "$root\libvlc.dll")){throw 'Set VLC_HOME to VLC 3 directory'}
$env:VLC_PLUGIN_PATH=Join-Path $root plugins
Add-Type -AssemblyName System.Windows.Forms
Add-Type -Name VLC -Namespace Cine -MemberDefinition @"
[DllImport("kernel32.dll",CharSet=CharSet.Unicode)] public static extern bool SetDllDirectory(string path);
[DllImport("libvlc",CallingConvention=CallingConvention.Cdecl)] public static extern IntPtr libvlc_new(int n,[MarshalAs(UnmanagedType.LPArray,ArraySubType=UnmanagedType.LPStr)]string[] args);
[DllImport("libvlc",CallingConvention=CallingConvention.Cdecl)] public static extern IntPtr libvlc_media_new_location(IntPtr i,string url);
[DllImport("libvlc",CallingConvention=CallingConvention.Cdecl)] public static extern IntPtr libvlc_media_player_new_from_media(IntPtr m);
[DllImport("libvlc",CallingConvention=CallingConvention.Cdecl)] public static extern void libvlc_media_player_set_hwnd(IntPtr p,IntPtr h);
[DllImport("libvlc",CallingConvention=CallingConvention.Cdecl)] public static extern int libvlc_media_player_play(IntPtr p);
[DllImport("libvlc",CallingConvention=CallingConvention.Cdecl)] public static extern int libvlc_media_player_get_state(IntPtr p);
[DllImport("libvlc",CallingConvention=CallingConvention.Cdecl)] public static extern long libvlc_media_player_get_time(IntPtr p);
[DllImport("libvlc",CallingConvention=CallingConvention.Cdecl)] public static extern void libvlc_media_player_set_time(IntPtr p,long m);
[DllImport("libvlc",CallingConvention=CallingConvention.Cdecl)] public static extern void libvlc_media_player_pause(IntPtr p);
[DllImport("libvlc",CallingConvention=CallingConvention.Cdecl)] public static extern uint libvlc_media_player_has_vout(IntPtr p);
[DllImport("libvlc",CallingConvention=CallingConvention.Cdecl)] public static extern void libvlc_media_player_stop(IntPtr p);
[DllImport("libvlc",CallingConvention=CallingConvention.Cdecl)] public static extern void libvlc_media_player_release(IntPtr p);
[DllImport("libvlc",CallingConvention=CallingConvention.Cdecl)] public static extern void libvlc_media_release(IntPtr m);
[DllImport("libvlc",CallingConvention=CallingConvention.Cdecl)] public static extern void libvlc_release(IntPtr i);
"@
$payload=[Console]::In.ReadToEnd() | ConvertFrom-Json
if($payload.kind -ne 'media' -or $payload.url -notmatch '^https://(v\.cdnlz14\.com|3ee59f732c9ba3662a3f6c18b60061d3\.r2\.cloudflarestorage\.com)/'){exit 16}
if(![Cine.VLC]::SetDllDirectory($root)){exit 10}
$opts=@('--quiet','--no-video-title-show','--network-caching=900')
if($Probe){$opts+=@('--no-audio','--vout=dummy')}
$i=[Cine.VLC]::libvlc_new($opts.Length,$opts)
if($i -eq [IntPtr]::Zero){exit 11}
$m=[Cine.VLC]::libvlc_media_new_location($i,$payload.url)
if($m -eq [IntPtr]::Zero){exit 12}
$p=[Cine.VLC]::libvlc_media_player_new_from_media($m)
[Cine.VLC]::libvlc_media_release($m)
if($p -eq [IntPtr]::Zero){exit 13}
$ok=$false
try {
 if(!$Probe){
  $w=New-Object System.Windows.Forms.Form
  $w.Width=1080
  $w.Height=640
  $w.Text='CineIsle   |   Space: pause   Left/Right: seek   Esc: close'
  $w.Add_KeyDown({switch($_.KeyCode.ToString()){
   'Escape' {$w.Close()}
   'Space' {[Cine.VLC]::libvlc_media_player_pause($p)}
   'Left' {[Cine.VLC]::libvlc_media_player_set_time($p,[Math]::Max(0L,[Cine.VLC]::libvlc_media_player_get_time($p)-10000))}
   'Right' {[Cine.VLC]::libvlc_media_player_set_time($p,[Cine.VLC]::libvlc_media_player_get_time($p)+10000)}
  }})
  $w.Show()
  [Cine.VLC]::libvlc_media_player_set_hwnd($p,$w.Handle)
 }
 $timer=[Diagnostics.Stopwatch]::StartNew()
 if([Cine.VLC]::libvlc_media_player_play($p) -ne 0){exit 14}
 while($Probe -or $w.Visible){
  if(!$Probe){[Windows.Forms.Application]::DoEvents()}
  if([Cine.VLC]::libvlc_media_player_get_state($p) -ge 5){break}
  if(!$ok -and [Cine.VLC]::libvlc_media_player_has_vout($p) -gt 0 -and [Cine.VLC]::libvlc_media_player_get_time($p) -gt 0){
    $ok=$true
    "VLC video output + clock $($timer.ElapsedMilliseconds) ms"
    if($Probe){break}
  }
  if(!$ok -and $timer.ElapsedMilliseconds -gt 25000){break}
  Start-Sleep -Milliseconds 60
 }
}finally{
 [Cine.VLC]::libvlc_media_player_stop($p)
 [Cine.VLC]::libvlc_media_player_release($p)
 [Cine.VLC]::libvlc_release($i)
 if($w){$w.Dispose()}
}
if(!$ok){exit 15}
