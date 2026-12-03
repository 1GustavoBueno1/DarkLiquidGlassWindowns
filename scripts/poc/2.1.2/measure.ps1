<#
.SYNOPSIS
  PoC 2.1.2 — coleta métricas de um cenário usando contadores de desempenho
  nativos do Windows (PDH, via Get-Counter). Não depende do código da aplicação.

.DESCRIPTION
  A cada amostra, identifica pelos próprios contadores (`ID Process` e
  `Creating Process ID`) a árvore de processos da aplicação:

    app     = liquid-glass-windows.exe (PID informado em -AppPid)
    webview = todos os descendentes do app (msedgewebview2.exe do app)
    dwm     = dwm.exe (compartilhado por todo o sistema)

  Processos msedgewebview2.exe de outras aplicações são ignorados.

  Unidades:
    cpu_*    -> % de UM núcleo lógico (contador `% Processor Time`; 100 = 1 núcleo).
                A máquina possui 16 núcleos lógicos: divida por 16 para % do total.
    priv_*   -> MB de memória privada (`Private Bytes`).
    gpu3d_*  -> % de utilização do motor 3D (`GPU Engine ... engtype_3D`), somada
                entre os processos do grupo.
    gpuany_* -> maior utilização entre todos os tipos de motor (soma por tipo).

.EXAMPLE
  .\measure.ps1 -Scenario B -AppPid 1234 -DurationSec 600 -OutDir .\resultados
  .\measure.ps1 -Scenario A -DurationSec 600 -OutDir .\resultados   # sem app
#>
param(
  [Parameter(Mandatory)] [string]$Scenario,
  [int]$AppPid = 0,
  [int]$DurationSec = 600,
  [int]$IntervalSec = 2,
  [Parameter(Mandatory)] [string]$OutDir
)

$ErrorActionPreference = 'Stop'
New-Item -ItemType Directory -Force $OutDir | Out-Null

# Em Windows localizado, o Get-Counter do PowerShell 5.1 só aceita os nomes no
# idioma do sistema. Traduzimos pelo índice do Perflib (registro); contadores
# sem tradução (ex.: GPU Engine) permanecem em inglês.
$perflib = 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Perflib'
$english = (Get-ItemProperty "$perflib\009" -Name Counter).Counter
$current = (Get-ItemProperty "$perflib\CurrentLanguage" -Name Counter).Counter
$indexOf = @{}; for ($i = 0; $i -lt $english.Count - 1; $i += 2) { if (-not $indexOf.ContainsKey($english[$i + 1])) { $indexOf[$english[$i + 1]] = $english[$i] } }
$nameOf = @{};  for ($i = 0; $i -lt $current.Count - 1; $i += 2) { $nameOf[$current[$i]] = $current[$i + 1] }
function L([string]$en) { $n = $nameOf[$indexOf[$en]]; if ($n) { $n } else { $en } }

$N = @{
  id = L 'ID Process'; parent = L 'Creating Process ID'; cpu = L '% Processor Time'
  priv = L 'Private Bytes'; handles = L 'Handle Count'; gpu = L 'Utilization Percentage'
}
$proc = L 'Process'
$counters = @(
  "\$proc(*)\$($N.id)", "\$proc(*)\$($N.parent)", "\$proc(*)\$($N.cpu)",
  "\$proc(*)\$($N.priv)", "\$proc(*)\$($N.handles)", "\$(L 'GPU Engine')(*)\$($N.gpu)"
)

# Chave = caminho da instância, ex. "\\pc\processo(msedgewebview2#3)".
# `InstanceName` não serve: processos homônimos chegam sem o sufixo "#n".
function Get-InstanceMap($samples, [string]$name) {
  $map = @{}
  foreach ($s in $samples) {
    if ($s.Path -like "*\$name") {
      $map[$s.Path.Substring(0, $s.Path.LastIndexOf('\'))] = [double]$s.CookedValue
    }
  }
  $map
}

$rows = New-Object System.Collections.Generic.List[object]
$maxSamples = [math]::Max(2, [int]($DurationSec / $IntervalSec))

Get-Counter -Counter $counters -SampleInterval $IntervalSec -MaxSamples $maxSamples -ErrorAction SilentlyContinue |
  ForEach-Object {
    $s = $_.CounterSamples
    $ids     = Get-InstanceMap $s $N.id
    $parents = Get-InstanceMap $s $N.parent
    $cpu     = Get-InstanceMap $s $N.cpu
    $priv    = Get-InstanceMap $s $N.priv
    $handles = Get-InstanceMap $s $N.handles

    # Árvore de processos da aplicação nesta amostra.
    $tree = @{}
    if ($AppPid -gt 0 -and $ids.Values -contains $AppPid) {
      $tree[$AppPid] = $true
      do {
        $added = $false
        foreach ($inst in $ids.Keys) {
          $procId = [int]$ids[$inst]
          if (-not $tree.ContainsKey($procId) -and $tree.ContainsKey([int]$parents[$inst])) {
            $tree[$procId] = $true; $added = $true
          }
        }
      } while ($added)
    }

    $r = [ordered]@{
      t = $_.Timestamp.ToString('HH:mm:ss'); scenario = $Scenario
      cpu_app = 0.0; cpu_webview = 0.0; priv_app = 0.0; priv_webview = 0.0
      procs = 0; handles = 0; cpu_dwm = 0.0
      gpu3d_app = 0.0; gpu3d_webview = 0.0; gpuany_webview = 0.0
      gpu3d_dwm = 0.0; gpuany_dwm = 0.0; gpu3d_system = 0.0
    }
    $dwmPid = -1
    foreach ($inst in $ids.Keys) {
      $procId = [int]$ids[$inst]
      if ($inst -like '*(dwm)') { $dwmPid = $procId; $r.cpu_dwm += $cpu[$inst] }
      if (-not $tree.ContainsKey($procId)) { continue }
      $r.procs++
      $r.handles += [int]$handles[$inst]
      if ($procId -eq $AppPid) {
        $r.cpu_app += $cpu[$inst]; $r.priv_app += $priv[$inst] / 1MB
      } else {
        $r.cpu_webview += $cpu[$inst]; $r.priv_webview += $priv[$inst] / 1MB
      }
    }

    # GPU: instâncias "pid_<PID>_luid_..._engtype_<TIPO>".
    $byType = @{ webview = @{}; dwm = @{} }
    foreach ($g in $s) {
      if ($g.Path -notlike "*\$($N.gpu)") { continue }
      if ($g.InstanceName -notmatch '^pid_(\d+)_.*engtype_(.+)$') { continue }
      $procId = [int]$Matches[1]; $type = $Matches[2]; $v = [double]$g.CookedValue
      if ($type -eq '3d') { $r.gpu3d_system += $v }
      $group = $null
      if ($procId -eq $AppPid) { $group = 'app' }
      elseif ($tree.ContainsKey($procId)) { $group = 'webview' }
      elseif ($procId -eq $dwmPid) { $group = 'dwm' }
      if (-not $group) { continue }
      if ($type -eq '3d') { $r["gpu3d_$group"] += $v }
      if ($group -ne 'app') { $byType[$group][$type] += $v }
    }
    foreach ($group in 'webview', 'dwm') {
      if ($byType[$group].Count) { $r["gpuany_$group"] = ($byType[$group].Values | Measure-Object -Maximum).Maximum }
    }
    $rows.Add([pscustomobject]$r)
  }

if ($AppPid -gt 0 -and -not ($rows | Where-Object { $_.procs -gt 0 })) {
  Write-Warning "Nenhuma amostra encontrou o processo ${AppPid}: verifique o PID e os contadores."
}
if (-not ($rows | Where-Object { $_.cpu_dwm -gt 0 -or $_.gpu3d_dwm -gt 0 })) {
  Write-Warning 'Nenhuma amostra do dwm.exe: os contadores de processo podem não ter sido lidos.'
}

$csv = Join-Path $OutDir "$Scenario.csv"
$rows | Export-Csv -NoTypeInformation -Encoding UTF8 $csv

# Resumo: mediana e p95 de cada métrica.
function Get-Percentile([double[]]$values, [double]$p) {
  if (-not $values.Count) { return [double]::NaN }
  $sorted = $values | Sort-Object
  $rank = [math]::Ceiling($p / 100 * $sorted.Count) - 1
  $sorted[[math]::Max(0, [math]::Min($rank, $sorted.Count - 1))]
}
$metrics = 'cpu_app','cpu_webview','priv_app','priv_webview','procs','handles','cpu_dwm','gpu3d_app','gpu3d_webview','gpuany_webview','gpu3d_dwm','gpuany_dwm','gpu3d_system'
$summary = foreach ($m in $metrics) {
  $v = [double[]]($rows | ForEach-Object { $_.$m })
  [pscustomobject]@{ scenario = $Scenario; metric = $m; samples = $v.Count
    median = [math]::Round((Get-Percentile $v 50), 3); p95 = [math]::Round((Get-Percentile $v 95), 3)
    max = [math]::Round(($v | Measure-Object -Maximum).Maximum, 3) }
}
$summary | Export-Csv -NoTypeInformation -Encoding UTF8 (Join-Path $OutDir "$Scenario.summary.csv")
$summary | Format-Table -AutoSize | Out-String
