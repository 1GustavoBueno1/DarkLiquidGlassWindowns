<#
.SYNOPSIS
  PoC 2.1.2 — executa em sequência os cenários de baseline de desempenho.

.DESCRIPTION
  Cenários (cada um: aquecimento de -WarmupSec, depois -DurationSec de coleta):

    A     Aplicação encerrada (só dwm.exe e GPU do sistema).
    Bpre  Executável ANTERIOR à PoC, sem janela experimental (opcional, -BaselineExe).
    B     Executável atual, sem a flag --glass-lab.
    C     Executável atual com --glass-lab (janela experimental aberta).
    D     Como C, mas a glass-lab é fechada (WM_CLOSE validado) antes do aquecimento.
    E0    Controle de E: executável atual sem a lab + fundo animado.
    E     Executável atual com a lab aberta sobre o fundo animado.

  Segurança (fail-safe; ver PocNative.psm1):
    - Só são operados processos iniciados por este script, identificados por
      handle + PID + horário de criação + caminho. Nada é encerrado por nome.
    - Janelas: título exato apenas como critério auxiliar; PID proprietário,
      classe e título revalidados imediatamente antes de WM_CLOSE/SetWindowPos.
    - Falha de identidade interrompe todo o benchmark (código 3).
    - Nenhuma entrada de teclado é simulada; a ordem Z é ajustada com
      SetWindowPos sem ativar janelas.

  Resultados: cada execução grava em um diretório novo, <OutDir>\run-<data>-<id>;
  nada é sobrescrito. Use somente a versão de produção (target\release), sem o
  servidor Vite. Deixe o computador ocioso durante a execução.

  Relatórios: cada coleta recebe um token novo; o relatório do coletor só é
  aceito se pertencer a esta coleta (token, cenário) e for coerente com o
  código de saída (ver Resolve-MeasurementReport em PocMetrics.psm1). Os
  arquivos do cenário não podem existir antes da coleta. Lista vazia ou com
  cenários repetidos é recusada antes de qualquer execução.

  Ordem Z (E0, E): confirmada antes do aquecimento, verificada de novo
  imediatamente antes da coleta (falha = Cancelado) e durante a coleta; sem
  verificações suficientes durante a coleta, o cenário não pode ter Sucesso.

  Status por cenário: Sucesso, Incompleto, Falha, Cancelado (ordem Z não
  confirmada), Ignorado, Não executado (benchmark interrompido antes).

  Códigos de saída: 0 = todos os executados com Sucesso (e ao menos um
  executado); 2 = algum Incompleto; 1 = alguma Falha/Cancelado, ou nenhum
  cenário executado; 3 = interrompido por falha de identidade.

  Limpeza final (v3.2): depois dos cenários, todos os processos próprios são
  verificados (identidade antes de qualquer ação) e o resultado de cada um é
  registrado em run-status.json (finalCleanup). Falha de identidade nessa
  passagem = 3; falha de encerramento ou processo remanescente = 1. Entram
  também os processos cuja criação falhou sem término confirmado
  (Get-UnconfirmedTermination; finalCleanup.registration). O código
  final é o mais grave entre o da coleta e o da limpeza (3 > 1 > 2 > 0). O
  status de cada cenário continua sendo o da coleta; o da execução completa
  fica em executionStatus.

  Finalização (2.1.2, bloqueante da revisão): o resumo consolidado e os logs
  finais acontecem ANTES de run-status.json; uma falha neles (ex.: run.log
  bloqueado) entra em reportingFailures com o motivo, resulta em
  reportingExitCode 1 e não impede a gravação do relatório. O código final é
  calculado uma única vez (3 > 1 > 2 > 0 entre coleta, limpeza final e
  finalização) e é o mesmo em run-status.json.exitCode e no exit; depois da
  gravação do relatório nada o altera. Se a gravação de run-status.json falhar:
  mensagem no stderr e código 1 (ou o mais grave já calculado), nunca 0.

  Gravação atômica (2.1.2, bloqueante da revisão do Codex): run-status.json e
  summary.csv são gravados num temporário no mesmo diretório (<nome>.tmp), com
  Flush e fechamento explícitos, relidos e validados, e só então publicados por
  File.Move/File.Replace (Publish-FinalReport). Uma falha em qualquer passo,
  inclusive na escrita dos últimos bytes, remove o temporário e nunca deixa o
  arquivo final parcial.

.EXAMPLE
  .\run-baseline.ps1 -OutDir .\resultados
  .\run-baseline.ps1 -OutDir .\resultados -Scenarios B,C -DurationSec 180
#>
param(
  [Parameter(Mandatory)] [string]$OutDir,
  [string]$Exe = '',
  [string]$BaselineExe = '',
  [string[]]$Scenarios = @('A', 'Bpre', 'B', 'C', 'D', 'E0', 'E'),
  [int]$DurationSec = 600,
  [int]$WarmupSec = 60,
  [int]$IntervalSec = 2
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 3.0
Import-Module (Join-Path $PSScriptRoot 'PocNative.psm1') -Force
Import-Module (Join-Path $PSScriptRoot 'PocMetrics.psm1') -Force

$MainTitle = 'Dark Liquid Glass Windows'
$LabTitle = 'Glass Lab ' + [char]0x2014 + ' PoC 2.1.2 (experimental)'
$BackdropTitle = 'PoC 2.1.2 - fundo real'
$PowerShellExe = Join-Path $PSHOME 'powershell.exe'
$Known = 'A', 'Bpre', 'B', 'C', 'D', 'E0', 'E'

# No PowerShell 5.1, $PSScriptRoot fica vazio nos padrões do bloco param com -File.
if (-not $Exe) { $Exe = Join-Path $PSScriptRoot '..\..\..\src-tauri\target\release\liquid-glass-windows.exe' }
$Exe = (Resolve-Path -LiteralPath $Exe).Path
if ($BaselineExe) { $BaselineExe = (Resolve-Path -LiteralPath $BaselineExe).Path }
# Com -File, "-Scenarios B,C" chega como uma única string.
$Scenarios = @($Scenarios -split ',' | ForEach-Object { $_.Trim() } | Where-Object { $_ })
if (-not $Scenarios.Count) { Write-Error 'lista de cenários vazia' -ErrorAction Continue; exit 1 }
$unknown = @($Scenarios | Where-Object { $Known -cnotcontains $_ })
if ($unknown.Count) { Write-Error "cenários desconhecidos: $($unknown -join ', ')" -ErrorAction Continue; exit 1 }
# Cada cenário grava arquivos com o próprio nome: repetições reutilizariam relatórios.
$dup = @($Scenarios | Group-Object | Where-Object { $_.Count -gt 1 } | ForEach-Object { $_.Name })
if ($dup.Count) { Write-Error "cenários duplicados: $($dup -join ', ')" -ErrorAction Continue; exit 1 }
if ($IntervalSec -lt 1 -or $DurationSec -lt $IntervalSec -or $WarmupSec -lt 0) { Write-Error 'durações inválidas' -ErrorAction Continue; exit 1 }
$measure = Join-Path $PSScriptRoot 'measure.ps1'
$backdrop = Join-Path $PSScriptRoot 'backdrop.ps1'

# Diretório exclusivo desta execução (falha se já existir).
New-Item -ItemType Directory -Force $OutDir | Out-Null
$runId = '{0}-{1}' -f (Get-Date -Format 'yyyyMMdd-HHmmss'), ([guid]::NewGuid().ToString('N').Substring(0, 6))
$RunDir = Join-Path (Resolve-Path -LiteralPath $OutDir).Path "run-$runId"
New-Item -ItemType Directory $RunDir | Out-Null
Set-PocLog (Join-Path $RunDir 'run.log')

# Plano e critérios registrados antes de qualquer coleta.
[ordered]@{
  runId = $runId; scenarios = $Scenarios; exe = $Exe; baselineExe = $BaselineExe
  durationSec = $DurationSec; warmupSec = $WarmupSec; intervalSec = $IntervalSec
  expectedSamplesPerScenario = [math]::Max(2, [int][math]::Floor($DurationSec / $IntervalSec))
  criteria = [ordered]@{
    sucesso = 'relatório da coleta atual (token) coerente com o código de saída; todas as métricas obrigatórias com 100% das amostras previstas coletadas e válidas; ordem Z confirmada antes do aquecimento e imediatamente antes da coleta, e mantida em verificações suficientes durante a coleta (E0, E)'
    incompleto = 'coleta concluída sem condição insegura, mas com amostras ausentes/inválidas em métrica obrigatória, ordem Z alterada durante a coleta ou verificações da ordem Z insuficientes'
    falha = 'falha de identidade (código 3), processo encerrado inesperadamente, erro de execução, relatório ausente/antigo/inválido/incoerente ou ordem Z não confirmada (cancelado)'
    obrigatorias = 'cenários com app: todas as métricas exceto gpu3d_system; cenário A: cpu_dwm, gpu3d_dwm, gpuany_dwm'
  }
} | ConvertTo-Json -Depth 4 | Set-Content -LiteralPath (Join-Path $RunDir 'run-plan.json') -Encoding UTF8
Write-PocLog INFO "execução $runId em $RunDir; cenários: $($Scenarios -join ', ')"

# Pré-condição: nenhuma instância do app em execução. Somente leitura: o script
# nunca encerra processos que não iniciou.
foreach ($path in @($Exe, $BaselineExe) | Where-Object { $_ }) {
  $name = [IO.Path]::GetFileNameWithoutExtension($path)
  if (Get-Process -Name $name -ErrorAction SilentlyContinue) {
    Write-PocLog ERRO "'$name' já está em execução. Encerre a aplicação antes de iniciar."
    exit 1
  }
}

function Start-App([string]$Path, [switch]$Lab, [string]$Label) {
  $argList = if ($Lab) { @('--glass-lab') } else { @() }
  Start-OwnedProcess -FilePath $Path -ArgumentList $argList -Label $Label
}

# Confirma as janelas do app e se a lab está (ou não) presente, conforme o cenário.
function Wait-AppReady($App, [bool]$ExpectLab) {
  $main = Find-OwnedWindow -Owner $App -Title $MainTitle -TimeoutSec 30
  $lab = $null
  if ($ExpectLab) { $lab = Find-OwnedWindow -Owner $App -Title $LabTitle -TimeoutSec 30 }
  else {
    Start-Sleep -Seconds 3
    if (-not (Test-NoOwnedWindow $App $LabTitle)) { throw 'janela experimental aberta em cenário sem --glass-lab' }
  }
  [pscustomobject]@{ Main = $main; Lab = $lab }
}

# Aquecimento em passos de 1 s, verificando se o app continua em execução.
function Wait-Warmup([string]$Name, $App) {
  Write-PocLog INFO "$Name aquecimento ${WarmupSec}s"
  for ($i = 0; $i -lt $WarmupSec; $i++) {
    # Término do app = Falha do cenário; identidade não confirmada = código 3.
    if ($App) { Assert-OwnedProcess $App 'aquecimento' }
    Start-Sleep -Seconds 1
  }
}

<#
  Executa measure.ps1 em um processo PowerShell novo (o PDH reaproveita a lista
  de instâncias de consultas anteriores dentro do mesmo processo) e acompanha a
  coleta (Watch-OwnedCollection): app em execução e, quando houver $Stack, a
  ordem Z. O resultado vem de Resolve-MeasurementReport: só um relatório desta
  coleta (token), coerente com o código de saída, é aceito.
  stdout e stderr do coletor vão para <cenário>.measure.console.txt (criado pelo
  executor): o coletor nunca recebe os handles de saída do executor e os erros
  anteriores à abertura de <cenário>.measure.log ficam preservados.
#>
function Invoke-Measurement([string]$Name, $App, [object[]]$Stack, $Result) {
  $files = @('csv', 'summary.csv', 'status.json', 'measure.log', 'measure.console.txt' | ForEach-Object { Join-Path $RunDir "$Name.$_" })
  $existing = @($files | Where-Object { Test-Path -LiteralPath $_ })
  if ($existing.Count) { throw "arquivos do cenário $Name já existem antes da coleta: $(@($existing | ForEach-Object { Split-Path $_ -Leaf }) -join ', ')" }
  $token = [guid]::NewGuid().ToString('N')
  $Result.runToken = $token
  $expected = [math]::Max(2, [int][math]::Floor($DurationSec / $IntervalSec))
  $argList = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $measure, '-Scenario', $Name,
    '-DurationSec', $DurationSec, '-IntervalSec', $IntervalSec, '-RunToken', $token, '-OutDir', $RunDir)
  if ($App) { $argList += @('-AppPid', $App.Pid, '-AppCreationTime', $App.CreationTime) }
  if ($Stack) {
    # A ordem Z precisa estar confirmada imediatamente antes da amostragem.
    $z = Test-ZOrder $Stack
    if (-not $z.Ok) { throw [PocZOrderException]::new("ordem Z não confirmada imediatamente antes da coleta: $($z.Reasons -join ' | ')") }
    Write-PocLog INFO "$Name ordem Z confirmada imediatamente antes da coleta"
  }
  Write-PocLog INFO "$Name coleta ${DurationSec}s (intervalo ${IntervalSec}s)"
  $m = Start-OwnedProcess -FilePath $PowerShellExe -ArgumentList ([string[]]$argList) -Label "measure-$Name" -OutputPath $files[4]
  Add-Owned $m $Name
  $checkMs = [int][math]::Min(5000, [math]::Max(1000, $DurationSec * 500))
  $w = Watch-OwnedCollection -Collector $m -App $App -Stack $Stack -TimeoutSec ($DurationSec + 180) -CheckIntervalMs $checkMs
  $Result.measureExit = $w.exitCode
  $Result.zChecksDuringCollection = $w.zChecks
  $Result.zViolationsDuringCollection = $w.zViolations
  $Result.zMaxCheckGapMs = $w.maxCheckGapMs
  $rep = Resolve-MeasurementReport -StatusPath $files[2] -Scenario $Name -RunToken $token -ExitCode $w.exitCode `
    -ExpectedSamples $expected -AppPid $(if ($App) { $App.Pid } else { 0 }) -CsvPath $files[0] -SummaryPath $files[1]
  $Result.status = $rep.status
  foreach ($r in @($rep.reasons)) { if ($r) { $Result.reasons.Add($r) } }
  if ($rep.identityFailure) { throw [PocIdentityException]::new("coletor de ${Name}: falha de identidade: $($rep.reasons -join ' | ')") }
  if ($w.appExited -and $Result.status -ne 'Falha') {
    # Salvaguarda: o app terminou durante a coleta; nenhum relatório pode transformar isso em sucesso.
    $Result.status = 'Falha'
    $Result.reasons.Add('app encerrado durante a coleta (detectado pelo executor)')
  }
  if ($Stack -and $Result.status -eq 'Sucesso') {
    if ($w.zViolations -gt 0) {
      $Result.status = 'Incompleto'
      $Result.reasons.Add("ordem Z fora do planejado em $($w.zViolations) de $($w.zChecks) verificações durante a coleta")
    } elseif (-not $w.zChecksSufficient) {
      $Result.status = 'Incompleto'
      $Result.reasons.Add("verificações da ordem Z insuficientes durante a coleta: $($w.zChecks) (maior intervalo sem verificação: $($w.maxCheckGapMs) ms; máximo $(2 * $checkMs) ms)")
    }
  }
  Write-PocLog INFO "$Name concluído: $($Result.status) (coletor: código $($w.exitCode))"
}

# Todos os processos iniciados por este script, com o cenário que os iniciou
# (percorridos na limpeza final).
$script:Owned = New-Object System.Collections.Generic.List[object]
function Add-Owned($Record, [string]$Scenario) { $script:Owned.Add([pscustomobject]@{ Record = $Record; Scenario = $Scenario }) }
# Processos cuja criação falhou sem término confirmado (Get-UnconfirmedTermination):
# entram na lista uma única vez, associados ao cenário em que surgiram.
function Add-UnconfirmedOwned([string]$Scenario) {
  foreach ($u in @(Get-UnconfirmedTermination)) {
    if (-not @($script:Owned | Where-Object { [object]::ReferenceEquals($_.Record, $u) }).Count) { Add-Owned $u $Scenario }
  }
}
$results = New-Object System.Collections.Generic.List[object]
$aborted = $null

foreach ($sc in $Scenarios) {
  $res = [ordered]@{
    scenario = $sc; status = $null; reasons = New-Object System.Collections.Generic.List[string]
    runToken = $null; measureExit = $null; zOrderAttempts = @(); zChecksDuringCollection = 0; zViolationsDuringCollection = 0
    zMaxCheckGapMs = $null; cleanup = @()
  }
  $results.Add($res)
  if ($aborted) { $res.status = 'Não executado'; $res.reasons.Add('benchmark interrompido'); continue }
  $app = $null; $bd = $null
  try {
    switch ($sc) {
      'A' { Wait-Warmup 'A' $null; Invoke-Measurement 'A' $null $null $res }
      'Bpre' {
        if (-not $BaselineExe) { $res.status = 'Ignorado'; $res.reasons.Add('-BaselineExe não informado'); Write-PocLog INFO 'Bpre ignorado: -BaselineExe não informado'; break }
        $app = Start-App $BaselineExe -Label 'Bpre-app'; Add-Owned $app $sc
        [void](Wait-AppReady $app $false); Wait-Warmup 'Bpre' $app; Invoke-Measurement 'Bpre' $app $null $res
      }
      'B' { $app = Start-App $Exe -Label 'B-app'; Add-Owned $app $sc; [void](Wait-AppReady $app $false); Wait-Warmup 'B' $app; Invoke-Measurement 'B' $app $null $res }
      'C' { $app = Start-App $Exe -Lab -Label 'C-app'; Add-Owned $app $sc; [void](Wait-AppReady $app $true); Wait-Warmup 'C' $app; Invoke-Measurement 'C' $app $null $res }
      'D' {
        $app = Start-App $Exe -Lab -Label 'D-app'; Add-Owned $app $sc
        $w = Wait-AppReady $app $true
        Start-Sleep -Seconds 5   # deixa a lab terminar de renderizar antes de fechá-la
        if (-not (Close-OwnedWindow -Window $w.Lab -TimeoutSec 10)) { throw 'glass-lab não fechou após WM_CLOSE' }
        Start-Sleep -Seconds 2
        Assert-OwnedProcess $app 'após fechar a lab'
        Assert-WindowIdentity $w.Main
        if (-not (Test-NoOwnedWindow $app $LabTitle)) { throw 'glass-lab ainda presente após o fechamento' }
        Write-PocLog INFO 'D: glass-lab fechada via WM_CLOSE (identidade validada); janela principal preservada'
        Wait-Warmup 'D' $app; Invoke-Measurement 'D' $app $null $res
      }
      { $_ -in 'E0', 'E' } {
        $bd = Start-OwnedProcess -FilePath $PowerShellExe -ArgumentList @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $backdrop, '-Animate') -Label "$sc-fundo" -NoWindow
        Add-Owned $bd $sc
        $bdWin = Find-OwnedWindow -Owner $bd -Title $BackdropTitle -TimeoutSec 30
        $app = Start-App $Exe -Lab:($sc -eq 'E') -Label "$sc-app"; Add-Owned $app $sc
        $w = Wait-AppReady $app ($sc -eq 'E')
        Start-Sleep -Seconds 5
        # Planejado (de baixo para cima): principal < fundo animado < lab.
        $stack = @($w.Main, $bdWin); if ($sc -eq 'E') { $stack += $w.Lab }
        try { $res.zOrderAttempts = @(Set-VerifiedZOrder -Stack $stack) }
        catch [PocZOrderException] { $res.zOrderAttempts = @($_.Exception.Data['attempts']); throw }
        Wait-Warmup $sc $app
        # Invoke-Measurement verifica a ordem Z de novo imediatamente antes da coleta.
        Invoke-Measurement $sc $app $stack $res
      }
    }
  } catch [PocIdentityException] {
    $res.status = 'Falha'; $res.reasons.Add("identidade: $($_.Exception.Message)")
    $aborted = $_.Exception.Message
    Write-PocLog ERRO "$sc interrompido por falha de identidade; benchmark cancelado: $aborted"
  } catch [PocZOrderException] {
    $res.status = 'Cancelado'; $res.reasons.Add($_.Exception.Message)
    Write-PocLog ERRO "$sc cancelado: $($_.Exception.Message)"
  } catch {
    $res.status = 'Falha'; $res.reasons.Add([string]$_.Exception.Message)
    Write-PocLog ERRO "ERRO em ${sc}: $($_.Exception.Message)"
  } finally {
    Add-UnconfirmedOwned $sc
    foreach ($pair in @(@($app, $MainTitle), @($bd, $BackdropTitle))) {
      if ($null -eq $pair[0]) { continue }
      try { $res.cleanup += Stop-OwnedProcess -Owner $pair[0] -MainTitle $pair[1] }
      catch {
        $res.reasons.Add("limpeza: $($_.Exception.Message)")
        if ($_.Exception -is [PocIdentityException]) { $aborted = $_.Exception.Message }
        if ($res.status -in 'Sucesso', 'Incompleto') { $res.status = 'Falha' }
        Write-PocLog ERRO "limpeza de ${sc}: $($_.Exception.Message)"
      }
    }
    if ($null -eq $res.status) { $res.status = 'Falha'; $res.reasons.Add('cenário terminou sem status') }
    Start-Sleep -Seconds 3
  }
}

<#
  Limpeza final (v3.2): percorre TODOS os processos próprios e registra o
  resultado de cada um em finalCleanup. A identidade é verificada antes de
  qualquer ação; sobre identidade não confirmada nada é feito. Resultados:
    'já encerrado'               identidade confirmada, processo encerrado;
    'encerrado na limpeza final' encerrado agora, com Exited CONFIRMADO depois;
    'falha'                      encerramento falhou ou o processo continua ativo;
    'falha de identidade'        identidade não confirmada (antes ou depois).
  Uma falha de identidade resulta em código 3; uma falha, em 1 (ver abaixo).
  Registros de Get-UnconfirmedTermination (criação falhou e o término não foi
  confirmado) passam por Resolve-UnconfirmedTermination, com os mesmos
  resultados; o motivo do registro fica em finalCleanup.registration.
#>
function Get-CleanupState($Record) {
  # Get-OwnedProcessState já converte falhas de consulta em Unconfirmed; uma
  # exceção inesperada também é tratada como estado não confirmado.
  try { Get-OwnedProcessState $Record }
  catch { [pscustomobject]@{ State = 'Unconfirmed'; Reason = "estado não pôde ser verificado: $($_.Exception.Message)" } }
}
$finalCleanup = New-Object System.Collections.Generic.List[object]
Add-UnconfirmedOwned $null   # salvaguarda: nenhum registro pendente fica de fora
foreach ($o in $script:Owned) {
  $rec = $o.Record
  $entry = [ordered]@{ label = $rec.Label; scenario = $o.Scenario; pid = $rec.Pid; creationTime = $rec.CreationTime; image = $rec.ImagePath; registration = $null; result = $null; reason = $null }
  if ($rec.PSObject.Properties['TerminationUnconfirmed']) {
    # Criação falhou sem término confirmado (Stop-CreatedProcess): identidade
    # verificada pelo handle de CreateProcess antes de qualquer ação.
    $entry.registration = "término não confirmado na criação ($($rec.Stage)): $($rec.Reason)"
    $r = try { Resolve-UnconfirmedTermination $rec } catch { [pscustomobject]@{ result = 'falha de identidade'; reason = "limpeza não pôde ser verificada: $($_.Exception.Message)" } }
    $entry.result = $r.result; $entry.reason = $r.reason
  } else {
    $state = Get-CleanupState $rec
    if ($state.State -eq 'Unconfirmed') { $entry.result = 'falha de identidade'; $entry.reason = "nenhuma ação executada: $($state.Reason)" }
    elseif ($state.State -eq 'Exited') { $entry.result = 'já encerrado'; $entry.reason = $state.Reason }
    else {
      $stopError = $null; $method = $null
      try { $method = (Stop-OwnedProcess -Owner $rec).method }
      catch [PocIdentityException] { $entry.result = 'falha de identidade'; $entry.reason = $_.Exception.Message }
      catch { $stopError = [string]$_.Exception.Message }
      if ($null -eq $entry.result) {
        # Só é "encerrado" quando o estado confirmado depois da ação é Exited.
        $after = Get-CleanupState $rec
        if ($after.State -eq 'Unconfirmed') { $entry.result = 'falha de identidade'; $entry.reason = (@($stopError, $after.Reason) | Where-Object { $_ }) -join '; ' }
        elseif ($stopError) { $entry.result = 'falha'; $entry.reason = $stopError }
        elseif ($after.State -eq 'Exited') { $entry.result = 'encerrado na limpeza final'; $entry.reason = "método: $method" }
        else { $entry.result = 'falha'; $entry.reason = "processo $($rec.Pid) continua em execução após a limpeza final (método: $method)" }
      }
    }
  }
  $finalCleanup.Add([pscustomobject]$entry)
  $level = if ($entry.result -in 'falha', 'falha de identidade') { 'ERRO' } else { 'INFO' }
  Write-PocLog $level "limpeza final de $($entry.label) (cenário $($entry.scenario), PID $($entry.pid)): $($entry.result)$(if ($entry.reason) { " - $($entry.reason)" })"
}

<#
  Finalização (2.1.2, bloqueante da revisão do relatório final). Ordem fixa:
    1. códigos da coleta e da limpeza final (cálculo puro, sem log);
    2. resumo consolidado e logs finais: uma falha (ex.: run.log bloqueado) é
       registrada em reportingFailures e resulta em reportingExitCode 1, sem
       interromper a finalização;
    3. código final ($exitCode) calculado UMA vez, o mais grave entre coleta,
       limpeza final e finalização (3 > 1 > 2 > 0, nunca rebaixa);
    4. run-status.json publicado atomicamente com esse código (Publish-FinalReport);
    5. exit com esse mesmo código. Entre 4 e 5 nada pode alterá-lo.
  Se a publicação de 4 falhar (escrita, releitura, validação ou substituição),
  não há relatório: a falha vai para o stderr e o processo sai com o mais grave
  entre $exitCode e 1 (nunca 0).
#>
$severity = @{ 0 = 0; 2 = 1; 1 = 2; 3 = 3 }
function Join-ExitCode([int]$A, [int]$B) { if ($severity[$B] -gt $severity[$A]) { $B } else { $A } }
$statusNames = @{ 0 = 'Sucesso'; 2 = 'Incompleto'; 1 = 'Falha'; 3 = 'Falha de identidade' }

# 1. Código da COLETA (status dos cenários; inalterado em relação à v3.1).
$statuses = @($results | ForEach-Object { $_.status })
$executed = @($statuses | Where-Object { $_ -ne 'Ignorado' })
$unexpected = @($statuses | Where-Object { $_ -notin 'Sucesso', 'Incompleto', 'Falha', 'Cancelado', 'Ignorado', 'Não executado' })
$noneExecuted = $false
$collectionExitCode = if ($aborted) { 3 }
            elseif ($unexpected.Count -or $statuses -contains 'Falha' -or $statuses -contains 'Cancelado' -or $statuses -contains 'Não executado') { 1 }
            elseif (-not $executed.Count) { $noneExecuted = $true; 1 }
            elseif ($statuses -contains 'Incompleto') { 2 }
            else { 0 }
# Código da limpeza final.
$cleanupResults = @($finalCleanup | ForEach-Object { $_.result })
$cleanupExitCode = if ($cleanupResults -contains 'falha de identidade') { 3 } elseif ($cleanupResults -contains 'falha') { 1 } else { 0 }
# Coleta + limpeza final (antes da finalização).
$runExitCode = Join-ExitCode $collectionExitCode $cleanupExitCode

# 2. Resumo consolidado e logs finais. Uma falha nunca interrompe a
# finalização: vai para reportingFailures (e para o stderr).
$reportingFailures = New-Object System.Collections.Generic.List[string]
# Mensagem em uma linha: as do Windows terminam com quebra de linha.
function Get-InnerMessage($ErrorRecord) { $e = $ErrorRecord.Exception; if ($e.InnerException) { $e = $e.InnerException }; ($e.Message -replace '\s*[\r\n]+\s*', ' ').Trim() }

<#
  Publicação atômica de um relatório final (2.1.2, bloqueante da revisão do
  Codex). Antes, Set-Content podia falhar só no fechamento do fluxo, fora do
  try: o executor saía com o código da coleta e o arquivo ficava vazio ou
  truncado. Agora, tudo dentro do try do chamador:
    1. grava <nome>.tmp no MESMO diretório (mesmo volume), com Write, Flush até
       o disco (Flush($true)) e fechamento (Dispose) explícitos: qualquer falha
       de escrita, inclusive dos últimos bytes, vira exceção aqui;
    2. relê o temporário: os bytes precisam ser idênticos aos gravados e
       $Validate (opcional) recebe o texto relido e lança se ele for inválido;
    3. publica com substituição atômica: File.Move (destino ausente, o caso
       normal num diretório de execução novo) ou File.Replace (destino presente).
  Em qualquer falha: o temporário é removido se possível e uma exceção com o
  motivo é lançada; <nome> nunca recebe conteúdo parcial. O nome do temporário
  é fixo porque o diretório da execução é exclusivo (criado novo).
#>
function Publish-FinalReport([string]$Name, [string]$Text, [Text.Encoding]$Encoding, [scriptblock]$Validate) {
  $path = Join-Path $RunDir $Name
  $tmp = "$path.tmp"
  try {
    [byte[]]$bytes = @($Encoding.GetPreamble()) + @($Encoding.GetBytes($Text))
    $fs = [IO.FileStream]::new($tmp, [IO.FileMode]::Create, [IO.FileAccess]::Write, [IO.FileShare]::Read)
    try { $fs.Write($bytes, 0, $bytes.Length); $fs.Flush($true) }
    catch {
      # Dispose repetiria o Flush que falhou; a falha original é a relevante.
      try { $fs.Dispose() } catch { }
      throw
    }
    $fs.Dispose()
    $back = [IO.File]::ReadAllBytes($tmp)
    if ([Convert]::ToBase64String($back) -cne [Convert]::ToBase64String($bytes)) { throw "conteúdo relido de $Name.tmp difere do gravado ($($back.Length) de $($bytes.Length) bytes)" }
    if ($Validate) { & $Validate ([IO.File]::ReadAllText($tmp, $Encoding)) }
    if ([IO.File]::Exists($path)) { [IO.File]::Replace($tmp, $path, $null) } else { [IO.File]::Move($tmp, $path) }
  } catch {
    $why = Get-InnerMessage $_
    if (Test-Path -LiteralPath $tmp) {
      try { [IO.File]::Delete($tmp) } catch { $why += "; temporário $Name.tmp não removido: $(Get-InnerMessage $_)" }
    }
    throw $why
  }
}
function Write-FinalLog([string]$Level, [string]$Message) {
  try { Write-PocLog $Level $Message }
  catch {
    $why = Get-InnerMessage $_
    $reportingFailures.Add("falha ao gravar o log final: $why")
    Write-PocStderr ('[{0}] {1} {2} (falha ao gravar o log final: {3})' -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss.fff'), $Level, $Message, $why)
  }
}

# Resumo consolidado (um cabeçalho, linhas de todos os cenários coletados).
# A primeira coluna traz o status do cenário: dados parciais de cenários sem
# Sucesso continuam disponíveis, mas nunca aparecem como resultado aprovado.
try {
  $statusOf = @{}; foreach ($r in $results) { $statusOf[$r.scenario] = $r.status }
  $sumFiles = @($Scenarios | ForEach-Object { [pscustomobject]@{ name = $_; path = (Join-Path $RunDir "$_.summary.csv") } } | Where-Object { Test-Path -LiteralPath $_.path })
  if ($sumFiles.Count) {
    $all = @('"scenario_status",' + @(Get-Content -LiteralPath $sumFiles[0].path -Encoding UTF8 -TotalCount 1)[0])
    foreach ($f in $sumFiles) {
      $prefix = '"' + ([string]$statusOf[$f.name] -replace '"', '""') + '",'
      $all += @(Get-Content -LiteralPath $f.path -Encoding UTF8 | Select-Object -Skip 1 | ForEach-Object { $prefix + $_ })
    }
    # Mesmo formato de antes (File.WriteAllLines): UTF-8 sem BOM, CRLF após cada linha.
    Publish-FinalReport 'summary.csv' ((([string[]]$all) -join "`r`n") + "`r`n") ([Text.UTF8Encoding]::new($false)) $null
  }
} catch {
  $msg = "resumo consolidado (summary.csv) não gravado: $(Get-InnerMessage $_)"
  $reportingFailures.Add($msg)
  Write-FinalLog ERRO $msg
}

if ($noneExecuted) { Write-FinalLog ERRO 'nenhum cenário executado' }
if ($runExitCode -ne $collectionExitCode) { Write-FinalLog ERRO "limpeza final: código da execução $runExitCode ($($statusNames[$runExitCode])); código da coleta $collectionExitCode" }
foreach ($r in $results) { Write-FinalLog INFO ("{0,-5} {1}{2}" -f $r.scenario, $r.status, $(if ($r.reasons.Count) { ' - ' + ($r.reasons -join ' | ') } else { '' })) }
# Código previsto até aqui (falhas anteriores de finalização já contam).
$pendingExitCode = Join-ExitCode $runExitCode $(if ($reportingFailures.Count) { 1 } else { 0 })
Write-FinalLog INFO "Fim. Execução: $($statusNames[$pendingExitCode]) (código de saída $pendingExitCode; coleta: $collectionExitCode; limpeza final: $cleanupExitCode). Resultados em $RunDir"

# 3. Código final: calculado uma única vez; única fonte do relatório e do exit.
$reportingExitCode = if ($reportingFailures.Count) { 1 } else { 0 }
$exitCode = Join-ExitCode $runExitCode $reportingExitCode
$executionStatus = $statusNames[$exitCode]
if ($reportingExitCode) {
  # O run.log pode não ter recebido as linhas acima: o código final vai para o stderr.
  Write-PocStderr "finalização com $($reportingFailures.Count) falha(s) (ver reportingFailures em run-status.json); código de saída $exitCode ($executionStatus)"
}

# 4. Relatório. "status" de cada cenário = resultado da COLETA (dados
# preservados); executionStatus/exitCode = resultado da EXECUÇÃO completa,
# inclusive a limpeza final e a finalização. Publicação atômica
# (Publish-FinalReport): run-status.json só aparece completo, relido e com
# exitCode/executionStatus iguais ao código final; numa falha, não aparece.
try {
  $json = [ordered]@{
    runId = $runId; exitCode = $exitCode; executionStatus = $executionStatus
    collectionExitCode = $collectionExitCode; cleanupExitCode = $cleanupExitCode
    reportingExitCode = $reportingExitCode; reportingFailures = $reportingFailures
    aborted = $aborted; scenarios = $results; finalCleanup = $finalCleanup
  } | ConvertTo-Json -Depth 6
  # Mesmo formato de antes (Set-Content -Encoding UTF8): UTF-8 com BOM e CRLF final.
  Publish-FinalReport 'run-status.json' ($json + "`r`n") ([Text.UTF8Encoding]::new($true)) {
    param([string]$Back)
    $o = $Back | ConvertFrom-Json
    if ("$($o.exitCode)" -cne "$exitCode" -or [string]$o.executionStatus -cne $executionStatus) {
      throw "run-status.json relido com exitCode '$($o.exitCode)' e executionStatus '$($o.executionStatus)'; esperado $exitCode ($executionStatus)"
    }
  }
} catch {
  # Sem relatório publicado: o código nunca pode ser 0 (prioridade 3 > 1 > 2 > 0).
  $exitCode = Join-ExitCode $exitCode 1
  Write-PocStderr ('[{0}] ERRO run-status.json não foi gravado: {1}; código de saída {2}' -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss.fff'), (Get-InnerMessage $_), $exitCode)
}

# 5. Nenhuma operação entre a publicação do relatório e o exit.
exit $exitCode
