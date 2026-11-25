# perfwin.ps1 -Base <exe> -Head <exe> -Out <dir>: builder CD's accessibility perf A/B on Windows, the
# same runs as perf.sh: the real app held to 2 CPUs (affinity 0x3), scratch profile, notes window open,
# idle (40 seeded notes, 120 s) and a recorded meeting (cloud engine against stub_server.py, the
# fixture looping on the VB-Audio cable, 600 s), each with no screen reader and with Narrator running.
# Base and head alternate. One JSON line per run in <Out>\perf.jsonl.
param([string]$Base, [string]$Head, [string]$Out)
$ErrorActionPreference = 'Continue'
$Here = $PSScriptRoot
$Root = (Resolve-Path "$Here\..").Path
$CiDir = "$Root\scripts\ci\meetings"
$Fix = "$Root\apps\desktop-gpui\tests\fixtures\meetings"
$IdleS = 120; $MeetS = 600; $Settle = 30
if ($env:CD_IDLE_S) { $IdleS = [int]$env:CD_IDLE_S }
if ($env:CD_MEET_S) { $MeetS = [int]$env:CD_MEET_S }
$py = (Get-Command python).Source
New-Item -ItemType Directory -Force $Out | Out-Null
ffmpeg -v error -y -i "$Fix\you.opus" -ac 2 -ar 48000 "$Out\mic.wav"
$player = Start-Job -ScriptBlock { param($wav) $s = New-Object System.Media.SoundPlayer $wav; while ($true) { $s.PlaySync() } } -ArgumentList "$Out\mic.wav"
$stub = Start-Process -PassThru -WindowStyle Hidden $py -ArgumentList "`"$CiDir\stub_server.py`" 8899 `"$Out\stub.jsonl`""

function WaitLine($path, $pattern, $secs) {
  for ($i = 0; $i -lt $secs * 4; $i++) {
    if (Select-String -Quiet -Path $path -Pattern $pattern -ErrorAction SilentlyContinue) { return $true }
    Start-Sleep -Milliseconds 250
  }
  return $false
}

function RunOne($arm, $bin, $mode, $sr) {
  $D = Join-Path $env:RUNNER_TEMP ("cdperf-" + [guid]::NewGuid().ToString('N').Substring(0, 8))
  New-Item -ItemType Directory -Force "$D\meetings", "$D\logs", "$D\rec" | Out-Null
  '{"enabled": true, "setupCompleted": true, "notifications": {"scheduled": false, "detected": false}, "transcription": {"engine": "cloud", "live": true}}' | Set-Content -Encoding ascii "$D\meetings\settings.json"
  "{`"general_settings`":{`"hasCompletedOnboarding`":true,`"hasCompletedStartup`":true,`"enableNotifications`":false,`"enableTelemetry`":false,`"recordingCountdown`":0,`"serverUrl`":`"http://127.0.0.1:8899`"},`"auth`":{`"secret`":{`"api_key`":`"ci-test-key`"},`"user_id`":`"citestuser0001`",`"plan`":{`"upgraded`":true,`"manual`":false,`"last_checked`":$([DateTimeOffset]::Now.ToUnixTimeSeconds())},`"organizations`":[]}}" | Set-Content -Encoding ascii "$D\store"
  foreach ($k in 'CAP_GPUI_DOCS_SEED', 'CAP_GPUI_DOCS_OPEN', 'CAP_GPUI_AUTO_MEETING') { Remove-Item "Env:$k" -ErrorAction SilentlyContinue }
  $env:CAP_GPUI_APP_DATA_DIR = $D; $env:CAP_GPUI_LOG_DIR = "$D\logs"; $env:CAP_GPUI_RECORDINGS_DIR = "$D\rec"
  $env:CAP_GPUI_NO_TRAY = '1'; $env:RUST_LOG = 'warn,cap_gpui=info'
  if ($mode -eq 'idle') { $env:CAP_GPUI_DOCS_SEED = '40'; $env:CAP_GPUI_DOCS_OPEN = '1'; $win = $IdleS }
  else { $env:CAP_GPUI_AUTO_MEETING = "$($MeetS + $Settle + 60)"; $env:CAP_GPUI_DOCS_OPEN = 'live'; $win = $MeetS }
  $log = "$Out\$arm-$mode-$sr.log"
  $p = Start-Process -PassThru -FilePath $bin -RedirectStandardOutput $log -RedirectStandardError "$log.err"
  Start-Sleep -Milliseconds 300
  try { $p.ProcessorAffinity = [IntPtr]3 } catch { Write-Host "affinity failed: $_" }
  $pattern = if ($mode -eq 'idle') { 'DOCS READY' } else { 'CAP_GPUI_AUTO_MEETING: recording' }
  $ready = WaitLine $log $pattern 120
  if (-not $ready) { $ready = WaitLine "$D\logs\*" $pattern 5 }
  Start-Sleep -Seconds $Settle
  $p.Refresh(); $t0 = Get-Date; $c0 = $p.TotalProcessorTime.TotalSeconds
  Start-Sleep -Seconds $win
  $p.Refresh(); $t1 = Get-Date; $c1 = $p.TotalProcessorTime.TotalSeconds
  $rss = $p.WorkingSet64; $peak = $p.PeakWorkingSet64; $priv = $p.PrivateMemorySize64
  $nodes = 0
  if ($sr -eq 'on') {
    & "$Here\uia.ps1" tree $p.Id "$Out\$arm-$mode-tree.txt"
    $m = Select-String -Path "$Out\$arm-$mode-tree.txt" -Pattern 'nodes=(\d+)' | Select-Object -Last 1
    if ($m) { $nodes = [int]$m.Matches[0].Groups[1].Value }
  }
  Stop-Process -Id $p.Id -ErrorAction SilentlyContinue; Start-Sleep 3; Stop-Process -Id $p.Id -Force -ErrorAction SilentlyContinue
  $wall = ($t1 - $t0).TotalSeconds; $cpu = $c1 - $c0
  $row = [ordered]@{ arm = $arm; mode = $mode; sr = $sr; ready = [bool]$ready; wall_s = [math]::Round($wall, 1)
    cpu_s = [math]::Round($cpu, 2); cpu_pct = [math]::Round(100 * $cpu / $wall, 2)
    rss_mb = [math]::Round($rss / 1MB, 1); peak_mb = [math]::Round($peak / 1MB, 1); private_mb = [math]::Round($priv / 1MB, 1)
    a11y_nodes = $nodes }
  $line = $row | ConvertTo-Json -Compress
  Add-Content "$Out\perf.jsonl" $line; Write-Host $line
  Remove-Item -Recurse -Force $D -ErrorAction SilentlyContinue
}

foreach ($sr in 'off', 'on') {
  if ($sr -eq 'on') {
    Start-Process "$env:WINDIR\System32\Narrator.exe"
    Start-Sleep -Seconds 10
    if (Get-Process Narrator -ErrorAction SilentlyContinue) { Write-Host 'narrator running' } else { Write-Host 'narrator did not start' }
  }
  foreach ($mode in 'idle', 'meeting') {
    RunOne 'base' $Base $mode $sr
    RunOne 'head' $Head $mode $sr
  }
}
Stop-Process -Name Narrator -Force -ErrorAction SilentlyContinue
Stop-Job $player -ErrorAction SilentlyContinue; Remove-Job -Force $player -ErrorAction SilentlyContinue
Stop-Process -Id $stub.Id -Force -ErrorAction SilentlyContinue
Get-Content "$Out\perf.jsonl"
