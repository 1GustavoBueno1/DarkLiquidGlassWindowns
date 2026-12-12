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
Invoke-TestCase 'Sucesso declarado com CSV incompatível (registro faltando; só cabeçalho) -> executor 1, Falha, dados preservados (2.1.2 final, Correção 01)' {
  foreach ($case in @(@{ mode = 'success-short-csv'; like = '*CSV com 1 registro(s), relatório declara 2*' },
                      @{ mode = 'success-header-only'; like = '*CSV com 0 registro(s), relatório declara 2*' })) {
    $r = Invoke-FakeRunner $case.mode (Join-Path $work "f-$($case.mode)")
    Assert-Equal 1 $r.code "código ($($case.mode); antes da correção: 0)"
    Assert-Equal 'Falha' $r.status.scenarios[0].status "status ($($case.mode))"
    Assert-True (($r.status.scenarios[0].reasons -join ' ') -like $case.like) "motivo ($($case.mode)): $($r.status.scenarios[0].reasons -join ' | ')"
    Assert-True ((Test-Path (Join-Path $r.dir 'A.csv')) -and (Test-Path (Join-Path $r.dir 'A.summary.csv'))) "dados parciais preservados ($($case.mode))"
    $sum = @(Import-Csv (Join-Path $r.dir 'summary.csv') -Encoding UTF8)
    Assert-True ($sum.Count -ge 1 -and @($sum | Where-Object { $_.scenario_status -ne 'Falha' }).Count -eq 0) "resumo consolidado marcado como Falha ($($case.mode))"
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

Write-Host 'PIDs da árvore (2.1.2, quarta rodada, Correção 01; app real + coletor artificial)'
Invoke-TestCase 'reprodução integrada do Codex: Sucesso declarado com tree_pids repetindo um PID -> executor 1, Falha (antes: 0)' {
  $r = Invoke-FakeRunner 'success-dup-pids' (Join-Path $work 'f-pid-duplicado') 'B'
  Assert-Equal 1 $r.code 'código'
  Assert-Equal 'Falha' $r.status.scenarios[0].status 'status'
  Assert-True (($r.status.scenarios[0].reasons -join ' ') -like '*tree_pids com PID duplicado: 4194300*') "motivo: $($r.status.scenarios[0].reasons -join ' | ')"
  Assert-True ((Test-Path (Join-Path $r.dir 'B.csv')) -and (Test-Path (Join-Path $r.dir 'B.summary.csv'))) 'dados originais preservados'
  Assert-Equal 0 @(Get-Process -Name 'liquid-glass-windows' -ErrorAction SilentlyContinue).Count 'app de teste encerrado pelo executor'
}

# Segunda cópia: o MESMO executor (bytes idênticos), com os ganchos de teste de
# fake-native-hooks.ps1 inseridos numa cópia de PocNative.psm1 (falhas de
# encerramento injetadas; handle sem SYNCHRONIZE). O módulo real não muda.
$hooked = Join-Path $work 'executor-com-ganchos'
New-Item -ItemType Directory $hooked | Out-Null
foreach ($f in 'run-baseline.ps1', 'PocMetrics.psm1', 'backdrop.ps1') { Copy-Item (Join-Path $PSScriptRoot "..\$f") $hooked }
Copy-Item (Join-Path $PSScriptRoot 'fake-measure.ps1') (Join-Path $hooked 'measure.ps1')
$nat = [IO.File]::ReadAllText((Join-Path $PSScriptRoot '..\PocNative.psm1'), [Text.Encoding]::UTF8)
foreach ($fn in 'Start-OwnedProcess', 'Stop-OwnedProcess', 'Watch-OwnedCollection') {
  Assert-Equal 1 ([regex]::Matches($nat, "(?m)^function $fn \{")).Count "definição única de $fn"
  $nat = [regex]::Replace($nat, "(?m)^function $fn \{", "function ${fn}Original {")
}
$at = $nat.LastIndexOf('Export-ModuleMember')
$nat = $nat.Substring(0, $at) + [IO.File]::ReadAllText((Join-Path $PSScriptRoot 'fake-native-hooks.ps1'), [Text.Encoding]::UTF8) + "`r`n" + $nat.Substring($at)
[IO.File]::WriteAllText((Join-Path $hooked 'PocNative.psm1'), $nat, [Text.UTF8Encoding]::new($true))
Assert-True ((Get-FileHash (Join-Path $hooked 'run-baseline.ps1')).Hash -eq (Get-FileHash $runner).Hash) 'cópia idêntica do executor (ganchos)'

function Invoke-HookedRunner([string]$Out, [hashtable]$Env, [string]$Scenarios = 'B') {
  $ErrorActionPreference = 'Continue'
  foreach ($k in $Env.Keys) { Set-Item "Env:\$k" $Env[$k] }
  # Saída do executor em ARQUIVOS e espera pelo processo do executor: nestes
  # testes o app pode ficar em execução de propósito (falhas injetadas) e ele
  # herda os handles de saída do executor; com um pipe (& ... | Out-File), a
  # leitura só terminaria quando o app saísse e o teste ficaria bloqueado.
  $tag = [guid]::NewGuid().ToString('N').Substring(0, 8)
  $stdout = Join-Path $work "hooked-$tag.out.txt"; $stderr = Join-Path $work "hooked-$tag.err.txt"
  $argLine = '-NoProfile -ExecutionPolicy Bypass -File "{0}" -OutDir "{1}" -Exe "{2}" -Scenarios {3} -DurationSec 4 -WarmupSec 0' -f (Join-Path $hooked 'run-baseline.ps1'), $Out, $exe, $Scenarios
  try {
    $p = Start-Process -FilePath $ps -ArgumentList $argLine -RedirectStandardOutput $stdout -RedirectStandardError $stderr -NoNewWindow -PassThru
    [void]$p.Handle   # mantém o handle do processo para ler ExitCode depois do término
    if (-not $p.WaitForExit(300000)) { throw "executor com ganchos não terminou em 300 s (PID $($p.Id))" }
    $code = $p.ExitCode
    Get-Content -LiteralPath $stdout, $stderr -ErrorAction SilentlyContinue | Out-File -Append (Join-Path $work 'runner-output.txt')
  } finally { foreach ($k in $Env.Keys) { Remove-Item "Env:\$k" -ErrorAction SilentlyContinue } }
  $dir = @(Get-ChildItem $Out -Directory -ErrorAction SilentlyContinue)
  $d = if ($dir.Count -eq 1) { $dir[0].FullName } else { $null }
  $st = if ($d -and (Test-Path (Join-Path $d 'run-status.json'))) { Get-Content (Join-Path $d 'run-status.json') -Raw -Encoding UTF8 | ConvertFrom-Json } else { $null }
  [pscustomobject]@{ code = $code; status = $st; dir = $d }
}
<#
  Apps deixados em execução pela execução de teste (falhas injetadas). Só são
  encerrados processos cujo PID E horário de criação constam do run.log dessa
  execução ("[<cenário>-app] iniciado: PID n, criação t") e cuja imagem é o
  executável de teste; o handle aberto na verificação impede a reutilização do
  PID até o encerramento. Devolve quantos foram encerrados.
  -Kind measure: o mesmo para o coletor ("[measure-<cenário>] iniciado: ..."),
  cuja imagem é o powershell.exe de $PSHOME (processo sem janela: Kill direto).
#>
function Stop-RunnerLeftover([string]$Dir, [ValidateSet('app', 'measure')] [string]$Kind = 'app') {
  $n = 0
  $log = if ($Dir) { Join-Path $Dir 'run.log' } else { $null }
  if (-not $log -or -not (Test-Path $log)) { return 0 }
  $labelRx = if ($Kind -eq 'measure') { 'measure-[^\]]+' } else { '[^\]]+-app' }
  $image = if ($Kind -eq 'measure') { $ps } else { $exe }
  foreach ($m in [regex]::Matches((Get-Content $log -Raw -Encoding UTF8), "\[$labelRx\] iniciado: PID (\d+), criação (\S+)")) {
    $procId = [int]$m.Groups[1].Value
    $h = try { [PocNative]::OpenForQuery($procId) } catch { $null }
    if ($null -eq $h) { continue }
    try {
      if ([DateTime]::FromFileTimeUtc([PocNative]::GetCreationTime($h)).ToString('o') -ne $m.Groups[2].Value) { continue }
      if (-not [string]::Equals([PocNative]::GetImagePath($h), $image, [StringComparison]::OrdinalIgnoreCase)) { continue }
      if (-not [PocNative]::IsRunning($h)) { continue }
      $p = [Diagnostics.Process]::GetProcessById($procId)
      if ([PocNative]::GetCreationTime($p.SafeHandle) -ne [PocNative]::GetCreationTime($h)) { continue }
      if (-not $p.CloseMainWindow() -or -not $p.WaitForExit(10000)) { $p.Kill(); [void]$p.WaitForExit(5000) }
      $n++
    } finally { $h.Dispose() }
  }
  Start-Sleep -Seconds 2   # descendentes (WebView2) terminam depois do app
  $n
}
function Get-FinalEntry($Run, [string]$Label) { @($Run.status.finalCleanup | Where-Object { $_.label -eq $Label }) }
# Evidências da coleta preservadas e status da COLETA distinto do status da execução.
function Assert-EvidencePreserved($Run, [string]$CollectionStatus) {
  foreach ($f in 'B.csv', 'B.summary.csv', 'B.status.json', 'summary.csv', 'run.log') { Assert-True (Test-Path (Join-Path $Run.dir $f)) "evidência preservada: $f" }
  Assert-Equal $CollectionStatus $Run.status.scenarios[0].status 'status da coleta B'
}

Write-Host 'Limpeza final dos processos próprios (2.1.2, quarta rodada, Correção 02; app real + coletor artificial + falhas injetadas)'
Invoke-TestCase 'limpeza bem-sucedida, processos próprios já encerrados -> 0, limpeza final registrada sem falhas' {
  $r = Invoke-HookedRunner (Join-Path $work 'g-limpeza-ok') @{ POC212_FAKE_MEASURE_MODE = 'valid' }
  try {
    Assert-Equal 0 $r.code 'código'; Assert-Equal 'Sucesso' $r.status.executionStatus 'status da execução'
    Assert-EvidencePreserved $r 'Sucesso'
    foreach ($label in 'B-app', 'measure-B') {
      $e = @(Get-FinalEntry $r $label)
      Assert-Equal 1 $e.Count "registro de $label na limpeza final"
      Assert-Equal 'já encerrado' $e[0].result "$label já encerrado"; Assert-Equal 'B' $e[0].scenario "cenário de $label"
    }
  } finally { Assert-Equal 0 (Stop-RunnerLeftover $r.dir) 'nenhum app remanescente' }
}
Invoke-TestCase 'processo próprio ainda ativo, encerrado e confirmado pela limpeza final -> 0, registrado' {
  $r = Invoke-HookedRunner (Join-Path $work 'g-limpeza-final-ok') @{ POC212_FAKE_MEASURE_MODE = 'valid'; POC212_FAKE_STOP_MODE = 'final-ok' }
  try {
    Assert-Equal 0 $r.code 'código'
    Assert-Equal 'encerrado na limpeza final' @(Get-FinalEntry $r 'B-app')[0].result 'resultado'
  } finally { Assert-Equal 0 (Stop-RunnerLeftover $r.dir) 'nenhum app remanescente' }
}
Invoke-TestCase 'reprodução 1 do Codex: coleta válida seguida de falha de identidade na limpeza final -> 3 (antes: 0, Sucesso)' {
  $r = Invoke-HookedRunner (Join-Path $work 'g-identidade') @{ POC212_FAKE_MEASURE_MODE = 'valid'; POC212_FAKE_STOP_MODE = 'final-identity' }
  try {
    Assert-Equal 3 $r.code 'código'
    Assert-Equal 'Falha de identidade' $r.status.executionStatus 'status da execução'
    Assert-EvidencePreserved $r 'Sucesso'
    $e = @(Get-FinalEntry $r 'B-app')
    Assert-True ($e.Count -eq 1 -and $e[0].result -eq 'falha de identidade' -and $e[0].reason -like '*identidade injetada*') "registro: $($e | ConvertTo-Json -Compress)"
    Assert-Equal 'B' $e[0].scenario 'cenário associado'
    Assert-True ($e[0].pid -gt 0 -and $e[0].creationTime -gt 0) 'processo identificado (PID e horário de criação)'
  } finally { Assert-Equal 1 (Stop-RunnerLeftover $r.dir) 'o app ficou em execução (nenhuma ação sobre identidade incerta) e foi encerrado pelo teste' }
}
Invoke-TestCase 'reprodução 2 do Codex: coleta válida seguida de falha de encerramento injetada -> 1 (antes: 0, Sucesso)' {
  $r = Invoke-HookedRunner (Join-Path $work 'g-encerramento') @{ POC212_FAKE_MEASURE_MODE = 'valid'; POC212_FAKE_STOP_MODE = 'final-fail' }
  try {
    Assert-Equal 1 $r.code 'código'; Assert-Equal 'Falha' $r.status.executionStatus 'status da execução'
    Assert-EvidencePreserved $r 'Sucesso'
    $e = @(Get-FinalEntry $r 'B-app')
    Assert-True ($e.Count -eq 1 -and $e[0].result -eq 'falha' -and $e[0].reason -like '*encerramento injetada*') "registro: $($e | ConvertTo-Json -Compress)"
  } finally { Assert-Equal 1 (Stop-RunnerLeftover $r.dir) 'app remanescente encerrado pelo teste' }
}
Invoke-TestCase 'processo próprio remanescente (encerramento sem efeito, sem exceção) -> 1, não declarado como encerrado' {
  $r = Invoke-HookedRunner (Join-Path $work 'g-remanescente') @{ POC212_FAKE_MEASURE_MODE = 'valid'; POC212_FAKE_STOP_MODE = 'final-noop' }
  try {
    Assert-Equal 1 $r.code 'código'
    $e = @(Get-FinalEntry $r 'B-app')
    Assert-True ($e.Count -eq 1 -and $e[0].result -eq 'falha' -and $e[0].reason -like '*continua em execução após a limpeza final*') "registro: $($e | ConvertTo-Json -Compress)"
  } finally { Assert-Equal 1 (Stop-RunnerLeftover $r.dir) 'app remanescente encerrado pelo teste' }
}
Invoke-TestCase 'falha geral da coleta seguida de falha de identidade na limpeza final -> 3 (identidade tem prioridade)' {
  $r = Invoke-HookedRunner (Join-Path $work 'g-falha-identidade') @{ POC212_FAKE_MEASURE_MODE = 'missing'; POC212_FAKE_STOP_MODE = 'final-identity' }
  try {
    Assert-Equal 3 $r.code 'código'
    Assert-Equal 'Falha' $r.status.scenarios[0].status 'status da coleta'
    Assert-True (Test-Path (Join-Path $r.dir 'B.csv')) 'dados parciais preservados'
    Assert-Equal 'falha de identidade' @(Get-FinalEntry $r 'B-app')[0].result 'resultado'
  } finally { Assert-Equal 1 (Stop-RunnerLeftover $r.dir) 'app remanescente encerrado pelo teste' }
}

Write-Host 'WAIT_FAILED no executor (2.1.2, quarta rodada, Correção 03; app real + handle sem SYNCHRONIZE injetado)'
Invoke-TestCase 'estado não consultável (WAIT_FAILED) -> falha de identidade, executor 3, app não encerrado (antes: 1)' {
  $r = Invoke-HookedRunner (Join-Path $work 'g-wait-failed') @{ POC212_FAKE_MEASURE_MODE = 'valid'; POC212_FAKE_NATIVE_MODE = 'limited-handle' } 'B,C'
  try {
    Assert-Equal 3 $r.code 'código'
    Assert-Equal 'Falha' $r.status.scenarios[0].status 'status de B'
    Assert-True (($r.status.scenarios[0].reasons -join ' ') -like '*identidade*WAIT_FAILED*') "motivo: $($r.status.scenarios[0].reasons -join ' | ')"
    Assert-True ($null -ne $r.status.aborted) 'benchmark interrompido'
    Assert-Equal 'Não executado' $r.status.scenarios[1].status 'status de C'
    Assert-Equal 'falha de identidade' @(Get-FinalEntry $r 'B-app')[0].result 'limpeza final: nenhuma ação sobre identidade incerta'
  } finally { Assert-Equal 1 (Stop-RunnerLeftover $r.dir) 'o app não foi encerrado pelo executor e foi encerrado pelo teste' }
}

<#
  Executor com stdout/stderr em PIPES reais (Process com redirecionamento) e
  leitura assíncrona dos dois fluxos. Prazos máximos: o executor precisa
  terminar em 300 s e o fim dos dois fluxos precisa chegar em $EofTimeoutMs
  depois disso. Não espera além dos prazos: se o fim não chegar, devolve
  eofReceived = $false e a limpeza do teste (Stop-RunnerLeftover) encerra o app
  remanescente, o que fecha o pipe e libera as leituras pendentes.
#>
function Invoke-PipedRunner([string]$Out, [hashtable]$Env, [string]$Scenarios = 'B', [int]$EofTimeoutMs = 15000) {
  $psi = [Diagnostics.ProcessStartInfo]::new($ps)
  $psi.UseShellExecute = $false
  $psi.CreateNoWindow = $true
  $psi.RedirectStandardOutput = $true
  $psi.RedirectStandardError = $true
  $psi.Arguments = '-NoProfile -ExecutionPolicy Bypass -File "{0}" -OutDir "{1}" -Exe "{2}" -Scenarios {3} -DurationSec 4 -WarmupSec 0' -f (Join-Path $hooked 'run-baseline.ps1'), $Out, $exe, $Scenarios
  foreach ($k in $Env.Keys) { $psi.EnvironmentVariables[$k] = $Env[$k] }
  $p = [Diagnostics.Process]::Start($psi)
  $outTask = $p.StandardOutput.ReadToEndAsync()
  $errTask = $p.StandardError.ReadToEndAsync()
  if (-not $p.WaitForExit(300000)) { throw "executor com pipes não terminou em 300 s (PID $($p.Id))" }
  $code = $p.ExitCode
  $eof = [Threading.Tasks.Task]::WaitAll([Threading.Tasks.Task[]]@($outTask, $errTask), $EofTimeoutMs)
  $dir = @(Get-ChildItem $Out -Directory -ErrorAction SilentlyContinue)
  $d = if ($dir.Count -eq 1) { $dir[0].FullName } else { $null }
  $st = if ($d -and (Test-Path (Join-Path $d 'run-status.json'))) { Get-Content (Join-Path $d 'run-status.json') -Raw -Encoding UTF8 | ConvertFrom-Json } else { $null }
  [pscustomobject]@{ code = $code; status = $st; dir = $d; eofReceived = $eof; stdout = $outTask; stderr = $errTask; process = $p }
}
# O app registrado na limpeza final (PID + horário de criação + imagem de teste) ainda está em execução?
function Test-LeftoverAlive($Run, [string]$Label = 'B-app', [string]$Image = $exe) {
  $e = @(Get-FinalEntry $Run $Label)
  if ($e.Count -ne 1) { return $false }
  $h = try { [PocNative]::OpenForQuery([int]$e[0].pid) } catch { $null }
  if ($null -eq $h) { return $false }
  try {
    ([PocNative]::GetCreationTime($h) -eq [long]$e[0].creationTime) -and
      [string]::Equals([PocNative]::GetImagePath($h), $Image, [StringComparison]::OrdinalIgnoreCase) -and
      [PocNative]::IsRunning($h)
  } finally { $h.Dispose() }
}

Write-Host 'Saída do executor por pipe com processo próprio remanescente (2.1.2, revisão da v3.2; app real + coletor artificial + falhas injetadas)'
foreach ($case in @(@{ mode = 'final-fail'; code = 1 }, @{ mode = 'final-identity'; code = 3 })) {
  Invoke-TestCase "pipe real: executor termina com $($case.code) ($($case.mode)) e o chamador recebe o fim de stdout e stderr com o app remanescente vivo (antes: leitura bloqueada)" {
    $r = Invoke-PipedRunner (Join-Path $work "p-$($case.mode)") @{ POC212_FAKE_MEASURE_MODE = 'valid'; POC212_FAKE_STOP_MODE = $case.mode }
    try {
      Assert-Equal $case.code $r.code 'código do executor'
      $alive = Test-LeftoverAlive $r
      Assert-True $alive 'app remanescente ainda em execução (pré-condição do cenário)'
      Assert-True $r.eofReceived 'fim de stdout e stderr recebido em até 15 s após o término do executor'
      Assert-True (Test-LeftoverAlive $r) 'app remanescente continua vivo depois do fim dos fluxos'
      # Só ASCII: o executor escreve na página de código do console (acentos podem não sobreviver à decodificação).
      Assert-True ($r.stdout.Result -like "*Fim. Execu*Resultados em $($r.dir)*") 'stdout completo (linha final do executor recebida)'
    } finally {
      Assert-Equal 1 (Stop-RunnerLeftover $r.dir) 'app remanescente encerrado pelo teste'
      if ($r) {
        [void][Threading.Tasks.Task]::WaitAll([Threading.Tasks.Task[]]@($r.stdout, $r.stderr), 30000)
        if ($r.stdout.IsCompleted) { $r.stdout.Result, $r.stderr.Result | Out-File -Append (Join-Path $work 'runner-output.txt') }
        $r.process.Dispose()
      }
    }
  }
}

Write-Host 'Saída do executor por pipe com o COLETOR remanescente (2.1.2, revisão dirigida, achado 1; app real + coletor artificial + falhas injetadas)'
# O coletor (powershell.exe, processo de console que compartilha o console do
# executor) continua em execução: o acompanhamento atinge o prazo, o encerramento
# do coletor é simulado sem efeito e a limpeza final falha (1) ou não confirma a
# identidade (3).
foreach ($case in @(@{ mode = 'final-fail'; code = 1 }, @{ mode = 'final-identity'; code = 3 })) {
  Invoke-TestCase "pipe real: executor termina com $($case.code) ($($case.mode)) e o chamador recebe o fim de stdout e stderr com o COLETOR remanescente vivo" {
    $r = Invoke-PipedRunner (Join-Path $work "pc-$($case.mode)") @{
      POC212_FAKE_MEASURE_MODE = 'linger'; POC212_FAKE_WATCH_MODE = 'timeout'; POC212_FAKE_STOP_TARGET = 'measure'; POC212_FAKE_STOP_MODE = $case.mode
    }
    try {
      Assert-Equal $case.code $r.code 'código do executor'
      Assert-True (Test-LeftoverAlive $r 'measure-B' $ps) 'coletor remanescente ainda em execução (pré-condição do cenário)'
      Assert-True $r.eofReceived 'fim de stdout e stderr recebido em até 15 s após o término do executor'
      Assert-True (Test-LeftoverAlive $r 'measure-B' $ps) 'coletor remanescente continua vivo depois do fim dos fluxos'
      Assert-True ($r.stdout.Result -like "*Fim. Execu*Resultados em $($r.dir)*") 'stdout completo (linha final do executor recebida)'
    } finally {
      Assert-Equal 1 (Stop-RunnerLeftover $r.dir 'measure') 'coletor remanescente encerrado pelo teste'
      Assert-Equal 0 (Stop-RunnerLeftover $r.dir) 'nenhum app remanescente'
      if ($r) {
        [void][Threading.Tasks.Task]::WaitAll([Threading.Tasks.Task[]]@($r.stdout, $r.stderr), 30000)
        if ($r.stdout.IsCompleted) { $r.stdout.Result, $r.stderr.Result | Out-File -Append (Join-Path $work 'runner-output.txt') }
        $r.process.Dispose()
      }
    }
  }
}
Invoke-TestCase 'erro do coletor anterior à abertura de measure.log -> preservado no diretório da execução, executor 1' {
  $r = Invoke-FakeRunner 'early-error' (Join-Path $work 'f-erro-inicial')
  Assert-Equal 1 $r.code 'código'; Assert-Equal 'Falha' $r.status.scenarios[0].status 'status'
  Assert-True (-not (Test-Path (Join-Path $r.dir 'A.measure.log'))) 'pré-condição: measure.log não foi aberto'
  $console = Join-Path $r.dir 'A.measure.console.txt'
  Assert-True (Test-Path $console) 'saída de console do coletor preservada'
  # O formatador de erros do PowerShell quebra a mensagem na largura do console.
  Assert-True ((Get-Content $console -Raw) -match 'erro\s+inicial\s+do\s+coletor\s+artificial\s+antes\s+do\s+measure\.log') "conteúdo: $(Get-Content $console -Raw)"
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
