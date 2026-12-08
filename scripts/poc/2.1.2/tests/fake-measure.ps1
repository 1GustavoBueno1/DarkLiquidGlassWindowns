<#
.SYNOPSIS
  Coletor ARTIFICIAL para os testes do executor (PoC 2.1.2). Não é usado no
  benchmark: test-runner.ps1 copia run-baseline.ps1 e os módulos para uma pasta
  temporária e coloca este arquivo no lugar de measure.ps1.

.DESCRIPTION
  Aceita os mesmos parâmetros de measure.ps1. O comportamento vem da variável
  de ambiente POC212_FAKE_MEASURE_MODE (herdada do executor):

    valid          relatório correto (token atual), Sucesso, código 0
    incompleto     relatório correto, Incompleto, código 2
    stale-success  grava um relatório "antigo" (sem o token atual) indicando
                   Sucesso, grava dados parciais e termina com código 1
    missing        dados parciais, nenhum relatório, código 1
    mismatch       relatório correto indicando Sucesso/0, mas termina com código 2
    corrupt        relatório com JSON inválido, código 0
    wrong-scenario relatório com o token atual, mas de outro cenário, código 0
    identity       relatório correto de falha de identidade (Falha), código 3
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
function Write-Report([string]$Status, [int]$Code, [string]$Token, [string]$Name = $Scenario) {
  $json = [ordered]@{
    scenario = $Name; status = $Status; exitCode = $Code; identityFailure = ($Code -eq 3); runToken = $Token
    reasons = @("coletor artificial: $mode"); expectedSamples = $expected; collectedSamples = $expected
  } | ConvertTo-Json -Depth 3
  [IO.File]::WriteAllText((Join-Path $OutDir "$Scenario.status.json"), $json, $enc)
}
Start-Sleep -Milliseconds 500
switch ($mode) {
  'valid'          { Write-Data; Write-Report 'Sucesso' 0 $RunToken; exit 0 }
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
  default          { [Console]::Error.WriteLine("modo desconhecido: '$mode'"); exit 1 }
}
