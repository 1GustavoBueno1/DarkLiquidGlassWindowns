<#
.SYNOPSIS
  PoC 2.1.2 — testes de segurança da identificação de processos e janelas
  (PocNative.psm1), usando exclusivamente janelas artificiais iniciadas aqui.

.DESCRIPTION
  "Iscas" são janelas de outros processos de teste, com títulos parecidos ou
  idênticos ao procurado. Elas registram em arquivo todo WM_CLOSE recebido e
  recusam o fechamento; ao final, os registros precisam estar vazios.
  Nenhuma aplicação real do usuário é tocada.
#>
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 3.0
Import-Module (Join-Path $PSScriptRoot 'TestHelpers.psm1') -Force
Import-Module (Join-Path $PSScriptRoot '..\PocNative.psm1') -Force

$work = Join-Path ([IO.Path]::GetTempPath()) ("poc212-identity-" + [guid]::NewGuid().ToString('N').Substring(0, 8))
New-Item -ItemType Directory $work | Out-Null
Set-PocLog (Join-Path $work 'test.log')
$fake = Join-Path $PSScriptRoot 'fake-window.ps1'
$ps = Join-Path $PSHOME 'powershell.exe'
$Lab = 'Glass Lab ' + [char]0x2014 + ' PoC 2.1.2 (experimental)'
$owned = New-Object System.Collections.Generic.List[object]

function Start-Fake([string]$Label, [string]$Title, [string[]]$Extra = @()) {
  $log = Join-Path $work "$Label.log"
  $a = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $fake, '-Title', $Title, '-LogPath', $log, '-LifetimeSec', '300') + $Extra
  $o = Start-OwnedProcess -FilePath $ps -ArgumentList $a -Label $Label -NoWindow
  $o | Add-Member NoteProperty Log $log
  $o | Add-Member NoteProperty Title $Title
  $owned.Add($o); $o
}
function Get-CloseLog($o) { if (Test-Path -LiteralPath $o.Log) { @(Get-Content -LiteralPath $o.Log) } else { @() } }
function Copy-Record($o, [hashtable]$Override) {
  $c = [pscustomobject]@{ Label = $o.Label; Process = $o.Process; Pid = $o.Pid; CreationTime = $o.CreationTime; ImagePath = $o.ImagePath; ExpectedPath = $o.ExpectedPath }
  foreach ($k in $Override.Keys) { $c.$k = $Override[$k] }
  $c
}

try {
  Write-Host 'Preparando janelas artificiais...'
  $expected = Start-Fake 'esperada' $Lab @('-X', '1100', '-Y', '20', '-Width', '220', '-Height', '60')
  # Iscas em outros processos: recusam WM_CLOSE e registram qualquer tentativa.
  $decoys = @(
    Start-Fake 'isca-identica'    $Lab                                   @('-CancelClose', '-X', '1120', '-Y', '44', '-Width', '220', '-Height', '60')
    Start-Fake 'isca-minusculas'  $Lab.ToLowerInvariant()                @('-CancelClose', '-X', '1140', '-Y', '68', '-Width', '220', '-Height', '60')
    Start-Fake 'isca-maiusculas'  $Lab.ToUpperInvariant()                @('-CancelClose', '-X', '1160', '-Y', '92', '-Width', '220', '-Height', '60')
    Start-Fake 'isca-sufixo-num'  "$Lab 2"                               @('-CancelClose', '-X', '1180', '-Y', '116', '-Width', '220', '-Height', '60')
    Start-Fake 'isca-sufixo-par'  "$Lab (1)"                             @('-CancelClose', '-X', '1200', '-Y', '140', '-Width', '220', '-Height', '60')
    Start-Fake 'isca-prefixo'     'Glass Lab'                            @('-CancelClose', '-X', '1220', '-Y', '164', '-Width', '220', '-Height', '60')
  )
  $similarOnly = Start-Fake 'so-similar' "$Lab 2" @('-CancelClose', '-X', '1240', '-Y', '188', '-Width', '220', '-Height', '60')
  $renamed = $null
  $twoWindows = Start-Fake 'duas-janelas' $Lab @('-CancelClose', '-Count', '2', '-X', '1260', '-Y', '212', '-Width', '220', '-Height', '60')
  $crash = Start-Fake 'encerramento-inesperado' $Lab @('-X', '1300', '-Y', '260', '-Width', '220', '-Height', '60')
  $graceful = Start-Fake 'encerramento-normal' 'Dark Liquid Glass Windows' @('-X', '1320', '-Y', '284', '-Width', '220', '-Height', '60')
  $stubborn = Start-Fake 'recusa-wm-close' 'Dark Liquid Glass Windows' @('-CancelClose', '-X', '1340', '-Y', '308', '-Width', '220', '-Height', '60')
  $pidReuse = Start-Fake 'pid-reutilizado' 'Dark Liquid Glass Windows' @('-CancelClose', '-X', '1360', '-Y', '332', '-Width', '220', '-Height', '60')
  foreach ($d in $decoys + @($similarOnly, $crash, $graceful, $stubborn, $pidReuse)) { [void](Find-OwnedWindow -Owner $d -Title $d.Title -TimeoutSec 30) }

  Write-Host 'Identificação'
  $savedWindow = $null
  Invoke-TestCase 'janela correta do processo esperado: encontrada, validada e fechada' {
    $w = Find-OwnedWindow -Owner $expected -Title $Lab -TimeoutSec 30
    Assert-Equal $expected.Pid ([PocNative]::Describe($w.Hwnd)).Pid 'PID proprietário'
    Assert-Equal $null (Test-WindowIdentity $w) 'identidade'
    $script:savedWindow = $w
    Assert-True (Close-OwnedWindow -Window $w -TimeoutSec 10) 'janela fechou'
    Assert-True (@(Get-CloseLog $expected) -join '' -like '*WM_CLOSE*') 'WM_CLOSE registrado pela janela esperada'
    Assert-True ($expected.Process.WaitForExit(10000)) 'processo esperado encerrou'
  }
  Invoke-TestCase 'outro processo com título idêntico não é aceito' {
    Assert-Throws { Find-OwnedWindow -Owner $similarOnly -Title $Lab -TimeoutSec 2 } ([PocIdentityException]) 'não encontrada' 'busca'
  }
  Invoke-TestCase 'maiúsculas/minúsculas e sufixos não correspondem' {
    foreach ($t in @($Lab.ToLowerInvariant(), $Lab.ToUpperInvariant(), "$Lab 2", "$Lab (1)", 'Glass Lab')) {
      Assert-Equal 0 @([PocNative]::FindTopLevel($twoWindows.Pid, $t)).Count "título '$t' no processo errado"
    }
    $lower = $decoys | Where-Object Label -eq 'isca-minusculas'
    Assert-Equal 0 @([PocNative]::FindTopLevel($lower.Pid, $Lab)).Count 'isca em minúsculas não corresponde ao título exato'
    $suffix = $decoys | Where-Object Label -eq 'isca-sufixo-num'
    Assert-Equal 0 @([PocNative]::FindTopLevel($suffix.Pid, $Lab)).Count 'isca com sufixo não corresponde (o método antigo usava prefixo)'
  }
  Invoke-TestCase 'duas janelas com o título no mesmo processo = ambiguidade' {
    Assert-Throws { Find-OwnedWindow -Owner $twoWindows -Title $Lab -TimeoutSec 10 } ([PocIdentityException]) 'ambígua' 'busca'
  }
  Invoke-TestCase 'PID inválido ou inexistente' {
    Assert-Throws { [PocNative]::OpenForQuery(0) } ([Exception]) '' 'PID 0'
    Assert-Throws { [PocNative]::OpenForQuery(4194303) } ([Exception]) '' 'PID inexistente'
    $ghost = Copy-Record $graceful @{ Process = $null; Pid = 4194303 }
    Assert-True ((Test-OwnedProcess $ghost) -like '*ausente*') 'registro sem processo'
    Assert-Throws { Find-OwnedWindow -Owner $ghost -Title 'x' -TimeoutSec 1 } ([PocIdentityException]) '' 'busca com PID inexistente'
  }
  Invoke-TestCase 'HWND inválido' {
    foreach ($h in @(0, 0x12345)) {
      $w = [pscustomobject]@{ Label = 'invalido'; Owner = $graceful; Hwnd = [long]$h; Title = 'Dark Liquid Glass Windows'; ClassName = 'x' }
      Assert-True ($null -ne (Test-WindowIdentity $w)) ('HWND 0x{0:X} recusado' -f $h)
      Assert-Throws { Close-OwnedWindow -Window $w } ([PocIdentityException]) '' ('WM_CLOSE para 0x{0:X}' -f $h)
    }
  }
  Invoke-TestCase 'janela já destruída: registro antigo é recusado' {
    Assert-True ($null -ne $script:savedWindow) 'registro do primeiro teste'
    Assert-True ($null -ne (Test-WindowIdentity $script:savedWindow)) 'identidade recusada'
    Assert-Throws { Close-OwnedWindow -Window $script:savedWindow } ([PocIdentityException]) '' 'WM_CLOSE'
  }
  Invoke-TestCase 'HWND de outro processo (reutilização de HWND) é recusado' {
    $decoy = $decoys | Where-Object Label -eq 'isca-identica'
    $real = Find-OwnedWindow -Owner $decoy -Title $Lab -TimeoutSec 5
    $forged = [pscustomobject]@{ Label = 'forjada'; Owner = $similarOnly; Hwnd = $real.Hwnd; Title = $Lab; ClassName = $real.ClassName }
    Assert-True ((Test-WindowIdentity $forged) -like '*pertence ao PID*') 'PID proprietário divergente'
    Assert-Throws { Close-OwnedWindow -Window $forged } ([PocIdentityException]) '' 'WM_CLOSE'
  }
  Invoke-TestCase 'PID reutilizado (horário de criação diferente) é recusado sem enviar nada' {
    $w = Find-OwnedWindow -Owner $pidReuse -Title 'Dark Liquid Glass Windows' -TimeoutSec 10
    $other = Copy-Record $pidReuse @{ CreationTime = $pidReuse.CreationTime + 1 }
    $w2 = [pscustomobject]@{ Label = 'reuso'; Owner = $other; Hwnd = $w.Hwnd; Title = $w.Title; ClassName = $w.ClassName }
    Assert-True ((Test-OwnedProcess $other) -like '*horário de criação*') 'horário divergente'
    Assert-Throws { Close-OwnedWindow -Window $w2 } ([PocIdentityException]) '' 'WM_CLOSE'
    Assert-Throws { Stop-OwnedProcess -Owner $other -MainTitle 'Dark Liquid Glass Windows' } ([PocIdentityException]) '' 'encerramento'
    Assert-True (-not $pidReuse.Process.HasExited) 'processo não foi encerrado'
    Assert-Equal 0 @(Get-CloseLog $pidReuse).Count 'nenhum WM_CLOSE recebido'
  }
  Invoke-TestCase 'título alterado após a descoberta: identidade não confirmada' {
    # Criada aqui: o título muda 6 s depois de a janela abrir.
    $script:renamed = Start-Fake 'renomeada' $Lab @('-CancelClose', '-RenameAfterSec', '6', '-X', '1280', '-Y', '236', '-Width', '220', '-Height', '60')
    $w = Find-OwnedWindow -Owner $renamed -Title $Lab -TimeoutSec 5
    Assert-Equal $null (Test-WindowIdentity $w) 'identidade antes da mudança'
    Start-Sleep -Seconds 7
    Assert-True ((Test-WindowIdentity $w) -like '*título*') 'mudança de título detectada'
    Assert-Throws { Close-OwnedWindow -Window $w } ([PocIdentityException]) '' 'WM_CLOSE'
    Assert-Equal 0 @(Get-CloseLog $renamed).Count 'nenhum WM_CLOSE recebido'
  }
  Invoke-TestCase 'encerramento inesperado do processo esperado' {
    $w = Find-OwnedWindow -Owner $crash -Title $Lab -TimeoutSec 10
    $crash.Process.Kill(); [void]$crash.Process.WaitForExit(5000)   # simula falha (processo de teste próprio)
    Assert-True ((Test-WindowIdentity $w) -like '*encerrado*') 'identidade recusada'
    Assert-Throws { Close-OwnedWindow -Window $w } ([PocIdentityException]) '' 'WM_CLOSE'
    $r = Stop-OwnedProcess -Owner $crash -MainTitle $Lab
    Assert-Equal 'já encerrado' $r.method 'método'
  }

  Write-Host 'Encerramento'
  Invoke-TestCase 'encerramento normal por WM_CLOSE validado' {
    $r = Stop-OwnedProcess -Owner $graceful -MainTitle 'Dark Liquid Glass Windows'
    Assert-Equal 'WM_CLOSE' $r.method 'método'
    Assert-True (@(Get-CloseLog $graceful) -join '' -like '*WM_CLOSE*') 'janela recebeu WM_CLOSE'
  }
  Invoke-TestCase 'processo que recusa WM_CLOSE: 3 tentativas e Kill no handle próprio' {
    $r = Stop-OwnedProcess -Owner $stubborn -MainTitle 'Dark Liquid Glass Windows'
    Assert-Equal 'Kill (handle próprio)' $r.method 'método'
    Assert-Equal 3 @(Get-CloseLog $stubborn).Count 'WM_CLOSE recebidos'
    Assert-True $stubborn.Process.HasExited 'encerrado'
  }

  Write-Host 'Ordem Z'
  # Geometria do cenário E deslocada para a metade direita da tela: o teste não
  # move nem cobre janelas do usuário que estejam à esquerda.
  $zMain = Start-Fake 'z-principal' 'Z principal' @('-X', '1260', '-Y', '640', '-Width', '600', '-Height', '380')
  $zBack = Start-Fake 'z-fundo' 'Z fundo' @('-X', '1000', '-Y', '560', '-Width', '760', '-Height', '360')
  $zTop = Start-Fake 'z-topo' 'Z topo' @('-X', '1056', '-Y', '616', '-Width', '640', '-Height', '240')
  $stack = @(
    (Find-OwnedWindow -Owner $zMain -Title 'Z principal' -TimeoutSec 30)
    (Find-OwnedWindow -Owner $zBack -Title 'Z fundo' -TimeoutSec 30)
    (Find-OwnedWindow -Owner $zTop -Title 'Z topo' -TimeoutSec 30)
  )
  Invoke-TestCase 'ordem Z solicitada e confirmada' {
    # Começa invertida (topo < fundo < principal), com posicionamento relativo:
    # HWND_TOP pode ser recusado conforme a janela em primeiro plano.
    [void][PocNative]::PlaceBelow($stack[1].Hwnd, $stack[0].Hwnd)
    [void][PocNative]::PlaceBelow($stack[2].Hwnd, $stack[1].Hwnd)
    Start-Sleep -Milliseconds 300
    Assert-True (-not (Test-ZOrder $stack).Ok) 'ordem inicial invertida detectada'
    try { $a = @(Set-VerifiedZOrder -Stack $stack) }
    catch [PocZOrderException] {
      # Janela de um aplicativo do usuário (fora dos processos de teste) cobrindo a
      # área, com a ativação recusada: o ambiente impede a verificação positiva.
      $testPids = @($owned | ForEach-Object { $_.Pid })
      $reasons = @($_.Exception.Data['attempts'] | ForEach-Object { $_.reasons }) -join ' '
      $foreign = @([regex]::Matches($reasons, 'cobre o fundo: PID (\d+)') | ForEach-Object { [int]$_.Groups[1].Value } | Where-Object { $testPids -notcontains $_ } | Sort-Object -Unique)
      if ($foreign.Count -and $reasons -like '*ativação*recusada*') { throw "INCONCLUSIVO: janela de outro aplicativo (PID $($foreign -join ', ')) cobre a área de teste e a ativação foi recusada" }
      throw
    }
    Assert-True $a[-1].ok 'confirmada'; Assert-True ($a.Count -le 3) 'no máximo 3 tentativas'
    Assert-True (Test-ZOrder $stack).Ok 'verificação independente'
  }
  Invoke-TestCase 'janela estranha sobre o fundo: 3 tentativas e cancelamento' {
    $occ = Start-Fake 'z-obstrucao' 'Z obstrucao' @('-TopMost', '-X', '1460', '-Y', '700', '-Width', '300', '-Height', '150')
    $occWin = Find-OwnedWindow -Owner $occ -Title 'Z obstrucao' -TimeoutSec 30
    # Pré-condição: a obstrução precisa ser de fato "topmost" (WS_EX_TOPMOST).
    $deadline = [DateTime]::UtcNow.AddSeconds(5)
    while (-not ([PocNative]::Describe($occWin.Hwnd)).TopMost -and [DateTime]::UtcNow -lt $deadline) { Start-Sleep -Milliseconds 100 }
    if (-not ([PocNative]::Describe($occWin.Hwnd)).TopMost) {
      [void](Stop-OwnedProcess -Owner $occ -MainTitle 'Z obstrucao')
      throw 'INCONCLUSIVO: o Windows não aplicou WS_EX_TOPMOST à janela de obstrução (processo de teste sem primeiro plano)'
    }
    $sw = [Diagnostics.Stopwatch]::StartNew()
    $ex = Assert-Throws { Set-VerifiedZOrder -Stack $stack -DelayMs 500 } ([PocZOrderException]) '3 tentativas' 'cancelamento'
    $att = @($ex.Data['attempts'])
    Assert-Equal 3 $att.Count 'tentativas registradas'
    Assert-True ($att[0].reasons -join ' ' -like '*cobre o fundo*') "motivo: $($att[0].reasons -join ' ')"
    Assert-True ($sw.Elapsed.TotalSeconds -lt 10) "tempo limitado ($([int]$sw.Elapsed.TotalSeconds)s)"
    [void](Stop-OwnedProcess -Owner $occ -MainTitle 'Z obstrucao')
  }
  Invoke-TestCase 'ordem impossível de confirmar: exatamente 3 tentativas, intervalo limitado e cancelamento' {
    # A janela de topo não se sobrepõe ao fundo: a verificação falha sempre,
    # independentemente das janelas do usuário.
    $far = Start-Fake 'z-distante' 'Z distante' @('-X', '700', '-Y', '420', '-Width', '200', '-Height', '100')
    $farStack = @($stack[0], $stack[1], (Find-OwnedWindow -Owner $far -Title 'Z distante' -TimeoutSec 30))
    $sw = [Diagnostics.Stopwatch]::StartNew()
    $ex = Assert-Throws { Set-VerifiedZOrder -Stack $farStack -DelayMs 500 } ([PocZOrderException]) '3 tentativas' 'cancelamento'
    $att = @($ex.Data['attempts'])
    Assert-Equal 3 $att.Count 'tentativas registradas'
    Assert-True (@($att | Where-Object { -not $_.ok }).Count -eq 3) 'todas registradas como não confirmadas'
    Assert-True ($att[2].reasons -join ' ' -like '*não se sobrepõe*') "motivo: $($att[2].reasons -join ' ')"
    Assert-True ($sw.Elapsed.TotalSeconds -lt 6) "tempo limitado ($([math]::Round($sw.Elapsed.TotalSeconds, 1))s)"
    [void](Stop-OwnedProcess -Owner $far -MainTitle 'Z distante')
  }
  Invoke-TestCase 'falha de identidade na ordem Z: sem novas tentativas' {
    Assert-True (Close-OwnedWindow -Window $stack[2] -TimeoutSec 10) 'janela de topo fechada'
    $sw = [Diagnostics.Stopwatch]::StartNew()
    Assert-Throws { Set-VerifiedZOrder -Stack $stack -DelayMs 2000 } ([PocIdentityException]) '' 'identidade'
    Assert-True ($sw.Elapsed.TotalSeconds -lt 1.5) "sem espera entre tentativas ($($sw.Elapsed.TotalSeconds)s)"
  }

  Invoke-TestCase 'nenhuma isca recebeu WM_CLOSE em todo o teste' {
    foreach ($d in $decoys + @($similarOnly, $twoWindows, $renamed, $pidReuse)) {
      Assert-Equal 0 @(Get-CloseLog $d).Count "WM_CLOSE em '$($d.Label)'"
      Assert-True (-not $d.Process.HasExited) "'$($d.Label)' continua em execução"
    }
  }
} finally {
  # Limpeza: apenas os processos de teste iniciados acima, pelo handle próprio.
  foreach ($o in $owned) {
    if ($o.Process -and -not $o.Process.HasExited) {
      try { $o.Process.Kill(); [void]$o.Process.WaitForExit(5000) } catch { Write-Warning "limpeza de $($o.Label): $_" }
    }
  }
  $left = @($owned | Where-Object { $_.Process -and -not $_.Process.HasExited })
  Write-Host "Processos de teste ainda ativos após a limpeza: $($left.Count)"
  Write-Host "Registros em $work"
}
Complete-Tests 'test-identity'
