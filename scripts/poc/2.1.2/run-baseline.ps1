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

  Status por cenário: Sucesso, Incompleto, Falha, Cancelado (ordem Z não
  confirmada), Ignorado, Não executado (benchmark interrompido antes).

  Códigos de saída: 0 = todos com Sucesso; 2 = algum Incompleto; 1 = alguma
  Falha/Cancelado; 3 = interrompido por falha de identidade.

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
$unknown = @($Scenarios | Where-Object { $Known -cnotcontains $_ })
if ($unknown.Count) { Write-Error "cenários desconhecidos: $($unknown -join ', ')" -ErrorAction Continue; exit 1 }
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
    sucesso = 'todas as métricas obrigatórias com 100% das amostras previstas coletadas e válidas; ordem Z confirmada antes e mantida durante a coleta (E0, E)'
    incompleto = 'coleta concluída sem condição insegura, mas com amostras ausentes/inválidas em métrica obrigatória ou ordem Z alterada durante a coleta'
    falha = 'falha de identidade, processo encerrado inesperadamente, erro de execução ou ordem Z não confirmada (cancelado)'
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
    if ($App) { $r = Test-OwnedProcess $App; if ($r) { throw "app encerrou durante o aquecimento: $r" } }
    Start-Sleep -Seconds 1
  }
}

<#
  Executa measure.ps1 em um processo PowerShell novo (o PDH reaproveita a lista
  de instâncias de consultas anteriores dentro do mesmo processo) e acompanha a
  coleta: app em execução e, quando houver $Stack, a ordem Z a cada 5 s.
#>
function Invoke-Measurement([string]$Name, $App, [object[]]$Stack, $Result) {
  $argList = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $measure, '-Scenario', $Name,
    '-DurationSec', $DurationSec, '-IntervalSec', $IntervalSec, '-OutDir', $RunDir)
  if ($App) { $argList += @('-AppPid', $App.Pid, '-AppCreationTime', $App.CreationTime) }
  Write-PocLog INFO "$Name coleta ${DurationSec}s (intervalo ${IntervalSec}s)"
  $m = Start-OwnedProcess -FilePath $PowerShellExe -ArgumentList ([string[]]$argList) -Label "measure-$Name"
  $script:Owned.Add($m)
  $deadline = [DateTime]::UtcNow.AddSeconds($DurationSec + 180)
  $zChecks = 0; $zBad = 0
  while (-not $m.Process.WaitForExit(5000)) {
    if ([DateTime]::UtcNow -gt $deadline) {
      Write-PocLog ERRO "$Name coleta excedeu o tempo limite; encerrando o coletor"
      [void](Stop-OwnedProcess $m)
      throw 'tempo limite da coleta excedido'
    }
    if ($App -and (Test-OwnedProcess $App)) { continue }   # o coletor detecta e registra o encerramento
    if ($Stack) {
      $zChecks++
      $z = Test-ZOrder $Stack
      if (-not $z.Ok) {
        $zBad++
        if ($zBad -eq 1) { Write-PocLog AVISO "$Name ordem Z alterada durante a coleta: $($z.Reasons -join ' | ')" }
      }
    }
  }
  $Result.measureExit = $m.Process.ExitCode
  $Result.zChecksDuringCollection = $zChecks
  $Result.zViolationsDuringCollection = $zBad
  $statusFile = Join-Path $RunDir "$Name.status.json"
  if (-not (Test-Path -LiteralPath $statusFile)) { throw "coletor terminou (código $($m.Process.ExitCode)) sem gravar $statusFile" }
  $st = Get-Content -LiteralPath $statusFile -Raw -Encoding UTF8 | ConvertFrom-Json
  $Result.status = $st.status
  foreach ($r in @($st.reasons)) { if ($r) { $Result.reasons.Add($r) } }
  if ($m.Process.ExitCode -eq 3) { throw [PocIdentityException]::new("coletor de ${Name}: falha de identidade: $($st.reasons -join ' | ')") }
  if ($zBad -gt 0 -and $Result.status -eq 'Sucesso') {
    $Result.status = 'Incompleto'
    $Result.reasons.Add("ordem Z fora do planejado em $zBad de $zChecks verificações durante a coleta")
  }
  Write-PocLog INFO "$Name concluído: $($Result.status) (coletor: código $($m.Process.ExitCode))"
}

$script:Owned = New-Object System.Collections.Generic.List[object]
$results = New-Object System.Collections.Generic.List[object]
$aborted = $null

foreach ($sc in $Scenarios) {
  $res = [ordered]@{
    scenario = $sc; status = $null; reasons = New-Object System.Collections.Generic.List[string]
    measureExit = $null; zOrderAttempts = @(); zChecksDuringCollection = 0; zViolationsDuringCollection = 0; cleanup = @()
  }
  $results.Add($res)
  if ($aborted) { $res.status = 'Não executado'; $res.reasons.Add('benchmark interrompido'); continue }
  $app = $null; $bd = $null
  try {
    switch ($sc) {
      'A' { Wait-Warmup 'A' $null; Invoke-Measurement 'A' $null $null $res }
      'Bpre' {
        if (-not $BaselineExe) { $res.status = 'Ignorado'; $res.reasons.Add('-BaselineExe não informado'); Write-PocLog INFO 'Bpre ignorado: -BaselineExe não informado'; break }
        $app = Start-App $BaselineExe -Label 'Bpre-app'; $script:Owned.Add($app)
        [void](Wait-AppReady $app $false); Wait-Warmup 'Bpre' $app; Invoke-Measurement 'Bpre' $app $null $res
      }
      'B' { $app = Start-App $Exe -Label 'B-app'; $script:Owned.Add($app); [void](Wait-AppReady $app $false); Wait-Warmup 'B' $app; Invoke-Measurement 'B' $app $null $res }
      'C' { $app = Start-App $Exe -Lab -Label 'C-app'; $script:Owned.Add($app); [void](Wait-AppReady $app $true); Wait-Warmup 'C' $app; Invoke-Measurement 'C' $app $null $res }
      'D' {
        $app = Start-App $Exe -Lab -Label 'D-app'; $script:Owned.Add($app)
        $w = Wait-AppReady $app $true
        Start-Sleep -Seconds 5   # deixa a lab terminar de renderizar antes de fechá-la
        if (-not (Close-OwnedWindow -Window $w.Lab -TimeoutSec 10)) { throw 'glass-lab não fechou após WM_CLOSE' }
        Start-Sleep -Seconds 2
        $r = Test-OwnedProcess $app; if ($r) { throw "app encerrou ao fechar a lab: $r" }
        Assert-WindowIdentity $w.Main
        if (-not (Test-NoOwnedWindow $app $LabTitle)) { throw 'glass-lab ainda presente após o fechamento' }
        Write-PocLog INFO 'D: glass-lab fechada via WM_CLOSE (identidade validada); janela principal preservada'
        Wait-Warmup 'D' $app; Invoke-Measurement 'D' $app $null $res
      }
      { $_ -in 'E0', 'E' } {
        $bd = Start-OwnedProcess -FilePath $PowerShellExe -ArgumentList @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $backdrop, '-Animate') -Label "$sc-fundo" -NoWindow
        $script:Owned.Add($bd)
        $bdWin = Find-OwnedWindow -Owner $bd -Title $BackdropTitle -TimeoutSec 30
        $app = Start-App $Exe -Lab:($sc -eq 'E') -Label "$sc-app"; $script:Owned.Add($app)
        $w = Wait-AppReady $app ($sc -eq 'E')
        Start-Sleep -Seconds 5
        # Planejado (de baixo para cima): principal < fundo animado < lab.
        $stack = @($w.Main, $bdWin); if ($sc -eq 'E') { $stack += $w.Lab }
        try { $res.zOrderAttempts = @(Set-VerifiedZOrder -Stack $stack) }
        catch [PocZOrderException] { $res.zOrderAttempts = @($_.Exception.Data['attempts']); throw }
        Wait-Warmup $sc $app
        $z = Test-ZOrder $stack
        if (-not $z.Ok) { throw [PocZOrderException]::new("ordem Z alterada durante o aquecimento: $($z.Reasons -join ' | ')") }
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

# Garantia final: processos próprios que ainda estejam em execução.
foreach ($o in $script:Owned) {
  try { if ($o.Process -and -not $o.Process.HasExited) { [void](Stop-OwnedProcess -Owner $o) } }
  catch { Write-PocLog ERRO "limpeza final de $($o.Label): $($_.Exception.Message)" }
}

$statuses = @($results | ForEach-Object { $_.status })
$exitCode = if ($aborted) { 3 } elseif ($statuses | Where-Object { $_ -in 'Falha', 'Cancelado' }) { 1 } elseif ($statuses -contains 'Incompleto') { 2 } else { 0 }

[ordered]@{ runId = $runId; exitCode = $exitCode; aborted = $aborted; scenarios = $results } |
  ConvertTo-Json -Depth 6 | Set-Content -LiteralPath (Join-Path $RunDir 'run-status.json') -Encoding UTF8

# Resumo consolidado (um cabeçalho, linhas de todos os cenários coletados).
$sumFiles = @($Scenarios | ForEach-Object { Join-Path $RunDir "$_.summary.csv" } | Where-Object { Test-Path -LiteralPath $_ })
if ($sumFiles.Count) {
  $all = @(Get-Content -LiteralPath $sumFiles[0] -Encoding UTF8 -TotalCount 1)
  foreach ($f in $sumFiles) { $all += @(Get-Content -LiteralPath $f -Encoding UTF8 | Select-Object -Skip 1) }
  [IO.File]::WriteAllLines((Join-Path $RunDir 'summary.csv'), [string[]]$all, [Text.UTF8Encoding]::new($false))
}

foreach ($r in $results) { Write-PocLog INFO ("{0,-5} {1}{2}" -f $r.scenario, $r.status, $(if ($r.reasons.Count) { ' - ' + ($r.reasons -join ' | ') } else { '' })) }
Write-PocLog INFO "Fim. Código de saída $exitCode. Resultados em $RunDir"
exit $exitCode
