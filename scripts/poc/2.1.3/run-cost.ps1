<#
.SYNOPSIS
  PoC 2.1.3 — custo em repouso da Glass Lab com Acrylic, usando o executor
  APROVADO da 2.1.2 (run-baseline.ps1, cenário C) SEM alterá-lo.

.DESCRIPTION
  Control : cenário C (principal + lab, --glass-lab) com o executável atual.
  Acrylic : o mesmo, com GLASS_LAB_ACRYLIC=1 no ambiente do executor (herdado
            pelo app): o executor continua iniciando o app só com --glass-lab e
            a lab abre com Acrylic (ver acrylic.rs).

  Em paralelo, foreground-probe.ps1 ativa a lab (premissa: o usuário a abriu) e
  mede o contraste do mesmo conteúdo em instantes fixos, para provar por pixels
  se o Acrylic estava presente durante a coleta (e que o Control não o tinha).

  Control existe porque a coleta de referência (run-20261214-130735-c42313) usou
  outro executável (o de 2026-12-02, anterior à 2.1.3) e outra sessão: o par
  Control/Acrylic compara só o efeito do Acrylic; a referência fica como
  comparação histórica (seção 7 da documentação da 2.1.3).

  Requisitos: nenhuma instância do app aberta; NÃO usar o computador durante a
  execução (cada modo leva ~12 min); executável de produção compilado com a 2.1.3.

.EXAMPLE
  powershell -NoProfile -ExecutionPolicy Bypass -File scripts\poc\2.1.3\run-cost.ps1 -Mode Both
#>
param(
  [ValidateSet('Control', 'Acrylic', 'Both')] [string]$Mode = 'Both',
  [string]$OutDir = (Join-Path $PSScriptRoot '..\..\..\resultados'),
  [int]$DurationSec = 600,
  [int]$WarmupSec = 60
)
$ErrorActionPreference = 'Stop'
New-Item -ItemType Directory -Force $OutDir | Out-Null
$OutDir = (Resolve-Path -LiteralPath $OutDir).Path
$probeDir = Join-Path $OutDir '2.1.3'
New-Item -ItemType Directory -Force $probeDir | Out-Null
$baseline = Join-Path $PSScriptRoot '..\2.1.2\run-baseline.ps1'
$probe = Join-Path $PSScriptRoot 'foreground-probe.ps1'
$ps = Join-Path $PSHOME 'powershell.exe'
$modes = if ($Mode -eq 'Both') { @('Control', 'Acrylic') } else { @($Mode) }
$overall = 0

foreach ($m in $modes) {
  if (@(Get-Process liquid-glass-windows -ErrorAction SilentlyContinue).Count) { Write-Host 'instancia do app aberta; abortando'; exit 1 }
  $stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
  $probeCsv = Join-Path $probeDir "probe-$m-$stamp.csv"
  Write-Host "[$m] inicio $stamp; sonda: $probeCsv"
  $pp = Start-Process $ps -PassThru -WindowStyle Hidden -ArgumentList @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $probe, '-OutFile', $probeCsv)
  if ($m -eq 'Acrylic') { $env:GLASS_LAB_ACRYLIC = '1' }
  try {
    & $ps -NoProfile -ExecutionPolicy Bypass -File $baseline -OutDir $OutDir -Scenarios C -DurationSec $DurationSec -WarmupSec $WarmupSec
    $code = $LASTEXITCODE
  }
  finally { Remove-Item Env:\GLASS_LAB_ACRYLIC -ErrorAction SilentlyContinue }
  Write-Host "[$m] executor terminou com codigo $code"
  if (-not $pp.WaitForExit(60000)) { $pp.Kill(); Write-Host "[$m] sonda encerrada por prazo" }
  if ($code -gt $overall) { $overall = $code }
  Start-Sleep -Seconds 5
}
exit $overall
