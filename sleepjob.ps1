# Sleep timer for the moon menu: pauses the music after N minutes, or when the current song ends.
# Runs as its own hidden process started by the helper, so it keeps counting even while Wallpaper Engine has the
# wallpaper paused (a maximized window on top, a locked or sleeping screen). Its state goes to sleep.json so
# every monitor's copy of the wallpaper shows the same countdown. Cancelling = the helper ends this process.
param([string]$Mode, [string]$State)
$ErrorActionPreference = 'SilentlyContinue'

Add-Type -AssemblyName System.Runtime.WindowsRuntime
$asTask = ([System.WindowsRuntimeSystemExtensions].GetMethods() | Where-Object {
  $_.Name -eq 'AsTask' -and $_.GetParameters().Count -eq 1 -and $_.GetParameters()[0].ParameterType.Name -eq 'IAsyncOperation`1' })[0]
function Await($op, [Type]$t) { $task = $asTask.MakeGenericMethod($t).Invoke($null, @($op)); $null = $task.Wait(4000); $task.Result }
$null = [Windows.Media.Control.GlobalSystemMediaTransportControlsSessionManager, Windows.Media.Control, ContentType = WindowsRuntime]
$MgrType = [Windows.Media.Control.GlobalSystemMediaTransportControlsSessionManager]
$Mgr = Await ($MgrType::RequestAsync()) $MgrType

# the same music app the helper follows: Spotify first, never a browser tab
function Get-Music {
  $all = @($Mgr.GetSessions()) | Where-Object { $_.SourceAppUserModelId -notmatch 'chrome|msedge|firefox|brave|opera|vivaldi|waterfox|zen|arc|iexplore' }
  $sp = @($all | Where-Object { $_.SourceAppUserModelId -match 'Spotify' })
  $pick = ($sp | Where-Object { $_.GetPlaybackInfo().PlaybackStatus -eq 'Playing' } | Select-Object -First 1)
  if (-not $pick) { $pick = $sp | Select-Object -First 1 }
  if (-not $pick) { $pick = $all | Where-Object { $_.GetPlaybackInfo().PlaybackStatus -eq 'Playing' } | Select-Object -First 1 }
  return $pick
}
function Get-Key($s) {
  try { $p = Await ($s.TryGetMediaPropertiesAsync()) ([Windows.Media.Control.GlobalSystemMediaTransportControlsSessionMediaProperties]); return "$($p.Artist)|$($p.Title)" } catch { return '' }
}
# pause (never "toggle": if it's already paused it stays paused)
function Stop-Music {
  $s = Get-Music
  if ($s -and $s.GetPlaybackInfo().PlaybackStatus -eq 'Playing') { $null = Await ($s.TryPauseAsync()) ([bool]) }
}
function Save($o) { try { [IO.File]::WriteAllText($State, ($o | ConvertTo-Json -Compress), (New-Object Text.UTF8Encoding $false)) } catch {} }

$done = $false
try {
  if ($Mode -eq 'track') {
    $s = Get-Music; $k0 = if ($s) { Get-Key $s } else { '' }
    Save @{ mode = 'track'; end = 0; pid = $PID }
    $limit = (Get-Date).AddHours(6)
    while ((Get-Date) -lt $limit) {
      Start-Sleep -Milliseconds 800
      $s = Get-Music; if (-not $s) { continue }
      $k = Get-Key $s
      if (-not $k0) { $k0 = $k; continue }
      if ($k -and $k -ne '|' -and $k -ne $k0) { Stop-Music; $done = $true; break }   # the next song just started: stop here
    }
  } else {
    $min = 0; [void][int]::TryParse($Mode, [ref]$min)
    if ($min -lt 1 -or $min -gt 600) { exit }
    $end = (Get-Date).AddMinutes($min)
    Save @{ mode = "$min"; end = [DateTimeOffset]::new($end).ToUnixTimeMilliseconds(); pid = $PID }
    while ((Get-Date) -lt $end) { Start-Sleep -Seconds 1 }
    Stop-Music; $done = $true
  }
} finally {
  Remove-Item -LiteralPath $State -Force -ErrorAction SilentlyContinue
  # finished on its own (not cancelled): leave a note so the wallpaper can say "Spotify en pausa"
  if ($done) { try { [IO.File]::WriteAllText("$State.done", [string][DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds()) } catch {} }
}
