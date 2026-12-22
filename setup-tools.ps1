# Music Desktop Skin — downloads the two free tools the music videos need, in the background.
#   yt-dlp  (finds each song's official video in HD)          ~23 MB, from its official GitHub release
#   FFmpeg  (sharp video, no black bars; converts WE videos)  ~35 MB (.7z) / ~113 MB (.zip), from gyan.dev
# Straight downloads instead of winget: winget pulls a "full" FFmpeg plus a second copy for yt-dlp (~1 GB).
# Progress goes to %LOCALAPPDATA%\MusicSkin\setup.json so the wallpaper can show a small progress bar.
# Nothing here needs admin rights and nothing leaves this PC besides the two downloads.
param([string]$BinDir = '', [string]$StateFile = '', [switch]$SkipYtdlp, [switch]$SkipFfmpeg, [switch]$Force)
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

$base = Join-Path $env:LOCALAPPDATA 'MusicSkin'
if (-not $BinDir) { $BinDir = Join-Path $base 'bin' }
if (-not $StateFile) { $StateFile = Join-Path $base 'setup.json' }
$null = New-Item -ItemType Directory -Force $BinDir

# one copy at a time (the installer and the helper may both start it)
$lock = New-Object Threading.Mutex($false, 'Global\MusicSkinSetupTools')
try { if (-not $lock.WaitOne(0)) { exit } } catch [Threading.AbandonedMutexException] {}

function Save($stage, [int]$pct, $msg) {
  $o = @{ stage = $stage; pct = [math]::Max(0, [math]::Min(100, $pct)); msg = $msg; t = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds() }
  try { [IO.File]::WriteAllText($StateFile, ($o | ConvertTo-Json -Compress), (New-Object Text.UTF8Encoding $false)) } catch {}
}
# same places the helper looks (an earlier winget install counts too)
function Have($n) {
  if (Get-Command $n -ErrorAction SilentlyContinue) { return $true }
  foreach ($d in @($BinDir, "$env:LOCALAPPDATA\Microsoft\WinGet\Links", "$env:ProgramFiles\WinGet\Links")) { if (Test-Path (Join-Path $d "$n.exe")) { return $true } }
  return [bool](Get-ChildItem "$env:LOCALAPPDATA\Microsoft\WinGet\Packages" -Recurse -Filter "$n.exe" -ErrorAction SilentlyContinue | Select-Object -First 1)
}
# download with progress: overall bar goes from $from% to $to% while this file arrives
function Fetch($url, $out, $stage, [int]$from, [int]$to, $msg) {
  $req = [Net.HttpWebRequest]::Create($url)
  $req.UserAgent = 'MusicDesktopSkin-Setup'; $req.Timeout = 30000; $req.ReadWriteTimeout = 60000; $req.AllowAutoRedirect = $true
  $res = $req.GetResponse()
  try {
    $len = $res.ContentLength; $in = $res.GetResponseStream(); $fs = [IO.File]::Create($out)
    try {
      $buf = New-Object byte[] 262144; $got = 0; $last = [DateTime]::MinValue
      while (($n = $in.Read($buf, 0, $buf.Length)) -gt 0) {
        $fs.Write($buf, 0, $n); $got += $n
        if (((Get-Date) - $last).TotalMilliseconds -ge 400) {
          $last = Get-Date
          $p = if ($len -gt 0) { $from + ($to - $from) * $got / $len } else { $from }
          Save $stage $p $msg
        }
      }
    } finally { $fs.Close(); $in.Close() }
    if ($len -gt 0 -and $got -lt $len) { throw "incompleto ($got de $len bytes)" }
  } finally { $res.Close() }
}

$needY = -not $SkipYtdlp -and ($Force -or -not (Have 'yt-dlp'))
$needF = -not $SkipFfmpeg -and ($Force -or -not (Have 'ffmpeg'))
if (-not $needY -and -not $needF) { Save 'done' 100 'Videos HD listos'; exit }

$tmp = Join-Path ([IO.Path]::GetTempPath()) ("musicskin-setup-" + [guid]::NewGuid().ToString('N').Substring(0, 8))
$null = New-Item -ItemType Directory -Force $tmp
$failed = @()
try {
  # ── 1. yt-dlp: a single .exe ────────────────────────────────────────────────
  if ($needY) {
    try {
      $part = Join-Path $tmp 'yt-dlp.exe'
      Fetch 'https://github.com/yt-dlp/yt-dlp/releases/latest/download/yt-dlp.exe' $part 'ytdlp' 2 ($(if ($needF) { 35 } else { 98 })) 'Videos HD: buscador de videos'
      if ((Get-Item $part).Length -lt 1MB) { throw 'archivo muy chico' }
      Move-Item -LiteralPath $part -Destination (Join-Path $BinDir 'yt-dlp.exe') -Force
    } catch { $failed += 'yt-dlp' }
  }
  # ── 2. FFmpeg: only ffmpeg.exe out of the "essentials" build ─────────────────
  if ($needF) {
    $from = if ($needY) { 35 } else { 2 }
    $dst = Join-Path $BinDir 'ffmpeg.exe'
    $ok = $false
    # Windows 11's own tar opens .7z (35 MB): try that first
    try {
      $a = Join-Path $tmp 'ffmpeg.7z'
      Fetch 'https://www.gyan.dev/ffmpeg/builds/ffmpeg-release-essentials.7z' $a 'ffmpeg' $from 92 'Videos HD: calidad de imagen'
      Save 'ffmpeg' 94 'Videos HD: preparando'
      $x = Join-Path $tmp 'x'; $null = New-Item -ItemType Directory -Force $x
      & tar.exe -xf $a -C $x 2>$null | Out-Null
      $exe = Get-ChildItem $x -Recurse -Filter 'ffmpeg.exe' -ErrorAction SilentlyContinue | Select-Object -First 1
      if ($exe) { Move-Item -LiteralPath $exe.FullName -Destination $dst -Force; $ok = $true }
    } catch {}
    # older Windows: the .zip (113 MB), taking just ffmpeg.exe out of it
    if (-not $ok) {
      try {
        $z = Join-Path $tmp 'ffmpeg.zip'
        Fetch 'https://www.gyan.dev/ffmpeg/builds/ffmpeg-release-essentials.zip' $z 'ffmpeg' $from 92 'Videos HD: calidad de imagen'
        Save 'ffmpeg' 94 'Videos HD: preparando'
        Add-Type -AssemblyName System.IO.Compression.FileSystem
        $zip = [IO.Compression.ZipFile]::OpenRead($z)
        try {
          $e = $zip.Entries | Where-Object { $_.FullName -match '/bin/ffmpeg\.exe$' } | Select-Object -First 1
          if ($e) { [IO.Compression.ZipFileExtensions]::ExtractToFile($e, "$dst.part", $true); Move-Item -LiteralPath "$dst.part" -Destination $dst -Force; $ok = $true }
        } finally { $zip.Dispose() }
      } catch {}
    }
    if (-not $ok) { $failed += 'ffmpeg' }
  }
} finally {
  Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue
}

if ($failed.Count) { Save 'error' 100 ('No se pudo descargar: ' + ($failed -join ', ') + '. Revisa tu internet; se intenta otra vez al reiniciar la PC.') }
else { Save 'done' 100 'Videos HD listos' }
