# winb2b.ps1 -Bin <cap-gpui.exe> -Out <dir> -Variant auto|autooff: a back-to-back calendar through the
# real app on Windows. Meeting A (now+30 s .. now+270 s) is recorded automatically; meeting B starts at
# now+170 s. auto: calendar prompts on; autooff: prompts off. Mic and computer audio are the VB-Audio
# cable (setup_audio.ps1) playing the fixture on a loop. Cloud engine against stub_server.py.
param([string]$Bin, [string]$Out, [string]$Variant = 'auto')
$ErrorActionPreference = 'Continue'
$Here = $PSScriptRoot
$Root = (Resolve-Path "$Here\..").Path
$CiDir = "$Root\scripts\ci\meetings"
$Fix = "$Root\apps\desktop-gpui\tests\fixtures\meetings"
$py = (Get-Command python).Source
$R = "$Out\b2b-$Variant"; $D = "$R\data"; $F = "$R\facts.txt"
New-Item -ItemType Directory -Force "$D\meetings", "$D\feed", "$R\shots", "$R\logs" | Out-Null
function Log($m) { $l = "$(Get-Date -Format HH:mm:ss) $m"; Add-Content $F $l; Write-Host $l }
Add-Type -AssemblyName System.Windows.Forms, System.Drawing
function Shot($name) {
  $b = [System.Windows.Forms.Screen]::PrimaryScreen.Bounds
  $bmp = New-Object System.Drawing.Bitmap $b.Width, $b.Height
  $g = [System.Drawing.Graphics]::FromImage($bmp); $g.CopyFromScreen($b.Location, [System.Drawing.Point]::Empty, $b.Size)
  $bmp.Save("$R\shots\$name.png"); $g.Dispose(); $bmp.Dispose()
}

ffmpeg -v error -y -i "$Fix\you.opus" -ac 2 -ar 48000 "$R\mic.wav"
$feed = @"
import datetime, sys
now = datetime.datetime.now(datetime.timezone.utc)
f = lambda s: (now + datetime.timedelta(seconds=s)).strftime("%Y%m%dT%H%M%SZ")
ev = lambda uid, a, b, t, who: (f"BEGIN:VEVENT\r\nUID:{uid}\r\nDTSTART:{f(a)}\r\nDTEND:{f(b)}\r\nSUMMARY:{t}\r\n"
    f"ATTENDEE;CN={who}:mailto:x@example.com\r\nEND:VEVENT\r\n")
open(sys.argv[1], "w", newline="").write("BEGIN:VCALENDAR\r\nVERSION:2.0\r\nX-WR-CALNAME:Work\r\n"
    + ev("cd-a", 30, 270, "Discovery call with Northwind", "Ana Ruiz")
    + ev("cd-b", 270, 1900, "Demo with Contoso", "Kofi Mensah") + "END:VCALENDAR\r\n")
"@
$feed | Set-Content -Encoding ascii "$R\feed.py"
& $py "$R\feed.py" "$D\feed\feed.ics"
$feedSrv = Start-Process -PassThru -WindowStyle Hidden $py -ArgumentList '-m', 'http.server', '8787', '--bind', '127.0.0.1', '--directory', "`"$D\feed`""
$stub = Start-Process -PassThru -WindowStyle Hidden $py -ArgumentList "`"$CiDir\stub_server.py`" 8899 `"$R\stub.jsonl`""
$sched = if ($Variant -eq 'autooff') { 'false' } else { 'true' }
"{`"enabled`": true, `"setupCompleted`": true, `"notifications`": {`"scheduled`": $sched, `"detected`": false, `"leadSecs`": 60}, `"automation`": {`"autoRecord`": `"scheduled`", `"countdownSecs`": 1}, `"transcription`": {`"engine`": `"cloud`", `"live`": true}}" | Set-Content -Encoding ascii "$D\meetings\settings.json"
'{"sources":[{"id":"ics-cd","name":"Work","config":{"kind":"ics","url":"http://127.0.0.1:8787/feed.ics"},"status":{}}]}' | Set-Content -Encoding ascii "$D\meetings\calendars.json"
"{`"general_settings`":{`"hasCompletedOnboarding`":true,`"hasCompletedStartup`":true,`"enableNotifications`":false,`"enableTelemetry`":false,`"recordingCountdown`":0,`"serverUrl`":`"http://127.0.0.1:8899`"},`"auth`":{`"secret`":{`"api_key`":`"ci-test-key`"},`"user_id`":`"citestuser0001`",`"plan`":{`"upgraded`":true,`"manual`":false,`"last_checked`":$([DateTimeOffset]::Now.ToUnixTimeSeconds())},`"organizations`":[]}}" | Set-Content -Encoding ascii "$D\store"
Start-Sleep 1
$T0 = Get-Date
$env:CAP_GPUI_APP_DATA_DIR = $D; $env:CAP_GPUI_LOG_DIR = "$R\logs"; $env:CAP_GPUI_NO_TRAY = '1'
$env:RUST_LOG = 'warn,cap_gpui=info,cap_meetings=info'
$p = Start-Process -PassThru -FilePath $Bin -RedirectStandardOutput "$R\app.out" -RedirectStandardError "$R\app.err"
# The fixture on a loop to the default output (the cable): the app hears it as mic and computer audio.
$player = Start-Job -ScriptBlock { param($wav) $s = New-Object System.Media.SoundPlayer $wav; while ($true) { $s.PlaySync() } } -ArgumentList "$R\mic.wav"
function At($s) { while (((Get-Date) - $T0).TotalSeconds -lt $s) { Start-Sleep -Milliseconds 500 } }
function Docs { (& $py "$Here\b2bdocs.py" docs "$D\documents") -join ';' }

At 40; Shot '1-a-auto'; Log "A auto-started? $(Docs)"
At 220; Shot '1b-b-prompt'
At 282; Shot '2-b-start'; Log "at B start +12 s: $(Docs)"
At 310; Shot '3-b-start-30'; Log "at B start +30 s: $(Docs)"
Log "$((& $py "$Here\b2bdocs.py" gap "$D\documents") -join ';')"
Log "notes requests: $((Select-String -Path "$R\stub.jsonl" -Pattern '/api/desktop/meetings/notes' -ErrorAction SilentlyContinue | Measure-Object).Count)"
Stop-Job $player -ErrorAction SilentlyContinue; Remove-Job -Force $player -ErrorAction SilentlyContinue
Stop-Process -Id $p.Id -ErrorAction SilentlyContinue; Start-Sleep 4; Stop-Process -Id $p.Id -Force -ErrorAction SilentlyContinue
Stop-Process -Id $feedSrv.Id, $stub.Id -Force -ErrorAction SilentlyContinue
Log "final: $(Docs)"
New-Item -ItemType Directory -Force "$R\docs" | Out-Null
Get-ChildItem "$D\documents" -Directory -ErrorAction SilentlyContinue | ForEach-Object { if (Test-Path "$($_.FullName)\doc.json") { Copy-Item "$($_.FullName)\doc.json" "$R\docs\$($_.Name).json" } }
Get-ChildItem "$R\logs" -File -ErrorAction SilentlyContinue | ForEach-Object { Get-Content $_.FullName } | Select-String -Pattern 'prompt|recording|replaced|panicked' | Select-Object -First 40 | ForEach-Object { $_.Line } | Set-Content "$R\log-excerpt.txt"
Remove-Item -Recurse -Force $D -ErrorAction SilentlyContinue
Get-Content $F
