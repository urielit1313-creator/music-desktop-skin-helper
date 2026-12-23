# MusicSkin helper — tiny local server the wallpaper talks to (http://localhost:47800)
# Gives the wallpaper what Wallpaper Engine can't: media controls, shuffle, seek, volume,
# opening songs on Spotify / YouTube Music / SoundCloud…, YouTube music-video lookup and a search box.
# Listens on localhost only. Run hidden via start-helper.vbs.

$ErrorActionPreference = 'Continue'
$ProgressPreference = 'SilentlyContinue'   # makes Invoke-WebRequest ~10x faster on PS 5.1
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
$Port = 47800
$Root = $PSScriptRoot

# single instance
$mutex = New-Object System.Threading.Mutex($false, 'Global\MusicSkinHelper47800')
if (-not $mutex.WaitOne(0)) { exit }

# small diary in %LOCALAPPDATA%\MusicSkin\helper.log (kept under ~200 KB): why it stopped, if it ever does
$LogFile = Join-Path $env:LOCALAPPDATA 'MusicSkin\helper.log'
function Write-Log($m) {
  try {
    $null = New-Item -ItemType Directory -Force (Split-Path $LogFile)
    if ((Test-Path -LiteralPath $LogFile) -and (Get-Item -LiteralPath $LogFile).Length -gt 200KB) {
      $keep = Get-Content -LiteralPath $LogFile -Tail 300 -Encoding UTF8; Set-Content -LiteralPath $LogFile -Value $keep -Encoding UTF8
    }
    Add-Content -LiteralPath $LogFile -Value ("{0:yyyy-MM-dd HH:mm:ss} [{1}] {2}" -f (Get-Date), $PID, $m) -Encoding UTF8
  } catch {}
}
Write-Log 'ayudante iniciado'

Add-Type -AssemblyName System.Runtime.WindowsRuntime
Add-Type -AssemblyName System.Windows.Forms, System.Drawing
Add-Type @"
using System; using System.Runtime.InteropServices;
public static class MSKeys {
  [DllImport("user32.dll")] static extern void keybd_event(byte k, byte s, uint f, UIntPtr e);
  public static void Press(byte k){ keybd_event(k,0,0,UIntPtr.Zero); keybd_event(k,0,2,UIntPtr.Zero); }
}
// Is a game / video / browser running fullscreen on any monitor? (the wallpaper freezes so it costs nothing)
public static class MSScreen {
  [StructLayout(LayoutKind.Sequential)] public struct RECT { public int L, T, R, B; }
  [StructLayout(LayoutKind.Sequential)] public struct MONITORINFO { public int cb; public RECT rc; public RECT work; public uint flags; }
  [DllImport("user32.dll")] static extern IntPtr GetForegroundWindow();
  [DllImport("user32.dll")] static extern bool GetWindowRect(IntPtr h, out RECT r);
  [DllImport("user32.dll")] static extern IntPtr MonitorFromWindow(IntPtr h, uint f);
  [DllImport("user32.dll")] static extern bool GetMonitorInfo(IntPtr m, ref MONITORINFO i);
  [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern int GetClassName(IntPtr h, System.Text.StringBuilder s, int n);
  [DllImport("user32.dll")] static extern bool IsWindowVisible(IntPtr h);
  [DllImport("user32.dll")] static extern bool IsIconic(IntPtr h);
  [DllImport("user32.dll")] static extern bool IsZoomed(IntPtr h);
  [DllImport("user32.dll")] static extern int GetWindowLong(IntPtr h, int i);
  [DllImport("shell32.dll")] static extern int SHQueryUserNotificationState(out int state);
  public static bool Fullscreen() {
    // Direct3D/Vulkan exclusive fullscreen games (3) or presentation mode (4)
    int q = 0;
    try { if (SHQueryUserNotificationState(out q) == 0 && (q == 3 || q == 4)) return true; } catch {}
    IntPtr h = GetForegroundWindow(); if (h == IntPtr.Zero || !IsWindowVisible(h) || IsIconic(h)) return false;
    var sb = new System.Text.StringBuilder(64); GetClassName(h, sb, 64); string c = sb.ToString();
    if (c == "Progman" || c == "WorkerW" || c == "Shell_TrayWnd" || c == "Shell_SecondaryTrayWnd" || c == "Shell_InputSwitchTopLevelWindow" || c == "TaskListThumbnailWnd") return false;
    RECT r; if (!GetWindowRect(h, out r)) return false;
    var mi = new MONITORINFO(); mi.cb = Marshal.SizeOf(mi);
    if (!GetMonitorInfo(MonitorFromWindow(h, 2), ref mi)) return false;
    // Covers the entire monitor (including taskbar): matches YouTube/VLC/F11 fullscreen and borderless games
    if (!(r.L <= mi.rc.L && r.T <= mi.rc.T && r.R >= mi.rc.R && r.B >= mi.rc.B)) return false;
    // If the taskbar is auto-hidden (work == rc), ignore normal maximized windows with a title bar
    bool hasTaskbar = mi.work.L > mi.rc.L || mi.work.T > mi.rc.T || mi.work.R < mi.rc.R || mi.work.B < mi.rc.B;
    if (!hasTaskbar && IsZoomed(h) && (GetWindowLong(h, -16) & 0x00C00000) == 0x00C00000) return false;
    return true;
  }
}
"@

$asTask = ([System.WindowsRuntimeSystemExtensions].GetMethods() | Where-Object {
  $_.Name -eq 'AsTask' -and $_.GetParameters().Count -eq 1 -and $_.GetParameters()[0].ParameterType.Name -eq 'IAsyncOperation`1' })[0]
function Await($op, [Type]$t) { $task = $asTask.MakeGenericMethod($t).Invoke($null, @($op)); $null = $task.Wait(4000); $task.Result }

$null = [Windows.Media.Control.GlobalSystemMediaTransportControlsSessionManager, Windows.Media.Control, ContentType = WindowsRuntime]
$MgrType = [Windows.Media.Control.GlobalSystemMediaTransportControlsSessionManager]
$Mgr = Await ($MgrType::RequestAsync()) $MgrType

function Get-Session {
  # Never read browser tabs/PWAs (YouTube, TikTok, etc.); only dedicated music apps (Spotify first).
  $browsers = 'chrome|msedge|firefox|brave|opera|vivaldi|waterfox|zen|arc|iexplore'
  $all = @($Mgr.GetSessions()) | Where-Object { $_.SourceAppUserModelId -notmatch $browsers }
  $sp = $all | Where-Object { $_.SourceAppUserModelId -match 'Spotify' }
  $s1 = $sp | Where-Object { $_.GetPlaybackInfo().PlaybackStatus -eq 'Playing' } | Select-Object -First 1
  if ($s1) { return $s1 }
  if ($sp) { return ($sp | Select-Object -First 1) }
  $music = 'AppleMusic|ZuneMusic|TIDAL|Deezer|AmazonMusic|foobar|MusicBee|Winamp|AIMP'
  $mp = $all | Where-Object { $_.SourceAppUserModelId -match $music }
  $m1 = $mp | Where-Object { $_.GetPlaybackInfo().PlaybackStatus -eq 'Playing' } | Select-Object -First 1
  if ($m1) { return $m1 }
  return ($mp | Select-Object -First 1)
}

function Get-Status {
  $s = Get-Session
  $fs = $false; try { $fs = [MSScreen]::Fullscreen() } catch {}
  if (-not $s) { return @{ ok = $true; active = $false; fullscreen = $fs } }
  $pi = $s.GetPlaybackInfo(); $tl = $s.GetTimelineProperties()
  $props = $null
  try { $props = Await ($s.TryGetMediaPropertiesAsync()) ([Windows.Media.Control.GlobalSystemMediaTransportControlsSessionMediaProperties]) } catch {}
  $title = if ($props) { "$($props.Title)" } else { '' }
  $artist = if ($props) { "$($props.Artist)" } else { '' }
  # Ignore Spotify ads / empty metadata so they never replace a song or pollute history
  if (-not $title -or (-not $artist -and $title -match '^(Advertisement|Spotify|Anuncio)$')) {
    return @{ ok = $true; active = $false; fullscreen = $fs }
  }
  $playing = ($pi.PlaybackStatus -eq 'Playing')
  $pos = $tl.Position.TotalSeconds
  if ($playing -and $tl.LastUpdatedTime.Year -gt 2000) {
    $pos += ([DateTimeOffset]::Now - $tl.LastUpdatedTime).TotalSeconds
  }
  $dur = ($tl.EndTime - $tl.StartTime).TotalSeconds
  if ($dur -gt 0 -and $pos -gt $dur) { $pos = $dur }
  return @{
    ok = $true; active = $true; fullscreen = $fs
    app = $s.SourceAppUserModelId
    title = if ($props) { $props.Title } else { '' }
    artist = if ($props) { $props.Artist } else { '' }
    album = if ($props) { $props.AlbumTitle } else { '' }
    playing = $playing
    shuffle = [bool]$pi.IsShuffleActive
    repeat = "$($pi.AutoRepeatMode)"   # None / List (repeat all) / Track (repeat one)
    position = [math]::Round($pos, 2)
    duration = [math]::Round($dur, 2)
  }
}

function Invoke-Cmd($a, $q) {
  $s = Get-Session
  switch ($a) {
    'playpause' { if ($s) { Await ($s.TryTogglePlayPauseAsync()) ([bool]) | Out-Null } else { [MSKeys]::Press(0xB3) } }
    'next'      { if ($s) { Await ($s.TrySkipNextAsync()) ([bool]) | Out-Null } else { [MSKeys]::Press(0xB0) } }
    'prev'      { if ($s) { Await ($s.TrySkipPreviousAsync()) ([bool]) | Out-Null } else { [MSKeys]::Press(0xB1) } }
    'shuffle'   { if ($s) { $cur = [bool]$s.GetPlaybackInfo().IsShuffleActive; Await ($s.TryChangeShuffleActiveAsync(-not $cur)) ([bool]) | Out-Null } }
    'repeat'    {
      # same cycle as Spotify's button: off → repeat all → repeat this song → off
      if ($s) {
        $cur = "$($s.GetPlaybackInfo().AutoRepeatMode)"
        $next = switch ($cur) { 'None' { 'List' } 'List' { 'Track' } default { 'None' } }
        Await ($s.TryChangeAutoRepeatModeAsync([Windows.Media.MediaPlaybackAutoRepeatMode]::$next)) ([bool]) | Out-Null
      }
    }    'seek'      { if ($s) { $t = [double]$q['pos']; Await ($s.TryChangePlaybackPositionAsync([long]($t * 10000000))) ([bool]) | Out-Null } }
    'volup'     { [MSKeys]::Press(0xAF); [MSKeys]::Press(0xAF) }
    'voldown'   { [MSKeys]::Press(0xAE); [MSKeys]::Press(0xAE) }
    'mute'      { [MSKeys]::Press(0xAD) }
  }
  return @{ ok = $true }
}

$OpenAllow = '^(https://(open\.spotify\.com|music\.youtube\.com|www\.youtube\.com|soundcloud\.com|music\.apple\.com|music\.amazon\.com|www\.deezer\.com)/|spotify:(search|track|album|artist):)'
function Open-Url($u) {
  if ($u -match $OpenAllow) { Start-Process $u; return @{ ok = $true } }
  return @{ ok = $false; error = 'blocked' }
}

$ytCache = @{}
function Search-YouTube($q) {
  if ($ytCache.ContainsKey($q)) { return $ytCache[$q] }
  $url = 'https://www.youtube.com/results?sp=EgIQAQ%253D%253D&search_query=' + [uri]::EscapeDataString($q)
  $r = Invoke-WebRequest -UseBasicParsing $url -Headers @{ 'Accept-Language' = 'en-US,en;q=0.8' } -TimeoutSec 8
  $html = try { [Text.Encoding]::UTF8.GetString($r.RawContentStream.ToArray()) } catch { $r.Content }
  $ids = @([regex]::Matches($html, '"videoId":"([\w-]{11})"') | ForEach-Object { $_.Groups[1].Value } | Select-Object -Unique | Select-Object -First 6)
  # titles + channel for the search panel (raw JSON-escaped strings; the page decodes them)
  $items = @()
  $chunks = $html -split '"videoRenderer":\{', 10
  for ($i = 1; $i -lt $chunks.Count -and $items.Count -lt 8; $i++) {
    $c = $chunks[$i]; if ($c.Length -gt 12000) { $c = $c.Substring(0, 12000) }
    $id = [regex]::Match($c, '^"videoId":"([\w-]{11})"')
    $ti = [regex]::Match($c, '"title":\{"runs":\[\{"text":"((?:[^"\\]|\\.)*)"')
    $ch = [regex]::Match($c, '"ownerText":\{"runs":\[\{"text":"((?:[^"\\]|\\.)*)"')
    $ln = [regex]::Match($c, '"lengthText":\{.{0,400}?"simpleText":"(\d+(?::\d+)+)"'); $sec = 0
    if ($ln.Success) { foreach ($p in $ln.Groups[1].Value.Split(':')) { $sec = $sec * 60 + [int]$p } }
    if ($id.Success -and $ti.Success) { $items += @{ id = $id.Groups[1].Value; title = $ti.Groups[1].Value; channel = $ch.Groups[1].Value; dur = $sec } }
  }
  $res = @{ ok = $true; ids = $ids; items = $items }
  if ($ids.Count -gt 0) {
    if ($ytCache.Count -ge 80) { $ytCache.Clear() }
    $ytCache[$q] = $res
  }
  return $res
}

$ProxyAllow = '^https://(lrclib\.net|api\.deezer\.com|itunes\.apple\.com)/'
function Proxy-Get($u) {
  if ($u -notmatch $ProxyAllow) { return $null }
  $r = Invoke-WebRequest -UseBasicParsing $u -TimeoutSec 8 -Headers @{ 'User-Agent' = 'MusicSkin/1.0' }
  return $r.Content
}

# ── the user's other Wallpaper Engine wallpapers (to use as background under the widgets) ──
# find Wallpaper Engine: Steam's registry key first, then the default install path
$WeRoot = ''
try { $steam = (Get-ItemProperty 'HKCU:\Software\Valve\Steam' -ErrorAction Stop).SteamPath -replace '/', '\'; $WeRoot = Join-Path $steam 'steamapps\common\wallpaper_engine' } catch {}
if (-not $WeRoot -or -not (Test-Path (Join-Path $WeRoot 'projects'))) { $WeRoot = 'C:\Program Files (x86)\Steam\steamapps\common\wallpaper_engine' }
$WsRoot = Join-Path $WeRoot '..\..\workshop\content\431960'
try { $WsRoot = (Resolve-Path $WsRoot -ErrorAction Stop).Path } catch { $WsRoot = '' }
$SelfDir = (Resolve-Path (Join-Path $Root '..')).Path
$CacheDir = Join-Path $env:LOCALAPPDATA 'MusicSkin\webm'
$null = New-Item -ItemType Directory -Force $CacheDir
# (old caches are cleaned in the background once the helper is answering: see Start-Background below)
# tools installed by INSTALAR (winget) may not be on this process's PATH yet: also look where winget puts them
function Find-Tool($n) {
  $c = (Get-Command $n -ErrorAction SilentlyContinue).Source; if ($c) { return $c }
  foreach ($d in @("$env:LOCALAPPDATA\Microsoft\WinGet\Links", "$env:ProgramFiles\WinGet\Links", "$env:LOCALAPPDATA\MusicSkin\bin")) { $p = Join-Path $d "$n.exe"; if (Test-Path $p) { return $p } }
  $p = Get-ChildItem "$env:LOCALAPPDATA\Microsoft\WinGet\Packages" -Recurse -Filter "$n.exe" -ErrorAction SilentlyContinue | Select-Object -First 1
  if ($p) { return $p.FullName }
}
$Ffmpeg = Find-Tool ffmpeg
$Converting = @{}
$Ytdlp = Find-Tool yt-dlp
$MvJobs = @{}; $SubJobs = @{}
# The video tools may arrive while the helper is already running (they download in the background after
# installing): look for them again now and then, so videos start working without restarting anything.
$ToolCheckAt = [DateTime]::MinValue
function Update-Tools {
  if ($script:Ytdlp -and $script:Ffmpeg) { return }
  if (((Get-Date) - $script:ToolCheckAt).TotalSeconds -lt 8) { return }
  $script:ToolCheckAt = Get-Date
  if (-not $script:Ytdlp) { $script:Ytdlp = Find-Tool yt-dlp }
  if (-not $script:Ffmpeg) { $script:Ffmpeg = Find-Tool ffmpeg }
}
# Missing tools → fetch them in the background (hidden window, its own lock so it never runs twice)
$SetupState = Join-Path $env:LOCALAPPDATA 'MusicSkin\setup.json'
$SetupJob = Join-Path $Root 'setup-tools.ps1'
if ((-not $Ytdlp -or -not $Ffmpeg) -and (Test-Path -LiteralPath $SetupJob)) {
  Start-Process powershell.exe -ArgumentList @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-WindowStyle', 'Hidden', '-File', "`"$SetupJob`"") -WindowStyle Hidden
}
# progress of that background download, for the little bar on the wallpaper (only while it matters)
function Get-SetupState {
  try {
    if (-not (Test-Path -LiteralPath $SetupState)) { return $null }
    $s = Get-Content -LiteralPath $SetupState -Raw -Encoding UTF8 | ConvertFrom-Json
    $age = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds() - [long]$s.t
    if ($s.stage -eq 'done' -and $age -gt 90) { return $null }
    if ($s.stage -eq 'error' -and $age -gt 600) { return $null }
    if ($s.stage -notin @('done', 'error') -and $age -gt 900) { return $null }   # a download that died long ago
    return @{ stage = "$($s.stage)"; pct = [int]$s.pct; msg = "$($s.msg)" }
  } catch { return $null }
}

# ── sleep timer (moon menu): runs as its own process so it keeps counting while the wallpaper is paused ──
$SleepState = Join-Path $env:LOCALAPPDATA 'MusicSkin\sleep.json'
$SleepJobFile = Join-Path $Root 'sleepjob.ps1'
function Stop-SleepJob {
  try {
    if (Test-Path -LiteralPath $SleepState) {
      $o = Get-Content -LiteralPath $SleepState -Raw -Encoding UTF8 | ConvertFrom-Json
      if ($o.pid) { Stop-Process -Id ([int]$o.pid) -Force -ErrorAction SilentlyContinue }
    }
  } catch {}
  Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" -ErrorAction SilentlyContinue | Where-Object { $_.CommandLine -like '*sleepjob.ps1*' } | ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }
  Remove-Item -LiteralPath $SleepState -Force -ErrorAction SilentlyContinue
}
function Get-SleepState {
  try {
    if (-not (Test-Path -LiteralPath $SleepState)) { return $null }
    $o = Get-Content -LiteralPath $SleepState -Raw -Encoding UTF8 | ConvertFrom-Json
    if (-not $o.pid -or -not (Get-Process -Id ([int]$o.pid) -ErrorAction SilentlyContinue)) { Remove-Item -LiteralPath $SleepState -Force -ErrorAction SilentlyContinue; return $null }
    $left = if ([long]$o.end -gt 0) { [math]::Max(0, [math]::Ceiling(([long]$o.end - [DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds()) / 1000)) } else { 0 }
    return @{ mode = "$($o.mode)"; left = [int]$left }
  } catch { return $null }
}
function Get-SleepDone {
  # when the timer last finished on its own (shown for a minute, so the wallpaper can say Spotify was paused)
  try { $f = "$SleepState.done"; if (-not (Test-Path -LiteralPath $f)) { return $null }; $t = [long](Get-Content -LiteralPath $f -Raw); if ([DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds() - $t -gt 60000) { return $null }; return $t } catch { return $null }
}
function Set-Sleep($m) {
  Stop-SleepJob
  if ($m -notmatch '^(15|30|60|track)$') { return @{ ok = $true; sleep = $null } }
  if (-not (Test-Path -LiteralPath $SleepJobFile)) { return @{ ok = $false; error = 'no-sleepjob' } }
  Start-Process powershell.exe -ArgumentList @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-WindowStyle', 'Hidden', '-File', "`"$SleepJobFile`"", '-Mode', $m, '-State', "`"$SleepState`"") -WindowStyle Hidden
  # wait a moment for it to write its state, so the answer already carries the countdown
  for ($i = 0; $i -lt 40 -and -not (Test-Path -LiteralPath $SleepState); $i++) { Start-Sleep -Milliseconds 100 }
  return @{ ok = $true; sleep = (Get-SleepState) }
}

# ── monitors: which wallpaper each one shows, so one monitor's panel can change the other ──
$WeExe = Join-Path $WeRoot 'wallpaper64.exe'; if (-not (Test-Path -LiteralPath $WeExe)) { $WeExe = Join-Path $WeRoot 'wallpaper32.exe' }
function Get-WeSelection {
  # Wallpaper Engine keeps the wallpaper of each monitor ("Monitor0", "Monitor1"…) in its config.json
  # (read with a pattern, not a full JSON parse: Windows PowerShell's parser takes seconds even on this small file)
  $sel = @{}
  try {
    $t = [IO.File]::ReadAllText((Join-Path $WeRoot 'config.json'))
    $blk = [regex]::Match($t, '"selectedwallpapers"\s*:\s*\{(.*?)\}\s*\}', 'Singleline')
    if ($blk.Success) {
      foreach ($m in [regex]::Matches($blk.Groups[1].Value, '"Monitor(\d+)"\s*:\s*\{[^}]*?"file"\s*:\s*"((?:[^"\\]|\\.)*)"')) {
        $sel[[int]$m.Groups[1].Value] = $m.Groups[2].Value -replace '\\/', '/' -replace '\\\\', '\'
      }
    }
  } catch {}
  return $sel
}
function Get-WallTitle($file) {
  if (-not $file) { return '' }
  try {
    $dir = Split-Path -Parent ($file -replace '/', '\')
    $pj = Join-Path $dir 'project.json'
    if (Test-Path -LiteralPath $pj) { $t = "$((Get-Content -LiteralPath $pj -Raw -Encoding UTF8 | ConvertFrom-Json).title)"; if ($t) { return $t } }
  } catch {}
  return [IO.Path]::GetFileNameWithoutExtension($file)
}
function Get-Monitors($q) {
  $scr = [Windows.Forms.Screen]::AllScreens
  $sel = Get-WeSelection
  $list = @()
  for ($i = 0; $i -lt $scr.Count; $i++) {
    $b = $scr[$i].Bounds; $t = Get-WallTitle $sel[$i]
    $list += @{ i = $i; w = $b.Width; h = $b.Height; x = $b.X; y = $b.Y; primary = [bool]$scr[$i].Primary; title = $t; skin = ($t -like 'Music Desktop Skin*') }
  }
  # which one is asking: the wallpaper sends where its window sits (Wallpaper Engine places it on its monitor)
  $me = -1
  try {
    $x = [double]$q['x']; $y = [double]$q['y']; $w = [double]$q['w']; $h = [double]$q['h']; $dpr = [double]$q['dpr']; if ($dpr -le 0) { $dpr = 1 }
    foreach ($k in @(1, $dpr, (1 / $dpr))) {
      $cx = ($x + $w / 2) * $k; $cy = ($y + $h / 2) * $k
      foreach ($m in $list) { if ($cx -ge $m.x -and $cx -lt $m.x + $m.w -and $cy -ge $m.y -and $cy -lt $m.y + $m.h) { $me = $m.i; break } }
      if ($me -ge 0) { break }
    }
    if ($me -lt 0) { foreach ($m in $list) { if ([math]::Abs($m.w - $w * $dpr) -lt 4 -and [math]::Abs($m.h - $h * $dpr) -lt 4) { $me = $m.i; break } } }
  } catch {}
  return @{ ok = $true; me = $me; list = $list; we = [bool](Test-Path -LiteralPath $WeExe) }
}
function Find-SkinProject {
  # this skin's own folder (Workshop copy or the creator's project): prefer the one already on a monitor
  $cands = @()
  foreach ($root in @($WsRoot, (Join-Path $WeRoot 'projects\myprojects'))) {
    if (-not $root -or -not (Test-Path -LiteralPath $root)) { continue }
    foreach ($d in Get-ChildItem -LiteralPath $root -Directory -ErrorAction SilentlyContinue) {
      $pj = Join-Path $d.FullName 'project.json'
      if (-not (Test-Path -LiteralPath $pj)) { continue }
      try { if ("$((Get-Content -LiteralPath $pj -Raw -Encoding UTF8 | ConvertFrom-Json).title)" -like 'Music Desktop Skin*') { $cands += $pj } } catch {}
    }
  }
  $used = (Get-WeSelection).Values | ForEach-Object { ($_ -replace '/', '\').ToLower() }
  foreach ($pj in $cands) { $dir = (Split-Path -Parent $pj).ToLower(); if ($used | Where-Object { $_.StartsWith($dir) }) { return $pj } }
  return ($cands | Select-Object -First 1)
}
function Set-MonitorWall($q) {
  # puts a wallpaper on one monitor through Wallpaper Engine's own command line (same as picking it in its app)
  $m = "$($q['m'])"
  if ($m -notmatch '^\d$') { return @{ ok = $false; error = 'monitor' } }
  if (-not (Test-Path -LiteralPath $WeExe)) { return @{ ok = $false; error = 'no-we' } }
  if ("$($q['skin'])" -eq '1') { $pj = Find-SkinProject }
  else {
    $id = "$($q['id'])"; if ($id -notmatch '^[\w.-]+$') { return @{ ok = $false; error = 'id' } }
    $baseDir = if ($q['base'] -eq 'ws') { $WsRoot } else { Join-Path $WeRoot 'projects\myprojects' }
    $pj = Join-Path (Join-Path $baseDir $id) 'project.json'
  }
  if (-not $pj -or -not (Test-Path -LiteralPath $pj) -or -not (Test-Allowed $pj)) { return @{ ok = $false; error = 'not-found' } }
  Start-Process -FilePath $WeExe -ArgumentList @('-control', 'openWallpaper', '-file', "`"$pj`"", '-monitor', $m) -WindowStyle Hidden
  return @{ ok = $true; monitor = [int]$m; title = (Get-WallTitle $pj) }
}
function Start-Webm($src, $dst, [int]$maxW = 1920) {
  $cur = $Converting[$dst]
  if ($cur -and -not $cur.HasExited) { return }
  if ($maxW -lt 1280 -or $maxW -gt 2560) { $maxW = 1920 }
  $part = "$dst.part"
  # Crisp high-quality VP9 (CRF 16 + Lanczos scaling) so video wallpapers look sharp like the original MP4
  $al = "/c `"`"$Ffmpeg`" -y -loglevel error -i `"$src`" -an -vf `"scale='min($maxW,iw)':-2:flags=lanczos`" -c:v libvpx-vp9 -pix_fmt yuv420p -deadline good -cpu-used 3 -row-mt 1 -tile-columns 2 -b:v 0 -crf 16 -f webm `"$part`" && move /y `"$part`" `"$dst`"`""
  $p = Start-Process cmd.exe -ArgumentList $al -WindowStyle Hidden -PassThru
  try { $p.PriorityClass = 'BelowNormal' } catch {}
  $Converting[$dst] = $p
}
$WallMeta = @{}
function Get-Wallpapers {
  $out = @()
  $dirs = @()
  if ($WsRoot) { $dirs += Get-ChildItem $WsRoot -Directory -ErrorAction SilentlyContinue }
  $mine = Join-Path $WeRoot 'projects\myprojects'
  if (Test-Path $mine) { $dirs += Get-ChildItem $mine -Directory -ErrorAction SilentlyContinue | Where-Object { $_.FullName -ne $SelfDir } }
  foreach ($d in $dirs) {
    $pj = Join-Path $d.FullName 'project.json'
    if (-not (Test-Path $pj)) { continue }
    # parsed project.json kept in memory until the file changes (re-reading 30 of them made the list slow)
    $stamp = (Get-Item -LiteralPath $pj).LastWriteTimeUtc.Ticks
    $hit = $WallMeta[$pj]
    if ($hit -and $hit.S -eq $stamp) { $j = $hit.J } else { try { $j = [IO.File]::ReadAllText($pj) | ConvertFrom-Json; $WallMeta[$pj] = @{ S = $stamp; J = $j } } catch { continue } }
    if ("$($j.title)" -like 'Music Desktop Skin*') { continue }   # don't list this skin inside itself
    $type = "$($j.type)".ToLower()
    # .pkg scenes can't play inside this web wallpaper (only their tiny preview), but Wallpaper Engine itself
    # can show them on another monitor: list them, marked, and the panel offers them only for that
    $prev = if ($j.preview) { Join-Path $d.FullName $j.preview } else { '' }
    $file = if ($j.file) { Join-Path $d.FullName $j.file } else { '' }
    # a scene's scene.json lives packed inside scene.pkg: the .pkg is what has to be there
    if ($type -eq 'scene' -and $file -and -not (Test-Path -LiteralPath $file)) { $pkg = Join-Path $d.FullName 'scene.pkg'; if (Test-Path -LiteralPath $pkg) { $file = $pkg } }
    if (-not $file -or -not (Test-Path -LiteralPath $file)) { continue }
    $base = if ($d.FullName.StartsWith($WsRoot, [StringComparison]::OrdinalIgnoreCase) -and $WsRoot) { 'ws' } else { 'my' }
    $rel = { param($f) if ($f) { $f.Substring($d.FullName.Length + 1).Replace('\', '/') } else { '' } }
    $item = @{ id = $d.Name; base = $base; title = "$($j.title)"; type = $type; file = (& $rel $file); preview = (& $rel $prev) }
    # Wallpaper Engine's built-in browser can't play MP4 (H.264). Make a high-quality WebM copy once (needs ffmpeg) and use it.
    if ($type -eq 'video' -and $file -notmatch '\.webm$') {
      $wm = Join-Path $CacheDir ("hq-$($d.Name).webm")
      if (Test-Path -LiteralPath $wm) { $item.webm = "cache/hq-$($d.Name).webm" }
      elseif ($Converting[$wm] -and -not $Converting[$wm].HasExited) { $item.converting = $true }
      $item.canconvert = [bool]$Ffmpeg
    }
    $out += $item
  }
  return @{ ok = $true; items = $out }
}
function Test-Allowed($p) {
  try { $full = [IO.Path]::GetFullPath($p) } catch { return $false }
  foreach ($r in @($WsRoot, (Join-Path $WeRoot 'projects'), $CacheDir)) { if ($r -and $full.StartsWith($r, [StringComparison]::OrdinalIgnoreCase)) { return $true } }
  return $false
}
$Mime = @{ '.mp4' = 'video/mp4'; '.webm' = 'video/webm'; '.jpg' = 'image/jpeg'; '.jpeg' = 'image/jpeg'; '.png' = 'image/png'; '.gif' = 'image/gif'; '.html' = 'text/html; charset=utf-8'; '.js' = 'text/javascript'; '.css' = 'text/css'; '.json' = 'application/json' }
# Files (wallpaper videos, previews) go out on their own threads. Wallpaper Engine reads a video slowly, at
# playback speed: done on the main loop, every other answer (controls, the wallpaper list, the monitors…) had to
# wait behind it — with two monitors playing videos, long enough for the panel to give up and show nothing.
$FilePool = [RunspaceFactory]::CreateRunspacePool(1, 8); $FilePool.Open()
$FileJobs = New-Object System.Collections.ArrayList
$FileWorker = {
  param($ctx, $p, $mime)
  $res = $ctx.Response; $fs = $null
  try {
    $fs = [IO.File]::Open($p, 'Open', 'Read', 'ReadWrite')
    $len = $fs.Length; $start = 0; $end = $len - 1
    $ext = [IO.Path]::GetExtension($p).ToLower()
    $res.ContentType = if ($mime[$ext]) { $mime[$ext] } else { 'application/octet-stream' }
    $res.AddHeader('Access-Control-Allow-Origin', '*'); $res.AddHeader('Accept-Ranges', 'bytes')
    $range = $ctx.Request.Headers['Range']
    if (-not $range -and $len -gt 2097152 -and $res.ContentType -like 'video/*') { $range = 'bytes=0-' }
    if ($range -match 'bytes=(\d*)-(\d*)') {
      if ($matches[1]) { $start = [long]$matches[1] }
      if ($matches[2]) { $end = [long]$matches[2] }
      if ($end -ge $len) { $end = $len - 1 }
      if ($end - $start + 1 -gt 4194304) { $end = $start + 4194303 }   # at most 4 MB per answer: the player asks for more
      $res.StatusCode = 206
      $res.AddHeader('Content-Range', "bytes $start-$end/$len")
    }
    $count = $end - $start + 1
    $res.ContentLength64 = $count
    $null = $fs.Seek($start, 'Begin')
    $buf = New-Object byte[] 262144
    while ($count -gt 0) {
      $n = $fs.Read($buf, 0, [int][math]::Min($buf.Length, $count)); if ($n -le 0) { break }
      $res.OutputStream.Write($buf, 0, $n); $count -= $n
    }
  } catch {} finally { if ($fs) { $fs.Close() }; try { $res.OutputStream.Close() } catch {} }
}
function Send-File($ctx, $p) {
  if (-not (Test-Allowed $p) -or -not (Test-Path -LiteralPath $p)) { Send $ctx 404 'text/plain' ([Text.Encoding]::UTF8.GetBytes('not found')); return }
  # tidy up threads that already finished
  for ($i = $FileJobs.Count - 1; $i -ge 0; $i--) {
    $j = $FileJobs[$i]
    if ($j.H.IsCompleted) { try { $null = $j.P.EndInvoke($j.H) } catch {}; $j.P.Dispose(); $FileJobs.RemoveAt($i) }
  }
  $ps = [PowerShell]::Create(); $ps.RunspacePool = $FilePool
  $null = $ps.AddScript($FileWorker).AddArgument($ctx).AddArgument($p).AddArgument($Mime)
  $null = $FileJobs.Add(@{ P = $ps; H = $ps.BeginInvoke() })
}
function Show-Prompt($title, $initial) {
  $f = New-Object Windows.Forms.Form
  $f.FormBorderStyle = 'None'; $f.StartPosition = 'Manual'; $f.TopMost = $true; $f.ShowInTaskbar = $false
  $f.BackColor = [Drawing.Color]::FromArgb(28, 28, 32); $f.Width = 560; $f.Height = 64
  $wa = [Windows.Forms.Screen]::PrimaryScreen.WorkingArea
  $f.Left = $wa.Left + [int](($wa.Width - $f.Width) / 2); $f.Top = $wa.Top + [int]($wa.Height * 0.72)
  $tb = New-Object Windows.Forms.TextBox
  $tb.BorderStyle = 'None'; $tb.Font = New-Object Drawing.Font('Segoe UI', 16)
  $tb.BackColor = $f.BackColor; $tb.ForeColor = [Drawing.Color]::White
  $tb.Left = 22; $tb.Top = 16; $tb.Width = 516; $tb.Text = $initial
  $f.Controls.Add($tb)
  $script:promptResult = $null
  $tb.Add_KeyDown({ param($s, $e)
    if ($e.KeyCode -eq 'Enter') { $script:promptResult = $tb.Text; $f.Close() }
    if ($e.KeyCode -eq 'Escape') { $f.Close() } })
  $f.Add_Deactivate({ $f.Close() })
  $f.Add_Shown({ $f.Activate(); $tb.Focus(); $tb.SelectAll() })
  [void]$f.ShowDialog()
  return @{ ok = $true; text = $script:promptResult }
}

function Send($ctx, $code, $type, [byte[]]$bytes) {
  $res = $ctx.Response
  $res.StatusCode = $code
  $res.ContentType = $type
  $res.AddHeader('Access-Control-Allow-Origin', '*')
  $res.AddHeader('Access-Control-Allow-Private-Network', 'true')
  $res.AddHeader('Access-Control-Allow-Headers', '*')
  $res.AddHeader('Cache-Control', 'no-store')
  $res.ContentLength64 = $bytes.Length
  $res.OutputStream.Write($bytes, 0, $bytes.Length)
  $res.OutputStream.Close()
}
function SendJson($ctx, $obj) { Send $ctx 200 'application/json; charset=utf-8' ([Text.Encoding]::UTF8.GetBytes(($obj | ConvertTo-Json -Compress -Depth 5))) }

function Parse-Query([string]$qs) {
  $h = @{}
  if (-not $qs) { return $h }
  foreach ($pair in $qs.TrimStart('?').Split('&')) {
    if (-not $pair) { continue }
    $kv = $pair.Split('=', 2)
    $k = [uri]::UnescapeDataString(($kv[0] -replace '\+', ' '))
    $v = if ($kv.Count -gt 1) { [uri]::UnescapeDataString(($kv[1] -replace '\+', ' ')) } else { '' }
    $h[$k] = $v
  }
  return $h
}

function Open-Listener {
  $l = New-Object Net.HttpListener
  $l.Prefixes.Add("http://localhost:$Port/")
  $l.Start()
  return $l
}
$listener = Open-Listener
$listenErrors = 0

# Slow chores run on their own thread once the helper is already answering (they used to add ~8 s to every start:
# Windows takes ~6 s just to load its scheduled-task tools): the watchdog check and clearing old caches.
$BgJob = [PowerShell]::Create()
$null = $BgJob.AddScript({
  param($root, $cache, $log)
  function L($m) { try { Add-Content -LiteralPath $log -Value ("{0:yyyy-MM-dd HH:mm:ss} [{1}] {2}" -f (Get-Date), $PID, $m) -Encoding UTF8 } catch {} }
  try {
    Get-ChildItem -LiteralPath $cache -Filter '*.json' -ErrorAction SilentlyContinue | Where-Object { ((Get-Date) - $_.LastWriteTime).TotalHours -gt 24 } | Remove-Item -Force -ErrorAction SilentlyContinue
    Get-ChildItem -LiteralPath $cache -Filter '*.webm' -ErrorAction SilentlyContinue | Where-Object { $_.Name -notlike 'hq-*' } | Remove-Item -Force -ErrorAction SilentlyContinue
  } catch {}
  try {
    $vbs = Join-Path $root 'start-helper.vbs'
    $tk = Get-ScheduledTask -TaskName 'MusicSkinHelper' -ErrorAction SilentlyContinue
    $good = $tk -and ($tk.Actions | Where-Object { "$($_.Arguments)" -like "*$vbs*" }) -and ($tk.Triggers | Where-Object { "$($_.Repetition.Interval)" -eq 'PT5M' })
    if (-not $good) {
      $me = "$env:USERDOMAIN\$env:USERNAME"
      $act = New-ScheduledTaskAction -Execute 'wscript.exe' -Argument "`"$vbs`""
      $trg = @((New-ScheduledTaskTrigger -AtLogOn -User $me), (New-ScheduledTaskTrigger -Once -At (Get-Date).AddMinutes(2) -RepetitionInterval (New-TimeSpan -Minutes 5)))
      $set = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -StartWhenAvailable -MultipleInstances IgnoreNew -ExecutionTimeLimit (New-TimeSpan -Minutes 2)
      $pr = New-ScheduledTaskPrincipal -UserId $me -LogonType Interactive -RunLevel Limited
      $null = Register-ScheduledTask -TaskName 'MusicSkinHelper' -Action $act -Trigger $trg -Settings $set -Principal $pr -Force
      L 'vigilante registrado: revisa cada 5 minutos que el ayudante siga encendido'
    }
  } catch { L "no se pudo registrar el vigilante: $($_.Exception.Message)" }
}).AddArgument($Root).AddArgument($CacheDir).AddArgument($LogFile)
$null = $BgJob.BeginInvoke()

while ($true) {
  # a failure while waiting (sleep/resume, network stack hiccup…) must not end the helper: reopen and go on
  try { $ctx = $listener.GetContext(); $listenErrors = 0 }
  catch {
    $listenErrors++; Write-Log "esperando peticiones: $($_.Exception.Message)"
    try { $listener.Close() } catch {}
    Start-Sleep -Seconds ([math]::Min(30, $listenErrors * 2))
    try { $listener = Open-Listener } catch { Write-Log "no se pudo reabrir el puerto ${Port}: $($_.Exception.Message)" }
    continue
  }
  try {
    $req = $ctx.Request
    if ($req.HttpMethod -eq 'OPTIONS') { Send $ctx 204 'text/plain' ([byte[]]@()); continue }
    $q = Parse-Query $req.Url.Query
    Update-Tools
    switch ($req.Url.AbsolutePath) {
      '/status' { $st = Get-Status; $su = Get-SetupState; if ($su) { $st.setup = $su }; $sl = Get-SleepState; if ($sl) { $st.sleep = $sl }; $sd = Get-SleepDone; if ($sd) { $st.sleepDone = $sd }; SendJson $ctx $st }
      '/sleep'  { SendJson $ctx (Set-Sleep "$($q['m'])") }
      '/monitors' { SendJson $ctx (Get-Monitors $q) }
      '/setwall' { SendJson $ctx (Set-MonitorWall $q) }
      '/cmd'    { SendJson $ctx (Invoke-Cmd $q['a'] $q) }
      '/open'   { SendJson $ctx (Open-Url $q['url']) }
      '/yt'     { SendJson $ctx (Search-YouTube $q['q']) }
      '/prompt' { SendJson $ctx (Show-Prompt $q['title'] $q['text']) }
      '/proxy'  {
        $c = Proxy-Get $q['u']
        if ($null -eq $c) { Send $ctx 403 'text/plain' ([Text.Encoding]::UTF8.GetBytes('blocked')) }
        else { Send $ctx 200 'application/json; charset=utf-8' ([Text.Encoding]::UTF8.GetBytes($c)) }
      }
      '/wallpapers' { SendJson $ctx (Get-Wallpapers) }
      '/play'   {
        # play one song in the Spotify app (search it, then press that song's Play button) — runs in the background
        $t = "$($q['t'])"; $a = "$($q['a'])"
        if ($t.Length -gt 0 -and $t.Length -lt 200 -and $a.Length -lt 200) {
          if ($script:PlayJob -and -not $script:PlayJob.HasExited) { try { $script:PlayJob.Kill() } catch {} }
          $job = Join-Path $Root 'playjob.ps1'
          $script:PlayJob = Start-Process powershell.exe -ArgumentList @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-WindowStyle', 'Hidden', '-File', "`"$job`"", '-Title', "`"$($t -replace '"', '')`"", '-Artist', "`"$($a -replace '"', '')`"") -WindowStyle Hidden -PassThru
          SendJson $ctx @{ ok = $true }
        } else { SendJson $ctx @{ ok = $false } }
      }
      '/mvurl'  {
        # Wallpaper Engine blocks the YouTube page inside wallpapers: give it the video stream itself (VP9, plays in WE).
        # yt-dlp runs in the background (~20 s); the wallpaper asks again until the link is ready.
        $id = "$($q['id'])"
        if ($id -notmatch '^[\w-]{11}$') { SendJson $ctx @{ ok = $false; error = 'bad-id' } }
        elseif (-not $Ytdlp) { SendJson $ctx @{ ok = $false; error = 'no-ytdlp' } }
        else {
          $hq = 1440; if ("$($q['h'])" -match '^(1080|1440|2160)$') { $hq = [int]$q['h'] }
          $uf = Join-Path $CacheDir "$id-$hq.json"
          # the wallpaper says the saved link stopped working (YouTube links can expire early): get a new one
          if ("$($q['fresh'])" -eq '1') { Remove-Item -LiteralPath $uf -Force -ErrorAction SilentlyContinue; $MvJobs.Remove($id) }
          $fresh = (Test-Path -LiteralPath $uf) -and ((Get-Date) - (Get-Item -LiteralPath $uf).LastWriteTime).TotalHours -lt 4
          if ($fresh) {
            $MvJobs.Remove($id)
            Send $ctx 200 'application/json; charset=utf-8' ([IO.File]::ReadAllBytes($uf))
          } else {
            $pr = $MvJobs[$id]
            if ($pr -and $pr.HasExited) { $MvJobs.Remove($id); SendJson $ctx @{ ok = $false; error = 'failed' } }
            else {
              if (-not $pr) {
                $job = Join-Path $Root 'mvjob.ps1'
                $MvJobs[$id] = Start-Process powershell.exe -ArgumentList @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-WindowStyle', 'Hidden', '-File', "`"$job`"", '-Id', $id, '-Out', "`"$uf`"", '-Ytdlp', "`"$Ytdlp`"", '-Ffmpeg', "`"$Ffmpeg`"", '-H', "$hq") -WindowStyle Hidden -PassThru
              }
              SendJson $ctx @{ ok = $true; pending = $true }
            }
          }
        }
      }
      '/subs'   {
        # timed lyrics from the song video's own captions, for songs the lyrics database has no timings for
        $id = "$($q['id'])"
        if ($id -notmatch '^[\w-]{11}$') { SendJson $ctx @{ ok = $false; error = 'bad-id' } }
        elseif (-not $Ytdlp) { SendJson $ctx @{ ok = $false; error = 'no-ytdlp' } }
        else {
          $sf = Join-Path $CacheDir "$id.subs.json"
          if (Test-Path -LiteralPath $sf) { $SubJobs.Remove($id); Send $ctx 200 'application/json; charset=utf-8' ([IO.File]::ReadAllBytes($sf)) }
          else {
            $pr = $SubJobs[$id]
            if ($pr -and $pr.HasExited) { $SubJobs.Remove($id); SendJson $ctx @{ ok = $false; error = 'failed' } }
            else {
              if (-not $pr) {
                $job = Join-Path $Root 'subsjob.ps1'
                $SubJobs[$id] = Start-Process powershell.exe -ArgumentList @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-WindowStyle', 'Hidden', '-File', "`"$job`"", '-Id', $id, '-Out', "`"$sf`"", '-Ytdlp', "`"$Ytdlp`"") -WindowStyle Hidden -PassThru
              }
              SendJson $ctx @{ ok = $true; pending = $true }
            }
          }
        }
      }
      '/diag'   {
        # one report per wallpaper copy (one per monitor), so two monitors don't overwrite each other
        if (-not $script:Diags) { $script:Diags = @{} }
        if ($q['d']) { $mon = "$($q['mon'])"; if ($mon -notmatch '^[\w.-]{1,40}$') { $mon = 'm' }; $script:Diag = "$($q['d'])"; $script:Diags[$mon] = $script:Diag }
        $body = if ($q['all'] -eq '1') { '{' + (($script:Diags.Keys | ForEach-Object { '"' + $_ + '":' + $script:Diags[$_] }) -join ',') + '}' } elseif ($script:Diag) { $script:Diag } else { '{}' }
        Send $ctx 200 'application/json; charset=utf-8' ([Text.Encoding]::UTF8.GetBytes($body))
      }
      '/prepare' {
        # make the high-quality WebM copy of one video wallpaper (only the one the person picked)
        $id = "$($q['id'])"; $ok = $false
        $mw = 1920; if ("$($q['w'])" -match '^(1920|2560)$') { $mw = [int]$q['w'] }
        if ($Ffmpeg -and $id -match '^[\w-]+$') {
          $baseDir = if ($q['base'] -eq 'ws') { $WsRoot } else { Join-Path $WeRoot 'projects\myprojects' }
          $d = Join-Path $baseDir $id; $pj = Join-Path $d 'project.json'
          if (Test-Path -LiteralPath $pj) {
            $j = Get-Content $pj -Raw -Encoding UTF8 | ConvertFrom-Json
            $src = Join-Path $d "$($j.file)"
            if ((Test-Allowed $src) -and (Test-Path -LiteralPath $src)) { Start-Webm $src (Join-Path $CacheDir "hq-$id.webm") $mw; $ok = $true }
          }
        }
        SendJson $ctx @{ ok = $ok }
      }
      '/file'   { Send-File $ctx $q['p'] }
      '/player' { Send $ctx 200 'text/html; charset=utf-8' ([IO.File]::ReadAllBytes((Join-Path $Root 'player.html'))) }
      default   {
        # /ws/<id>/<file>  → workshop wallpaper files,  /my/<id>/<file> → your own projects
        $ap = [uri]::UnescapeDataString($req.Url.AbsolutePath)
        if ($ap -match '^/cache/([\w-]+\.webm)$') {
          $cf = Join-Path $CacheDir $matches[1]
          if (Test-Path -LiteralPath $cf) { Send-File $ctx $cf } else { Send $ctx 404 'text/plain' ([byte[]]@()) }
        } elseif ($ap -match '^/(ws|my)/([^/\\]+)/(.+)$') {
          $baseDir = if ($matches[1] -eq 'ws') { $WsRoot } else { Join-Path $WeRoot 'projects\myprojects' }
          Send-File $ctx (Join-Path (Join-Path $baseDir $matches[2]) ($matches[3] -replace '/', '\'))
        } else { SendJson $ctx @{ ok = $true; name = 'musicskin-helper' } }
      }
    }
  } catch {
    Write-Log "error en $($ctx.Request.Url.AbsolutePath): $($_.Exception.Message)"
    try { SendJson $ctx @{ ok = $false; error = "$_" } } catch {}
  }
}