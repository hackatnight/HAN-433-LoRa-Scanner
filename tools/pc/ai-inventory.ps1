# ai-inventory.ps1 - READ-ONLY snapshot of your AI setup, so Claude can plan the cleanup.
#
# It changes nothing: no installs, no deletes, no settings. It only looks and writes one
# text file to your Desktop (ai-inventory.txt) and copies it to the clipboard.
# It does NOT read your files' contents, passwords or environment variable values.
#
# Run it (no admin needed):
#   1. Save this file as  C:\AI\ai-inventory.ps1
#   2. Open PowerShell and run:
#        powershell -ExecutionPolicy Bypass -File C:\AI\ai-inventory.ps1
#   3. Read Desktop\ai-inventory.txt if you like, then paste it to Claude (it is on your clipboard).
#
# Different folder?  ...\ai-inventory.ps1 -AiRoot "D:\MyAI"
param([string]$AiRoot = 'C:\AI')

$ErrorActionPreference = 'Continue'
$out = New-Object System.Collections.Generic.List[string]
function Say([string]$s) { $out.Add($s) }
function Head([string]$s) { Say ''; Say ('=' * 70); Say "== $s"; Say ('=' * 70) }
function Try-Run([scriptblock]$b) { try { & $b } catch { Say "  (could not read: $($_.Exception.Message))" } }
function GB($bytes) { '{0:n1} GB' -f ($bytes / 1GB) }
# Hide anything that looks like a key or token in command lines.
function Redact([string]$s) {
  if (-not $s) { return '' }
  $s = $s -replace '(?i)((api[_-]?key|token|secret|password|passwd|pwd|auth)[=:\s]+)\S+', '$1<hidden>'
  $s = $s -replace '\b(sk|pk|hf|ghp|gho|xox[abp])[-_][A-Za-z0-9_\-]{10,}', '<hidden>'
  if ($s.Length -gt 300) { $s = $s.Substring(0, 300) + ' ...' }
  return $s
}

$total = 9; $step = 0
function Progress([string]$what) {
  $script:step++
  Write-Progress -Activity 'AI inventory (read-only)' -Status $what -PercentComplete ([int](100 * $script:step / $total))
}

Say "AI inventory  $(Get-Date -Format 'yyyy-MM-dd HH:mm')   folder: $AiRoot"

# 1. Machine ------------------------------------------------------------------
Progress 'Machine'
Head 'MACHINE'
Try-Run {
  $os  = Get-CimInstance Win32_OperatingSystem
  $cpu = Get-CimInstance Win32_Processor | Select-Object -First 1
  $cs  = Get-CimInstance Win32_ComputerSystem
  Say "  OS:   $($os.Caption) $($os.Version)"
  Say "  CPU:  $($cpu.Name.Trim())  ($($cpu.NumberOfCores) cores / $($cpu.NumberOfLogicalProcessors) threads)"
  Say "  RAM:  $(GB $cs.TotalPhysicalMemory) total, $(GB ($os.FreePhysicalMemory * 1KB)) free right now"
}
Try-Run {
  Get-CimInstance Win32_LogicalDisk -Filter 'DriveType=3' | ForEach-Object {
    Say ("  Disk {0}  {1} free of {2}" -f $_.DeviceID, (GB $_.FreeSpace), (GB $_.Size))
  }
}

# 2. GPU ----------------------------------------------------------------------
Progress 'GPU'
Head 'GPU'
$nv = Get-Command nvidia-smi -ErrorAction SilentlyContinue
if ($nv) {
  Try-Run {
    & nvidia-smi --query-gpu=name,memory.total,memory.used,driver_version --format=csv,noheader 2>&1 |
      ForEach-Object { Say "  NVIDIA: $_" }
    Say '  GPU memory per process:'
    & nvidia-smi --query-compute-apps=pid,process_name,used_memory --format=csv,noheader 2>&1 |
      ForEach-Object { Say "    $_" }
  }
} else { Say '  nvidia-smi not found (no NVIDIA card, or driver tools not on PATH)' }
Try-Run {
  Get-CimInstance Win32_VideoController | ForEach-Object {
    Say "  Adapter: $($_.Name)  driver $($_.DriverVersion)"
  }
}

# 3. Installed tools ----------------------------------------------------------
Progress 'Installed tools'
Head 'TOOLS ON PATH'
$tools = 'ollama','python','py','pip','node','npm','git','docker','wsl','conda','uv','lms','llama-server','nvcc'
foreach ($t in $tools) {
  $c = Get-Command $t -ErrorAction SilentlyContinue | Select-Object -First 1
  if (-not $c) { Say ("  {0,-13} -" -f $t); continue }
  $v = ''
  try {
    switch ($t) {
      'wsl'    { $v = (& wsl --version 2>$null | Select-Object -First 1) -replace "`0", '' }
      'docker' { $v = & docker --version 2>$null }
      'lms'    { $v = 'installed' }
      default  { $v = (& $t --version 2>&1 | Select-Object -First 1) }
    }
  } catch { $v = '?' }
  Say ("  {0,-13} {1}   [{2}]" -f $t, "$v".Trim(), $c.Source)
}
Head 'AI APPS INSTALLED (from the Windows apps list)'
Try-Run {
  $keys = 'HKLM:\Software\Microsoft\Windows\CurrentVersion\Uninstall\*',
          'HKLM:\Software\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*',
          'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\*'
  Get-ItemProperty $keys -ErrorAction SilentlyContinue |
    Where-Object { $_.DisplayName -match '(?i)ollama|lm studio|gpt4all|jan|anything ?llm|docker|python|node\.js|cuda|claude|open ?webui|koboldcpp|text-generation|comfy|automatic1111|msty' } |
    Sort-Object DisplayName -Unique |
    ForEach-Object { Say "  $($_.DisplayName)  $($_.DisplayVersion)" }
}

# 4. Local models -------------------------------------------------------------
Progress 'Local models'
Head 'LOCAL MODELS'
if (Get-Command ollama -ErrorAction SilentlyContinue) {
  Say '  ollama list:';  Try-Run { & ollama list 2>&1 | ForEach-Object { Say "    $_" } }
  Say '  ollama ps (loaded in memory now):'; Try-Run { & ollama ps 2>&1 | ForEach-Object { Say "    $_" } }
} else { Say '  ollama not installed' }
$modelDirs = @("$env:USERPROFILE\.ollama\models", "$env:USERPROFILE\.lmstudio\models",
               "$env:USERPROFILE\.cache\lm-studio\models", "$env:USERPROFILE\.cache\huggingface\hub", $AiRoot)
foreach ($d in $modelDirs) {
  if (-not (Test-Path $d)) { continue }
  Try-Run {
    $files = Get-ChildItem $d -Recurse -File -Include *.gguf,*.safetensors,*.bin,*.onnx -ErrorAction SilentlyContinue |
             Where-Object { $_.Length -gt 100MB }
    if ($files) {
      Say "  Big model files under $d :"
      $files | Sort-Object Length -Descending | Select-Object -First 25 |
        ForEach-Object { Say ("    {0,9}  {1}" -f (GB $_.Length), $_.FullName) }
    }
  }
}

# 5. The AI folder ------------------------------------------------------------
Progress "Folder $AiRoot"
Head "FOLDER $AiRoot (names and sizes only, no contents)"
if (Test-Path $AiRoot) {
  $skip = '(?i)\\(node_modules|\.git|venv|\.venv|env|__pycache__|site-packages|\.cache|dist|build)(\\|$)'
  Try-Run {
    Get-ChildItem $AiRoot -Force -ErrorAction SilentlyContinue | ForEach-Object {
      if ($_.PSIsContainer) {
        $all = Get-ChildItem $_.FullName -Recurse -File -Force -ErrorAction SilentlyContinue
        $sz  = ($all | Measure-Object Length -Sum).Sum
        Say ("  [DIR] {0,-40} {1,9}  {2} files" -f $_.Name, (GB $sz), $all.Count)
      } else {
        Say ("  {0,-46} {1,9}  {2}" -f $_.Name, ('{0:n0} KB' -f ($_.Length / 1KB)), $_.LastWriteTime.ToString('yyyy-MM-dd'))
      }
    }
  }
  Say ''
  Say '  Layout (3 levels, skipping node_modules/.git/venv/caches):'
  Try-Run {
    Get-ChildItem $AiRoot -Recurse -Depth 2 -Force -ErrorAction SilentlyContinue |
      Where-Object { $_.FullName -notmatch $skip } | Select-Object -First 400 |
      ForEach-Object {
        $rel = $_.FullName.Substring($AiRoot.Length).TrimStart('\')
        $ind = '  ' * ($rel.Split('\').Count)
        if ($_.PSIsContainer) { Say "  $ind$($_.Name)\" } else { Say "  $ind$($_.Name)" }
      }
  }
  Say ''
  Say '  Start/launch files found (scripts, compose, config names):'
  Try-Run {
    Get-ChildItem $AiRoot -Recurse -Depth 4 -File -Force -ErrorAction SilentlyContinue `
      -Include *.bat,*.cmd,*.ps1,*.sh,docker-compose*.yml,compose*.yaml,package.json,requirements*.txt,pyproject.toml,*.config.json,Modelfile,*.md |
      Where-Object { $_.FullName -notmatch $skip } | Select-Object -First 150 |
      ForEach-Object { Say "    $($_.FullName)" }
  }
} else { Say "  $AiRoot does not exist. Run again with -AiRoot <your folder>." }

# 6. What is running ----------------------------------------------------------
Progress 'Running processes'
Head 'AI-RELATED PROCESSES RUNNING NOW'
$aiPat = '(?i)ollama|python|node|llama|lms|lm studio|docker|wsl|vmmem|uvicorn|gradio|koboldcpp|jan|gpt4all|claude|agent|java'
Try-Run {
  $procs = Get-CimInstance Win32_Process
  $procs | Where-Object { $_.Name -match $aiPat -or $_.CommandLine -match [regex]::Escape($AiRoot) } |
    Sort-Object WorkingSetSize -Descending | Select-Object -First 40 | ForEach-Object {
      Say ("  PID {0,-6} {1,9}  {2}" -f $_.ProcessId, (GB $_.WorkingSetSize), $_.Name)
      Say ("               started by PID {0}: {1}" -f $_.ParentProcessId, (Redact $_.CommandLine))
    }
}
Head 'TOP 15 MEMORY USERS (anything)'
Try-Run {
  Get-Process | Sort-Object WorkingSet64 -Descending | Select-Object -First 15 |
    ForEach-Object { Say ("  {0,9}  {1}" -f (GB $_.WorkingSet64), $_.ProcessName) }
}

# 7. Network ports ------------------------------------------------------------
Progress 'Listening ports'
Head 'PROGRAMS LISTENING ON PORTS (local servers / agent APIs)'
Try-Run {
  $names = @{}; Get-Process | ForEach-Object { $names[$_.Id] = $_.ProcessName }
  Get-NetTCPConnection -State Listen -ErrorAction Stop | Sort-Object LocalPort -Unique |
    Where-Object { $_.LocalPort -lt 49152 } |
    ForEach-Object { Say ("  {0,-15}:{1,-6} {2}" -f $_.LocalAddress, $_.LocalPort, $names[[int]$_.OwningProcess]) }
}

# 8. Docker / WSL -------------------------------------------------------------
Progress 'Docker / WSL'
Head 'DOCKER AND WSL'
if (Get-Command docker -ErrorAction SilentlyContinue) {
  Try-Run { & docker ps -a --format '{{.Names}}  {{.Image}}  {{.Status}}' 2>&1 | ForEach-Object { Say "  docker: $_" } }
}
if (Get-Command wsl -ErrorAction SilentlyContinue) {
  Try-Run { (& wsl -l -v 2>&1) -replace "`0", '' | Where-Object { $_.Trim() } | ForEach-Object { Say "  wsl: $_" } }
}

# 9. Things that start by themselves ------------------------------------------
Progress 'Startup items'
Head 'AUTO-START ITEMS AND SCHEDULED TASKS THAT LOOK AI-RELATED'
Try-Run {
  Get-CimInstance Win32_StartupCommand |
    Where-Object { $_.Command -match $aiPat -or $_.Command -match [regex]::Escape($AiRoot) } |
    ForEach-Object { Say "  startup: $($_.Name) -> $(Redact $_.Command)" }
}
Try-Run {
  Get-ScheduledTask -ErrorAction Stop | Where-Object { $_.TaskPath -notlike '\Microsoft\*' } | ForEach-Object {
    $a = ($_.Actions | ForEach-Object { "$($_.Execute) $($_.Arguments)" }) -join ' ; '
    if ($a -match $aiPat -or $a -match [regex]::Escape($AiRoot) -or $_.TaskName -match $aiPat) {
      Say "  task: $($_.TaskName) [$($_.State)] -> $(Redact $a)"
    }
  }
}
Try-Run {
  Get-Service | Where-Object { $_.Name -match '(?i)ollama|docker|llama|lm' -and $_.Name -notmatch '(?i)^lmhosts$' } |
    ForEach-Object { Say "  service: $($_.Name) [$($_.Status), $($_.StartType)]" }
}

Write-Progress -Activity 'AI inventory (read-only)' -Completed
$file = Join-Path ([Environment]::GetFolderPath('Desktop')) 'ai-inventory.txt'
$out | Set-Content -Path $file -Encoding UTF8
try { $out -join "`r`n" | Set-Clipboard } catch {}
Write-Host ''
Write-Host "Done. Nothing was changed." -ForegroundColor Green
Write-Host "Report saved to: $file"
Write-Host "It is also on your clipboard - paste it into the Claude chat."
