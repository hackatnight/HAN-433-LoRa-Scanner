# monitor.ps1 - router + system monitor with a live page at http://localhost:8765
#
# Router: finds the router by itself over UPnP (works on most home routers) and reads
#         its internet traffic counters: download/upload speed now, peak speed ever
#         reached, and the line's max speed. Router temperature is not available over
#         UPnP; it needs the router model (see README).
# PC:     CPU, RAM, GPU (NVIDIA), temps where Windows exposes them, disk, this PC's
#         network speed, ping to the router.
#
# Peaks are kept in C:\AI\monitor\state.json, so they survive reboots.
# A CSV per day goes to C:\AI\monitor\logs (kept 30 days).
#
#   monitor.ps1           run (setup.ps1 starts this at every logon, hidden)
#   monitor.ps1 -Once     take two readings 5 s apart, print them, exit (used by the test)
param(
  [string]$Root = 'C:\AI\monitor',
  [int]$Port = 8765,
  [int]$Every = 5,
  [switch]$Once
)
$ErrorActionPreference = 'SilentlyContinue'
if (-not $Once) { New-Item -ItemType Directory -Force -Path $Root, "$Root\logs" | Out-Null }   # -Once writes nothing
$stateFile = Join-Path $Root 'state.json'

# ---------- router over UPnP -------------------------------------------------------
function Find-Router {
  $udp = New-Object System.Net.Sockets.UdpClient
  $udp.Client.ReceiveTimeout = 1500
  $msg = "M-SEARCH * HTTP/1.1`r`nHOST: 239.255.255.250:1900`r`nMAN: `"ssdp:discover`"`r`nMX: 2`r`nST: urn:schemas-upnp-org:device:InternetGatewayDevice:1`r`n`r`n"
  $bytes = [Text.Encoding]::ASCII.GetBytes($msg)
  $ep = New-Object System.Net.IPEndPoint ([Net.IPAddress]::Parse('239.255.255.250')), 1900
  $locs = @()
  try {
    1..2 | ForEach-Object { [void]$udp.Send($bytes, $bytes.Length, $ep) }
    $end = (Get-Date).AddSeconds(3)
    while ((Get-Date) -lt $end) {
      try {
        $from = New-Object System.Net.IPEndPoint ([Net.IPAddress]::Any), 0
        $resp = [Text.Encoding]::ASCII.GetString($udp.Receive([ref]$from))
        if ($resp -match '(?im)^LOCATION:\s*(\S+)') { $locs += $Matches[1] }
      } catch { break }
    }
  } finally { $udp.Close() }
  foreach ($loc in ($locs | Select-Object -Unique)) {
    try {
      $wc = New-Object Net.WebClient
      [xml]$x = $wc.DownloadString($loc)
      $u = [Uri]$loc
      $base = "$($u.Scheme)://$($u.Authority)"
      $r = @{ Name = "$($x.root.device.friendlyName) $($x.root.device.modelName)".Trim(); Host = $u.Host }
      foreach ($s in $x.GetElementsByTagName('service')) {
        $url = $s.controlURL; if ($url -notmatch '^http') { $url = $base + '/' + $url.TrimStart('/') }
        if ($s.serviceType -match 'WANCommonInterfaceConfig') { $r.Common = $url; $r.CommonType = $s.serviceType }
        if ($s.serviceType -match 'WAN(IP|PPP)Connection' -and -not $r.Conn) { $r.Conn = $url; $r.ConnType = $s.serviceType }
      }
      if ($r.Common) { return $r }
    } catch {}
  }
  return $null
}

function Soap($url, $svc, $action) {
  $body = '<?xml version="1.0"?><s:Envelope xmlns:s="http://schemas.xmlsoap.org/soap/envelope/" s:encodingStyle="http://schemas.xmlsoap.org/soap/encoding/"><s:Body><u:' + $action + ' xmlns:u="' + $svc + '"/></s:Body></s:Envelope>'
  $req = [Net.HttpWebRequest]::Create($url)
  $req.Method = 'POST'; $req.Timeout = 2500; $req.ContentType = 'text/xml; charset="utf-8"'
  $req.Headers.Add('SOAPACTION', "`"$svc#$action`"")
  $b = [Text.Encoding]::UTF8.GetBytes($body)
  $st = $req.GetRequestStream(); $st.Write($b, 0, $b.Length); $st.Close()
  $resp = $req.GetResponse()
  $rd = New-Object IO.StreamReader $resp.GetResponseStream()
  [xml]$x = $rd.ReadToEnd(); $resp.Close()
  return $x
}
function Val($x, $tag) { $n = $x.GetElementsByTagName($tag); if ($n.Count) { $n[0].InnerText } }

# ---------- state (peaks) ----------------------------------------------------------
$state = @{ routerDownPeak = 0; routerUpPeak = 0; routerDownPeakAt = ''; routerUpPeakAt = '';
            pcDownPeak = 0; pcUpPeak = 0; pcDownPeakAt = ''; pcUpPeakAt = '' }
if (Test-Path $stateFile) {
  try { (Get-Content $stateFile -Raw | ConvertFrom-Json).PSObject.Properties | ForEach-Object { $state[$_.Name] = $_.Value } } catch {}
}
function Save-State { if ($Once) { return }; $state | ConvertTo-Json | Set-Content $stateFile -Encoding UTF8 }

# ---------- sampling ---------------------------------------------------------------
$router = Find-Router
$lastRouterFind = Get-Date
$prev = $null
$history = New-Object System.Collections.Generic.List[object]
$hasNv = [bool](Get-Command nvidia-smi -ErrorAction SilentlyContinue)
$gateway = ([Net.NetworkInformation.NetworkInterface]::GetAllNetworkInterfaces() |
  Where-Object { $_.OperationalStatus -eq 'Up' } | ForEach-Object { $_.GetIPProperties().GatewayAddresses } |
  Where-Object { $_.Address.AddressFamily -eq 'InterNetwork' -and $_.Address.ToString() -ne '0.0.0.0' } |
  Select-Object -First 1).Address
$pinger = New-Object Net.NetworkInformation.Ping

function Take-Sample {
  $now = Get-Date
  $s = [ordered]@{ time = $now.ToString('yyyy-MM-dd HH:mm:ss') }

  # router counters
  if (-not $router -and ($now - $script:lastRouterFind).TotalMinutes -ge 5) {
    $script:router = Find-Router; $script:lastRouterFind = $now
  }
  $s.routerName = if ($router) { $router.Name } else { 'not found over UPnP' }
  if ($router) {
    try {
      $rx = [double](Val (Soap $router.Common $router.CommonType 'GetTotalBytesReceived') 'NewTotalBytesReceived')
      $tx = [double](Val (Soap $router.Common $router.CommonType 'GetTotalBytesSent') 'NewTotalBytesSent')
      $s.routerRxBytes = $rx; $s.routerTxBytes = $tx
      if (-not $script:linkInfo) {
        $l = Soap $router.Common $router.CommonType 'GetCommonLinkProperties'
        $script:linkInfo = @{ down = [double](Val $l 'NewLayer1DownstreamMaxBitRate') / 1e6
                              up   = [double](Val $l 'NewLayer1UpstreamMaxBitRate') / 1e6 }
      }
      $s.lineDownMax = $script:linkInfo.down; $s.lineUpMax = $script:linkInfo.up
      if ($router.Conn) {
        $s.externalIp = Val (Soap $router.Conn $router.ConnType 'GetExternalIPAddress') 'NewExternalIPAddress'
        $up = Val (Soap $router.Conn $router.ConnType 'GetStatusInfo') 'NewUptime'
        if ($up) { $s.routerUptimeH = [math]::Round([double]$up / 3600, 1) }
      }
    } catch { $s.routerError = 'router stopped answering' }
  }
  $s.routerTempC = $null   # not exposed over UPnP

  # this PC's network
  $rxPc = 0; $txPc = 0
  foreach ($ni in [Net.NetworkInformation.NetworkInterface]::GetAllNetworkInterfaces()) {
    if ($ni.OperationalStatus -ne 'Up' -or $ni.NetworkInterfaceType -eq 'Loopback' -or $ni.Description -match '(?i)virtual|hyper-v|vpn|tap|wsl') { continue }
    $st = $ni.GetIPStatistics(); $rxPc += $st.BytesReceived; $txPc += $st.BytesSent
  }
  $s.pcRxBytes = [double]$rxPc; $s.pcTxBytes = [double]$txPc

  # CPU / RAM / disk / temps
  $s.cpuPct = [math]::Round((Get-CimInstance Win32_Processor | Measure-Object LoadPercentage -Average).Average, 0)
  $os = Get-CimInstance Win32_OperatingSystem
  $s.ramUsedGB = [math]::Round(($os.TotalVisibleMemorySize - $os.FreePhysicalMemory) / 1MB, 1)
  $s.ramTotalGB = [math]::Round($os.TotalVisibleMemorySize / 1MB, 1)
  $c = Get-CimInstance Win32_LogicalDisk -Filter "DeviceID='C:'"
  $s.diskCFreeGB = [math]::Round($c.FreeSpace / 1GB, 0)
  $tz = Get-CimInstance -Namespace root/wmi MSAcpi_ThermalZoneTemperature | Select-Object -First 1
  if ($tz) { $s.boardTempC = [math]::Round($tz.CurrentTemperature / 10 - 273.15, 0) }
  if ($hasNv) {
    $g = (& nvidia-smi --query-gpu=utilization.gpu,temperature.gpu,memory.used,memory.total --format=csv,noheader,nounits 2>$null | Select-Object -First 1)
    if ($g) { $p = $g.Split(',') | ForEach-Object { $_.Trim() }
      $s.gpuPct = [int]$p[0]; $s.gpuTempC = [int]$p[1]; $s.gpuMemGB = [math]::Round([double]$p[2] / 1024, 1); $s.gpuMemTotalGB = [math]::Round([double]$p[3] / 1024, 1) }
  }
  if ($gateway) {
    try { $r = $pinger.Send($gateway, 1000); if ($r.Status -eq 'Success') { $s.pingMs = $r.RoundtripTime } } catch {}
  }

  # speeds from the previous sample
  if ($script:prev) {
    $dt = ($now - [datetime]$script:prev.time).TotalSeconds
    if ($dt -gt 0) {
      function Rate($a, $b, $wrap) { if ($null -eq $a -or $null -eq $b) { return $null }; $d = $a - $b; if ($d -lt 0 -and $wrap) { $d += 4294967296 }; if ($d -lt 0) { return $null }; [math]::Round($d * 8 / $dt / 1e6, 2) }
      $s.routerDownMbps = Rate $s.routerRxBytes $script:prev.routerRxBytes $true
      $s.routerUpMbps   = Rate $s.routerTxBytes $script:prev.routerTxBytes $true
      $s.pcDownMbps     = Rate $s.pcRxBytes $script:prev.pcRxBytes $false
      $s.pcUpMbps       = Rate $s.pcTxBytes $script:prev.pcTxBytes $false
      $changed = $false
      foreach ($k in @(@('routerDownMbps','routerDownPeak'), @('routerUpMbps','routerUpPeak'), @('pcDownMbps','pcDownPeak'), @('pcUpMbps','pcUpPeak'))) {
        $v = $s[$k[0]]
        # ignore impossible jumps (counter resets) above 10 Gbit/s
        if ($null -ne $v -and $v -lt 10000 -and $v -gt [double]$state[$k[1]]) { $state[$k[1]] = $v; $state[$k[1] + 'At'] = $s.time; $changed = $true }
      }
      if ($changed) { Save-State }
    }
  }
  $script:prev = $s
  return $s
}

$cols = 'time','routerDownMbps','routerUpMbps','pcDownMbps','pcUpMbps','pingMs','cpuPct','ramUsedGB','gpuPct','gpuTempC','gpuMemGB','boardTempC','diskCFreeGB'
function Log-Sample($s) {
  $f = Join-Path "$Root\logs" ("monitor-{0}.csv" -f (Get-Date -Format 'yyyy-MM-dd'))
  if (-not (Test-Path $f)) { ($cols -join ',') | Set-Content $f }
  ($cols | ForEach-Object { $s[$_] }) -join ',' | Add-Content $f
}

if ($Once) {
  Write-Host "Router: $(if ($router) { "$($router.Name) at $($router.Host) (UPnP OK)" } else { 'NOT found over UPnP - speeds will come from this PC only' })"
  [void](Take-Sample); Start-Sleep -Seconds 5; $s = Take-Sample
  $s.GetEnumerator() | Where-Object { $_.Key -notmatch 'Bytes$' } | ForEach-Object { '  {0,-15} {1}' -f $_.Key, $_.Value }
  exit 0
}

# ---------- web page ---------------------------------------------------------------
$page = @'
<!doctype html><html><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
<title>AI Monitor</title><style>
:root{--bg:#f4f5f7;--card:#fff;--fg:#1b1d21;--mut:#6b7280;--acc:#2563eb}
@media (prefers-color-scheme:dark){:root{--bg:#111317;--card:#1b1e24;--fg:#e8eaed;--mut:#9aa0a6;--acc:#7aa2ff}}
body{margin:0;background:var(--bg);color:var(--fg);font:15px system-ui,Segoe UI,sans-serif}
main{max-width:1000px;margin:0 auto;padding:16px}h1{font-size:20px;margin:0 0 4px}h2{font-size:14px;color:var(--mut);margin:20px 0 8px;text-transform:uppercase;letter-spacing:.05em}
.g{display:grid;grid-template-columns:repeat(auto-fill,minmax(170px,1fr));gap:10px}
.c{background:var(--card);border-radius:10px;padding:12px}.l{color:var(--mut);font-size:12px}.v{font-size:24px;font-weight:600;margin-top:2px}.s{color:var(--mut);font-size:12px;margin-top:2px}
canvas{width:100%;height:140px;background:var(--card);border-radius:10px}
</style></head><body><main><h1>AI Monitor</h1><div class="s" id="t"></div>
<h2>Router (internet)</h2><div class="g" id="r"></div><canvas id="ch"></canvas>
<h2>This PC</h2><div class="g" id="p"></div></main><script>
const f=(v,u)=>v==null||v===''?'-':v+(u||'');
function card(l,v,s){return `<div class="c"><div class="l">${l}</div><div class="v">${v}</div><div class="s">${s||''}</div></div>`}
async function go(){try{const d=await (await fetch('/data')).json(),s=d.now,p=d.peaks;
document.getElementById('t').textContent=(s.routerName||'')+'  -  updated '+s.time;
document.getElementById('r').innerHTML=card('Download now',f(s.routerDownMbps,' Mb/s'),'line max '+f(s.lineDownMax,' Mb/s'))+
card('Upload now',f(s.routerUpMbps,' Mb/s'),'line max '+f(s.lineUpMax,' Mb/s'))+
card('Peak download',f(p.routerDownPeak,' Mb/s'),p.routerDownPeakAt)+card('Peak upload',f(p.routerUpPeak,' Mb/s'),p.routerUpPeakAt)+
card('Ping to router',f(s.pingMs,' ms'))+card('Router temp',f(s.routerTempC,' C'),s.routerTempC==null?'needs router model':'')+
card('Router uptime',f(s.routerUptimeH,' h'))+card('Public IP',f(s.externalIp));
document.getElementById('p').innerHTML=card('CPU',f(s.cpuPct,'%'),s.boardTempC!=null?'board '+s.boardTempC+' C':'')+
card('RAM',f(s.ramUsedGB)+' / '+f(s.ramTotalGB,' GB'))+card('GPU',f(s.gpuPct,'%'),s.gpuTempC!=null?s.gpuTempC+' C':'')+
card('GPU memory',f(s.gpuMemGB)+' / '+f(s.gpuMemTotalGB,' GB'))+card('PC download',f(s.pcDownMbps,' Mb/s'),'peak '+f(p.pcDownPeak,' Mb/s'))+
card('PC upload',f(s.pcUpMbps,' Mb/s'),'peak '+f(p.pcUpPeak,' Mb/s'))+card('C: free',f(s.diskCFreeGB,' GB'));
draw(d.history)}catch(e){document.getElementById('t').textContent='monitor not responding'}}
function draw(h){const c=document.getElementById('ch'),x=c.getContext('2d'),W=c.width=c.clientWidth*devicePixelRatio,H=c.height=c.clientHeight*devicePixelRatio;
const k=h.map(o=>o.routerDownMbps??o.pcDownMbps??0),u=h.map(o=>o.routerUpMbps??o.pcUpMbps??0),m=Math.max(1,...k,...u);
const cs=getComputedStyle(document.documentElement);[[k,cs.getPropertyValue('--acc')],[u,'#f59e0b']].forEach(([a,col])=>{x.beginPath();x.strokeStyle=col;x.lineWidth=2*devicePixelRatio;
a.forEach((v,i)=>{const X=i/(Math.max(1,a.length-1))*W,Y=H-v/m*(H-10)-5;i?x.lineTo(X,Y):x.moveTo(X,Y)});x.stroke()});
x.fillStyle=cs.getPropertyValue('--mut');x.font=(11*devicePixelRatio)+'px sans-serif';x.fillText('max '+m.toFixed(1)+' Mb/s  (blue down, orange up, last 10 min)',6,14*devicePixelRatio)}
go();setInterval(go,3000);
</script></body></html>
'@

$listener = New-Object Net.HttpListener
$listener.Prefixes.Add("http://localhost:$Port/")
$listener.Start()
$pending = $listener.GetContextAsync()
$nextSample = Get-Date
$lastClean = (Get-Date).AddDays(-1)
$now = $null

while ($true) {
  if ((Get-Date) -ge $nextSample) {
    $now = Take-Sample
    $copy = @{}; foreach ($k in $now.Keys) { $copy[$k] = $now[$k] }
    $history.Add($copy); while ($history.Count -gt (600 / $Every)) { $history.RemoveAt(0) }
    Log-Sample $now
    $nextSample = (Get-Date).AddSeconds($Every)
    if (((Get-Date) - $lastClean).TotalHours -ge 24) {
      Get-ChildItem "$Root\logs\monitor-*.csv" | Where-Object { $_.LastWriteTime -lt (Get-Date).AddDays(-30) } | Remove-Item -Force
      $lastClean = Get-Date
    }
  }
  if ($pending.Wait(250)) {
    $ctx = $pending.Result
    $pending = $listener.GetContextAsync()
    try {
      if ($ctx.Request.Url.AbsolutePath -eq '/data') {
        $body = @{ now = $now; peaks = $state; history = $history } | ConvertTo-Json -Depth 4 -Compress
        $ctx.Response.ContentType = 'application/json'
      } else { $body = $page; $ctx.Response.ContentType = 'text/html; charset=utf-8' }
      $b = [Text.Encoding]::UTF8.GetBytes($body)
      $ctx.Response.OutputStream.Write($b, 0, $b.Length)
    } catch {} finally { $ctx.Response.Close() }
  }
}
