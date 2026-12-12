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
  Invoke-TestCase 'erro anterior à abertura de measure.log, coletor iniciado como no executor (Start-OwnedProcess -OutputPath) -> preservado no arquivo de saída (2.1.2, revisão dirigida, achado 1)' {
    $dir = Join-Path $work 'neg-saida'; New-Item -ItemType Directory $dir | Out-Null
    $out = Join-Path $dir 'inicial.measure.console.txt'
    # Sem -NoWindow: o coletor compartilha o console, como em run-baseline.ps1.
    $m = Start-OwnedProcess -FilePath $ps -Label 'measure-erro-inicial' -OutputPath $out -ArgumentList @(
      '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $measure, '-Scenario', '..\fora', '-OutDir', $dir, '-DurationSec', '4')
    $owned.Add($m)
    Assert-True $m.Process.WaitForExit(60000) 'coletor terminou'
    Assert-Equal 1 $m.Process.ExitCode 'código'
    Assert-Equal 0 @(Get-ChildItem $dir -Filter '*.measure.log').Count 'pré-condição: measure.log não foi aberto'
    # O console grava na página de código OEM: só ASCII na comparação.
    $text = [IO.File]::ReadAllText($out)
    Assert-True ($text -match 'nome\s+de\s+cen\S+\s+inv\S+lido') "erro inicial preservado: $text"
    Assert-Throws { Start-OwnedProcess -FilePath $ps -Label 'saida-existente' -OutputPath $out -ArgumentList @('-NoProfile', '-Command', 'exit 0') } ([Exception]) 'arquivo de saída' 'arquivo de saída existente não é sobrescrito' | Out-Null
    Assert-True ([IO.File]::ReadAllText($out) -eq $text) 'arquivo de saída intacto'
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

  Write-Host 'Identidade de descendentes que saem da árvore (2.1.2 final, Correção 02; processos artificiais)'
  function Start-Sleeper([string]$Label) {
    $o = Start-OwnedProcess -FilePath $ps -NoWindow -Label $Label -ArgumentList @('-NoProfile', '-Command', 'Start-Sleep -Seconds 120')
    $owned.Add($o); $o
  }
  # Este processo de teste faz o papel do app (raiz); os artificiais, de descendentes.
  function New-Times([hashtable]$Map) { $t = [Collections.Generic.Dictionary[int, long]]::new(); $t[$PID] = 0; foreach ($k in $Map.Keys) { $t[[int]$k] = [long]$Map[$k] }; , $t }
  Invoke-TestCase 'handle aberto ao entrar na árvore: descendente ativo fora da árvore e descendente encerrado no intervalo -> identidade confirmada' {
    $a = Start-Sleeper 'desc-ativo'; $b = Start-Sleeper 'desc-encerrado'
    $reg = @{}
    try {
      Update-TreeHandle $reg (New-Times @{ $a.Pid = $a.CreationTime; $b.Pid = $b.CreationTime }) $PID
      Assert-True ($reg[$a.Pid] -isnot [string] -and $reg[$b.Pid] -isnot [string]) "handles abertos: $($reg[$a.Pid]) / $($reg[$b.Pid])"
      Assert-True (-not $reg.ContainsKey($PID)) 'raiz não recebe handle (o coletor já mantém o do app)'
      $start = [DateTime]::UtcNow.ToFileTimeUtc()
      Start-Sleep -Milliseconds 50
      $b.Process.Kill(); [void]$b.Process.WaitForExit(5000)
      $d = Get-DepartedIdentity -Registry $reg -PreviousTree @($PID, $a.Pid, $b.Pid) -Tree @($PID) -AppPid $PID -IntervalStartFileTime $start
      Assert-Equal $true $d[$a.Pid] "ativo, fora da árvore: $($d[$a.Pid])"
      Assert-Equal $true $d[$b.Pid] "encerrado durante o intervalo: $($d[$b.Pid])"
      # Correspondência temporal: término anterior ao início do intervalo não é aceito.
      $late = [DateTime]::UtcNow.AddSeconds(5).ToFileTimeUtc()
      $d2 = Get-DepartedIdentity -Registry $reg -PreviousTree @($PID, $b.Pid) -Tree @($PID) -AppPid $PID -IntervalStartFileTime $late
      Assert-True ($d2[$b.Pid] -is [string] -and $d2[$b.Pid] -like '*antes do início do intervalo*') "término fora do intervalo: $($d2[$b.Pid])"
      # Quem continua na árvore não é avaliado.
      Assert-Equal 0 (Get-DepartedIdentity -Registry $reg -PreviousTree @($PID, $a.Pid) -Tree @($PID, $a.Pid) -AppPid $PID -IntervalStartFileTime $start).Count 'nenhuma saída'
    } finally { Close-TreeHandle $reg }
  }
  Invoke-TestCase 'PID reutilizado (criação diferente da validada pela árvore, ou registro alterado) -> associação não comprovada' {
    $c = Start-Sleeper 'desc-reuso'; $e = Start-Sleeper 'desc-alterado'
    $reg = @{}
    try {
      # A árvore validou outro processo com o mesmo PID (criação diferente): simula reutilização antes da abertura do handle.
      Update-TreeHandle $reg (New-Times @{ $c.Pid = $c.CreationTime + 1; $e.Pid = $e.CreationTime }) $PID
      Assert-True ($reg[$c.Pid] -is [string] -and $reg[$c.Pid] -like '*reutilizado*') "registro: $($reg[$c.Pid])"
      $reg[$e.Pid].CreationTime = $e.CreationTime + 1
      $d = Get-DepartedIdentity -Registry $reg -PreviousTree @($PID, $c.Pid, $e.Pid) -Tree @($PID) -AppPid $PID -IntervalStartFileTime 0
      Assert-True ($d[$c.Pid] -like '*reutilizado*') "reutilizado: $($d[$c.Pid])"
      Assert-True ($d[$e.Pid] -is [string] -and $d[$e.Pid] -like '*horário de criação*') "alterado: $($d[$e.Pid])"
    } finally { Close-TreeHandle $reg }
  }
  Invoke-TestCase 'evidência de identidade indisponível (sem handle ou criação não lida) -> associação não comprovada' {
    $f = Start-Sleeper 'desc-sem-handle'
    $reg = @{}
    try {
      $d = Get-DepartedIdentity -Registry $reg -PreviousTree @($PID, $f.Pid) -Tree @($PID) -AppPid $PID -IntervalStartFileTime 0
      Assert-True ($d[$f.Pid] -like '*evidência de identidade indisponível*') "sem registro: $($d[$f.Pid])"
      Update-TreeHandle $reg (New-Times @{ $f.Pid = [long]::MaxValue }) $PID
      $d = Get-DepartedIdentity -Registry $reg -PreviousTree @($PID, $f.Pid) -Tree @($PID) -AppPid $PID -IntervalStartFileTime 0
      Assert-True ($d[$f.Pid] -like '*não lido*') "criação não lida: $($d[$f.Pid])"
    } finally { Close-TreeHandle $reg }
  }
  Invoke-TestCase 'handles dos descendentes liberados ao final' {
    $g = Start-Sleeper 'desc-liberado'
    $reg = @{}
    Update-TreeHandle $reg (New-Times @{ $g.Pid = $g.CreationTime }) $PID
    $h = $reg[$g.Pid].Handle
    Close-TreeHandle $reg
    Assert-True $h.IsClosed 'handle fechado'; Assert-Equal 0 $reg.Count 'registro vazio'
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
  Invoke-TestCase 'descendente com motor de GPU na consulta encerra durante a coleta -> leitura contabilizada com identidade confirmada ou GPU indisponível; nunca descartada' {
    # Filho que cria motores de GPU ANTES da coleta (entram na consulta) e termina durante ela.
    $g = Start-OwnedProcess -FilePath $ps -NoWindow -Label 'gpu-saida' -ArgumentList @(
      '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $fake, '-Title', 'app artificial gpu-saida', '-LifetimeSec', '120',
      '-GpuChildAfterSec', '1', '-GpuChildLifetimeSec', '20')
    $owned.Add($g)
    [void](Find-OwnedWindow -Owner $g -Title 'app artificial gpu-saida' -TimeoutSec 30)
    $cat = [Diagnostics.PerformanceCounterCategory]::new('GPU Engine')
    $child = $null; $deadline = [DateTime]::UtcNow.AddSeconds(12)
    while ($null -eq $child -and [DateTime]::UtcNow -lt $deadline) {
      $desc = @(Get-ProcessTreePids $g | Where-Object { $_ -ne $g.Pid })
      $hit = @($cat.GetInstanceNames() | Where-Object { $_ -match '^pid_(\d+)_' -and $desc -contains [int]$Matches[1] } | ForEach-Object { [void]($_ -match '^pid_(\d+)_'); [int]$Matches[1] } | Select-Object -Unique)
      if ($hit.Count -eq 1) { $child = $hit[0] } else { Start-Sleep -Milliseconds 300 }
    }
    if ($null -eq $child) { throw 'INCONCLUSIVO: o filho não criou motores de GPU antes da coleta' }
    $dir = Join-Path $work 'gpu-saida'
    $m = Start-OwnedProcess -FilePath $ps -NoWindow -Label 'measure-gpu-saida' -ArgumentList @(
      '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $measure, '-Scenario', 'gpusaida', '-OutDir', $dir,
      '-AppPid', $g.Pid, '-AppCreationTime', $g.CreationTime, '-DurationSec', '24', '-IntervalSec', '2')
    $owned.Add($m)
    if (-not $m.Process.WaitForExit(90000)) { throw 'coletor não terminou em 90 s' }
    $rows = @(Import-Csv -LiteralPath (Join-Path $dir 'gpusaida.csv') -Encoding UTF8)
    $st = Get-Content -LiteralPath (Join-Path $dir 'gpusaida.status.json') -Raw -Encoding UTF8 | ConvertFrom-Json
    $withChild = @(for ($i = 0; $i -lt $rows.Count; $i++) { if ($rows[$i].tree_pids -split ' ' -contains [string]$child) { $i } })
    $exited = [PocNative]::TryGetCreationTimeByPid($child) -lt 0
    if (-not $withChild.Count -or -not $exited -or $withChild[-1] -ge $rows.Count - 1) {
      throw "INCONCLUSIVO: saída do filho $child durante a coleta não observada (amostras com o filho: $($withChild -join ','); encerrado: $exited; amostras: $($rows.Count))"
    }
    $after = $rows[$withChild[-1] + 1]
    Write-Host ("    amostra seguinte à saída do filho {0}: gpu3d_webview='{1}'; notas: {2}" -f $child, $after.gpu3d_webview, $after.notes)
    Assert-True ($st.exitCode -in 0, 2) "código do coletor $($st.exitCode) (motivos: $($st.reasons -join ' | '))"
    Assert-True ($after.gpu3d_webview -eq '' -or $after.notes -like "*pid_${child}_*identidade confirmada*") 'leitura do filho que saiu: contabilizada com identidade confirmada ou métrica indisponível'
  }
} finally {
  foreach ($o in $owned) { if (-not $o.Process.HasExited) { $o.Process.Kill(); [void]$o.Process.WaitForExit(5000) } }
  Write-Host "Registros em $work"
}
Complete-Tests 'test-measure'
