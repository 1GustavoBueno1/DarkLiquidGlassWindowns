<#
.SYNOPSIS
  PoC 2.1.2 — coleta métricas de um cenário usando contadores de desempenho
  nativos do Windows (PDH, via Get-Counter). Não depende do código da aplicação.

.DESCRIPTION
  Identidade do processo monitorado:
    -AppPid e -AppCreationTime (FILETIME UTC, registrado por quem iniciou o
    processo) precisam corresponder ao processo real. O script abre um handle
    próprio para o PID (impede a reutilização do PID durante a coleta), compara
    o horário de criação e verifica, a cada amostra, se o processo continua em
    execução. Divergência = falha de identidade (código 3), sem coleta.

  Grupos:
    app     = processo -AppPid
    webview = descendentes do app (Toolhelp, filtrados por horário de criação),
              conferidos a cada amostra contra a árvore vista pelo PDH
    dwm     = dwm.exe da sessão atual (compartilhado por todo o sistema)

  Validade: ver PocMetrics.psm1. Valores indisponíveis ficam vazios no CSV;
  nunca são substituídos por zero.

  GPU: o Get-Counter fixa as instâncias de "GPU Engine" no início. A cada
  amostra, a lista ATUAL de instâncias é lida (PerformanceCounterCategory, sem
  cache dentro do processo) e comparada à consulta: motor de um grupo fora da
  consulta = métrica de GPU do grupo indisponível naquela amostra. Cada
  descendente recebe um handle próprio quando entra na árvore (criação
  conferida com a da árvore); se ele sair da árvore com leitura de GPU válida,
  o handle comprova a identidade (sem reutilização de PID, existente no
  intervalo) e a leitura é contabilizada; sem comprovação, a GPU do grupo fica
  indisponível naquela amostra. Ao final,
  uma lista obtida em outro processo é comparada à inicial (verificação
  adicional).

  -RunToken: identificador da coleta (32 dígitos hexadecimais) gravado no
  status.json; o executor só aceita relatórios com o token que ele gerou.

  Unidades:
    cpu_*    -> % de UM núcleo lógico (`% Processor Time`; 100 = 1 núcleo).
    priv_*   -> MiB (Private Bytes / 1.048.576).
    gpu3d_*  -> % de utilização do motor 3D (`GPU Engine`), somada no grupo.
    gpuany_* -> maior soma entre os tipos de motor do grupo.

  Arquivos gerados em -OutDir (nunca sobrescritos):
    <cenário>.csv          amostras (ponto decimal; vazio = indisponível)
    <cenário>.summary.csv  esperadas/coletadas/válidas/inválidas, cobertura, estatísticas
    <cenário>.status.json  status final, motivos, identidade, critérios
    <cenário>.measure.log  log da coleta e erros do PDH

  Códigos de saída:
    0 = Sucesso, 1 = Falha, 2 = Incompleto, 3 = Falha de identidade.

.EXAMPLE
  .\measure.ps1 -Scenario B -AppPid 1234 -AppCreationTime 134094... -DurationSec 600 -OutDir .\run-x
  .\measure.ps1 -Scenario A -DurationSec 600 -OutDir .\run-x   # sem app
#>
param(
  [Parameter(Mandatory)] [string]$Scenario,
  [int]$AppPid = 0,
  [long]$AppCreationTime = 0,
  [int]$DurationSec = 600,
  [int]$IntervalSec = 2,
  [string]$RunToken = '',
  [Parameter(Mandatory)] [string]$OutDir
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 3.0
Import-Module (Join-Path $PSScriptRoot 'PocNative.psm1') -Force
Import-Module (Join-Path $PSScriptRoot 'PocMetrics.psm1') -Force

$EXIT = @{ Sucesso = 0; Falha = 1; Incompleto = 2; Identidade = 3 }

# Validação dos parâmetros antes de qualquer escrita: o nome do cenário compõe
# nomes de arquivo.
$paramError = $null
if ($Scenario -notmatch '^[A-Za-z0-9_-]{1,32}$') { $paramError = "nome de cenário inválido: '$Scenario'" }
elseif ($IntervalSec -lt 1 -or $IntervalSec -gt 60) { $paramError = "IntervalSec fora de 1..60: $IntervalSec" }
elseif ($DurationSec -lt $IntervalSec -or $DurationSec -gt 86400) { $paramError = "DurationSec inválido: $DurationSec" }
elseif ($AppPid -lt 0) { $paramError = "AppPid inválido: $AppPid" }
elseif ($AppPid -gt 0 -and $AppCreationTime -le 0) { $paramError = 'AppCreationTime é obrigatório quando AppPid é informado' }
elseif ($RunToken -and $RunToken -cnotmatch '^[0-9a-f]{32}$') { $paramError = 'RunToken inválido (esperados 32 dígitos hexadecimais minúsculos)' }
if ($paramError) { Write-Error $paramError -ErrorAction Continue; exit $EXIT.Falha }

New-Item -ItemType Directory -Force $OutDir | Out-Null
$paths = @{
  csv = Join-Path $OutDir "$Scenario.csv"; summary = Join-Path $OutDir "$Scenario.summary.csv"
  status = Join-Path $OutDir "$Scenario.status.json"; log = Join-Path $OutDir "$Scenario.measure.log"
}
foreach ($p in $paths.Values) {
  if (Test-Path -LiteralPath $p) { Write-Error "arquivo já existe, não será sobrescrito: $p" -ErrorAction Continue; exit $EXIT.Falha }
}
Set-PocLog $paths.log

$expected = [math]::Max(2, [int][math]::Floor($DurationSec / $IntervalSec))
$rows = New-Object System.Collections.Generic.List[object]
$fatal = New-Object System.Collections.Generic.List[string]
$identityFailure = $false
$invalidated = @{}
$pdhErrors = @()
$appHandle = $null
$app = $null
$dwmPid = -1
$startedAt = Get-Date
$maxGapSec = 0.0
$gpuListErrors = 0
# Handles dos descendentes, abertos quando entram na árvore (Update-TreeHandle):
# comprovam a identidade de quem sai da árvore com leitura de GPU válida.
$treeHandles = @{}

try {
  # ---- identidade do processo monitorado
  if ($AppPid -gt 0) {
    try { $appHandle = [PocNative]::OpenForQuery($AppPid) }
    catch { $identityFailure = $true; throw "PID $AppPid inexistente ou inacessível: $($_.Exception.Message)" }
    $creation = [PocNative]::GetCreationTime($appHandle)
    if ($creation -ne $AppCreationTime) {
      $identityFailure = $true
      throw "PID $AppPid tem horário de criação $creation, esperado $AppCreationTime (PID reutilizado ou processo diferente)"
    }
    # Estado que não pode ser consultado (WAIT_FAILED) = identidade não confirmada.
    $running = try { [PocNative]::IsRunning($appHandle) } catch { $identityFailure = $true; throw "estado do processo $AppPid não pôde ser consultado: $($e = $_.Exception; if ($e.InnerException) { $e.InnerException.Message } else { $e.Message })" }
    if (-not $running) { $identityFailure = $true; throw "processo $AppPid já encerrado" }
    $app = [ordered]@{ pid = $AppPid; creationTime = $creation; imagePath = [PocNative]::GetImagePath($appHandle) }
    Write-PocLog INFO "[$Scenario] identidade confirmada: PID $AppPid, $($app.imagePath)"
  }
  $dwmPid = Get-DwmPid

  # ---- nomes dos contadores
  # Em Windows localizado, o Get-Counter do PowerShell 5.1 só aceita os nomes no
  # idioma do sistema. Traduzimos pelo índice do Perflib (registro); contadores
  # sem tradução (ex.: GPU Engine) permanecem em inglês.
  $perflib = 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Perflib'
  $english = (Get-ItemProperty "$perflib\009" -Name Counter).Counter
  $current = (Get-ItemProperty "$perflib\CurrentLanguage" -Name Counter).Counter
  $indexOf = @{}; for ($i = 0; $i -lt $english.Count - 1; $i += 2) { if (-not $indexOf.ContainsKey($english[$i + 1])) { $indexOf[$english[$i + 1]] = $english[$i] } }
  $nameOf = @{};  for ($i = 0; $i -lt $current.Count - 1; $i += 2) { $nameOf[$current[$i]] = $current[$i + 1] }
  function L([string]$en) { $idx = $indexOf[$en]; $n = if ($idx) { $nameOf[$idx] } else { $null }; if ($n) { $n } else { $en } }

  $N = @{
    id = L 'ID Process'; parent = L 'Creating Process ID'; cpu = L '% Processor Time'
    priv = L 'Private Bytes'; handles = L 'Handle Count'; gpu = L 'Utilization Percentage'
  }
  $procObj = L 'Process'; $gpuObj = L 'GPU Engine'
  $counters = @(
    "\$procObj(*)\$($N.id)", "\$procObj(*)\$($N.parent)", "\$procObj(*)\$($N.cpu)",
    "\$procObj(*)\$($N.priv)", "\$procObj(*)\$($N.handles)", "\$gpuObj(*)\$($N.gpu)"
  )

  $metricNames = @((Get-MetricDefinitions).name)
  $header = @('t', 'scenario') + $metricNames + @('tree_pids', 'notes')
  [IO.File]::WriteAllText($paths.csv, (ConvertTo-CsvLine $header) + "`r`n", [Text.UTF8Encoding]::new($false))
  Write-PocLog INFO "[$Scenario] coleta: $expected amostras previstas, intervalo ${IntervalSec}s, dwm PID $dwmPid"

  $initialGpu = $null
  $lastTree = @()
  $prevTree = $null
  $prevGpuNow = $null
  $prevTime = $null
  $gpuCategory = [Diagnostics.PerformanceCounterCategory]::new($gpuObj)

  # Get-Counter expande os curingas uma única vez, no início. Erros não
  # terminais (amostras inválidas) são registrados em $pdhErrors; o status de
  # cada valor é verificado em ConvertTo-MetricRow.
  Get-Counter -Counter $counters -SampleInterval $IntervalSec -MaxSamples $expected -ErrorAction SilentlyContinue -ErrorVariable +pdhErrors |
    ForEach-Object {
      $set = $_
      if ($null -ne $appHandle) {
        $running = try { [PocNative]::IsRunning($appHandle) } catch { $identityFailure = $true; throw "estado do processo monitorado $AppPid não pôde ser consultado: $($e = $_.Exception; if ($e.InnerException) { $e.InnerException.Message } else { $e.Message })" }
        if (-not $running) { throw "processo monitorado $AppPid encerrou durante a coleta" }
      }
      if ($null -ne $prevTime) { $maxGapSec = [math]::Max($maxGapSec, ($set.Timestamp - $prevTime).TotalSeconds) }
      $intervalStart = $prevTime
      $prevTime = $set.Timestamp

      # dwm reiniciado: o novo PID passa a valer. Se não houver exatamente um
      # dwm.exe na sessão, as métricas do dwm desta amostra ficam indisponíveis.
      $nowDwm = try { Get-DwmPid } catch { Write-PocLog AVISO "[$Scenario] $($_.Exception.Message)"; -1 }
      if ($nowDwm -ne $dwmPid) { Write-PocLog AVISO "[$Scenario] dwm.exe mudou de PID ($dwmPid -> $nowDwm)"; $dwmPid = $nowDwm }

      $tree = $null; $uncertain = $null; $departed = @{}
      if ($AppPid -gt 0) {
        $times = [PocNative]::ProcessTreeTimes($AppPid, $AppCreationTime, [PocNative]::SnapshotProcesses(), [ref]$uncertain)
        $tree = [int[]]@($times.Keys | Sort-Object)
        $lastTree = $tree
        Update-TreeHandle $treeHandles $times $AppPid
        if ($null -ne $prevTree) {
          $departed = Get-DepartedIdentity -Registry $treeHandles -PreviousTree $prevTree -Tree $tree -AppPid $AppPid -IntervalStartFileTime $intervalStart.ToFileTimeUtc()
        }
      }
      # Lista atual dos motores de GPU, logo após a amostra ($null = indisponível).
      $gpuNow = try { [string[]]$gpuCategory.GetInstanceNames() } catch {
        $gpuListErrors++
        if ($gpuListErrors -le 3) { Write-PocLog AVISO "[$Scenario] lista atual de motores de GPU indisponível: $($_.Exception.Message)" }
        $null
      }
      $samples = @($set.CounterSamples)
      if ($null -eq $initialGpu) {
        $initialGpu = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
        foreach ($s in $samples) { if ($s.Path -like "*\$($N.gpu)") { [void]$initialGpu.Add($s.InstanceName) } }
      }
      # A partir da 2ª amostra, a lista anterior também é verificada ($null = aquela leitura falhou).
      $previous = @{}; if ($rows.Count -gt 0) { $previous.PreviousGpuInstances = $prevGpuNow }
      $row = ConvertTo-MetricRow -Samples $samples -Names $N -AppPid $AppPid -Tree $tree -TreeUncertain $uncertain `
        -DwmPid $dwmPid -Timestamp $set.Timestamp.ToString('o') -Scenario $Scenario -GpuInstances $gpuNow -PreviousTree $prevTree `
        -DepartedIdentity $departed @previous
      $prevTree = $tree
      $prevGpuNow = $gpuNow
      $rows.Add($row)
      $fields = @($header | ForEach-Object { $row.$_ })
      [IO.File]::AppendAllText($paths.csv, (ConvertTo-CsvLine $fields) + "`r`n", [Text.UTF8Encoding]::new($false))
    }

  # ---- motores de GPU criados durante a coleta (verificação adicional)
  # A cobertura principal é verificada a cada amostra (ConvertTo-MetricRow).
  # Aqui, uma lista obtida em outro processo (sem o cache do PDH deste) é
  # comparada à inicial; motores novos dos grupos monitorados invalidam as
  # métricas de GPU do grupo em todas as amostras.
  if ($null -ne $initialGpu) {
    $gpuGroups = @{ gpu3d_app = @($AppPid); gpu3d_webview = @($lastTree | Where-Object { $_ -ne $AppPid }); gpu3d_dwm = @($dwmPid) }
    $gpuGroups.gpuany_webview = $gpuGroups.gpu3d_webview; $gpuGroups.gpuany_dwm = $gpuGroups.gpu3d_dwm
    $fresh = $null
    try {
      $cmd = "[Diagnostics.PerformanceCounterCategory]::new('$gpuObj').GetInstanceNames()"
      $fresh = @(& "$PSHOME\powershell.exe" -NoProfile -NonInteractive -Command $cmd)
      if ($LASTEXITCODE -ne 0) { throw "código $LASTEXITCODE" }
    } catch {
      Write-PocLog ERRO "[$Scenario] verificação de instâncias de GPU indisponível: $_"
      $fresh = $null
    }
    foreach ($metric in $gpuGroups.Keys) {
      if ($metric -like '*_app' -and $AppPid -le 0) { continue }
      if ($metric -like '*_webview' -and $AppPid -le 0) { continue }
      if ($null -eq $fresh) { $invalidated[$metric] = 'verificação de instâncias de GPU indisponível'; continue }
      $pids = $gpuGroups[$metric]
      $new = @($fresh | Where-Object { $_ -match '^pid_(\d+)_' -and $pids -contains [int]$Matches[1] -and -not $initialGpu.Contains($_) })
      if ($new.Count) {
        $invalidated[$metric] = "motores de GPU criados durante a coleta: $($new.Count)"
        Write-PocLog AVISO "[$Scenario] ${metric}: $($new.Count) instâncias de GPU novas; métrica invalidada"
      }
    }
  }
  if ($rows.Count -eq 0) { throw 'nenhuma amostra retornada pelo PDH' }
} catch {
  $fatal.Add([string]$_.Exception.Message)
  Write-PocLog ERRO "[$Scenario] $($_.Exception.Message)"
} finally {
  if ($null -ne $appHandle) { $appHandle.Dispose() }
  Close-TreeHandle $treeHandles
}

# ---- erros do PDH, resumo e status (também em caso de falha: dados parciais)
# -ErrorVariable pode conter ErrorRecord ou exceções diretamente.
foreach ($e in $pdhErrors) {
  $msg = if ($e -is [Management.Automation.ErrorRecord]) { $e.Exception.Message } elseif ($e -is [Exception]) { $e.Message } else { [string]$e }
  Write-PocLog AVISO "[$Scenario] PDH: $msg"
}
$summary = @(Get-MetricSummary -Rows $rows.ToArray() -Expected $expected -AppPid $AppPid -Invalidated $invalidated)
$state = Get-CollectionStatus -Summary $summary -Fatal $fatal.ToArray()
$exitCode = if ($identityFailure) { $EXIT.Identidade } else { $EXIT[$state.status] }

$sumHeader = 'scenario', 'metric', 'unit', 'applicable', 'required', 'expected', 'collected', 'valid', 'invalid', 'missing', 'coverage', 'median', 'p95', 'min', 'max', 'note'
$lines = @(ConvertTo-CsvLine $sumHeader) + @($summary | ForEach-Object { $s = $_; ConvertTo-CsvLine (@($Scenario) + @($sumHeader[1..15] | ForEach-Object { $s.$_ })) })
[IO.File]::WriteAllLines($paths.summary, [string[]]$lines, [Text.UTF8Encoding]::new($false))

[ordered]@{
  scenario = $Scenario; runToken = $RunToken; status = $state.status; exitCode = $exitCode; identityFailure = $identityFailure
  reasons = @($state.reasons); startedAt = $startedAt.ToString('o'); endedAt = (Get-Date).ToString('o')
  expectedSamples = $expected; collectedSamples = $rows.Count; intervalSec = $IntervalSec; maxGapSec = [math]::Round($maxGapSec, 3)
  pdhErrorCount = @($pdhErrors).Count; gpuListErrorCount = $gpuListErrors; app = $app; dwmPid = $dwmPid
  criteria = 'métricas obrigatórias: 100% das amostras previstas válidas; gpu3d_system informativa'
  invalidatedAfterCollection = $invalidated
} | ConvertTo-Json -Depth 4 | Set-Content -LiteralPath $paths.status -Encoding UTF8

$summary | Where-Object { $_.applicable } | Format-Table metric, valid, expected, @{ n = 'coverage'; e = { '{0:P1}' -f $_.coverage } }, median, p95, max -AutoSize | Out-String | Write-Host
Write-PocLog INFO "[$Scenario] status: $($state.status) (código $exitCode)$(if ($state.reasons) { ' - ' + ($state.reasons -join ' | ') })"
exit $exitCode
