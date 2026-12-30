<#!
Autoajustador de Equipo (Windows) - PowerShell
Detecta cambios de RAM/disco/CPU, aplica ajustes seguros y limpia temporales.
#>
[CmdletBinding()]
param(
  [switch]$Apply,
  [switch]$NoClean,
  [switch]$CleanOnly,
  [switch]$DryRun,
  [switch]$ShowState
)

$ErrorActionPreference = 'SilentlyContinue'
$AppName = 'autoajustador'
$Version = '1.0.0'
$ConfigDir = Join-Path $env:APPDATA $AppName
$StateFile = Join-Path $ConfigDir 'state.json'
$LogFile = Join-Path $ConfigDir 'autoajustador.log'
$ReportFile = Join-Path $ConfigDir 'last_report.txt'
New-Item -ItemType Directory -Force -Path $ConfigDir | Out-Null

function Write-Log {
  param([string]$Message)
  $ts = (Get-Date).ToString('s')
  $line = "[$ts] $Message"
  $line | Tee-Object -FilePath $LogFile -Append
}

function Get-RamBytes {
  try {
    return [int64](Get-CimInstance Win32_ComputerSystem).TotalPhysicalMemory
  } catch {
    $v = (Get-WmiObject Win32_ComputerSystem).TotalPhysicalMemory
    return [int64]$v
  }
}

function Get-CpuInfo {
  $cpu = Get-CimInstance Win32_Processor | Select-Object -First 1 Name,NumberOfLogicalProcessors
  return [pscustomobject]@{
    model = $cpu.Name
    logical_cores = [int]$cpu.NumberOfLogicalProcessors
    architecture = $env:PROCESSOR_ARCHITECTURE
  }
}

function Get-DiskSignature {
  $disks = @()
  try {
    $pd = Get-PhysicalDisk | Select-Object FriendlyName,Size,MediaType
    foreach ($d in $pd) {
      $type = 'unknown'
      if ($d.MediaType -match 'SSD' -or $d.MediaType -match 'Solid') { $type = 'ssd' }
      elseif ($d.MediaType -match 'HDD' -or $d.MediaType -match 'Hard') { $type = 'hdd' }
      $disks += [pscustomobject]@{
        name = $d.FriendlyName
        size_bytes = [int64]$d.Size
        type = $type
        model = $d.FriendlyName
      }
    }
  } catch {
    $dd = Get-CimInstance Win32_DiskDrive | Select-Object Model,Size,MediaType
    foreach ($d in $dd) {
      $type = 'unknown'
      if ($d.MediaType -match 'SSD' -or $d.Model -match 'SSD') { $type = 'ssd' }
      elseif ($d.MediaType -match 'Fixed' -or $d.MediaType -match 'Hard') { $type = 'hdd' }
      $disks += [pscustomobject]@{
        name = $d.Model
        size_bytes = [int64]$d.Size
        type = $type
        model = $d.Model
      }
    }
  }
  return $disks
}

function Get-Specs {
  $ram = Get-RamBytes
  $cpu = Get-CpuInfo
  $disks = Get-DiskSignature
  $obj = [ordered]@{
    timestamp = (Get-Date).ToString('s')
    hostname = $env:COMPUTERNAME
    os = [ordered]@{
      system = 'Windows'
      release = [System.Environment]::OSVersion.Version.ToString()
      machine = $env:PROCESSOR_ARCHITECTURE
    }
    cpu = $cpu
    ram_bytes = [int64]$ram
    ram_gib = [math]::Round($ram / 1GB, 2)
    disk_signature = $disks
  }
  return $obj
}

function Clean-Temps {
  param([switch]$DryRun)
  $targets = @($env:TEMP, $env:TMP, (Join-Path $env:LOCALAPPDATA 'Temp'), (Join-Path $env:WINDIR 'Temp'))
  $targets = $targets | Where-Object { $_ -and (Test-Path $_) } | Select-Object -Unique
  $freed = [int64]0
  $count = 0
  foreach ($t in $targets) {
    Get-ChildItem -LiteralPath $t -Force -ErrorAction SilentlyContinue | ForEach-Object {
      try {
        $size = 0
        if (-not $_.PSIsContainer) { $size = $_.Length } else { $size = (Get-ChildItem -LiteralPath $_.FullName -Recurse -Force -ErrorAction SilentlyContinue | Measure-Object -Property Length -Sum).Sum }
        if ($DryRun) {
          $freed += [int64]$size; $count++
        } else {
          Remove-Item -LiteralPath $_.FullName -Recurse -Force -ErrorAction SilentlyContinue
          if (-not (Test-Path $_.FullName)) { $freed += [int64]$size; $count++ }
        }
      } catch {}
    }
  }
  $mb = [math]::Round($freed / 1MB, 2)
  Write-Log "Temp cleanup: $count items, freed approx $mb MB (dry_run=$($DryRun.IsPresent))"
  return [pscustomobject]@{ freed_bytes = $freed; freed_mb = $mb; count = $count; dry_run = $DryRun.IsPresent }
}

function Get-Profile {
  param($Specs)
  $ram = [double]$Specs.ram_gib
  $hasSsd = $false; $hasHdd = $false
  foreach ($d in $Specs.disk_signature) { if ($d.type -eq 'ssd') { $hasSsd = $true }; if ($d.type -eq 'hdd') { $hasHdd = $true } }
  $tier = if ($ram -lt 4) { 'low' } elseif ($ram -lt 8) { 'medium' } else { 'high' }
  $plan = if ($tier -eq 'high') { 'High performance' } else { 'Balanced' }
  $recs = @()
  if ($tier -eq 'low') { $recs += 'RAM baja: reduce apps de inicio, usa apps ligeras, limpia temporales.' }
  elseif ($tier -eq 'medium') { $recs += 'RAM media: mantiene inicio moderado y limpia temporales periodicamente.' }
  else { $recs += 'RAM amplia: prioriza respuesta y evita bloat de inicio.' }
  if ($hasSsd) { $recs += 'SSD detectado: usa TRIM/Optimize, evita desfragmentacion clasica.' }
  if ($hasHdd) { $recs += 'HDD detectado: programa desfragmentacion periodica.' }
  return [pscustomobject]@{ tier = $tier; power_plan = $plan; has_ssd = $hasSsd; has_hdd = $hasHdd; recommendations = $recs }
}

function Test-IsAdmin {
  $id = [Security.Principal.WindowsIdentity]::GetCurrent()
  $p = New-Object Security.Principal.WindowsPrincipal($id)
  return $p.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

function Apply-Tuning {
  param($Profile, [switch]$DryRun)
  $isAdmin = Test-IsAdmin
  $planGuid = '381b4222-f694-41f0-9685-ff5bb260df2e' # Balanced
  if ($Profile.power_plan -match 'High') { $planGuid = '8c5e7fda-e8bf-4a96-9a85-a6e23a8c635c' }
  if (-not $isAdmin) {
    Write-Log "Not admin: cannot change power plan automatically. Recommended: $($Profile.power_plan) ($planGuid)"
    return
  }
  if ($DryRun) {
    Write-Log "[dry-run] would run powercfg /S $planGuid"
  } else {
    powercfg /S $planGuid | Out-Null
    Write-Log "Applied power plan: $($Profile.power_plan) ($planGuid)"
  }
}

# Main
if ($ShowState) {
  if (Test-Path $StateFile) { Get-Content -Raw -Path $StateFile } else { Write-Output 'No state file found.' }
  exit 0
}

if ($CleanOnly) {
  $r = Clean-Temps -DryRun:$DryRun
  $r | ConvertTo-Json -Depth 5
  exit 0
}

Write-Log "=== $AppName v$Version (Windows) ==="
$specs = Get-Specs
$old = $null
if (Test-Path $StateFile) {
  try { $old = Get-Content -Raw -Path $StateFile | ConvertFrom-Json } catch {}
}

$changes = @()
if ($null -eq $old) {
  Write-Log "No previous state. Saving baseline."
} else {
  if ([int64]$old.ram_bytes -ne [int64]$specs.ram_bytes) { $changes += "RAM: $($old.ram_gib) GiB -> $($specs.ram_gib) GiB" }
  $oldSig = ($old.disk_signature | ConvertTo-Json -Compress)
  $newSig = ($specs.disk_signature | ConvertTo-Json -Compress)
  if ($oldSig -ne $newSig) { $changes += "Disk configuration changed" }
  if ($old.cpu.logical_cores -ne $specs.cpu.logical_cores) { $changes += "CPU cores changed: $($old.cpu.logical_cores) -> $($specs.cpu.logical_cores)" }
  if ($changes.Count -eq 0) { Write-Log "No hardware changes detected." } else { Write-Log "Hardware changes detected:"; $changes | ForEach-Object { Write-Log " - $_" } }
}

$profile = Get-Profile -Specs $specs
Write-Log "Profile tier: $($profile.tier)"
$profile.recommendations | ForEach-Object { Write-Log "Rec: $_" }

if ($Apply) {
  Apply-Tuning -Profile $profile -DryRun:$DryRun
} else {
  Write-Log "Tuning not applied. Use -Apply to apply safe tuning."
}

$cleanup = $null
if (-not $NoClean) {
  $cleanup = Clean-Temps -DryRun:$DryRun
}

($specs | ConvertTo-Json -Depth 8) | Set-Content -Path $StateFile -Encoding UTF8
Write-Log "State saved to $StateFile"

# Console report
"Autoajustador v$Version" 
"Host: $($specs.hostname)"
"OS: Windows $($specs.os.release) ($($specs.os.machine))"
"CPU: $($specs.cpu.model) ($($specs.cpu.logical_cores) cores)"
"RAM: $($specs.ram_gib) GiB"
"Disks:"
foreach ($d in $specs.disk_signature) { " - $($d.name): $([math]::Round($d.size_bytes/1GB,2)) GiB type=$($d.type)" }
if ($null -eq $old) { "Changes: baseline saved" } elseif ($changes.Count -eq 0) { "Changes: none" } else { "Changes:"; $changes | ForEach-Object { " - $_" } }
"Profile: $($profile.tier)"
"Recommendations:"; $profile.recommendations | ForEach-Object { " - $_" }
if ($cleanup) { "Temp cleanup: freed $($cleanup.freed_mb) MB (dry_run=$($cleanup.dry_run))" }
"Log: $LogFile"
