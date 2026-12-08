<#
.SYNOPSIS
  PoC 2.1.2 — testes do executor run-baseline.ps1 que não dependem de uma
  coleta longa: validação de parâmetros, recusa quando o app já está aberto
  (sem encerrá-lo) e um diretório novo por execução.
  Requer o executável de produção (target\release) e nenhuma instância aberta.
#>
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 3.0
Import-Module (Join-Path $PSScriptRoot 'TestHelpers.psm1') -Force
Import-Module (Join-Path $PSScriptRoot '..\PocNative.psm1') -Force

$work = Join-Path ([IO.Path]::GetTempPath()) ("poc212-runner-" + [guid]::NewGuid().ToString('N').Substring(0, 8))
New-Item -ItemType Directory $work | Out-Null
Set-PocLog (Join-Path $work 'test.log')
$runner = Join-Path $PSScriptRoot '..\run-baseline.ps1'
$exe = (Resolve-Path (Join-Path $PSScriptRoot '..\..\..\..\src-tauri\target\release\liquid-glass-windows.exe')).Path
$ps = Join-Path $PSHOME 'powershell.exe'

function Invoke-Runner([string]$Out, [string[]]$Extra) {
  $ErrorActionPreference = 'Continue'
  & $ps -NoProfile -ExecutionPolicy Bypass -File $runner -OutDir $Out @Extra *>&1 | Out-File -Append (Join-Path $work 'runner-output.txt')
  $LASTEXITCODE
}

if (Get-Process -Name 'liquid-glass-windows' -ErrorAction SilentlyContinue) { throw 'Encerre a aplicação antes de executar este teste.' }

# Cópia do executor (bytes idênticos) com o coletor ARTIFICIAL no lugar de measure.ps1:
# permite simular falhas do coletor sem alterar o executor real.
$copy = Join-Path $work 'executor-com-coletor-artificial'
New-Item -ItemType Directory $copy | Out-Null
foreach ($f in 'run-baseline.ps1', 'PocNative.psm1', 'PocMetrics.psm1', 'backdrop.ps1') { Copy-Item (Join-Path $PSScriptRoot "..\$f") $copy }
Copy-Item (Join-Path $PSScriptRoot 'fake-measure.ps1') (Join-Path $copy 'measure.ps1')
Assert-True ((Get-FileHash (Join-Path $copy 'run-baseline.ps1')).Hash -eq (Get-FileHash $runner).Hash) 'cópia idêntica do executor'

function Invoke-FakeRunner([string]$Mode, [string]$Out, [string]$Scenarios = 'A', [string[]]$Extra = @('-DurationSec', '4', '-WarmupSec', '0')) {
  $ErrorActionPreference = 'Continue'
  $env:POC212_FAKE_MEASURE_MODE = $Mode
  try {
    & $ps -NoProfile -ExecutionPolicy Bypass -File (Join-Path $copy 'run-baseline.ps1') -OutDir $Out -Exe $exe -Scenarios $Scenarios @Extra *>&1 | Out-File -Append (Join-Path $work 'runner-output.txt')
    $code = $LASTEXITCODE
  } finally { Remove-Item Env:\POC212_FAKE_MEASURE_MODE -ErrorAction SilentlyContinue }
  $dir = @(Get-ChildItem $Out -Directory -ErrorAction SilentlyContinue)
  $st = if ($dir.Count -eq 1 -and (Test-Path (Join-Path $dir[0].FullName 'run-status.json'))) { Get-Content (Join-Path $dir[0].FullName 'run-status.json') -Raw -Encoding UTF8 | ConvertFrom-Json } else { $null }
  [pscustomobject]@{ code = $code; status = $st; dir = $(if ($dir.Count -eq 1) { $dir[0].FullName } else { $null }) }
}

Invoke-TestCase 'cenário desconhecido -> 1, nenhuma execução' {
  $out = Join-Path $work 'desconhecido'
  Assert-Equal 1 (Invoke-Runner $out @('-Scenarios', 'B,X')) 'código'
  Assert-True ((Get-Content (Join-Path $work 'runner-output.txt') -Raw) -like '*desconhecidos: X*') 'motivo registrado'
  Assert-True (-not (Test-Path $out) -or -not @(Get-ChildItem $out).Count) 'nenhum diretório de execução'
}

Invoke-TestCase 'app já aberto (não iniciado pelo executor) -> 1 e o app NÃO é encerrado' {
  $app = Start-OwnedProcess -FilePath $exe -Label 'pre-existente'
  try {
    [void](Find-OwnedWindow -Owner $app -Title 'Dark Liquid Glass Windows' -TimeoutSec 30)
    Assert-Equal 1 (Invoke-Runner (Join-Path $work 'preexistente') @('-Scenarios', 'B', '-DurationSec', '4', '-WarmupSec', '0')) 'código'
    Assert-Equal $null (Test-OwnedProcess $app) 'app pré-existente continua em execução'
    $log = @(Get-ChildItem (Join-Path $work 'preexistente') -Recurse -Filter run.log)[0].FullName
    Assert-True ((Get-Content $log -Raw -Encoding UTF8) -like '*já está em execução*') 'motivo registrado'
    Assert-Equal 1 @(Get-ChildItem (Join-Path $work 'preexistente') -Recurse -Filter run-plan.json).Count 'só o plano foi gravado'
    Assert-Equal 0 @(Get-ChildItem (Join-Path $work 'preexistente') -Recurse -Filter *.csv).Count 'nenhuma coleta'
  } finally {
    $r = Stop-OwnedProcess -Owner $app -MainTitle 'Dark Liquid Glass Windows'
    Write-Host "  (limpeza do app de teste: $($r.method), descendentes restantes: $(@($r.leftover).Count))"
  }
}

Invoke-TestCase 'duas execuções -> dois diretórios independentes, nada sobrescrito' {
  $out = Join-Path $work 'repetido'
  Assert-Equal 0 (Invoke-Runner $out @('-Scenarios', 'A', '-DurationSec', '4', '-WarmupSec', '0')) 'primeira execução'
  $first = @(Get-ChildItem $out -Directory)
  $hash = (Get-FileHash (Join-Path $first[0].FullName 'A.csv')).Hash
  Assert-Equal 0 (Invoke-Runner $out @('-Scenarios', 'A', '-DurationSec', '4', '-WarmupSec', '0')) 'segunda execução'
  $dirs = @(Get-ChildItem $out -Directory)
  Assert-Equal 2 $dirs.Count 'diretórios'
  Assert-Equal $hash (Get-FileHash (Join-Path $first[0].FullName 'A.csv')).Hash 'primeiro resultado preservado'
  $st = Get-Content (Join-Path $dirs[1].FullName 'run-status.json') -Raw -Encoding UTF8 | ConvertFrom-Json
  Assert-Equal 'Sucesso' $st.scenarios[0].status 'status'
}

Write-Host 'Listas de cenários (Correção 02)'
Invoke-TestCase 'lista vazia -> 1, nada executado' {
  foreach ($s in @(',', ' , ')) {
    $out = Join-Path $work ('vazia-' + [guid]::NewGuid().ToString('N').Substring(0, 4))
    Assert-Equal 1 (Invoke-Runner $out @('-Scenarios', $s, '-DurationSec', '4', '-WarmupSec', '0')) "código com '$s'"
    Assert-True (-not (Test-Path $out) -or -not @(Get-ChildItem $out).Count) "nenhum diretório de execução com '$s'"
  }
  # O formatador de erros do PowerShell pode quebrar a mensagem em várias linhas.
  Assert-True ((Get-Content (Join-Path $work 'runner-output.txt') -Raw) -match 'lista\s+de\s+cen\S+\s+vazia') 'motivo registrado'
}
Invoke-TestCase 'cenários duplicados -> 1 antes de qualquer execução' {
  $out = Join-Path $work 'duplicados'
  Assert-Equal 1 (Invoke-Runner $out @('-Scenarios', 'A,A', '-DurationSec', '4', '-WarmupSec', '0')) 'código'
  Assert-True ((Get-Content (Join-Path $work 'runner-output.txt') -Raw) -match 'cen\S+\s+duplicados:\s+A') 'motivo registrado'
  Assert-True (-not (Test-Path $out) -or -not @(Get-ChildItem $out).Count) 'nenhum diretório de execução'
}

Write-Host 'Relatórios do coletor (Correção 02; coletor artificial)'
Invoke-TestCase 'execução válida -> 0, Sucesso, token conferido' {
  $r = Invoke-FakeRunner 'valid' (Join-Path $work 'f-valido')
  Assert-Equal 0 $r.code 'código'; Assert-Equal 'Sucesso' $r.status.scenarios[0].status 'status'
  Assert-True ($r.status.scenarios[0].runToken -match '^[0-9a-f]{32}$') 'token gerado'
}
Invoke-TestCase 'falha do coletor acompanhada de JSON antigo indicando Sucesso -> 1, Falha, dados parciais preservados' {
  $r = Invoke-FakeRunner 'stale-success' (Join-Path $work 'f-antigo')
  Assert-Equal 1 $r.code 'código (antes da correção: 0)'; Assert-Equal 'Falha' $r.status.scenarios[0].status 'status'
  Assert-True (($r.status.scenarios[0].reasons -join ' ') -like '*não pertence a esta coleta*') "motivo: $($r.status.scenarios[0].reasons -join ' | ')"
  Assert-True (Test-Path (Join-Path $r.dir 'A.csv')) 'dados parciais preservados'
  Assert-True (Test-Path (Join-Path $r.dir 'A.status.json')) 'relatório recusado preservado para análise'
}
Invoke-TestCase 'JSON ausente -> 1, Falha, dados parciais preservados' {
  $r = Invoke-FakeRunner 'missing' (Join-Path $work 'f-ausente')
  Assert-Equal 1 $r.code 'código'; Assert-Equal 'Falha' $r.status.scenarios[0].status 'status'
  Assert-True (($r.status.scenarios[0].reasons -join ' ') -like '*relatório da coleta ausente*') 'motivo'
  Assert-True (Test-Path (Join-Path $r.dir 'A.csv')) 'dados parciais preservados'
}
Invoke-TestCase 'JSON incompatível com o código de saída, inválido ou de outro cenário -> 1, Falha' {
  foreach ($mode in 'mismatch', 'corrupt', 'wrong-scenario') {
    $r = Invoke-FakeRunner $mode (Join-Path $work "f-$mode")
    Assert-Equal 1 $r.code "código ($mode)"; Assert-Equal 'Falha' $r.status.scenarios[0].status "status ($mode)"
  }
}
Invoke-TestCase 'coleta Incompleta propagada -> 2 (nunca Sucesso)' {
  $r = Invoke-FakeRunner 'incompleto' (Join-Path $work 'f-incompleto')
  Assert-Equal 2 $r.code 'código'; Assert-Equal 'Incompleto' $r.status.scenarios[0].status 'status'
  $sum = @(Import-Csv (Join-Path $r.dir 'summary.csv') -Encoding UTF8)
  Assert-True ($sum.Count -ge 1 -and @($sum | Where-Object { $_.scenario_status -ne 'Incompleto' }).Count -eq 0) 'resumo consolidado marcado como Incompleto'
}
Invoke-TestCase 'falha de identidade no coletor (código 3) -> executor 3, cenários seguintes não executados' {
  $r = Invoke-FakeRunner 'identity' (Join-Path $work 'f-identidade') 'A,B'
  Assert-Equal 3 $r.code 'código do executor'
  Assert-Equal 'Falha' $r.status.scenarios[0].status 'status de A'
  Assert-True (($r.status.scenarios[0].reasons -join ' ') -like '*identidade*') "motivo: $($r.status.scenarios[0].reasons -join ' | ')"
  Assert-True ($null -ne $r.status.aborted) 'benchmark registrado como interrompido'
  Assert-Equal 'Não executado' $r.status.scenarios[1].status 'status de B'
  Assert-True ((Get-Content (Join-Path $r.dir 'run.log') -Raw -Encoding UTF8) -notlike '*B-app*') 'app do cenário B nunca foi iniciado'
  Assert-True (Test-Path (Join-Path $r.dir 'A.csv')) 'dados parciais de A preservados'
}
Invoke-TestCase 'resultado anterior preservado quando uma execução posterior falha' {
  $out = Join-Path $work 'f-preservado'
  $first = Invoke-FakeRunner 'valid' $out
  $csv = Join-Path $first.dir 'A.csv'; $hash = (Get-FileHash $csv).Hash
  $ErrorActionPreference = 'Continue'
  $env:POC212_FAKE_MEASURE_MODE = 'stale-success'
  try { & $ps -NoProfile -ExecutionPolicy Bypass -File (Join-Path $copy 'run-baseline.ps1') -OutDir $out -Exe $exe -Scenarios A -DurationSec 4 -WarmupSec 0 *>&1 | Out-File -Append (Join-Path $work 'runner-output.txt'); $code = $LASTEXITCODE }
  finally { Remove-Item Env:\POC212_FAKE_MEASURE_MODE -ErrorAction SilentlyContinue }
  Assert-Equal 1 $code 'segunda execução falhou'
  Assert-Equal 2 @(Get-ChildItem $out -Directory).Count 'dois diretórios'
  Assert-Equal $hash (Get-FileHash $csv).Hash 'primeiro resultado intacto'
}

Write-Host 'Verificações da ordem Z durante a coleta (Correção 05; app real + coletor artificial)'
Invoke-TestCase 'E0 sem verificações da ordem Z durante a coleta -> nunca Sucesso' {
  $r = Invoke-FakeRunner 'valid' (Join-Path $work 'f-e0') 'E0' @('-DurationSec', '4', '-WarmupSec', '0')
  $sc = $r.status.scenarios[0]
  if ($sc.status -eq 'Cancelado') {
    throw "INCONCLUSIVO: a ordem Z do cenário E0 não pôde ser estabelecida neste ambiente (direito de primeiro plano ou janela do usuário sobre a área): $($sc.reasons -join ' | ')"
  }
  Assert-Equal 'Incompleto' $sc.status "status (motivos: $($sc.reasons -join ' | '))"; Assert-Equal 2 $r.code 'código'
  Assert-Equal 0 $sc.zChecksDuringCollection 'nenhuma verificação durante a coleta'
  Assert-True (($sc.reasons -join ' ') -like '*verificações da ordem Z insuficientes*') 'motivo'
  Assert-Equal 0 @(Get-Process -Name 'liquid-glass-windows' -ErrorAction SilentlyContinue).Count 'app de teste encerrado pelo executor'
}

Write-Host "Registros em $work"
Complete-Tests 'test-runner'
