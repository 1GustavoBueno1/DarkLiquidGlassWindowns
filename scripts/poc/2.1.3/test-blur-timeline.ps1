<#
.SYNOPSIS
  Regressao da linha do tempo do desfoque e da regra do modo None (revisao do Codex).
   - item 7 da fase 3: "desfoque completo em ate 500 ms" nao pode ser satisfeito quando o
     desfoque nunca se mantem;
   - B1.2: o inicio do desfoque nao pode ser aceito por uma TINTA (que reduz o contraste das tres
     faixas na mesma proporcao). Sequencia do Codex: 1 s de tinta e depois Acrylic deve reportar
     o inicio real (~1 s) e reprovar o limite de 500 ms;
   - B1.2 (identidade): o criterio por quadro NAO distingue desfoque de uma imagem comum (um degrade suave passa). O
     inicio do desfoque so vale com a identidade da lab (HWND) confirmada em CADA quadro usado; qualquer quadro com outra
     janela na regiao, ou sem a amostragem, e Inconclusivo (REGIAO-COBERTA-NA-LINHA-DO-TEMPO). Caso do Codex: janela
     propria opaca cobrindo a regiao por ~1,5 s com a lab em primeiro plano aprovava o inicio em 0 ms;
   - None: qualquer quadro com o PID do app em primeiro plano (90 de 660 na sequencia do Codex)
     torna o resultado Inconclusivo, ate se o app tinha o foco ANTES da confirmacao.
  Casos sinteticos e dados REAIS versionados. Codigo de saida: 0 = aprovado; 1 = falhou.
#>
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'BlurTimeline.ps1')
$data = Join-Path $PSScriptRoot '..\..\..\docs\poc\2.1.3-dados\execucao-2026-12-15'
$fail = 0
function Assert-Case([string]$Name, $Actual, [string]$Expect) {
  # $Expect: 'null', 'ate:<segundos>' ou 'entre:<min>:<max>'
  $ok = if ($Expect -eq 'null') { $null -eq $Actual }
        elseif ($Expect.StartsWith('entre:')) { $p = $Expect.Split(':'); $null -ne $Actual -and $Actual -ge [double]$p[1] -and $Actual -le [double]$p[2] }
        else { $null -ne $Actual -and $Actual -le [double]($Expect.Substring(4)) }
  if (-not $ok) { $script:fail++ }
  Write-Host ('  [{0}] {1}: obtido {2}, esperado {3}' -f $(if ($ok) { 'OK ' } else { 'ERRO' }), $Name, $(if ($null -eq $Actual) { 'null (nunca)' } else { '{0:N3} s' -f $Actual }), $Expect)
}
function Assert-True([string]$Name, [bool]$Cond, [string]$Info) {
  if (-not $Cond) { $script:fail++ }
  Write-Host ('  [{0}] {1}: {2}' -f $(if ($Cond) { 'OK ' } else { 'ERRO' }), $Name, $Info)
}
# Quadros legados (so contraste medio): usados com -Legacy nos dados historicos e para MOSTRAR o defeito antigo.
function New-Frames([double[]]$Contrast, [double]$Dt = 0.005) {
  for ($i = 0; $i -lt $Contrast.Count; $i++) { [pscustomobject]@{ T = 10 + $i * $Dt; Visible = $true; Contrast = $Contrast[$i] } }
}
# Quadros com as razoes por faixa (contraste da faixa / referencia). Spec: @(@(fina, grossa, n), ...) em sequencia.
$ref = 61.2   # contraste medio da referencia (as tres faixas juntas)
function New-BandFrames($Spec, [double]$Dt = 0.005) {
  $t = 10.0
  foreach ($seg in $Spec) {
    for ($k = 0; $k -lt $seg[2]; $k++) {
      # o contraste medio e a media ponderada tipica (4 px domina): so para o caminho legado
      [pscustomobject]@{ T = $t; Visible = $true; FineRatio = [double]$seg[0]; CoarseRatio = [double]$seg[1]; Contrast = $ref * (0.7 * $seg[0] + 0.3 * $seg[1]) }
      $t += $Dt
    }
  }
}
function Read-Frames([string]$Csv) {
  $inv = [Globalization.CultureInfo]::InvariantCulture
  Import-Csv -LiteralPath $Csv | ForEach-Object {
    [pscustomobject]@{ T = [double]::Parse(($_.t -replace ',', '.'), $inv); Visible = ($_.lab_visivel -eq '1'); Contrast = [double]::Parse(($_.contraste -replace ',', '.'), $inv) }
  }
}
$thr = 30.6   # 50% da media de contraste da referencia (61,2); so no caminho legado

Write-Host 'Regressao: onset do desfoque sustentado (caminho legado, so contraste medio; dados historicos)'
$ramp = @(60..2 | ForEach-Object { [double]$_ }) + @(1..100 | ForEach-Object { 1.2 })
Assert-Case 'rampa que se mantem' (Get-BlurOnset (New-Frames $ramp) -Threshold $thr -Legacy) 'ate:0.4'
$vanish = @(60..20 | ForEach-Object { [double]$_ }) + @(1..200 | ForEach-Object { 60.0 })
Assert-Case 'rampa que some (transitoria)' (Get-BlurOnset (New-Frames $vanish) -Threshold $thr -Legacy) 'null'
Assert-Case 'nunca desfoca' (Get-BlurOnset (New-Frames @(1..200 | ForEach-Object { 60.0 })) -Threshold $thr -Legacy) 'null'
$osc = @(1..200 | ForEach-Object { if ($_ % 2) { 5.0 } else { 60.0 } })
Assert-Case 'oscila (nao se mantem)' (Get-BlurOnset (New-Frames $osc) -Threshold $thr -Legacy) 'null'
Assert-Case 'sem quadros visiveis' (Get-BlurOnset @([pscustomobject]@{ T = 1; Visible = $false; Contrast = 1 }) -Threshold $thr -Legacy) 'null'
Assert-Case 'REAL px9-final (desfoque mantido)' (Get-BlurOnset (Read-Frames (Join-Path $data 'px9-final\fase2-quadros.csv')) -Threshold $thr -Legacy) 'ate:0.5'
foreach ($n in 'sem-ttb-other-1', 'sem-ttb-other-2') {
  Assert-Case "REAL $n (desfoca ~100 ms e some)" (Get-BlurOnset (Read-Frames (Join-Path $data "$n\fase2-quadros.csv")) -Threshold $thr -Legacy) 'null'
}

Write-Host 'B1.2: o inicio nao pode ser aceito por uma tinta (criterio por quadro: fina <= 0,5 x grossa e grossa >= 2%)'
# Tinta 60%: as tres faixas a 40% (fina = grossa). Acrylic real medido: fina 0,9%, grossa 8,2% (a 32 px e o granulado).
$tint = @(0.4, 0.4); $acr = @(0.009, 0.082)
$seq = New-BandFrames @(@($tint[0], $tint[1], 200), @($acr[0], $acr[1], 200))   # 1 s de tinta, depois Acrylic
$onsetNew = Get-BlurOnset $seq
Assert-Case 'CODEX: 1 s de tinta e depois Acrylic reporta o inicio real' $onsetNew 'entre:0.95:1.05'
Assert-True 'CODEX: reprova o limite de 500 ms' (-not ($null -ne $onsetNew -and $onsetNew -le 0.5)) ('inicio {0:N3} s > 0,5 s' -f $onsetNew)
$seqOld = @($seq | Select-Object T, Visible, Contrast)   # so o contraste medio, como antes
$onsetOld = Get-BlurOnset $seqOld -Threshold ($ref * 0.5) -Legacy
Write-Host ('      (criterio ANTIGO sobre os mesmos quadros: {0:N3} s; a tinta ja contava como desfoque)' -f $onsetOld)
Assert-True 'o criterio antigo aprovaria a sequencia (regressao real)' ($null -ne $onsetOld -and $onsetOld -le 0.5) ('{0:N3} s <= 0,5 s' -f $onsetOld)
Assert-Case 'tinta permanente nunca e desfoque' (Get-BlurOnset (New-BandFrames @(,@($tint[0], $tint[1], 300)))) 'null'
Assert-Case 'tinta 90% permanente nunca e desfoque' (Get-BlurOnset (New-BandFrames @(,@(0.1, 0.1, 300)))) 'null'
Assert-Case 'sem efeito nunca e desfoque' (Get-BlurOnset (New-BandFrames @(,@(1.0, 1.0, 300)))) 'null'
Assert-Case 'janela opaca (grossa < 2%) nao e desfoque' (Get-BlurOnset (New-BandFrames @(,@(0.0, 0.005, 300)))) 'null'
Assert-Case 'Acrylic desde o primeiro quadro' (Get-BlurOnset (New-BandFrames @(,@($acr[0], $acr[1], 300)))) 'ate:0.001'
Assert-Case 'Acrylic que volta a tinta no fim nao se mantem' (Get-BlurOnset (New-BandFrames @(@($acr[0], $acr[1], 200), @($tint[0], $tint[1], 40)))) 'null'
$threw = $false; try { [void](Get-BlurOnset (New-Frames $ramp) -Threshold $thr) } catch { $threw = $true }
Assert-True 'quadros sem faixas nao caem em silencio no criterio antigo' $threw 'Get-BlurOnset sem -Legacy e sem FineRatio/CoarseRatio lanca erro'

Write-Host 'B1.2: identidade da lab (HWND) em cada quadro usado; cobertura na linha do tempo = Inconclusivo'
$lab = [int64]0x440582; $cover = [int64]0x9A0001; $coverPid = [uint32]5150
$bdH = [int64]0x1902F2   # HWND do fundo de teste (validado no teste ao vivo); a lab tem de precede-lo na ordem Z
$nPts = 54   # 27 pontos x (antes, depois), como o recorder
function New-IdFrames($Spec, [double]$Dt = 0.005) {
  # Spec: @(@(fina, grossa, n, hwnd[, nForaDeN]), ...). hwnd = quem esta na regiao (todos os pontos); nFora = quantas leituras de fora.
  $t = 10.0
  foreach ($seg in $Spec) {
    for ($k = 0; $k -lt $seg[2]; $k++) {
      $roots = @(1..$nPts | ForEach-Object { $lab }); $pids = @(1..$nPts | ForEach-Object { [uint32]999 })
      if ($seg[3] -ne $lab) { $n = if ($seg.Count -gt 4) { $seg[4] } else { $nPts }; for ($j = 0; $j -lt $n; $j++) { $roots[$j] = [int64]$seg[3]; $pids[$j] = $coverPid } }
      $zl = [object[]]@([pscustomobject]@{ Hwnd = $lab; Pid = [uint32]999; Cls = 'Tauri Window' }, [pscustomobject]@{ Hwnd = $bdH; Pid = [uint32]777; Cls = 'WindowsForms10.Window.8.app' })   # ordem Z limpa: lab e logo abaixo o fundo
      [pscustomobject]@{ T = $t; Visible = $true; FineRatio = [double]$seg[0]; CoarseRatio = [double]$seg[1]; Contrast = 1.0; Roots = [int64[]]$roots; RootPids = [uint32[]]$pids; ZBefore = $zl; ZAfter = $zl }
      $t += $Dt
    }
  }
}
# Recorte suave (degrade ~0,8 nivel/px): fina = 0,8/127,5, grossa = 0,8/15,9. Passa o criterio por quadro SEM desfoque nenhum.
$smooth = @((0.8 / 127.5), (0.8 / 15.9))
Assert-True 'LIMITE: um degrade suave (imagem comum) PASSA o criterio por quadro' (Test-BlurFrame ([pscustomobject]@{ FineRatio = $smooth[0]; CoarseRatio = $smooth[1] })) ('fina {0:P2}, grossa {1:P2}: o criterio sozinho nao prova desfoque' -f $smooth[0], $smooth[1])
Assert-True 'LIMITE: um degrade muito suave (0,2 nivel/px, grossa < 2%) nao passa' (-not (Test-BlurFrame ([pscustomobject]@{ FineRatio = 0.2 / 127.5; CoarseRatio = 0.2 / 15.9 }))) 'grossa 1,26% < 2%'
# Caso do Codex: 1,5 s (300 quadros) de janela propria opaca com recorte suave, depois o Acrylic real.
$codex = @(New-IdFrames @(@($smooth[0], $smooth[1], 300, $cover), @($acr[0], $acr[1], 200, $lab)))
$onsetCodex = Get-BlurOnset $codex
Write-Host ('      (so o criterio por quadro, como antes: inicio {0:N3} s; o desfoque real so comecou em 1,500 s)' -f $onsetCodex)
Assert-True 'CODEX: sem identidade, o criterio por quadro aprovaria o inicio em ~0 ms (regressao real)' ($null -ne $onsetCodex -and $onsetCodex -le 0.001) ('{0:N3} s' -f $onsetCodex)
$cv = Test-TimelineCoverage $codex $lab -BackdropHwnd $bdH
Assert-True 'CODEX: janela propria cobrindo a regiao por 1,5 s = violacao (Inconclusivo)' ($cv.Violation -and $cv.AffectedFrames -eq 300 -and $cv.Checked -eq 500) ('{0} de {1} quadros afetados' -f $cv.AffectedFrames, $cv.Checked)
Assert-True 'CODEX: informa o HWND e o PID de quem cobriu' ($cv.Foreign.Count -eq 1 -and $cv.Foreign[0].Hwnd -eq $cover -and $cv.Foreign[0].Pid -eq $coverPid -and $cv.Foreign[0].Frames -eq 300) ('HWND 0x{0:X}, PID {1}, {2} quadros, T={3:N3}..{4:N3} s' -f $cv.Foreign[0].Hwnd, $cv.Foreign[0].Pid, $cv.Foreign[0].Frames, $cv.Foreign[0].FirstT, $cv.Foreign[0].LastT)
$clean = @(New-IdFrames @(, @($acr[0], $acr[1], 300, $lab)))
$cc = Test-TimelineCoverage $clean $lab -BackdropHwnd $bdH
Assert-True 'Acrylic real so com a lab na regiao: sem violacao' ((-not $cc.Violation) -and $cc.Checked -eq 300 -and @($clean[0].Roots).Count -eq 54) ('{0} quadros verificados, 54 leituras cada' -f $cc.Checked)
Assert-True 'um unico quadro coberto basta' ((Test-TimelineCoverage @(New-IdFrames @(@($acr[0], $acr[1], 299, $lab), @($acr[0], $acr[1], 1, $cover), @($acr[0], $acr[1], 300, $lab))) $lab -BackdropHwnd $bdH).AffectedFrames -eq 1) '1 de 600'
Assert-True 'uma unica leitura (1 de 54) de outra janela basta' ((Test-TimelineCoverage @(New-IdFrames @(@($acr[0], $acr[1], 10, $lab), @($acr[0], $acr[1], 1, $cover, 1))) $lab -BackdropHwnd $bdH).Violation) '1 leitura de fora'
Assert-True 'nenhuma janela no ponto (HWND 0) tambem e violacao' ((Test-TimelineCoverage @(New-IdFrames @(, @($acr[0], $acr[1], 5, [int64]0, 3))) $lab -BackdropHwnd $bdH).Violation) 'HWND 0'
$old = @(New-BandFrames @(,@($acr[0], $acr[1], 50)))   # sem Roots: dado antigo/sem a amostragem
$ov = Test-TimelineCoverage $old $lab -BackdropHwnd $bdH
Assert-True 'dado sem amostragem de HWND (antigo) nao e aceito: falha fechada' ($ov.Violation -and $ov.Unidentified -eq 50) ('{0} quadros sem Roots' -f $ov.Unidentified)
$pre = @(New-IdFrames @(, @(1.0, 1.0, 100, $cover))) | ForEach-Object { $_.Visible = $false; $_ }
Assert-True 'quadros ainda sem a lab visivel nao entram (nao sao usados no inicio)' ($pre.Count -eq 100 -and (-not (Test-TimelineCoverage $pre $lab -BackdropHwnd $bdH).Violation)) '100 quadros invisiveis com outra janela'
$other = [int64]0x7B0002
$mix = @(New-IdFrames @(@($acr[0], $acr[1], 40, $lab), @($acr[0], $acr[1], 7, $other), @($acr[0], $acr[1], 20, $cover)))
$mv = Test-TimelineCoverage $mix $lab -BackdropHwnd $bdH
Assert-True 'varias janelas: cada HWND/PID e informado' ($mv.Foreign.Count -eq 2 -and $mv.AffectedFrames -eq 27) (($mv.Foreign | ForEach-Object { '0x{0:X}: {1}' -f $_.Hwnd, $_.Frames }) -join '; ')

Write-Host 'Ordem Z (click-through): janelas visiveis ACIMA da lab que cruzam a regiao, inclusive WS_EX_TRANSPARENT'
function New-ZEntry([int64]$H, [uint32]$ProcId, [string]$Cls) { [pscustomobject]@{ Hwnd = $H; Pid = $ProcId; Cls = $Cls; Ex = [uint32]0; L = 0; T = 0; R = 1; B = 1 } }
$zLab = New-ZEntry $lab 999 'Tauri Window'; $zBg = New-ZEntry ([int64]0x1902F2) 777 'WindowsForms10.Window.8.app'
$zOver = New-ZEntry ([int64]0x8F0001) 4321 'WindowsForms10.Window.8.app.0.click'; $zTray = New-ZEntry ([int64]131216) 10620 'Shell_TrayWnd'
function New-ZFrames([int]$N, $Above, $Below, [int]$AboveFrom = 0, [int]$AboveTo = 1000000) {
  # N quadros, lab so nas leituras do WindowFromPoint (Roots), com a lista da ordem Z (topo -> fundo). Above = janelas acima da lab.
  $fr = @(New-IdFrames @(, @($acr[0], $acr[1], $N, $lab)))
  for ($i = 0; $i -lt $fr.Count; $i++) {
    $up = if ($i -ge $AboveFrom -and $i -le $AboveTo) { @($Above) } else { @() }
    $z = @($up) + @($zLab) + @($Below)
    $fr[$i] | Add-Member -NotePropertyName ZBefore -NotePropertyValue ([object[]]$z) -Force
    $fr[$i] | Add-Member -NotePropertyName ZAfter -NotePropertyValue ([object[]]$z) -Force
  }
  $fr
}
$clean = @(New-ZFrames 100 @() @($zBg))
Assert-True 'ordem Z limpa (so o fundo ABAIXO da lab): sem violacao' (-not (Test-TimelineCoverage $clean $lab -BackdropHwnd $bdH).Violation) '100 quadros'
$ct = Test-TimelineCoverage @(New-ZFrames 300 @($zOver) @($zBg)) $lab -BackdropHwnd $bdH
Assert-True 'CLICK-THROUGH: o WindowFromPoint diz "so a lab" (54 leituras) e mesmo assim a ordem Z acusa' ($ct.Violation -and $ct.AffectedFrames -eq 300 -and $ct.Foreign.Count -eq 1) ('{0} de {1} quadros' -f $ct.AffectedFrames, $ct.Checked)
Assert-True 'CLICK-THROUGH: informa HWND, PID, classe e a origem (ordem Z)' ($ct.Foreign.Count -eq 1 -and $ct.Foreign[0].Hwnd -eq 0x8F0001 -and $ct.Foreign[0].Pid -eq 4321 -and $ct.Foreign[0].Class -like '*click*' -and ($ct.Foreign[0].Sources -join ',') -eq 'ordem-Z') ($ct.Foreign | ForEach-Object { '0x{0:X} pid {1} classe {2} fonte {3}' -f $_.Hwnd, $_.Pid, $_.Class, ($_.Sources -join ',') })
$part = Test-TimelineCoverage @(New-ZFrames 500 @($zOver) @($zBg) 100 399) $lab -BackdropHwnd $bdH
Assert-True 'intervalo afetado (quadros 100..399 de 500)' ($part.AffectedFrames -eq 300 -and $part.FirstT -lt $part.LastT -and [math]::Abs(($part.LastT - $part.FirstT) - 1.495) -lt 0.01) ('T={0:N3}..{1:N3} s' -f $part.FirstT, $part.LastT)
$below = Test-TimelineCoverage @(New-ZFrames 100 @() @($zBg, $zOver)) $lab -BackdropHwnd $bdH
Assert-True 'janela ABAIXO do fundo de teste (mesmo cruzando a regiao) nao e cobertura' (-not $below.Violation) 'abaixo do fundo na ordem Z'
$fr1 = @(New-ZFrames 50 @() @($zBg)); $fr1[20].ZAfter = [object[]]@($zOver, $zLab, $zBg)
Assert-True 'cobertura so na leitura DEPOIS da captura de um quadro: acusa' ((Test-TimelineCoverage $fr1 $lab -BackdropHwnd $bdH).AffectedFrames -eq 1) '1 de 50'
$fr2 = @(New-ZFrames 50 @() @($zBg)); $fr2[7].ZBefore = [object[]]@($zOver, $zLab)
Assert-True 'cobertura so na leitura ANTES da captura de um quadro: acusa' ((Test-TimelineCoverage $fr2 $lab -BackdropHwnd $bdH).AffectedFrames -eq 1) '1 de 50'
$tray = Test-TimelineCoverage @(New-ZFrames 80 @($zTray) @($zBg)) $lab -BackdropHwnd $bdH
Assert-True 'BARRA DE TAREFAS cruzando a regiao e cobertura (classe Shell_TrayWnd informada)' ($tray.Violation -and $tray.Foreign[0].Class -eq 'Shell_TrayWnd') ('classe {0}' -f $tray.Foreign[0].Class)
$noTray = Test-TimelineCoverage @(New-ZFrames 80 @() @($zBg)) $lab -BackdropHwnd $bdH
Assert-True 'BARRA DE TAREFAS que NAO cruza a regiao nao aparece na lista (filtrada na origem) e nao e cobertura' (-not $noTray.Violation) 'lista sem a barra'
$miss = @(New-ZFrames 10 @() @($zBg)); foreach ($f in $miss) { $f.ZBefore = [object[]]@($zBg); $f.ZAfter = [object[]]@($zBg) }
$mz = Test-TimelineCoverage $miss $lab -BackdropHwnd $bdH
Assert-True 'lab AUSENTE da ordem Z num quadro visivel: nao confiavel (falha fechada), contado a parte' ($mz.Violation -and $mz.LabMissingFrames -eq 10) ('{0} quadros sem a lab na lista' -f $mz.LabMissingFrames)
$noZ = @(New-IdFrames @(, @($acr[0], $acr[1], 20, $lab)))
foreach ($f in $noZ) { foreach ($pn in 'ZBefore', 'ZAfter') { if ($f.PSObject.Properties[$pn]) { $f.PSObject.Properties.Remove($pn) } } }
$nz = Test-TimelineCoverage $noZ $lab -BackdropHwnd $bdH
Assert-True 'quadros SEM a amostragem de ordem Z (dado antigo) nao sao aceitos: falha fechada' ($nz.Violation -and $nz.ZUnidentified -eq 20) ('{0} quadros' -f $nz.ZUnidentified)
Assert-True 'com -SkipZOrder (dado historico, declarado) so vale o WindowFromPoint' (-not (Test-TimelineCoverage $noZ $lab -SkipZOrder).Violation) 'explicito'
$both = @(New-ZFrames 30 @($zOver) @($zBg)); foreach ($f in $both) { $f.Roots = [int64[]]@(1..54 | ForEach-Object { if ($_ -le 3) { [int64]0x8F0001 } else { $lab } }); $f.RootPids = [uint32[]]@(1..54 | ForEach-Object { [uint32]4321 }) }
$bt = Test-TimelineCoverage $both $lab -BackdropHwnd $bdH
Assert-True 'mesma janela vista pelas duas fontes: UMA entrada com as duas origens' ($bt.Foreign.Count -eq 1 -and ($bt.Foreign[0].Sources -join ',') -eq 'WindowFromPoint,ordem-Z' -and $bt.Foreign[0].Frames -eq 30) (($bt.Foreign | ForEach-Object { $_.Sources -join '+' }) -join ';')

Write-Host 'Janela ENTRE a lab e o fundo de teste: a lab tem de preceder o fundo sem NENHUMA janela intermediaria cruzando a regiao'
$zWall = New-ZEntry ([int64]0x7A0010) 5555 'WindowsForms10.Window.8.app.0.papel'
$btw = Test-TimelineCoverage @(New-ZFrames 200 @() @($zWall, $zBg)) $lab -BackdropHwnd $bdH
Assert-True 'CODEX: papel de parede ENTRE a lab TOPMOST e o fundo = violacao' ($btw.Violation -and $btw.AffectedFrames -eq 200 -and $btw.BetweenFrames -eq 200) ('{0} de {1} quadros; entre: {2}' -f $btw.AffectedFrames, $btw.Checked, $btw.BetweenFrames)
Assert-True 'CODEX: informa HWND, PID, classe e a origem "entre lab e fundo"' ($btw.Foreign.Count -eq 1 -and $btw.Foreign[0].Hwnd -eq 0x7A0010 -and $btw.Foreign[0].Pid -eq 5555 -and $btw.Foreign[0].Class -like '*papel*' -and (@($btw.Foreign[0].Sources) -contains 'entre-lab-e-fundo')) (($btw.Foreign | ForEach-Object { '0x{0:X} pid {1} {2} [{3}]' -f $_.Hwnd, $_.Pid, $_.Class, ($_.Sources -join ',') }) -join '; ')
$fb = @(New-ZFrames 60 @() @($zBg)); $fb[30].ZAfter = [object[]]@($zLab, $zWall, $zBg)
Assert-True 'janela entre lab e fundo so na leitura DEPOIS de um quadro: acusa 1' ((Test-TimelineCoverage $fb $lab -BackdropHwnd $bdH).AffectedFrames -eq 1) '1 de 60'
$nb = @(New-ZFrames 40 @() @()); 
$nbr = Test-TimelineCoverage $nb $lab -BackdropHwnd $bdH
Assert-True 'fundo AUSENTE da ordem Z: nao confiavel (falha fechada)' ($nbr.Violation -and $nbr.BackdropMissingFrames -eq 40) ('{0} quadros' -f $nbr.BackdropMissingFrames)
$inv = @(New-ZFrames 40 @() @()); foreach ($f in $inv) { $f.ZBefore = [object[]]@($zBg, $zLab); $f.ZAfter = [object[]]@($zBg, $zLab) }
$invr = Test-TimelineCoverage $inv $lab -BackdropHwnd $bdH
Assert-True 'fundo ACIMA da lab (ordem invertida): violacao' ($invr.Violation -and $invr.BackdropMissingFrames -eq 0 -and $invr.AffectedFrames -eq 40) ('{0} quadros' -f $invr.AffectedFrames)
$nobd = Test-TimelineCoverage @(New-ZFrames 30 @() @($zBg)) $lab
Assert-True 'HWND do fundo NAO informado ao verificador: falha fechada' ($nobd.Violation -and $nobd.BackdropMissingFrames -eq 30) ('{0} quadros' -f $nobd.BackdropMissingFrames)
$okbd = Test-TimelineCoverage @(New-ZFrames 30 @() @($zBg, $zOver)) $lab -BackdropHwnd $bdH
Assert-True 'CONTROLE: lab, fundo e outra janela ABAIXO do fundo: sem violacao' (-not $okbd.Violation) 'ordem certa'
Assert-True 'com -SkipBackdropOrder (dado sem o fundo, declarado) so valem as janelas ACIMA da lab' (-not (Test-TimelineCoverage @(New-ZFrames 30 @() @()) $lab -SkipBackdropOrder).Violation) 'explicito'

Write-Host 'Test-ZStack (assinatura): uma leitura de SampleZ, a lab precede o fundo sem nada no meio e nada acima'
$s0 = Test-ZStack @($zLab, $zBg, $zOver) $lab $bdH
Assert-True 'pilha limpa (lab, fundo, abaixo): ok' (-not $s0.Violation) 'ok'
$s1 = Test-ZStack @($zOver, $zLab, $zBg) $lab $bdH
Assert-True 'click-through ACIMA da lab: violacao' ($s1.Violation -and @($s1.Above).Count -eq 1 -and $s1.Above[0].Hwnd -eq 0x8F0001) ('acima: 0x{0:X}' -f $s1.Above[0].Hwnd)
$s2 = Test-ZStack @($zLab, $zWall, $zBg) $lab $bdH
Assert-True 'janela ENTRE lab e fundo: violacao' ($s2.Violation -and @($s2.Between).Count -eq 1 -and $s2.Between[0].Hwnd -eq 0x7A0010) ('entre: 0x{0:X}' -f $s2.Between[0].Hwnd)
Assert-True 'lab ausente: violacao' ((Test-ZStack @($zBg) $lab $bdH).LabMissing) 'lab'
Assert-True 'fundo ausente: violacao' ((Test-ZStack @($zLab) $lab $bdH).BackdropMissing) 'fundo'
Assert-True 'fundo acima da lab: violacao' ((Test-ZStack @($zBg, $zLab) $lab $bdH).Violation) 'ordem'
Assert-True 'HWND do fundo 0 (nao informado): violacao' ((Test-ZStack @($zLab, $zBg) $lab 0).Violation) 'fundo 0'
Assert-True 'lista vazia: violacao' ((Test-ZStack @() $lab $bdH).Violation) 'vazia'
# Revisao adversarial: casos de borda
Assert-True 'fundo com o MESMO HWND da lab (erro de quem chama): violacao, nunca aprovacao vazia' ((Test-ZStack @($zLab, $zOver) $lab $lab).Violation) 'BackdropHwnd = LabHwnd'
$fbB = @(New-ZFrames 60 @() @($zBg)); $fbB[12].ZBefore = [object[]]@($zLab, $zWall, $zBg)
Assert-True 'janela entre lab e fundo so na leitura ANTES de um quadro: acusa 1' ((Test-TimelineCoverage $fbB $lab -BackdropHwnd $bdH).AffectedFrames -eq 1) '1 de 60'
$dup = Test-ZStack @($zLab, $zWall, $zLab, $zBg) $lab $bdH
Assert-True 'HWND da lab repetido na lista: a primeira ocorrencia vale e a janela no meio e acusada' ($dup.Violation -and @($dup.Between | Where-Object { $_.Hwnd -eq 0x7A0010 }).Count -eq 1) 'lab repetida'
$one = Test-ZStack @($zLab) $lab $bdH
Assert-True 'lista com UM elemento (so a lab): fundo ausente' ($one.Violation -and $one.BackdropMissing) 'um elemento'

# Dados REAIS (correcao-3): o caso do Codex executado ao vivo, uma execucao limpa e o limite do metodo. O CSV traz, por quadro, quantas
# das 54 leituras NAO eram a lab (leituras_fora_da_lab), e o primeiro HWND/PID de fora; os Roots sao reconstruidos a partir disso.
function Read-IdFrames([string]$Dir) {
  $inv = [Globalization.CultureInfo]::InvariantCulture
  $res = Get-Content -LiteralPath (Join-Path $Dir 'result.json') -Raw -Encoding UTF8 | ConvertFrom-Json
  $labH = [Convert]::ToInt64(([string]$res.timelineCoverage.labHwnd).Substring(2), 16)
  Import-Csv -LiteralPath (Join-Path $Dir 'fase2-quadros.csv') | ForEach-Object {
    $n = [int]$_.leituras_fora_da_lab
    $roots = @(1..54 | ForEach-Object { $labH }); $pids = @(1..54 | ForEach-Object { [uint32]0 })
    for ($j = 0; $j -lt [math]::Max($n, 0); $j++) { $roots[$j] = [int64]$_.hwnd_fora; $pids[$j] = [uint32]$_.pid_fora }
    $o = [pscustomobject]@{ T = [double]::Parse(($_.t -replace ',', '.'), $inv); Visible = ($_.lab_visivel -eq '1'); FineRatio = [double]::Parse(($_.razao_fina -replace ',', '.'), $inv); CoarseRatio = [double]::Parse(($_.razao_grossa -replace ',', '.'), $inv); Contrast = 1.0; Roots = [int64[]]$roots; RootPids = [uint32[]]$pids; Fora = $n }
    # Ordem Z reconstruida do CSV (so existe a partir de correcao-4): z_intrusos = quantas janelas acima da lab (-1 = nao amostrado);
    # o CSV guarda so a PRIMEIRA (z_hwnd/z_pid/z_classe), entao a lista e [intruso, lab].
    if ($null -ne $_.PSObject.Properties['z_intrusos'] -and [int]$_.z_intrusos -ge 0) {
      $zl = New-Object System.Collections.ArrayList
      if ([int]$_.z_intrusos -gt 0) { [void]$zl.Add([pscustomobject]@{ Hwnd = [int64]$_.z_hwnd; Pid = [uint32]$_.z_pid; Cls = [string]$_.z_classe }) }
      if ([int]$_.z_lab_ausente -eq 0) { [void]$zl.Add([pscustomobject]@{ Hwnd = $labH; Pid = [uint32]0; Cls = 'lab' }) }
      # A partir de correcao-5 o CSV traz tambem a janela ENTRE a lab e o fundo (a primeira) e se o fundo estava na lista.
      if ($null -ne $_.PSObject.Properties['z_entre'] -and $null -ne $res.PSObject.Properties['backdropHwnd']) {
        if ([int]$_.z_entre -gt 0) { [void]$zl.Add([pscustomobject]@{ Hwnd = [int64]$_.z_entre_hwnd; Pid = [uint32]$_.z_entre_pid; Cls = [string]$_.z_entre_classe }) }
        if ([int]$_.z_fundo_ausente -eq 0) { [void]$zl.Add([pscustomobject]@{ Hwnd = [Convert]::ToInt64(([string]$res.backdropHwnd).Substring(2), 16); Pid = [uint32]0; Cls = 'fundo' }) }
      }
      $o | Add-Member -NotePropertyName ZBefore -NotePropertyValue ([object[]]$zl.ToArray()) -Force; $o | Add-Member -NotePropertyName ZAfter -NotePropertyValue ([object[]]$zl.ToArray()) -Force
    }
    $o
  }
}
$ev = Join-Path $PSScriptRoot '..\..\..\docs\poc\2.1.3-dados\correcao-3'
$codexReal = @(Read-IdFrames (Join-Path $ev 'Falha-CoberturaNaLinhaDoTempo'))
$visR = @($codexReal | Where-Object { $_.Visible })
$onsetR = Get-BlurOnset $visR
Assert-True 'REAL (Codex, ao vivo): so o criterio por quadro aprovaria o inicio em poucos ms' ($visR.Count -gt 400 -and $null -ne $onsetR -and $onsetR -le 0.5) ('{0} quadros visiveis; inicio {1:N3} s <= 0,5 s (o desfoque real so comecou depois da cobertura)' -f $visR.Count, $onsetR)
$cvR = Test-TimelineCoverage $codexReal ([int64]((Get-Content -LiteralPath (Join-Path $ev 'Falha-CoberturaNaLinhaDoTempo\result.json') -Raw -Encoding UTF8 | ConvertFrom-Json).timelineCoverage.labHwnd.Substring(2) | ForEach-Object { [Convert]::ToInt64($_, 16) })) -SkipZOrder   # dados da rodada anterior: sem ordem Z (declarado)
$nFora = @($visR | Where-Object { $_.Fora -gt 0 }).Count
Assert-True 'REAL (Codex, ao vivo): a cobertura e detectada pelo HWND (Inconclusivo)' ($cvR.Violation -and $cvR.AffectedFrames -eq $nFora -and $nFora -gt 200 -and $cvR.Foreign.Count -eq 1) ('{0} de {1} quadros; HWND 0x{2:X}, PID {3}' -f $cvR.AffectedFrames, $cvR.Checked, $cvR.Foreign[0].Hwnd, $cvR.Foreign[0].Pid)
$cleanDir = Join-Path $ev 'Lab'
$cleanR = @(Read-IdFrames $cleanDir)
$labClean = [Convert]::ToInt64(([string]((Get-Content -LiteralPath (Join-Path $cleanDir 'result.json') -Raw -Encoding UTF8 | ConvertFrom-Json).timelineCoverage.labHwnd)).Substring(2), 16)
$cvC = Test-TimelineCoverage $cleanR $labClean -SkipZOrder
Assert-True 'REAL (execucao Lab, sem falha): 0 quadros com outra janela' ((-not $cvC.Violation) -and $cvC.Checked -gt 400) ('{0} quadros visiveis verificados' -f $cvC.Checked)
$ctDir = Join-Path $ev 'Falha-CoberturaAoMouseTransparente'
$ctR = @(Read-IdFrames $ctDir)
$labCt = [Convert]::ToInt64(([string]((Get-Content -LiteralPath (Join-Path $ctDir 'result.json') -Raw -Encoding UTF8 | ConvertFrom-Json).timelineCoverage.labHwnd)).Substring(2), 16)
$cvT = Test-TimelineCoverage $ctR $labCt -SkipZOrder
$onsetT = Get-BlurOnset @($ctR | Where-Object { $_.Visible })
Assert-True 'LIMITE (documentado): cobertura WS_EX_TRANSPARENT NAO e detectada pelo HWND (WindowFromPoint a ignora)' ((-not $cvT.Violation) -and $cvT.Checked -gt 400 -and $null -ne $onsetT -and $onsetT -le 0.5) ('0 quadros afetados de {0}; inicio {1:N3} s: um falso "<= 500 ms" que este metodo nao evita' -f $cvT.Checked, $onsetT)

# Dados REAIS com ordem Z (correcao-4): o que o WindowFromPoint nao via.
$ev4 = Join-Path $PSScriptRoot '..\..\..\docs\poc\2.1.3-dados\correcao-4'
function Get-Lab4([string]$Name) { [Convert]::ToInt64(([string]((Get-Content -LiteralPath (Join-Path $ev4 "$Name\result.json") -Raw -Encoding UTF8 | ConvertFrom-Json).timelineCoverage.labHwnd)).Substring(2), 16) }
foreach ($case in 'Falha-CoberturaAoMouseTransparente', 'Falha-CoberturaPapelDeParedeTransparente') {
  $fr = @(Read-IdFrames (Join-Path $ev4 $case)); $lh = Get-Lab4 $case
  $wfp = Test-TimelineCoverage $fr $lh -SkipZOrder; $zz = Test-TimelineCoverage $fr $lh -SkipBackdropOrder   # correcao-4 nao registrou o fundo (declarado)
  Assert-True "REAL $case : so o WindowFromPoint NAO ve (0 quadros)" ((-not $wfp.Violation) -and $wfp.Checked -gt 400) ('{0} quadros visiveis, 0 afetados' -f $wfp.Checked)
  Assert-True "REAL $case : com a ordem Z, Inconclusivo" ($zz.Violation -and $zz.ZOrderFrames -gt 200 -and $zz.Foreign.Count -eq 1 -and $zz.Foreign[0].Sources -contains 'ordem-Z' -and $zz.Foreign[0].Sources -notcontains 'WindowFromPoint') ('{0} de {1} quadros; HWND 0x{2:X}, PID {3}, classe {4}' -f $zz.AffectedFrames, $zz.Checked, $zz.Foreign[0].Hwnd, $zz.Foreign[0].Pid, $zz.Foreign[0].Class)
  $onsetBlind = Get-BlurOnset @($fr | Where-Object { $_.Visible })
  Write-Host ('      (sem identidade o criterio por quadro daria inicio {0}; a cobertura e real)' -f $(if ($null -ne $onsetBlind) { '{0:N3} s' -f $onsetBlind } else { 'nunca (a cobertura nao passa nem o criterio por quadro)' }))
}
$frC = @(Read-IdFrames (Join-Path $ev4 'Falha-CoberturaNaLinhaDoTempo')); $cC = Test-TimelineCoverage $frC (Get-Lab4 'Falha-CoberturaNaLinhaDoTempo') -SkipBackdropOrder
Assert-True 'REAL opaca (Codex) em correcao-4: Inconclusivo pelas DUAS origens' ($cC.Violation -and ($cC.Foreign[0].Sources -join ',') -eq 'WindowFromPoint,ordem-Z') ('{0} de {1}; fontes {2}' -f $cC.AffectedFrames, $cC.Checked, ($cC.Foreign[0].Sources -join '+'))
foreach ($ok in 'Lab', 'OtherApp', 'Taskbar') {
  $c = Test-TimelineCoverage @(Read-IdFrames (Join-Path $ev4 $ok)) (Get-Lab4 $ok) -SkipBackdropOrder
  Assert-True "REAL $ok em tela livre (com ordem Z): 0 quadros afetados" ((-not $c.Violation) -and $c.Checked -gt 400 -and $c.ZOrderChecked) ('{0} quadros visiveis' -f $c.Checked)
}
$ctk = Test-TimelineCoverage @(Read-IdFrames (Join-Path $ev4 'Falha-CoberturaAoMouseTransparente-Taskbar')) (Get-Lab4 'Falha-CoberturaAoMouseTransparente-Taskbar') -SkipBackdropOrder
Assert-True 'REAL modo Taskbar + click-through: so 5 quadros (a lab TOPMOST passa por cima da cobertura), ainda Inconclusivo' ($ctk.Violation -and $ctk.AffectedFrames -lt 20) ('{0} de {1} quadros' -f $ctk.AffectedFrames, $ctk.Checked)

# Dados REAIS com a regra lab -> fundo (correcao-5)
$ev5 = Join-Path $PSScriptRoot '..\..\..\docs\poc\2.1.3-dados\correcao-5'
function Get-Res5([string]$Name) { Get-Content -LiteralPath (Join-Path $ev5 "$Name\result.json") -Raw -Encoding UTF8 | ConvertFrom-Json }
function Get-H([string]$Hex) { [Convert]::ToInt64($Hex.Substring(2), 16) }
$r5 = Get-Res5 'Falha-EntreLabEFundo'
$fr5 = @(Read-IdFrames (Join-Path $ev5 'Falha-EntreLabEFundo'))
$above5 = Test-TimelineCoverage $fr5 (Get-H $r5.timelineCoverage.labHwnd) -SkipBackdropOrder
$full5 = Test-TimelineCoverage $fr5 (Get-H $r5.timelineCoverage.labHwnd) -BackdropHwnd (Get-H $r5.backdropHwnd)
Assert-True 'REAL EntreLabEFundo (correcao-5): so "acima da lab" (regra anterior) NAO ve nada' ((-not $above5.Violation) -and $above5.Checked -gt 400) ('{0} quadros visiveis, 0 afetados' -f $above5.Checked)
Assert-True 'REAL EntreLabEFundo (correcao-5): com a regra lab -> fundo, Inconclusivo (janela entre)' ($full5.Violation -and $full5.BetweenFrames -gt 200 -and @($full5.Foreign | Where-Object { $_.Sources -contains 'entre-lab-e-fundo' }).Count -eq 1) ('{0} de {1} quadros; HWND 0x{2:X}' -f $full5.BetweenFrames, $full5.Checked, $full5.Foreign[0].Hwnd)
foreach ($ok in 'Lab', 'OtherApp', 'Taskbar') {
  $rr = Get-Res5 $ok
  $c5 = Test-TimelineCoverage @(Read-IdFrames (Join-Path $ev5 $ok)) (Get-H $rr.timelineCoverage.labHwnd) -BackdropHwnd (Get-H $rr.backdropHwnd)
  Assert-True "REAL $ok em tela livre (correcao-5, regra lab -> fundo): 0 quadros afetados, fundo sempre presente" ((-not $c5.Violation) -and $c5.Checked -gt 400 -and $c5.BackdropOrderChecked -and $c5.BackdropMissingFrames -eq 0) ('{0} quadros visiveis' -f $c5.Checked)
}

Write-Host 'None: qualquer quadro com o PID do app em primeiro plano torna a captura Inconclusiva'
$appPid = [uint32]4242; $other = [uint32]777
# Sequencia do Codex: 660 quadros, 90 com o app em primeiro plano. Aqui os 90 vem ANTES da confirmacao do foco (tFocus),
# que e onde o filtro antigo (so quadros depois de tFocus) nao olhava.
$nf = @(for ($i = 0; $i -lt 660; $i++) { [pscustomobject]@{ T = $i * 0.005; FgPid = $(if ($i -ge 100 -and $i -lt 190) { $appPid } else { $other }) } })
$r = Test-AppNeverForeground $nf $appPid
Assert-True 'CODEX: 90 de 660 quadros com o app em primeiro plano' ($r.Violation -and $r.BadFrames -eq 90 -and $r.TotalFrames -eq 660) ('violacao={0}, {1} de {2}, primeiro em T={3:N3} s' -f $r.Violation, $r.BadFrames, $r.TotalFrames, $r.FirstT)
$tFocus = 1.0   # depois dos 90 quadros (T = 0,5 .. 0,95 s)
$old = @($nf | Where-Object { $_.T -ge $tFocus } | Where-Object { $_.FgPid -eq $appPid }).Count
Write-Host ('      (filtro ANTIGO, so quadros com T >= tFocus: {0} quadro(s) do app: nao acusaria nada)' -f $old)
Assert-True 'o filtro antigo nao pegava este caso (regressao real)' ($old -eq 0) "$old"
$r1 = Test-AppNeverForeground @($nf | Select-Object -Last 1 | ForEach-Object { [pscustomobject]@{ T = $_.T; FgPid = $appPid } }) $appPid
Assert-True 'um unico quadro basta' ($r1.Violation -and $r1.BadFrames -eq 1) ('{0} quadro' -f $r1.BadFrames)
$r0 = Test-AppNeverForeground @($nf | Where-Object { $_.FgPid -ne $appPid }) $appPid
Assert-True 'nenhum quadro do app: sem violacao' (-not $r0.Violation) ('{0} de {1}' -f $r0.BadFrames, $r0.TotalFrames)
$re = Test-AppNeverForeground @() $appPid
Assert-True 'sem quadros: sem violacao (a ausencia de quadros e tratada a parte)' (-not $re.Violation) 'vazio'

if ($fail) { Write-Host "REPROVADO: $fail caso(s)"; exit 1 } else { Write-Host 'APROVADO'; exit 0 }
