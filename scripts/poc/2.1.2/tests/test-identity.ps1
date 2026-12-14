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

# Operações de teste sobre janelas ARTIFICIAIS criadas aqui: título (WM_SETTEXT) e estado de exibição.
Add-Type -Namespace PocTest -Name Win -MemberDefinition @'
[DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern IntPtr SendMessageTimeoutW(IntPtr h, uint msg, IntPtr w, string l, uint flags, uint timeout, out IntPtr result);
[DllImport("user32.dll")] public static extern bool ShowWindowAsync(IntPtr h, int cmd);
'@
Add-Type -AssemblyName System.Drawing
function Set-TestTitle([long]$Hwnd, [string]$Title) {
  $r = [IntPtr]::Zero
  [void][PocTest.Win]::SendMessageTimeoutW([IntPtr]::new($Hwnd), 0x000C, [IntPtr]::Zero, $Title, 2, 2000, [ref]$r)   # WM_SETTEXT, SMTO_ABORTIFHUNG
}
function Show-TestWindow([long]$Hwnd, [int]$Cmd) { [void][PocTest.Win]::ShowWindowAsync([IntPtr]::new($Hwnd), $Cmd); Start-Sleep -Milliseconds 400 }
# Ordem relativa (de baixo para cima) sem ativar: não depende do direito de primeiro plano.
function Set-TestOrder([object[]]$BottomToTop) {
  for ($i = $BottomToTop.Count - 2; $i -ge 0; $i--) { [void][PocNative]::PlaceBelow($BottomToTop[$i].Hwnd, $BottomToTop[$i + 1].Hwnd) }
  Start-Sleep -Milliseconds 300
}
function Test-IsAbove([long]$Upper, [long]$Lower) { @([PocNative]::WindowsAbove($Lower, 10000)) -contains $Upper }
function Get-ScreenPixel([int]$X, [int]$Y) {
  $bmp = New-Object System.Drawing.Bitmap 1, 1
  try { $g = [System.Drawing.Graphics]::FromImage($bmp); $g.CopyFromScreen($X, $Y, 0, 0, $bmp.Size); $g.Dispose(); $bmp.GetPixel(0, 0) } finally { $bmp.Dispose() }
}
# Processo auxiliar artificial que muda o título de uma janela de teste após um atraso.
$setTitleScript = Join-Path $work 'set-title.ps1'
[IO.File]::WriteAllText($setTitleScript, @'
param([long]$Hwnd, [string]$Title, [int]$DelayMs)
Add-Type -Namespace PocTestHelper -Name Win -MemberDefinition '[DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern IntPtr SendMessageTimeoutW(IntPtr h, uint msg, IntPtr w, string l, uint flags, uint timeout, out IntPtr result);'
Start-Sleep -Milliseconds $DelayMs
$r = [IntPtr]::Zero
[void][PocTestHelper.Win]::SendMessageTimeoutW([IntPtr]::new($Hwnd), 0x000C, [IntPtr]::Zero, $Title, 2, 2000, [ref]$r)
'@, [Text.UTF8Encoding]::new($true))
function Start-DelayedTitle([long]$Hwnd, [string]$Title, [int]$DelayMs) {
  $h = Start-OwnedProcess -FilePath $ps -NoWindow -Label 'titulo-atrasado' -ArgumentList @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $setTitleScript, '-Hwnd', $Hwnd, '-Title', $Title, '-DelayMs', $DelayMs)
  $owned.Add($h); $h
}
function New-FakeCollector([string]$Label, [int]$Ms) {
  $c = Start-OwnedProcess -FilePath $ps -NoWindow -Label $Label -ArgumentList @('-NoProfile', '-Command', "Start-Sleep -Milliseconds $Ms; exit 0")
  $owned.Add($c); $c
}

function Start-Fake([string]$Label, [string]$Title, [string[]]$Extra = @(), [int]$Lifetime = 300) {
  $log = Join-Path $work "$Label.log"
  $a = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $fake, '-Title', $Title, '-LogPath', $log, '-LifetimeSec', $Lifetime) + $Extra
  $o = Start-OwnedProcess -FilePath $ps -ArgumentList $a -Label $Label -NoWindow
  $o | Add-Member NoteProperty Log $log
  $o | Add-Member NoteProperty Title $Title
  $owned.Add($o); $o
}
function Get-CloseLog($o) { if (Test-Path -LiteralPath $o.Log) { @(Get-Content -LiteralPath $o.Log) } else { @() } }
# Classificação de uma PocZOrderException no teste de ordem Z: INCONCLUSIVO quando
# uma janela de outro aplicativo (fora dos processos de teste) cobre a área e a
# ativação foi recusada; caso contrário, a própria falha de ordem Z é propagada.
# PIDs de teste: somente dos itens que possuem a propriedade Pid (o registro
# 'sem-evidencia' não a possui; com StrictMode, ler $_.Pid nele lança
# PropertyNotFoundException e encobre o resultado).
function Resolve-ZOrderFailure([PocZOrderException]$Exception, $Owned) {
  $testPids = @($Owned | Where-Object { $_.PSObject.Properties['Pid'] } | ForEach-Object { $_.Pid })
  $att = @($Exception.Data['attempts'])
  $foreign = @($att | ForEach-Object { $_.obstructions } | Where-Object { $_ -and $testPids -notcontains $_.Pid } | ForEach-Object { $_.Pid } | Sort-Object -Unique)
  if ($foreign.Count -and (($att | ForEach-Object { $_.reasons }) -join ' ') -like '*ativação*recusada*') { throw "INCONCLUSIVO: janela de outro aplicativo (PID $($foreign -join ', ')) cobre a área de teste e a ativação foi recusada" }
  throw $Exception
}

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
  $disc = Start-Fake 'descoberta' 'Descoberta A' @('-CancelClose', '-SecondTitle', 'Descoberta B', '-X', '1380', '-Y', '356', '-Width', '220', '-Height', '60')
  foreach ($d in $decoys + @($similarOnly, $crash, $graceful, $stubborn, $pidReuse, $disc)) { [void](Find-OwnedWindow -Owner $d -Title $d.Title -TimeoutSec 30) }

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

  Write-Host 'Vínculo entre o PID registrado e o handle (Correção 01)'
  Invoke-TestCase 'PID correto: identidade confirmada' {
    Assert-Equal 'Running' (Get-OwnedProcessState $pidReuse).State 'estado'
    Assert-Equal $null (Test-OwnedProcess $pidReuse) 'motivo'
  }
  Invoke-TestCase 'PID adulterado para zero: recusado, nada enviado' {
    $zero = Copy-Record $pidReuse @{ Pid = 0 }
    $s = Get-OwnedProcessState $zero
    Assert-Equal 'Unconfirmed' $s.State 'estado'; Assert-True ($s.Reason -like '*PID registrado inválido*') "motivo: $($s.Reason)"
    Assert-Throws { Find-OwnedWindow -Owner $zero -Title 'Dark Liquid Glass Windows' -TimeoutSec 1 } ([PocIdentityException]) '' 'busca'
    Assert-Throws { Stop-OwnedProcess -Owner $zero -MainTitle 'Dark Liquid Glass Windows' } ([PocIdentityException]) '' 'encerramento'
    Assert-True (-not $pidReuse.Process.HasExited) 'processo intacto'; Assert-Equal 0 @(Get-CloseLog $pidReuse).Count 'nenhum WM_CLOSE'
  }
  Invoke-TestCase 'PID de outro processo artificial com o handle original: recusado, janela do outro não é aceita' {
    $decoy = $decoys | Where-Object Label -eq 'isca-identica'
    $forged = Copy-Record $pidReuse @{ Pid = $decoy.Pid }
    Assert-True ((Test-OwnedProcess $forged) -like "*não corresponde ao PID $($pidReuse.Pid) do handle*") "motivo: $(Test-OwnedProcess $forged)"
    # Antes da correção, esta busca aceitava a janela da isca como pertencente ao registro.
    Assert-Throws { Find-OwnedWindow -Owner $forged -Title $Lab -TimeoutSec 1 } ([PocIdentityException]) 'não corresponde' 'busca da janela do outro processo'
    Assert-Throws { Stop-OwnedProcess -Owner $forged -MainTitle $Lab } ([PocIdentityException]) '' 'encerramento'
    Assert-Equal 0 @(Get-CloseLog $decoy).Count 'isca não recebeu WM_CLOSE'; Assert-True (-not $decoy.Process.HasExited) 'isca intacta'
  }
  Invoke-TestCase 'handle válido associado a PID incorreto: recusado' {
    $decoy = $decoys | Where-Object Label -eq 'isca-identica'
    # Handle, horário de criação e imagem da isca; PID de outro processo de teste.
    $mixed = Copy-Record $decoy @{ Pid = $pidReuse.Pid }
    Assert-Equal 'Unconfirmed' (Get-OwnedProcessState $mixed).State 'estado'
    $w = Find-OwnedWindow -Owner $pidReuse -Title 'Dark Liquid Glass Windows' -TimeoutSec 5
    $win = [pscustomobject]@{ Label = 'mista'; Owner = $mixed; Hwnd = $w.Hwnd; Title = $w.Title; ClassName = $w.ClassName }
    Assert-Throws { Close-OwnedWindow -Window $win } ([PocIdentityException]) '' 'WM_CLOSE'
    Assert-Equal 0 @(Get-CloseLog $pidReuse).Count 'nenhum WM_CLOSE'
  }

  Write-Host 'Mudanças durante a descoberta (Correção 01)'
  Invoke-TestCase 'mudança transitória durante a descoberta: candidata descartada e busca continua até dados coerentes' {
    $script:hookCalls = 0
    $hook = {
      param($h)
      $script:hookCalls++
      if ($script:hookCalls -eq 1) {
        Set-TestTitle $h 'Descoberta A (transitória)'
        $script:restorer = Start-DelayedTitle $h 'Descoberta A' 800   # restaura depois de alguns ciclos de busca
      }
    }
    $w = Find-OwnedWindow -Owner $disc -Title 'Descoberta A' -TimeoutSec 15 -TestHookBeforeConfirm $hook
    Assert-True ($script:hookCalls -ge 2) "a primeira candidata foi descartada e a busca continuou (chamadas: $($script:hookCalls))"
    Assert-Equal 'Descoberta A' $w.Title 'registro com o título solicitado'
    Assert-Equal $null (Test-WindowIdentity $w) 'registro coerente com a janela'
    Assert-True ((Get-Content -LiteralPath (Join-Path $work 'test.log') -Raw -Encoding UTF8) -like '*candidata descartada*título diferente*') 'descarte registrado no log'
    [void]$script:restorer.Process.WaitForExit(10000)
  }
  Invoke-TestCase 'título alterado durante a descoberta: candidata descartada, nada registrado' {
    $hook = { param($h) Set-TestTitle $h 'Descoberta A (alterada)' }
    Assert-Throws { Find-OwnedWindow -Owner $disc -Title 'Descoberta A' -TimeoutSec 1 -TestHookBeforeConfirm $hook } ([PocIdentityException]) 'título diferente' 'busca'
    Assert-Equal 'Descoberta A (alterada)' ([PocNative]::Describe(@([PocNative]::FindTopLevel($disc.Pid, 'Descoberta A (alterada)'))[0])).Title 'pré-condição: título de fato alterado'
    Assert-Equal 0 @(Get-CloseLog $disc).Count 'nenhum WM_CLOSE'
  }
  Invoke-TestCase 'janela destruída durante a descoberta (processo vivo): candidata descartada' {
    # Registro obtido antes, para conferir depois que ele também é recusado.
    $script:discB = Find-OwnedWindow -Owner $disc -Title 'Descoberta B' -TimeoutSec 5
    $hook = {
      param($h)
      [void][PocNative]::PostClose($h)   # janela artificial deste teste
      $d = [DateTime]::UtcNow.AddSeconds(5)
      while ([PocNative]::WindowExists($h) -and [DateTime]::UtcNow -lt $d) { Start-Sleep -Milliseconds 50 }
    }
    Assert-Throws { Find-OwnedWindow -Owner $disc -Title 'Descoberta B' -TimeoutSec 1 -TestHookBeforeConfirm $hook } ([PocIdentityException]) 'destruída durante a descoberta' 'busca'
    Assert-True (-not [PocNative]::WindowExists($script:discB.Hwnd)) 'pré-condição: janela destruída'
    Assert-True (-not $disc.Process.HasExited) 'processo continua em execução'
    Assert-True ((Test-WindowIdentity $script:discB) -like '*não existe mais*') 'registro antigo recusado'
    Assert-Throws { Close-OwnedWindow -Window $script:discB } ([PocIdentityException]) '' 'WM_CLOSE no registro antigo'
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
  Invoke-TestCase 'janela já destruída com o processo encerrado: registro antigo é recusado' {
    Assert-True ($null -ne $script:savedWindow) 'registro do primeiro teste'
    Assert-True ($null -ne (Test-WindowIdentity $script:savedWindow)) 'identidade recusada'
    # O processo terminou junto com a janela: término (não identidade); nada é enviado.
    Assert-Throws { Close-OwnedWindow -Window $script:savedWindow } ([PocProcessExitedException]) 'encerrado' 'WM_CLOSE'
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
    Assert-Equal 'Exited' (Get-OwnedProcessState $crash).State 'término distinguido de identidade não confirmada'
    Assert-Throws { Close-OwnedWindow -Window $w } ([PocProcessExitedException]) 'encerrado' 'WM_CLOSE'
    # O mesmo processo encerrado com o registro adulterado continua sendo identidade não confirmada.
    Assert-Equal 'Unconfirmed' (Get-OwnedProcessState (Copy-Record $crash @{ Pid = $graceful.Pid })).State 'registro adulterado de processo encerrado'
    $r = Stop-OwnedProcess -Owner $crash -MainTitle $Lab
    Assert-Equal 'já encerrado' $r.method 'método'
  }

  Write-Host 'Prioridade da identidade sobre o estado de execução (2.1.2 final, Correção 03)'
  function Start-Sleeper([string]$Label) {
    $o = Start-OwnedProcess -FilePath $ps -NoWindow -Label $Label -ArgumentList @('-NoProfile', '-Command', 'Start-Sleep -Seconds 300')
    $owned.Add($o); $o
  }
  $idAlive = Start-Sleeper 'id-ativo'
  $idGone = Start-Sleeper 'id-encerrado'
  $idGone.Process.Kill(); [void]$idGone.Process.WaitForExit(5000)
  $notepad = Join-Path $env:SystemRoot 'System32\notepad.exe'
  Invoke-TestCase 'processo ativo com identidade válida -> Running' {
    Assert-Equal 'Running' (Get-OwnedProcessState $idAlive).State 'estado'
    Assert-Equal 'Running' (Get-OwnedProcessState (Copy-Record $idAlive @{})).State 'cópia fiel do registro'
  }
  Invoke-TestCase 'processo encerrado com identidade válida -> Exited (término, não identidade)' {
    Assert-True $idGone.Process.HasExited 'pré-condição: encerrado'
    $s = Get-OwnedProcessState $idGone
    Assert-Equal 'Exited' $s.State "estado ($($s.Reason))"
    Assert-Throws { Assert-OwnedProcess $idGone 'teste' } ([PocProcessExitedException]) 'encerrado' 'exceção de término'
  }
  Invoke-TestCase 'processo ativo com ImagePath adulterado -> Unconfirmed' {
    foreach ($img in @($notepad, $idAlive.ImagePath.ToUpperInvariant(), '', $null)) {
      $s = Get-OwnedProcessState (Copy-Record $idAlive @{ ImagePath = $img })
      Assert-Equal 'Unconfirmed' $s.State "estado com ImagePath '$img'"; Assert-True ($s.Reason -like '*imagem*') "motivo: $($s.Reason)"
    }
  }
  Invoke-TestCase 'processo encerrado com ImagePath adulterado -> Unconfirmed (antes da correção: Exited)' {
    foreach ($img in @($notepad, $idGone.ImagePath.ToUpperInvariant(), '', $null)) {
      $s = Get-OwnedProcessState (Copy-Record $idGone @{ ImagePath = $img })
      Assert-Equal 'Unconfirmed' $s.State "estado com ImagePath '$img'"; Assert-True ($s.Reason -like '*imagem*') "motivo: $($s.Reason)"
    }
    Assert-Throws { Assert-OwnedProcess (Copy-Record $idGone @{ ImagePath = $notepad }) 'teste' } ([PocIdentityException]) 'imagem' 'exceção de identidade'
  }
  Invoke-TestCase 'PID adulterado após o encerramento -> Unconfirmed' {
    foreach ($p in @($idAlive.Pid, 0, -1, 'abc')) {
      Assert-Equal 'Unconfirmed' (Get-OwnedProcessState (Copy-Record $idGone @{ Pid = $p })).State "PID '$p'"
    }
  }
  Invoke-TestCase 'horário de criação incompatível -> Unconfirmed (ativo e encerrado)' {
    foreach ($o in $idAlive, $idGone) {
      $s = Get-OwnedProcessState (Copy-Record $o @{ CreationTime = $o.CreationTime + 1 })
      Assert-Equal 'Unconfirmed' $s.State "$($o.Label)"; Assert-True ($s.Reason -like '*horário de criação*') "motivo: $($s.Reason)"
    }
    # Registro com os dados de outro processo artificial, mas o handle deste.
    Assert-Equal 'Unconfirmed' (Get-OwnedProcessState (Copy-Record $idGone @{ Pid = $idAlive.Pid; CreationTime = $idAlive.CreationTime })).State 'dados de outro processo'
  }
  Invoke-TestCase 'evidência de identidade indisponível (processo não iniciado por Start-OwnedProcess) -> Unconfirmed, ativo ou encerrado' {
    # Processo artificial iniciado diretamente: PID, criação e imagem verdadeiros, mas sem a evidência registrada na criação.
    $psi = [Diagnostics.ProcessStartInfo]::new($ps, '-NoProfile -Command "Start-Sleep -Seconds 120"')
    $psi.UseShellExecute = $false; $psi.CreateNoWindow = $true
    $raw = [Diagnostics.Process]::Start($psi)
    $owned.Add([pscustomobject]@{ Label = 'sem-evidencia'; Process = $raw })
    $rec = [pscustomobject]@{ Label = 'sem-evidencia'; Process = $raw; Pid = $raw.Id; CreationTime = [PocNative]::GetCreationTime($raw.SafeHandle)
      ImagePath = [IO.Path]::GetFullPath([PocNative]::GetImagePath($raw.SafeHandle)).TrimEnd('\'); ExpectedPath = $ps }
    $s = Get-OwnedProcessState $rec
    Assert-Equal 'Unconfirmed' $s.State 'ativo'; Assert-True ($s.Reason -like '*evidência de identidade indisponível*') "motivo: $($s.Reason)"
    $raw.Kill(); [void]$raw.WaitForExit(5000)
    Assert-Equal 'Unconfirmed' (Get-OwnedProcessState $rec).State 'encerrado'
    Assert-Throws { Stop-OwnedProcess -Owner $rec } ([PocIdentityException]) 'evidência' 'encerramento recusado'
  }
  Invoke-TestCase 'propagação: identidade adulterada de processo encerrado interrompe acompanhamento e encerramento (PocIdentityException = código 3 no executor)' {
    $forgedGone = Copy-Record $idGone @{ ImagePath = $notepad }
    # Antes da correção: appExited = true (Falha, código 1), sem interromper o benchmark.
    $coll = New-FakeCollector 'coletor-identidade-encerrado' 20000
    Assert-Throws { Watch-OwnedCollection -Collector $coll -App $forgedGone -TimeoutSec 30 -CheckIntervalMs 500 } ([PocIdentityException]) 'imagem' 'acompanhamento da coleta'
    Assert-True $coll.Process.HasExited 'coletor encerrado pelo handle próprio'
    Assert-Throws { Stop-OwnedProcess -Owner $forgedGone -MainTitle 'Dark Liquid Glass Windows' } ([PocIdentityException]) 'imagem' 'limpeza do cenário'
    # O mesmo processo com o registro íntegro: término (não identidade).
    $r = Watch-OwnedCollection -Collector (New-FakeCollector 'coletor-encerrado-integro' 1500) -App $idGone -TimeoutSec 30 -CheckIntervalMs 500
    Assert-True $r.appExited 'registro íntegro: término registrado'
  }

  Write-Host 'Resultado da espera (WaitForSingleObject) em IsRunning (2.1.2, quarta rodada, Correção 03)'
  # Handle de consulta SEM SYNCHRONIZE, aberto pelo teste para os processos artificiais acima.
  Add-Type -Namespace PocTest -Name Limited -UsingNamespace Microsoft.Win32.SafeHandles -MemberDefinition @'
[DllImport("kernel32.dll", SetLastError = true)] static extern SafeProcessHandle OpenProcess(uint access, bool inherit, int pid);
public static SafeProcessHandle OpenQueryOnly(int pid) {
  SafeProcessHandle h = OpenProcess(0x1000, false, pid);   // PROCESS_QUERY_LIMITED_INFORMATION, sem SYNCHRONIZE
  if (h.IsInvalid) throw new System.ComponentModel.Win32Exception(Marshal.GetLastWin32Error());
  return h;
}
'@
  # Exceção lançada pelo método nativo (sem o invólucro MethodInvocationException do PowerShell).
  function Get-NativeException([scriptblock]$Block) {
    try { & $Block } catch { $e = $_.Exception; if ($e.InnerException) { return $e.InnerException } return $e }
    throw 'nenhuma exceção lançada'
  }
  $limitedAlive = [PocTest.Limited]::OpenQueryOnly($idAlive.Pid)
  $limitedRec = Copy-Record $idAlive @{ Process = [pscustomobject]@{ SafeHandle = $limitedAlive } }
  Invoke-TestCase 'processo ativo com handle válido -> IsRunning verdadeiro, Running' {
    Assert-Equal $true ([PocNative]::IsRunning($idAlive.Process.SafeHandle)) 'handle do Process.Start'
    $q = [PocNative]::OpenForQuery($idAlive.Pid)
    try { Assert-Equal $true ([PocNative]::IsRunning($q)) 'handle de OpenForQuery (com SYNCHRONIZE)' } finally { $q.Dispose() }
    Assert-Equal 'Running' (Get-OwnedProcessState $idAlive).State 'estado'
  }
  Invoke-TestCase 'processo encerrado com handle válido -> IsRunning falso, Exited' {
    Assert-Equal $false ([PocNative]::IsRunning($idGone.Process.SafeHandle)) 'IsRunning'
    Assert-Equal 'Exited' (Get-OwnedProcessState $idGone).State 'estado'
  }
  Invoke-TestCase 'reprodução do Codex: processo ativo, handle sem SYNCHRONIZE -> WAIT_FAILED, Unconfirmed (antes: Exited)' {
    $e = Get-NativeException { [PocNative]::IsRunning($limitedAlive) }
    Assert-True ($e -is [ComponentModel.Win32Exception]) "tipo: $($e.GetType().FullName)"
    Assert-Equal 5 $e.NativeErrorCode 'erro nativo capturado (ERROR_ACCESS_DENIED)'
    Assert-True ($e.Message -like '*WAIT_FAILED*') "mensagem: $($e.Message)"
    $s = Get-OwnedProcessState $limitedRec
    Assert-Equal 'Unconfirmed' $s.State "estado ($($s.Reason))"
    Assert-True ($s.Reason -like '*WAIT_FAILED*') "motivo: $($s.Reason)"
    Assert-True (-not $idAlive.Process.HasExited) 'o processo artificial continua em execução'
  }
  Invoke-TestCase 'handle inválido ou fechado -> exceção, nunca "encerrado"; Unconfirmed' {
    $closed = [PocNative]::OpenForQuery($idAlive.Pid); $closed.Dispose()
    $e = Get-NativeException { [PocNative]::IsRunning($closed) }
    Assert-True ($e -is [ObjectDisposedException]) "handle fechado: $($e.GetType().FullName)"
    $invalid = [Microsoft.Win32.SafeHandles.SafeProcessHandle]::new([IntPtr]::Zero, $false)
    $e = Get-NativeException { [PocNative]::IsRunning($invalid) }
    Assert-True ($e -is [ComponentModel.Win32Exception] -and $e.NativeErrorCode -eq 6) "handle inválido: $($e.GetType().Name) $($e.Message)"
    foreach ($h in $closed, $invalid) {
      Assert-Equal 'Unconfirmed' (Get-OwnedProcessState (Copy-Record $idAlive @{ Process = [pscustomobject]@{ SafeHandle = $h } })).State 'estado'
    }
  }
  Invoke-TestCase 'resultado inesperado da espera (simulado em InterpretWait) -> exceção' {
    Assert-Equal $true ([PocNative]::InterpretWait(0x102, 0)) 'WAIT_TIMEOUT = em execução'
    Assert-Equal $false ([PocNative]::InterpretWait(0, 0)) 'WAIT_OBJECT_0 = encerrado'
    $e = Get-NativeException { [PocNative]::InterpretWait([uint32]::MaxValue, 6) }
    Assert-True ($e -is [ComponentModel.Win32Exception] -and $e.NativeErrorCode -eq 6) "WAIT_FAILED: $($e.Message)"
    foreach ($r in 0x80, 0x1, 0x101, 0x12345) {   # WAIT_ABANDONED e valores sem significado para um processo
      $e = Get-NativeException { [PocNative]::InterpretWait([uint32]$r, 0) }
      Assert-True ($e -is [InvalidOperationException] -and $e.Message -like ('*0x{0:X}*' -f $r)) ("0x{0:X}: {1}" -f $r, $e.Message)
    }
  }
  Invoke-TestCase 'propagação de Unconfirmed: verificação, janela, acompanhamento e encerramento (código 3 no executor); evidência de GPU indisponível' {
    Assert-Throws { Assert-OwnedProcess $limitedRec 'teste' } ([PocIdentityException]) 'WAIT_FAILED' 'Assert-OwnedProcess'
    Assert-Throws { Find-OwnedWindow -Owner $limitedRec -Title 'x' -TimeoutSec 0 } ([PocIdentityException]) 'WAIT_FAILED' 'Find-OwnedWindow'
    $coll = New-FakeCollector 'coletor-wait-failed' 20000
    Assert-Throws { Watch-OwnedCollection -Collector $coll -App $limitedRec -TimeoutSec 30 -CheckIntervalMs 500 } ([PocIdentityException]) 'WAIT_FAILED' 'Watch-OwnedCollection'
    Assert-True $coll.Process.HasExited 'coletor encerrado pelo handle próprio'
    Assert-Throws { Stop-OwnedProcess -Owner $limitedRec -MainTitle 'x' } ([PocIdentityException]) 'WAIT_FAILED' 'Stop-OwnedProcess'
    Assert-True (-not $idAlive.Process.HasExited) 'nenhuma ação destrutiva: o processo artificial continua em execução'
    # Get-DepartedIdentity: a consulta que falha não comprova a associação (leitura de GPU fica indisponível).
    $reg = @{ $idAlive.Pid = [pscustomobject]@{ Handle = $limitedAlive; CreationTime = $idAlive.CreationTime } }
    $d = Get-DepartedIdentity -Registry $reg -PreviousTree @(1, $idAlive.Pid) -Tree @(1) -AppPid 1 -IntervalStartFileTime 0
    Assert-True ($d[$idAlive.Pid] -is [string] -and $d[$idAlive.Pid] -like '*WAIT_FAILED*') "evidência: $($d[$idAlive.Pid])"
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

  Write-Host 'Start-OwnedProcess: descarte do objeto Process em falha antes da entrega (2.1.2, revisão dirigida, achado 2)'
  # O gancho recebe o Process já associado; guarda o SafeHandle dele (para verificar
  # o Dispose) e abre um handle próprio de consulta (impede a reutilização do PID).
  Invoke-TestCase 'falha antes de retomar o processo suspenso: Process descartado e processo encerrado pelo handle de CreateProcess' {
    $script:hookState = $null
    $hook = { param($stage, $proc)
      if ($stage -eq 'antes-de-retomar') {
        $script:hookState = [pscustomobject]@{ Handle = $proc.SafeHandle; Query = [PocNative]::OpenForQuery($proc.Id) }
        throw 'falha injetada antes de retomar'
      } }
    try {
      [void](Assert-Throws { Start-OwnedProcess -FilePath $ps -NoWindow -Label 'descarte-antes' -ArgumentList @('-NoProfile', '-Command', 'Start-Sleep -Seconds 60') -TestHook $hook } ([Exception]) 'falha injetada antes de retomar' 'exceção propagada')
      Assert-True ($null -ne $script:hookState) 'pré-condição: gancho chamado com o Process associado'
      Assert-True $script:hookState.Handle.IsClosed 'handle do objeto Process fechado (Dispose)'
      $d = [DateTime]::UtcNow.AddSeconds(5)
      while ([PocNative]::IsRunning($script:hookState.Query) -and [DateTime]::UtcNow -lt $d) { Start-Sleep -Milliseconds 100 }
      Assert-True (-not [PocNative]::IsRunning($script:hookState.Query)) 'processo suspenso encerrado (comportamento anterior preservado)'
    } finally { if ($script:hookState) { $script:hookState.Query.Dispose() } }
  }
  Invoke-TestCase 'falha depois de retomar e antes de devolver o registro: processo encerrado pelo handle de CreateProcess, término aguardado, handles liberados' {
    $script:hookState = $null
    $hook = { param($stage, $proc, $created)
      if ($stage -eq 'depois-de-retomar') {
        $q = [PocNative]::OpenForQuery($proc.Id)
        $script:hookState = [pscustomobject]@{ Handle = $proc.SafeHandle; Created = $created; Query = $q; Pid = $proc.Id; RunningAtHook = [PocNative]::IsRunning($q) }
        throw 'falha injetada depois de retomar'
      } }
    try {
      [void](Assert-Throws { Start-OwnedProcess -FilePath $ps -NoWindow -Label 'descarte-depois' -ArgumentList @('-NoProfile', '-Command', 'Start-Sleep -Seconds 60') -TestHook $hook } ([Exception]) 'falha injetada depois de retomar' 'exceção original propagada')
      Assert-True ($null -ne $script:hookState) 'pré-condição: gancho chamado com o Process associado'
      Assert-True $script:hookState.RunningAtHook 'pré-condição: processo retomado e em execução no momento da falha'
      # Sem espera no teste: o término já foi aguardado antes de a exceção ser propagada.
      Assert-True (-not [PocNative]::IsRunning($script:hookState.Query)) 'processo encerrado antes de a falha ser propagada'
      Assert-True $script:hookState.Handle.IsClosed 'handle do objeto Process fechado (Dispose)'
      Assert-True $script:hookState.Created.Process.IsClosed 'handle de processo de CreateProcess fechado'
      Assert-True $script:hookState.Created.Thread.IsClosed 'handle de thread de CreateProcess fechado'
      $log = [IO.File]::ReadAllText((Join-Path $work 'test.log'))
      Assert-True $log.Contains("[descarte-depois] processo retomado PID $($script:hookState.Pid) encerrado pelo handle de CreateProcess") 'encerramento registrado no log'
    } finally {
      if ($script:hookState) {
        # Limpeza do processo de teste: o handle de consulta impede a reutilização do PID.
        if ([PocNative]::IsRunning($script:hookState.Query)) {
          $k = [Diagnostics.Process]::GetProcessById($script:hookState.Pid)
          if ([PocNative]::GetCreationTime($k.SafeHandle) -eq [PocNative]::GetCreationTime($script:hookState.Query)) { $k.Kill(); [void]$k.WaitForExit(5000) }
          $k.Dispose()
        }
        $script:hookState.Query.Dispose()
      }
    }
  }

  Invoke-TestCase 'falha depois de retomar com o processo já terminado: falha original propagada, sem ERRO de encerramento' {
    $script:hookState = $null
    $hook = { param($stage, $proc, $created)
      if ($stage -eq 'depois-de-retomar') {
        $script:hookState = [pscustomobject]@{ Created = $created; Pid = $proc.Id; ExitedAtHook = [PocNative]::WaitCreatedExit($created, 15000) }
        throw 'falha injetada depois do término'
      } }
    [void](Assert-Throws { Start-OwnedProcess -FilePath $ps -NoWindow -Label 'descarte-terminado' -ArgumentList @('-NoProfile', '-Command', 'exit 0') -TestHook $hook } ([Exception]) 'falha injetada depois do término' 'exceção original propagada')
    Assert-True ($null -ne $script:hookState) 'pré-condição: gancho chamado'
    if (-not $script:hookState.ExitedAtHook) { throw 'INCONCLUSIVO: o processo artificial não terminou sozinho em 15 s' }
    Assert-True ($script:hookState.Created.Process.IsClosed -and $script:hookState.Created.Thread.IsClosed) 'handles de CreateProcess fechados'
    $log = [IO.File]::ReadAllText((Join-Path $work 'test.log'))
    Assert-True $log.Contains("[descarte-terminado] processo retomado PID $($script:hookState.Pid) já havia terminado") 'término reconhecido pela espera'
    Assert-True (-not $log.Contains("ERRO [descarte-terminado]")) 'sem ERRO de encerramento'
  }

  Write-Host 'Start-OwnedProcess: término não confirmado, log inicial e exceção original (2.1.2, rodada final, D1-D3)'
  # Somente processos de teste (powershell.exe iniciados aqui). O gancho abre um
  # handle próprio de consulta: ele impede a reutilização do PID e permite
  # verificar e, ao final, encerrar o processo de teste com identidade confirmada.
  $pocMod = Get-Module PocNative
  function Stop-HookProcess($State) {
    if ($null -eq $State -or $null -eq $State.Query) { return }
    try {
      if ([PocNative]::IsRunning($State.Query)) {
        $k = [Diagnostics.Process]::GetProcessById($State.Pid)
        try { if ([PocNative]::GetCreationTime($k.SafeHandle) -eq [PocNative]::GetCreationTime($State.Query)) { $k.Kill(); [void]$k.WaitForExit(5000) } }
        finally { $k.Dispose() }
      }
    } finally { $State.Query.Dispose() }
  }
  # Costura de teste no escopo do módulo: a chamada a TerminateProcess
  # (Invoke-CreatedTermination) é substituída por uma versão que conta as
  # chamadas e, no modo 'sem-efeito', é aceita sem encerrar nada (simula
  # "TerminateProcess aceito, término não confirmado no prazo"). O prazo de
  # espera é reduzido a 1 s. Os valores originais são restaurados em seguida.
  function Set-TerminationSeam([ValidateSet('real', 'sem-efeito')] [string]$Mode, [int]$WaitMs) {
    & $pocMod {
      param($Mode, $WaitMs)
      $script:TestSeamSaved = @{
        Fn = $(try { ${function:Invoke-CreatedTermination} } catch { $null })
        Wait = (Get-Variable -Scope Script -Name CreatedExitTimeoutMs -ValueOnly -ErrorAction SilentlyContinue)
      }
      $script:TestTerminationCalls = 0
      $script:CreatedExitTimeoutMs = $WaitMs
      if ($Mode -eq 'sem-efeito') { function script:Invoke-CreatedTermination($Created) { $script:TestTerminationCalls++; 0 } }
      else { function script:Invoke-CreatedTermination($Created) { $script:TestTerminationCalls++; [PocNative]::TerminateCreated($Created) } }
    } $Mode $WaitMs
  }
  function Reset-TerminationSeam {
    & $pocMod {
      if ($script:TestSeamSaved.Fn) { Set-Item function:script:Invoke-CreatedTermination $script:TestSeamSaved.Fn }
      if ($null -ne $script:TestSeamSaved.Wait) { $script:CreatedExitTimeoutMs = $script:TestSeamSaved.Wait }
    }
  }
  function Get-TerminationCalls { & $pocMod { $script:TestTerminationCalls } }
  function Get-PendingByLabel([string]$Label) { @(Get-UnconfirmedTermination | Where-Object { $_.Label -eq $Label }) }

  # D1: matriz encerramento (recusado | timeout) x momento (antes | depois de
  # retomar) x identidade. "com falha de identidade": a falha original injetada
  # é PocIdentityException (o tipo precisa ser preservado) e o registro
  # entregue é adulterado (horário de criação) antes da limpeza final, que
  # então não pode confirmar a identidade e não pode agir.
  #   recusado: o handle de CreateProcess é trocado por um handle sem
  #             PROCESS_TERMINATE: o Windows recusa TerminateProcess (erro 5 real);
  #   timeout:  TerminateProcess "aceito" sem efeito (costura acima, simulado).
  foreach ($kind in 'recusado', 'timeout') {
    foreach ($stage in 'antes-de-retomar', 'depois-de-retomar') {
      foreach ($identity in $false, $true) {
        $script:d1 = [pscustomobject]@{
          Kind = $kind; Stage = $stage; Identity = $identity
          Label = 'd1-{0}-{1}-{2}' -f $kind, $stage.Split('-')[0], $(if ($identity) { 'id' } else { 'ok' })
          StateName = $(if ($stage -eq 'antes-de-retomar') { 'suspenso' } else { 'retomado' })
          ReasonLike = $(if ($kind -eq 'recusado') { '*TerminateProcess recusado (erro 5)*término não confirmado*' } else { '*TerminateProcess aceito*término não confirmado*' })
        }
        $title = "D1: encerramento $kind, $($script:d1.StateName), $(if ($identity) { 'com' } else { 'sem' }) falha de identidade -> registro estruturado entregue à limpeza final; limpeza: $(if ($identity) { "'falha de identidade' sem ação" } else { "'falha' (processo vivo)" }); nunca declarado encerrado"
        Invoke-TestCase $title {
          $c = $script:d1
          $script:hookState = $null
          $hook = { param($stage, $proc, $created)
            if ($stage -ne $script:d1.Stage) { return }
            $q = [PocNative]::OpenForQuery($proc.Id)
            $script:hookState = [pscustomobject]@{ Pid = $proc.Id; Query = $q; Creation = [PocNative]::GetCreationTime($q); Handle = $proc.SafeHandle }
            if ($script:d1.Kind -eq 'recusado') {
              $orig = $created.Process; $created.Process = [PocNative]::OpenForQuery($proc.Id); $orig.Dispose()
            }
            if ($script:d1.Identity) { throw [PocIdentityException]::new("falha de identidade injetada ($($script:d1.Label))") }
            throw "falha injetada ($($script:d1.Label))"
          }
          Set-TerminationSeam $(if ($c.Kind -eq 'timeout') { 'sem-efeito' } else { 'real' }) 1000
          try {
            $type = if ($c.Identity) { [PocIdentityException] } else { [Exception] }
            [void](Assert-Throws { Start-OwnedProcess -FilePath $ps -NoWindow -Label $script:d1.Label -ArgumentList @('-NoProfile', '-Command', 'Start-Sleep -Seconds 120') -TestHook $hook } $type 'injetada' 'exceção original propagada com o tipo preservado')
            Assert-True ($null -ne $script:hookState) 'pré-condição: gancho chamado'
            Assert-True ([PocNative]::IsRunning($script:hookState.Query)) 'pré-condição: o processo não terminou (encerramento recusado/sem efeito)'
            Assert-True $script:hookState.Handle.IsClosed 'objeto Process descartado'
            $log = [IO.File]::ReadAllText((Join-Path $work 'test.log'))
            $lines = @($log -split "`r?`n" | Where-Object { $_.Contains("[$($c.Label)]") })
            Assert-True (@($lines | Where-Object { $_ -match 'encerrado pelo handle|término confirmado' }).Count -eq 0) "nunca declarado encerrado: $($lines -join ' / ')"
            $u = @(Get-PendingByLabel $c.Label)
            Assert-Equal 1 $u.Count 'registro estruturado do processo sem término confirmado (antes da correção: inexistente)'
            Assert-Equal $script:hookState.Pid $u[0].Pid 'PID registrado'
            Assert-Equal $script:hookState.Creation $u[0].CreationTime 'horário de criação registrado'
            Assert-Equal ([IO.Path]::GetFullPath($ps)) $u[0].ImagePath 'imagem registrada'
            Assert-Equal $c.StateName $u[0].Stage 'estado registrado'
            Assert-True ($u[0].Reason -like $c.ReasonLike) "motivo registrado: $($u[0].Reason)"
            if ($c.Identity) { $u[0].CreationTime = [long]$u[0].CreationTime + 1 }   # registro adulterado
            $calls = Get-TerminationCalls
            $r = Resolve-UnconfirmedTermination $u[0]
            if ($c.Identity) {
              Assert-Equal 'falha de identidade' $r.result "limpeza final ($($r.reason))"
              Assert-True ($r.reason -like '*nenhuma ação*') "motivo: $($r.reason)"
              Assert-Equal $calls (Get-TerminationCalls) 'nenhuma tentativa de encerramento sobre identidade não confirmada'
            } else {
              Assert-Equal 'falha' $r.result "limpeza final ($($r.reason))"
              Assert-True ($r.reason -like '*continua em execução*') "motivo: $($r.reason)"
              Assert-Equal ($calls + 1) (Get-TerminationCalls) 'nova tentativa de encerramento pelo handle de CreateProcess'
            }
            Assert-True ([PocNative]::IsRunning($script:hookState.Query)) 'processo continua vivo (não declarado encerrado)'
          } finally { Reset-TerminationSeam; Stop-HookProcess $script:hookState }
        }
      }
    }
  }

  Invoke-TestCase "D1: término não confirmado na criação, encerrado e CONFIRMADO na limpeza final -> 'encerrado na limpeza final'" {
    $script:hookState = $null
    $hook = { param($stage, $proc, $created)
      if ($stage -ne 'depois-de-retomar') { return }
      $q = [PocNative]::OpenForQuery($proc.Id)
      $script:hookState = [pscustomobject]@{ Pid = $proc.Id; Query = $q }
      throw 'falha injetada (d1-confirmado-na-limpeza)'
    }
    Set-TerminationSeam 'sem-efeito' 1000
    try {
      [void](Assert-Throws { Start-OwnedProcess -FilePath $ps -NoWindow -Label 'd1-confirmado-na-limpeza' -ArgumentList @('-NoProfile', '-Command', 'Start-Sleep -Seconds 120') -TestHook $hook } ([Exception]) 'falha injetada' 'exceção original')
      Assert-True ([PocNative]::IsRunning($script:hookState.Query)) 'pré-condição: término não ocorreu na criação'
      $u = @(Get-PendingByLabel 'd1-confirmado-na-limpeza')
      Assert-Equal 1 $u.Count 'registro pendente'
      Reset-TerminationSeam   # TerminateProcess real na limpeza final
      $r = Resolve-UnconfirmedTermination $u[0]
      Assert-Equal 'encerrado na limpeza final' $r.result "resultado ($($r.reason))"
      Assert-True (-not [PocNative]::IsRunning($script:hookState.Query)) 'término confirmado'
    } finally { Reset-TerminationSeam; Stop-HookProcess $script:hookState }
  }

  # D2 e D3: test.log bloqueado para escrita pelo gancho depois de retomar; o
  # stderr do próprio processo de teste é capturado ([Console]::SetError).
  function Invoke-LockedLogStart([string]$Label, [bool]$ThrowIdentity) {
    $script:hookState = $null
    $script:lockMode = $ThrowIdentity
    $hook = { param($stage, $proc, $created)
      if ($stage -ne 'depois-de-retomar') { return }
      $q = [PocNative]::OpenForQuery($proc.Id)
      $script:hookState = [pscustomobject]@{ Pid = $proc.Id; Query = $q; Handle = $proc.SafeHandle; Created = $created
        Lock = [IO.FileStream]::new((Join-Path $work 'test.log'), [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::Read) }
      if ($script:lockMode) { throw [PocIdentityException]::new('falha de identidade injetada com test.log bloqueado') }
    }
    $sw = New-Object IO.StringWriter
    $oldErr = [Console]::Error
    [Console]::SetError($sw)
    $ex = $null; $returned = $null
    try { $returned = Start-OwnedProcess -FilePath $ps -NoWindow -Label $Label -ArgumentList @('-NoProfile', '-Command', 'Start-Sleep -Seconds 120') -TestHook $hook }
    catch { $ex = $_.Exception }
    finally {
      [Console]::SetError($oldErr)
      if ($script:hookState -and $script:hookState.Lock) { $script:hookState.Lock.Dispose() }
    }
    [pscustomobject]@{ Exception = $ex; Returned = $returned; Stderr = $sw.ToString(); State = $script:hookState }
  }

  Invoke-TestCase 'D2: log inicial falha depois de retomar (test.log bloqueado) -> processo encerrado pelo handle de CreateProcess, falha no stderr, exceção propagada, registro não entregue' {
    $r = Invoke-LockedLogStart 'd2-log-inicial' $false
    try {
      Assert-True ($null -ne $r.State) 'pré-condição: gancho chamado'
      Assert-True ($null -eq $r.Returned) 'registro não entregue'
      Assert-True ($null -ne $r.Exception) 'exceção propagada'
      Assert-True ($r.Exception.Message -like '*test.log*') "exceção do log inicial: $($r.Exception.Message)"
      Assert-True (-not [PocNative]::IsRunning($r.State.Query)) 'processo encerrado antes de a exceção ser propagada (antes da correção: continuava em execução)'
      Assert-True $r.State.Handle.IsClosed 'objeto Process descartado'
      Assert-True ($r.State.Created.Process.IsClosed -and $r.State.Created.Thread.IsClosed) 'handles de CreateProcess fechados'
      Assert-True ($r.Stderr.Contains('[d2-log-inicial]') -and $r.Stderr.Contains('falha antes de devolver o registro')) "falha registrada no stderr: $($r.Stderr)"
      Assert-True ($r.Stderr.Contains("processo retomado PID $($r.State.Pid) encerrado pelo handle de CreateProcess")) "encerramento registrado no stderr: $($r.Stderr)"
      Assert-Equal 0 @(Get-PendingByLabel 'd2-log-inicial').Count 'término confirmado: nada pendente'
    } finally { Stop-HookProcess $r.State }
  }

  Invoke-TestCase 'D3: PocIdentityException com test.log bloqueado -> tipo original preservado (código 3 no executor), Process descartado, processo encerrado, falha secundária no stderr' {
    $r = Invoke-LockedLogStart 'd3-identidade' $true
    try {
      Assert-True ($null -ne $r.State) 'pré-condição: gancho chamado'
      Assert-True ($r.Exception -is [PocIdentityException]) "tipo original preservado (antes da correção: MethodInvocationException): $(if ($r.Exception) { $r.Exception.GetType().Name + ': ' + $r.Exception.Message })"
      Assert-True ($r.Exception.Message -like '*falha de identidade injetada*') "mensagem original: $($r.Exception.Message)"
      Assert-True $r.State.Handle.IsClosed 'objeto Process descartado (Dispose executado)'
      Assert-True ($r.State.Created.Process.IsClosed -and $r.State.Created.Thread.IsClosed) 'handles de CreateProcess fechados'
      Assert-True (-not [PocNative]::IsRunning($r.State.Query)) 'processo encerrado pelo handle de CreateProcess'
      Assert-True ($r.Stderr.Contains('[d3-identidade]') -and $r.Stderr.Contains('falha ao gravar o log')) "falha secundária registrada no stderr: $($r.Stderr)"
    } finally { Stop-HookProcess $r.State }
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
  # Pré-condição comum: a pilha artificial em ordem válida e sem obstruções.
  function Assert-StackReady {
    Set-TestOrder $stack
    $z = Test-ZOrder $stack
    if (-not $z.Ok) { throw "INCONCLUSIVO: pilha artificial não está em disposição válida antes do teste: $($z.Reasons -join ' | ')" }
  }
  Invoke-TestCase 'PocZOrderException simulada com item sem Pid em $owned -> INCONCLUSIVO ou a falha de ordem Z, nunca PropertyNotFoundException' {
    Assert-True (@($owned | Where-Object { -not $_.PSObject.Properties['Pid'] }).Count -ge 1) "pré-condição: `$owned contém item sem Pid ('sem-evidencia')"
    $refused = "ativação de 'Z topo' recusada pelo Windows (regras de primeiro plano)"
    # Obstrução: PID do próprio executor de testes (não está em $owned) ou de um processo de teste. Nenhum processo é tocado.
    function New-SimulatedZOrderException([long]$ObstructionPid, [string[]]$Reasons) {
      $ex = [PocZOrderException]::new('ordem Z planejada não confirmada após 3 tentativas (simulada)')
      $ex.Data['attempts'] = @([pscustomobject]@{ attempt = 1; ok = $false; activated = $false; reasons = $Reasons
          obstructions = @([pscustomobject]@{ Hwnd = 0x1234; Pid = $ObstructionPid; ClassName = 'Simulada'; ExStyle = 0 }) })
      $ex
    }
    # Mesmo caminho do teste de ordem Z: catch [PocZOrderException] -> Resolve-ZOrderFailure com o $owned real.
    function Invoke-Simulated($ex) { try { throw $ex } catch [PocZOrderException] { Resolve-ZOrderFailure $_.Exception $owned } }
    $cases = @(
      @{ Name = 'outro aplicativo + ativação recusada'; Pid = $PID; Reasons = @('obstrução', $refused); Expect = 'INCONCLUSIVO' }
      @{ Name = 'obstrução de processo de teste + ativação recusada'; Pid = $zMain.Pid; Reasons = @('obstrução', $refused); Expect = 'ZOrder' }
      @{ Name = 'outro aplicativo sem ativação recusada'; Pid = $PID; Reasons = @('obstrução'); Expect = 'ZOrder' }
    )
    foreach ($c in $cases) {
      $ex = Assert-Throws { Invoke-Simulated (New-SimulatedZOrderException $c.Pid $c.Reasons) } ([Exception]) '' $c.Name
      Assert-True (-not ($ex -is [Management.Automation.PropertyNotFoundException])) "$($c.Name): PropertyNotFoundException ($($ex.Message))"
      if ($c.Expect -eq 'INCONCLUSIVO') {
        Assert-True ($ex.Message -like "INCONCLUSIVO:*PID $PID*") "$($c.Name): mensagem $($ex.GetType().Name): $($ex.Message)"
      } else {
        Assert-True ($ex -is [PocZOrderException]) "$($c.Name): esperado PocZOrderException, obtido $($ex.GetType().Name): $($ex.Message)"
        Assert-True ($ex.Message -like '*simulada*') "$($c.Name): a própria falha simulada é propagada ($($ex.Message))"
      }
    }
  }
  Invoke-TestCase 'ordem Z solicitada e confirmada (cenário válido)' {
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
      Resolve-ZOrderFailure $_.Exception $owned
    }
    Assert-True $a[-1].ok 'confirmada'; Assert-True ($a.Count -le 3) 'no máximo 3 tentativas'
    $z = Test-ZOrder $stack
    Assert-True $z.Ok 'verificação independente'; Assert-Equal 0 @($z.Obstructions).Count 'sem obstruções'
  }

  Write-Host 'Validação da disposição (Correção 04)'
  Invoke-TestCase 'janela da pilha minimizada -> recusada' {
    Assert-StackReady
    try {
      Show-TestWindow $stack[1].Hwnd 7   # SW_SHOWMINNOACTIVE
      if (-not ([PocNative]::Describe($stack[1].Hwnd)).Minimized) { throw 'INCONCLUSIVO: a janela artificial não foi minimizada' }
      $z = Test-ZOrder $stack
      Assert-True (-not $z.Ok) 'recusada'
      Assert-True (($z.Reasons -join ' ') -like "*'$($stack[1].Label)' está minimizada*") "motivo: $($z.Reasons -join ' | ')"
    } finally { Show-TestWindow $stack[1].Hwnd 4; Set-TestOrder $stack }   # SW_SHOWNOACTIVATE
  }
  Invoke-TestCase 'janela da pilha invisível -> recusada' {
    Assert-StackReady
    try {
      Show-TestWindow $stack[1].Hwnd 0   # SW_HIDE
      if (([PocNative]::Describe($stack[1].Hwnd)).Visible) { throw 'INCONCLUSIVO: a janela artificial não foi ocultada' }
      $z = Test-ZOrder $stack
      Assert-True (-not $z.Ok) 'recusada'
      Assert-True (($z.Reasons -join ' ') -like "*'$($stack[1].Label)' não está visível*") "motivo: $($z.Reasons -join ' | ')"
    } finally { Show-TestWindow $stack[1].Hwnd 4; Set-TestOrder $stack }
  }
  Invoke-TestCase 'janela cloaked (simulação controlada pelo próprio processo) -> recusada na pilha; ignorada fora dela' {
    Assert-StackReady
    $cl = Start-Fake 'z-oculta' 'Z oculta' @('-CloakAfterSec', '6', '-X', '1100', '-Y', '650', '-Width', '400', '-Height', '150')
    try {
      $clWin = Find-OwnedWindow -Owner $cl -Title 'Z oculta' -TimeoutSec 5
      $d = [DateTime]::UtcNow.AddSeconds(12)
      while (-not ([PocNative]::Describe($clWin.Hwnd)).Cloaked -and [DateTime]::UtcNow -lt $d) { Start-Sleep -Milliseconds 200 }
      $info = [PocNative]::Describe($clWin.Hwnd)
      if (-not ($info.CloakKnown -and $info.Cloaked)) { throw 'INCONCLUSIVO: o DWM não informou a janela artificial como cloaked' }
      Assert-True $info.Visible 'pré-condição: IsWindowVisible continua verdadeiro (só o DWM a oculta)'
      $cs = @($stack[0], $stack[1], $clWin); Set-TestOrder $cs
      $z = Test-ZOrder $cs
      Assert-True (-not $z.Ok) 'pilha com janela cloaked recusada'
      Assert-True (($z.Reasons -join ' ') -like '*oculta pelo DWM (cloaked)*') "motivo: $($z.Reasons -join ' | ')"
      # Fora da pilha e acima do fundo: estado conhecido "oculta" não é obstrução.
      Set-TestOrder @($stack + $clWin)
      Assert-True (Test-IsAbove $clWin.Hwnd $stack[1].Hwnd) 'pré-condição: janela cloaked acima do fundo'
      Assert-True (@((Test-ZOrder $stack).Obstructions | ForEach-Object { $_.Hwnd }) -notcontains $clWin.Hwnd) 'janela cloaked não contada como obstrução'
    } finally { [void](Stop-OwnedProcess -Owner $cl -MainTitle 'Z oculta') }
  }
  Invoke-TestCase 'obstrução por outra janela artificial -> identificada pelo HWND' {
    Assert-StackReady
    $ob = Start-Fake 'z-obstrucao-relativa' 'Z obstrucao relativa' @('-X', '1400', '-Y', '700', '-Width', '300', '-Height', '150')
    try {
      $obWin = Find-OwnedWindow -Owner $ob -Title 'Z obstrucao relativa' -TimeoutSec 30
      Set-TestOrder @($stack + $obWin)
      if (-not (Test-IsAbove $obWin.Hwnd $stack[1].Hwnd)) { throw 'INCONCLUSIVO: a janela de obstrução não ficou acima do fundo' }
      $z = Test-ZOrder $stack
      Assert-True (-not $z.Ok) 'recusada'
      $hit = @($z.Obstructions | Where-Object { $_.Hwnd -eq $obWin.Hwnd })
      Assert-Equal 1 $hit.Count "a obstrução identificada é a janela artificial (obstruções: $(@($z.Obstructions | ForEach-Object { '0x{0:X}/PID {1}' -f $_.Hwnd, $_.Pid }) -join ', '))"
      Assert-Equal $ob.Pid $hit[0].Pid 'PID da obstrução'
    } finally { [void](Stop-OwnedProcess -Owner $ob -MainTitle 'Z obstrucao relativa') }
  }
  Invoke-TestCase 'janela WS_EX_TRANSPARENT visualmente opaca -> tratada como obstrução' {
    Assert-StackReady
    $tx = Start-Fake 'z-ex-transparente' 'Z ex-transparente' @('-ExTransparent', '-X', '1450', '-Y', '720', '-Width', '260', '-Height', '140')
    try {
      $txWin = Find-OwnedWindow -Owner $tx -Title 'Z ex-transparente' -TimeoutSec 30
      $d = [DateTime]::UtcNow.AddSeconds(5)
      while ((([PocNative]::Describe($txWin.Hwnd)).ExStyle -band 0x20) -eq 0 -and [DateTime]::UtcNow -lt $d) { Start-Sleep -Milliseconds 100 }
      $info = [PocNative]::Describe($txWin.Hwnd)
      if (($info.ExStyle -band 0x20) -eq 0) { throw 'INCONCLUSIVO: WS_EX_TRANSPARENT não foi aplicado à janela artificial' }
      Set-TestOrder @($stack + $txWin)
      if (-not (Test-IsAbove $txWin.Hwnd $stack[1].Hwnd)) { throw 'INCONCLUSIVO: a janela WS_EX_TRANSPARENT não ficou acima do fundo' }
      # Pré-condição visual: o pixel no centro da janela é a cor de fundo dela (40, 40, 48), não o que está atrás.
      $px = Get-ScreenPixel ([int](($info.Left + $info.Right) / 2)) ([int](($info.Top + $info.Bottom) / 2))
      if ($px.R -ne 40 -or $px.G -ne 40 -or $px.B -ne 48) { throw "INCONCLUSIVO: opacidade não confirmada na tela (pixel $($px.R),$($px.G),$($px.B))" }
      $z = Test-ZOrder $stack
      Assert-True (-not $z.Ok) 'recusada (antes da correção, esta janela era ignorada)'
      Assert-Equal 1 @($z.Obstructions | Where-Object { $_.Hwnd -eq $txWin.Hwnd -and ($_.ExStyle -band 0x20) }).Count 'obstrução WS_EX_TRANSPARENT identificada pelo HWND'
    } finally { [void](Stop-OwnedProcess -Owner $tx -MainTitle 'Z ex-transparente') }
  }
  Invoke-TestCase 'topo só parcialmente sobre o fundo (sobreposição necessária ausente) -> recusada' {
    Assert-StackReady
    $pt = Start-Fake 'z-parcial' 'Z parcial' @('-X', '1600', '-Y', '800', '-Width', '300', '-Height', '150')
    try {
      $ptWin = Find-OwnedWindow -Owner $pt -Title 'Z parcial' -TimeoutSec 30
      $ps2 = @($stack[0], $stack[1], $ptWin); Set-TestOrder $ps2
      $z = Test-ZOrder $ps2
      Assert-True (-not $z.Ok) 'recusada (antes da correção, qualquer interseção era aceita)'
      Assert-True (($z.Reasons -join ' ') -like "*'$($ptWin.Label)'*não está inteiramente sobre*") "motivo: $($z.Reasons -join ' | ')"
    } finally { [void](Stop-OwnedProcess -Owner $pt -MainTitle 'Z parcial'); Set-TestOrder $stack }
  }
  Invoke-TestCase 'janela estranha topmost sobre o fundo: 3 tentativas e cancelamento, obstrução identificada' {
    $occ = Start-Fake 'z-obstrucao' 'Z obstrucao' @('-TopMost', '-X', '1460', '-Y', '700', '-Width', '300', '-Height', '150')
    try {
      $occWin = Find-OwnedWindow -Owner $occ -Title 'Z obstrucao' -TimeoutSec 30
      # Pré-condição: a obstrução precisa ser de fato "topmost" (WS_EX_TOPMOST).
      $deadline = [DateTime]::UtcNow.AddSeconds(5)
      while (-not ([PocNative]::Describe($occWin.Hwnd)).TopMost -and [DateTime]::UtcNow -lt $deadline) { Start-Sleep -Milliseconds 100 }
      if (-not ([PocNative]::Describe($occWin.Hwnd)).TopMost) { throw 'INCONCLUSIVO: o Windows não aplicou WS_EX_TOPMOST à janela de obstrução (processo de teste sem primeiro plano)' }
      $sw = [Diagnostics.Stopwatch]::StartNew()
      $ex = Assert-Throws { Set-VerifiedZOrder -Stack $stack -DelayMs 500 } ([PocZOrderException]) '3 tentativas' 'cancelamento'
      $att = @($ex.Data['attempts'])
      Assert-Equal 3 $att.Count 'tentativas registradas'
      foreach ($a in $att) { Assert-True (@($a.obstructions | ForEach-Object { $_.Hwnd }) -contains $occWin.Hwnd) "tentativa $($a.attempt): obstrução artificial identificada pelo HWND" }
      Assert-True ($sw.Elapsed.TotalSeconds -lt 10) "tempo limitado ($([int]$sw.Elapsed.TotalSeconds)s)"
    } finally { [void](Stop-OwnedProcess -Owner $occ -MainTitle 'Z obstrucao') }
  }
  Invoke-TestCase 'ordem impossível de confirmar (sem sobreposição): exatamente 3 tentativas, intervalo limitado e cancelamento' {
    # A janela de topo não se sobrepõe ao fundo: a verificação falha sempre,
    # independentemente das janelas do usuário.
    $far = Start-Fake 'z-distante' 'Z distante' @('-X', '700', '-Y', '420', '-Width', '200', '-Height', '100')
    try {
      $farStack = @($stack[0], $stack[1], (Find-OwnedWindow -Owner $far -Title 'Z distante' -TimeoutSec 30))
      $sw = [Diagnostics.Stopwatch]::StartNew()
      $ex = Assert-Throws { Set-VerifiedZOrder -Stack $farStack -DelayMs 500 } ([PocZOrderException]) '3 tentativas' 'cancelamento'
      $att = @($ex.Data['attempts'])
      Assert-Equal 3 $att.Count 'tentativas registradas'
      Assert-True (@($att | Where-Object { -not $_.ok }).Count -eq 3) 'todas registradas como não confirmadas'
      Assert-True ($att[2].reasons -join ' ' -like '*não está inteiramente sobre*') "motivo: $($att[2].reasons -join ' ')"
      Assert-True ($sw.Elapsed.TotalSeconds -lt 6) "tempo limitado ($([math]::Round($sw.Elapsed.TotalSeconds, 1))s)"
    } finally { [void](Stop-OwnedProcess -Owner $far -MainTitle 'Z distante'); Set-TestOrder $stack }
  }

  Write-Host 'Revalidação das operações nativas (Correção 05)'
  Invoke-TestCase 'identidade modificada antes de uma operação intermediária: operação não executada, sem novas tentativas' {
    Set-TestOrder @($stack[2], $stack[1], $stack[0])   # invertida: o fundo fica abaixo da principal
    if (-not (Test-IsAbove $stack[0].Hwnd $stack[1].Hwnd)) { throw 'INCONCLUSIVO: ordem inicial invertida não estabelecida' }
    $script:ops = New-Object System.Collections.Generic.List[string]
    $hook = { param($op, $n) $script:ops.Add("${n}:$op"); if ($op -eq "PlaceBelow:$($script:stack[1].Label)") { Set-TestTitle $script:stack[1].Hwnd 'Z fundo (alterado)' } }
    try {
      Assert-Throws { Set-VerifiedZOrder -Stack $stack -DelayMs 2000 -TestHook $hook } ([PocIdentityException]) 'título' 'identidade'
    } finally { Set-TestTitle $stack[1].Hwnd 'Z fundo' }
    Assert-Equal "1:Activate,1:RaiseNoActivate,1:PlaceBelow:$($stack[1].Label)" ($script:ops -join ',') 'operações solicitadas (nenhuma depois da alteração)'
    Assert-True (Test-IsAbove $stack[0].Hwnd $stack[1].Hwnd) 'PlaceBelow do fundo não executado (o fundo continua abaixo da principal)'
    Assert-Equal $null (Test-WindowIdentity $stack[1]) 'título restaurado para os testes seguintes'
  }
  Invoke-TestCase 'falha de identidade durante a 2ª tentativa: interrompe sem 3ª tentativa' {
    $far = Start-Fake 'z-distante-2' 'Z distante 2' @('-X', '700', '-Y', '420', '-Width', '200', '-Height', '100')
    try {
      $farWin = Find-OwnedWindow -Owner $far -Title 'Z distante 2' -TimeoutSec 30
      $script:farHwnd = $farWin.Hwnd
      $script:ops = New-Object System.Collections.Generic.List[string]
      $hook = { param($op, $n) $script:ops.Add("${n}:$op"); if ($n -eq 2 -and $op -eq 'Activate') { Set-TestTitle $script:farHwnd 'Z distante 2 (alterada)' } }
      $sw = [Diagnostics.Stopwatch]::StartNew()
      Assert-Throws { Set-VerifiedZOrder -Stack @($stack[0], $stack[1], $farWin) -DelayMs 500 -TestHook $hook } ([PocIdentityException]) '' 'identidade'
      Assert-Equal '2:Activate' $script:ops[-1] 'última operação solicitada'
      Assert-Equal 0 @($script:ops | Where-Object { $_ -like '3:*' }).Count 'nenhuma 3ª tentativa'
      Assert-True ($sw.Elapsed.TotalSeconds -lt 5) "tempo limitado ($([math]::Round($sw.Elapsed.TotalSeconds, 1))s)"
    } finally { [void](Stop-OwnedProcess -Owner $far -MainTitle 'Z distante 2 (alterada)'); Set-TestOrder $stack }
  }
  Invoke-TestCase 'processo encerrado durante a coleta: registrado como término, não como identidade' {
    $short = Start-Fake 'app-curta' 'App curta' @('-X', '1400', '-Y', '380', '-Width', '200', '-Height', '60') -Lifetime 5
    $sw0 = [Diagnostics.Stopwatch]::StartNew()
    $shortWin = Find-OwnedWindow -Owner $short -Title 'App curta' -TimeoutSec 4
    $coll = New-FakeCollector 'coletor-artificial-1' 9000
    $r = Watch-OwnedCollection -Collector $coll -App $short -TimeoutSec 30 -CheckIntervalMs 1000
    Assert-True $short.Process.HasExited 'pré-condição: o app artificial terminou durante a coleta'
    Assert-True $r.appExited 'término registrado'; Assert-Equal 0 $r.exitCode 'coletor terminou normalmente'
    Assert-Equal 'Exited' (Get-OwnedProcessState $short).State 'estado'
    Assert-Throws { Assert-WindowIdentity $shortWin } ([PocProcessExitedException]) 'encerrado' 'revalidação da janela do processo encerrado'
  }
  Invoke-TestCase 'coleta sem tempo para verificar a ordem Z: verificações insuficientes' {
    Assert-StackReady
    $coll = New-FakeCollector 'coletor-artificial-2' 100
    $r = Watch-OwnedCollection -Collector $coll -Stack $stack -TimeoutSec 30 -CheckIntervalMs 4000
    Assert-Equal 0 $r.zChecks 'nenhuma verificação'; Assert-Equal $false $r.zChecksSufficient 'insuficiente'
  }
  Invoke-TestCase 'alteração da ordem Z durante a coleta: violação registrada' {
    Assert-StackReady
    $coll = New-FakeCollector 'coletor-artificial-3' 6000
    $hook = { param($k) if ($k -eq 1) { [void][PocNative]::PlaceBelow($script:stack[2].Hwnd, $script:stack[1].Hwnd); Start-Sleep -Milliseconds 200 } }
    $r = Watch-OwnedCollection -Collector $coll -Stack $stack -TimeoutSec 30 -CheckIntervalMs 1000 -TestHook $hook
    Assert-True ($r.zChecks -ge 3) "verificações: $($r.zChecks)"
    Assert-True ($r.zViolations -ge 1 -and $r.zViolations -lt $r.zChecks) "violações: $($r.zViolations) de $($r.zChecks) (a 1ª verificação era válida)"
    Assert-True ($r.firstViolation -like "*'$($stack[2].Label)' não está acima*") "motivo: $($r.firstViolation)"
    Assert-True $r.zChecksSufficient 'verificações suficientes'
    Set-TestOrder $stack
  }
  Invoke-TestCase 'identidade não confirmada durante a coleta: coletor encerrado e PocIdentityException' {
    Assert-StackReady
    $coll = New-FakeCollector 'coletor-artificial-4' 30000
    $hook = { param($k) if ($k -eq 0) { Set-TestTitle $script:stack[1].Hwnd 'Z fundo (alterado)' } }
    try {
      Assert-Throws { Watch-OwnedCollection -Collector $coll -Stack $stack -TimeoutSec 60 -CheckIntervalMs 1000 -TestHook $hook } ([PocIdentityException]) 'título' 'identidade'
    } finally { Set-TestTitle $stack[1].Hwnd 'Z fundo' }
    Assert-True $coll.Process.HasExited 'coletor encerrado pelo handle próprio'
  }
  Invoke-TestCase 'falha de identidade ou término na ordem Z: sem novas tentativas' {
    # Título alterado: identidade não confirmada.
    Set-TestTitle $stack[1].Hwnd 'Z fundo (alterado)'
    try {
      $sw = [Diagnostics.Stopwatch]::StartNew()
      Assert-Throws { Set-VerifiedZOrder -Stack $stack -DelayMs 2000 } ([PocIdentityException]) '' 'identidade'
      Assert-True ($sw.Elapsed.TotalSeconds -lt 1.5) "sem espera entre tentativas ($($sw.Elapsed.TotalSeconds)s)"
    } finally { Set-TestTitle $stack[1].Hwnd 'Z fundo' }
    # Janela de topo fechada (o processo artificial termina): término, também sem novas tentativas.
    Assert-True (Close-OwnedWindow -Window $stack[2] -TimeoutSec 10) 'janela de topo fechada'
    [void]$stack[2].Owner.Process.WaitForExit(5000)
    $sw = [Diagnostics.Stopwatch]::StartNew()
    Assert-Throws { Set-VerifiedZOrder -Stack $stack -DelayMs 2000 } ([PocProcessExitedException]) '' 'término'
    Assert-True ($sw.Elapsed.TotalSeconds -lt 1.5) "sem espera entre tentativas ($($sw.Elapsed.TotalSeconds)s)"
  }

  Invoke-TestCase 'nenhuma isca recebeu WM_CLOSE em todo o teste' {
    foreach ($d in $decoys + @($similarOnly, $twoWindows, $renamed, $pidReuse, $disc)) {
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
