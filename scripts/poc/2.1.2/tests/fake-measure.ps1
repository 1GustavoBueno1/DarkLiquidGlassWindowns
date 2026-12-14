<#
.SYNOPSIS
  Coletor ARTIFICIAL para os testes do executor (PoC 2.1.2). Não é usado no
  benchmark: test-runner.ps1 copia run-baseline.ps1 e os módulos para uma pasta
  temporária e coloca este arquivo no lugar de measure.ps1.

.DESCRIPTION
  Aceita os mesmos parâmetros de measure.ps1. O comportamento vem da variável
  de ambiente POC212_FAKE_MEASURE_MODE (herdada do executor):

    valid          relatório correto (token atual), Sucesso, código 0, com dados
                   brutos e resumo coerentes (gerados pelas funções de PocMetrics)
    success-short-csv    como valid, mas o CSV tem um registro a menos que o declarado
    success-header-only  como valid, mas o CSV contém apenas o cabeçalho
    success-dup-pids     como valid (com app), mas tree_pids repete um PID e procs conta a repetição
    incompleto     relatório correto, Incompleto, código 2
    stale-success  grava um relatório "antigo" (sem o token atual) indicando
                   Sucesso, grava dados parciais e termina com código 1
    missing        dados parciais, nenhum relatório, código 1
    mismatch       relatório correto indicando Sucesso/0, mas termina com código 2
    corrupt        relatório com JSON inválido, código 0
    wrong-scenario relatório com o token atual, mas de outro cenário, código 0
    identity       relatório correto de falha de identidade (Falha), código 3
    linger         escreve uma linha em stdout e outra em stderr e continua em
                   execução por até 120 s (coletor remanescente), sem relatório
    early-error    como measure.ps1 com parâmetro inválido: erro em stderr ANTES
                   de qualquer arquivo (inclusive measure.log), código 1

  POC212_FAKE_REPORT_PADDING=N (opcional): o relatório ganha um motivo extra de
  N caracteres, copiado pelo executor para run-status.json (relatório final
  maior que o buffer de 4096 bytes do FileStream; testes de gravação atômica).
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
$mode = $env:POC212_FAKE_MEASURE_MODE
$expected = [math]::Max(2, [int][math]::Floor($DurationSec / $IntervalSec))
$enc = [Text.UTF8Encoding]::new($false)
function Write-Data {
  [IO.File]::WriteAllText((Join-Path $OutDir "$Scenario.csv"), "`"t`",`"scenario`"`r`n`"parcial`",`"$Scenario`"`r`n", $enc)
  [IO.File]::WriteAllText((Join-Path $OutDir "$Scenario.summary.csv"), "`"scenario`",`"metric`"`r`n`"$Scenario`",`"x`"`r`n", $enc)
}
# Dados coerentes, no mesmo formato do coletor real: registros com valores
# sintéticos e resumo calculado por Get-MetricSummary. -DropRows remove os
# últimos registros do CSV depois do cálculo (o resumo continua declarando todos).
function Write-ValidData([int]$DropRows = 0, [switch]$DuplicatePid) {
  Import-Module (Join-Path $PSScriptRoot 'PocMetrics.psm1') -Force
  $defs = @(Get-MetricDefinitions)
  $header = @('t', 'scenario') + @($defs.name) + @('tree_pids', 'notes')
  $t0 = [DateTime]::new(2026, 12, 8, 12, 0, 0, [DateTimeKind]::Utc)
  $rows = @(for ($i = 0; $i -lt $expected; $i++) {
    $r = [ordered]@{ t = $t0.AddSeconds($IntervalSec * $i).ToString('o'); scenario = $Scenario }
    foreach ($d in $defs) { $r[$d.name] = if ($d.group -eq 'app' -and $AppPid -le 0) { $null } else { 1.25 + $i } }
    if ($AppPid -gt 0) { if ($DuplicatePid) { $r.procs = 3; $r.tree_pids = "$AppPid 4194300 4194300" } else { $r.procs = 2; $r.tree_pids = "$AppPid 4194300" }; $r.priv_total_mib = $r.priv_app_mib + $r.priv_webview_mib } else { $r.tree_pids = '' }
    $r.notes = ''
    [pscustomobject]$r
  })
  $lines = @(ConvertTo-CsvLine $header) + @($rows | ForEach-Object { $row = $_; ConvertTo-CsvLine @($header | ForEach-Object { $row.$_ }) })
  [IO.File]::WriteAllLines((Join-Path $OutDir "$Scenario.csv"), [string[]]@($lines[0..($lines.Count - 1 - $DropRows)]), $enc)
  $summary = @(Get-MetricSummary -Rows $rows -Expected $expected -AppPid $AppPid)
  $sumHeader = 'scenario', 'metric', 'unit', 'applicable', 'required', 'expected', 'collected', 'valid', 'invalid', 'missing', 'coverage', 'median', 'p95', 'min', 'max', 'note'
  $sl = @(ConvertTo-CsvLine $sumHeader) + @($summary | ForEach-Object { $s = $_; ConvertTo-CsvLine (@($Scenario) + @($sumHeader[1..15] | ForEach-Object { $s.$_ })) })
  [IO.File]::WriteAllLines((Join-Path $OutDir "$Scenario.summary.csv"), [string[]]$sl, $enc)
}
function Write-Report([string]$Status, [int]$Code, [string]$Token, [string]$Name = $Scenario) {
  $reasons = @("coletor artificial: $mode")
  if ([int]$env:POC212_FAKE_REPORT_PADDING -gt 0) { $reasons += 'preenchimento do teste: ' + ('x' * [int]$env:POC212_FAKE_REPORT_PADDING) }
  $json = [ordered]@{
    scenario = $Name; status = $Status; exitCode = $Code; identityFailure = ($Code -eq 3); runToken = $Token
    reasons = $reasons; expectedSamples = $expected; collectedSamples = $expected
    app = $(if ($AppPid -gt 0) { [ordered]@{ pid = $AppPid; creationTime = $AppCreationTime } } else { $null })
    invalidatedAfterCollection = @{}
  } | ConvertTo-Json -Depth 3
  [IO.File]::WriteAllText((Join-Path $OutDir "$Scenario.status.json"), $json, $enc)
}
Start-Sleep -Milliseconds 500
switch ($mode) {
  'valid'          { Write-ValidData; Write-Report 'Sucesso' 0 $RunToken; exit 0 }
  'success-short-csv'   { Write-ValidData -DropRows 1; Write-Report 'Sucesso' 0 $RunToken; exit 0 }
  'success-header-only' { Write-ValidData -DropRows $expected; Write-Report 'Sucesso' 0 $RunToken; exit 0 }
  'success-dup-pids'    { Write-ValidData -DuplicatePid; Write-Report 'Sucesso' 0 $RunToken; exit 0 }
  'incompleto'     { Write-Data; Write-Report 'Incompleto' 2 $RunToken; exit 2 }
  'stale-success'  {
    Write-Data; Write-Report 'Sucesso' 0 ''
    (Get-Item (Join-Path $OutDir "$Scenario.status.json")).LastWriteTime = (Get-Date).AddDays(-2)
    exit 1
  }
  'missing'        { Write-Data; exit 1 }
  'mismatch'       { Write-Data; Write-Report 'Sucesso' 0 $RunToken; exit 2 }
  'corrupt'        { Write-Data; [IO.File]::WriteAllText((Join-Path $OutDir "$Scenario.status.json"), '{ "status": "Sucesso", ', $enc); exit 0 }
  'wrong-scenario' { Write-Data; Write-Report 'Sucesso' 0 $RunToken 'B'; exit 0 }
  'identity'       { Write-Data; Write-Report 'Falha' 3 $RunToken; exit 3 }
  'linger'         {
    [Console]::Out.WriteLine('coletor artificial: linger (stdout)'); [Console]::Error.WriteLine('coletor artificial: linger (stderr)')
    Start-Sleep -Seconds 120; exit 1
  }
  'early-error'    { Write-Error "erro inicial do coletor artificial antes do measure.log: cenário '$Scenario'" -ErrorAction Continue; exit 1 }
  default          { [Console]::Error.WriteLine("modo desconhecido: '$mode'"); exit 1 }
}
