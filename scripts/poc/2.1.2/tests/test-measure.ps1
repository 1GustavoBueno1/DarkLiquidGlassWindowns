<#
.SYNOPSIS
  PoC 2.1.2 — testes positivos e negativos do coletor measure.ps1, usando como
  "app" um processo artificial iniciado aqui (janela WinForms + conhost filho).
  Coletas curtas (alguns segundos).
#>
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 3.0
Import-Module (Join-Path $PSScriptRoot 'TestHelpers.psm1') -Force
Import-Module (Join-Path $PSScriptRoot '..\PocNative.psm1') -Force

$work = Join-Path ([IO.Path]::GetTempPath()) ("poc212-measure-" + [guid]::NewGuid().ToString('N').Substring(0, 8))
New-Item -ItemType Directory $work | Out-Null
Set-PocLog (Join-Path $work 'test.log')
$measure = Join-Path $PSScriptRoot '..\measure.ps1'
$fake = Join-Path $PSScriptRoot 'fake-window.ps1'
$ps = Join-Path $PSHOME 'powershell.exe'
$owned = New-Object System.Collections.Generic.List[object]

function Start-FakeApp([string]$Label, [int]$LifetimeSec = 120) {
  $o = Start-OwnedProcess -FilePath $ps -Label $Label -NoWindow -ArgumentList @(
    '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $fake, '-Title', "app artificial $Label", '-LifetimeSec', $LifetimeSec)
  $owned.Add($o)
  [void](Find-OwnedWindow -Owner $o -Title "app artificial $Label" -TimeoutSec 30)
  $o
}
# Executa o coletor e devolve código de saída, status.json e linhas do CSV.
function Invoke-Measure([string]$Scenario, [string]$Dir, [string[]]$Extra) {
  # A saída de erro do processo filho é esperada nos testes negativos: não deve
  # virar exceção neste processo.
  $ErrorActionPreference = 'Continue'
  & $ps -NoProfile -ExecutionPolicy Bypass -File $measure -Scenario $Scenario -OutDir $Dir @Extra *>&1 | Out-File -Append (Join-Path $work 'measure-output.txt')
  $code = $LASTEXITCODE
  $statusPath = Join-Path $Dir "$Scenario.status.json"
  $csvPath = Join-Path $Dir "$Scenario.csv"
  [pscustomobject]@{
    code = $code
    status = if (Test-Path -LiteralPath $statusPath) { Get-Content -LiteralPath $statusPath -Raw -Encoding UTF8 | ConvertFrom-Json } else { $null }
    rows = if (Test-Path -LiteralPath $csvPath) { @(Import-Csv -LiteralPath $csvPath -Encoding UTF8) } else { @() }
    summary = if (Test-Path -LiteralPath (Join-Path $Dir "$Scenario.summary.csv")) { @(Import-Csv -LiteralPath (Join-Path $Dir "$Scenario.summary.csv") -Encoding UTF8) } else { @() }
  }
}
function D([string]$s) { if ($s -eq '') { $null } else { [double]::Parse($s, [Globalization.CultureInfo]::InvariantCulture) } }

try {
  Write-Host 'Negativos'
  Invoke-TestCase 'PID inexistente -> falha de identidade (3), nenhuma amostra' {
    $r = Invoke-Measure 'pidinexistente' (Join-Path $work 'neg1') @('-AppPid', '4194300', '-AppCreationTime', '1', '-DurationSec', '4', '-IntervalSec', '2')
    Assert-Equal 3 $r.code 'código'; Assert-Equal 'Falha' $r.status.status 'status'; Assert-True $r.status.identityFailure 'identityFailure'
    Assert-Equal 0 $r.status.collectedSamples 'amostras'
  }
  $app = Start-FakeApp 'principal'
  Invoke-TestCase 'PID reutilizado (horário de criação diferente) -> 3, sem coleta' {
    $r = Invoke-Measure 'pidreusado' (Join-Path $work 'neg2') @('-AppPid', $app.Pid, '-AppCreationTime', ($app.CreationTime + 10), '-DurationSec', '4', '-IntervalSec', '2')
    Assert-Equal 3 $r.code 'código'; Assert-True ($r.status.reasons -join ' ' -like '*horário de criação*') 'motivo'
    Assert-Equal 0 $r.status.collectedSamples 'amostras'
  }
  Invoke-TestCase 'parâmetros inválidos -> 1, nenhum arquivo' {
    $dir = Join-Path $work 'neg3'
    $r1 = Invoke-Measure '..\fora' $dir @('-DurationSec', '4')
    $r2 = Invoke-Measure 'semcriacao' $dir @('-AppPid', $app.Pid, '-DurationSec', '4')
    $r3 = Invoke-Measure 'tokeninvalido' $dir @('-DurationSec', '4', '-RunToken', 'abc')
    Assert-Equal 1 $r1.code 'cenário com caminho'; Assert-Equal 1 $r2.code 'AppPid sem AppCreationTime'
    Assert-Equal 1 $r3.code 'RunToken inválido'; Assert-Equal $null $r3.status 'nenhum relatório com token inválido'
    Assert-True (-not (Test-Path (Join-Path $work 'fora.csv'))) 'nada gravado fora do diretório'
  }

  Write-Host 'Positivos'
  $okDir = Join-Path $work 'pos'
  Invoke-TestCase 'coleta curta válida -> Sucesso (0), 100% de cobertura, token registrado' {
    $token = [guid]::NewGuid().ToString('N')
    $r = Invoke-Measure 'curta' $okDir @('-AppPid', $app.Pid, '-AppCreationTime', $app.CreationTime, '-DurationSec', '6', '-IntervalSec', '2', '-RunToken', $token)
    Assert-Equal 0 $r.code "código (motivos: $($r.status.reasons -join ' | '))"; Assert-Equal 'Sucesso' $r.status.status 'status'
    Assert-Equal $token $r.status.runToken 'token da coleta no relatório'; Assert-Equal 0 $r.status.exitCode 'código no relatório'
    Assert-Equal 0 $r.status.gpuListErrorCount 'lista de motores lida em todas as amostras'
    Assert-Equal 3 $r.status.expectedSamples 'previstas'; Assert-Equal 3 $r.rows.Count 'linhas'
    foreach ($s in $r.summary | Where-Object { $_.required -eq 'True' }) { Assert-Equal 1.0 (D $s.coverage) "cobertura de $($s.metric)" }
    foreach ($row in $r.rows) {
      Assert-True ($row.tree_pids -split ' ' -contains [string]$app.Pid) 'árvore contém o app'
      Assert-Equal ((D $row.priv_app_mib) + (D $row.priv_webview_mib)) (D $row.priv_total_mib) 'total por amostra'
      Assert-True ((D $row.procs) -ge 2) 'app + conhost filho'
    }
  }
  Invoke-TestCase 'não sobrescreve resultados existentes -> 1, arquivos intactos' {
    $csv = Join-Path $okDir 'curta.csv'; $before = (Get-FileHash $csv).Hash
    $r = Invoke-Measure 'curta' $okDir @('-AppPid', $app.Pid, '-AppCreationTime', $app.CreationTime, '-DurationSec', '4', '-IntervalSec', '2')
    Assert-Equal 1 $r.code 'código'; Assert-Equal $before (Get-FileHash $csv).Hash 'CSV preservado'
  }
  Invoke-TestCase 'cenário sem app -> Sucesso, métricas do app não aplicáveis' {
    $r = Invoke-Measure 'semapp' (Join-Path $work 'pos2') @('-DurationSec', '4', '-IntervalSec', '2')
    Assert-Equal 0 $r.code 'código'; Assert-Equal '' ($r.rows[0].cpu_app) 'cpu_app vazio (não zero)'
    Assert-True ($null -ne (D $r.rows[0].cpu_dwm)) 'cpu_dwm presente'
  }
  Invoke-TestCase 'processo encerra durante a coleta -> Falha (1), dados parciais preservados' {
    $short = Start-FakeApp 'curta-vida' 7
    $r = Invoke-Measure 'encerrado' (Join-Path $work 'neg4') @('-AppPid', $short.Pid, '-AppCreationTime', $short.CreationTime, '-DurationSec', '30', '-IntervalSec', '2')
    Assert-Equal 1 $r.code 'código'; Assert-Equal 'Falha' $r.status.status 'status'
    Assert-True ($r.status.reasons -join ' ' -like '*encerrou*') "motivo: $($r.status.reasons -join ' ')"
    Assert-True ($r.rows.Count -ge 1 -and $r.rows.Count -lt 15) "amostras parciais: $($r.rows.Count)"
    Assert-True ((Test-Path (Join-Path $work 'neg4\encerrado.summary.csv'))) 'resumo gravado'
  }

  Write-Host 'GPU (Correção 03), com contadores reais'
  Invoke-TestCase 'motor de GPU de processo da árvore presente só durante parte da coleta -> amostras indisponíveis, Incompleto (2)' {
    # App artificial cujo filho (já existente no início da coleta) abre uma janela
    # WPF após ~10 s (cria motores de GPU) e termina após ~17 s.
    $g = Start-OwnedProcess -FilePath $ps -NoWindow -Label 'gpu-app' -ArgumentList @(
      '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $fake, '-Title', 'app artificial gpu', '-LifetimeSec', '120',
      '-GpuChildAfterSec', '10', '-GpuChildLifetimeSec', '17')
    $owned.Add($g)
    [void](Find-OwnedWindow -Owner $g -Title 'app artificial gpu' -TimeoutSec 30)
    $dir = Join-Path $work 'gpu'
    $m = Start-OwnedProcess -FilePath $ps -NoWindow -Label 'measure-gpu' -ArgumentList @(
      '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $measure, '-Scenario', 'gpu', '-OutDir', $dir,
      '-AppPid', $g.Pid, '-AppCreationTime', $g.CreationTime, '-DurationSec', '26', '-IntervalSec', '2')
    $owned.Add($m)
    # Observação independente da pré-condição: motores de descendentes do app surgem durante a coleta?
    $cat = [Diagnostics.PerformanceCounterCategory]::new('GPU Engine')
    $seenAtStart = $null; $seen = @{}
    while (-not $m.Process.WaitForExit(500)) {
      $desc = @(Get-ProcessTreePids $g | Where-Object { $_ -ne $g.Pid })
      $now = @($cat.GetInstanceNames() | Where-Object { $_ -match '^pid_(\d+)_' -and $desc -contains [int]$Matches[1] })
      if ($null -eq $seenAtStart) { $seenAtStart = $now.Count }
      foreach ($n in $now) { $seen[$n] = $true }
    }
    if ($seenAtStart -ne 0 -or $seen.Count -eq 0) { throw "INCONCLUSIVO: pré-condição não estabelecida (motores do filho no início: $seenAtStart; vistos durante a coleta: $($seen.Count))" }
    $st = Get-Content -LiteralPath (Join-Path $dir 'gpu.status.json') -Raw -Encoding UTF8 | ConvertFrom-Json
    $rows = @(Import-Csv -LiteralPath (Join-Path $dir 'gpu.csv') -Encoding UTF8)
    Assert-Equal 2 $m.Process.ExitCode "código (motivos: $($st.reasons -join ' | '))"; Assert-Equal 'Incompleto' $st.status 'status'
    $flagged = @($rows | Where-Object { $_.gpu3d_webview -eq '' -and $_.notes -like '*GPU webview*fora da consulta*' })
    Assert-True ($flagged.Count -ge 1) "amostras com motor do filho fora da consulta marcadas como indisponíveis: $($flagged.Count)"
    Assert-True (@($rows | Where-Object { $_.gpu3d_webview -eq '0' }).Count -ge 1) 'antes do filho usar a GPU: zero comprovado (lista verificada)'
    Assert-True (@($rows | Where-Object { $_.gpu3d_webview -ne '' -and $_.notes -like '*fora da consulta*' }).Count -eq 0) 'nenhuma amostra com motor fora da consulta foi aceita'
    # Amostra em que o filho terminou: os motores já sumiram, mas existiram durante parte do intervalo.
    Assert-True (@($rows | Where-Object { $_.gpu3d_webview -eq '' -and $_.notes -like '*GPU webview*na amostra anterior*' }).Count -ge 1) 'amostra do término do filho também indisponível'
    $sum = @(Import-Csv -LiteralPath (Join-Path $dir 'gpu.summary.csv') -Encoding UTF8) | Where-Object metric -eq 'gpu3d_webview'
    Assert-True ((D $sum.coverage) -lt 1) "cobertura de gpu3d_webview < 100% ($($sum.coverage))"
  }
} finally {
  foreach ($o in $owned) { if (-not $o.Process.HasExited) { $o.Process.Kill(); [void]$o.Process.WaitForExit(5000) } }
  Write-Host "Registros em $work"
}
Complete-Tests 'test-measure'
