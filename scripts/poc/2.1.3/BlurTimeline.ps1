<#
  PoC 2.1.3 - analise da linha do tempo do desfoque (funcoes puras, sem E/S).
  Incluido por dot-sourcing em test-acrylic-pixels.ps1 e test-blur-timeline.ps1.
#>

# Limites do criterio POR QUADRO (B1.2 da revisao do Codex). Sao os mesmos da assinatura
# (a) de BlurSignature.ps1, aplicados a cada quadro:
#   razao(4 px) <= 0,5 * razao(32 px)  e  razao(32 px) >= 0,02
# Uma tinta e um ganho: reduz as tres faixas na MESMA proporcao (razao fina/grossa = 1,0,
# qualquer alfa), entao nunca satisfaz o criterio; o desfoque reduz muito mais a faixa fina.
# O antigo "contraste medio <= 50% da referencia" era satisfeito por uma tinta de 60%.
$script:FrameLimits = [pscustomobject]@{ FineOverCoarseMax = 0.5; CoarseFloor = 0.02 }
#
# LIMITE (revisao do Codex, B1.2): este criterio por quadro NAO distingue desfoque de uma imagem comum.
# Qualquer conteudo SUAVE (um degrade, um recorte do papel de parede) com inclinacao de pelo menos ~0,32
# nivel por pixel tem razao fina/grossa = 15,9/127,5 = 0,125 (< 0,5) e grossa >= 2%, ou seja, PASSA. O criterio
# so tem valor quando a IDENTIDADE da janela que produz os pixels esta confirmada em cada quadro usado
# (Test-TimelineCoverage, abaixo). A prova do desfoque continua sendo a assinatura de BlurSignature.ps1
# (borda espalhada, inversao do fundo e perfil diferencial), medida uma vez depois de assentar.

# O quadro tem desfoque? Precisa de FineRatio e CoarseRatio (contraste da faixa de 4 px e de
# 32 px do quadro, divididos pelo da referencia). Sem eles o quadro NAO e aceito (nunca por
# "contraste menor"), a menos que -Legacy seja pedido para dados historicos sem faixas.
function Test-BlurFrame {
  param($Frame, [double]$Threshold = [double]::NaN, [switch]$Legacy)
  $p = $Frame.PSObject.Properties
  if ($p['FineRatio'] -and $p['CoarseRatio']) {
    $f = [double]$Frame.FineRatio; $c = [double]$Frame.CoarseRatio
    if ([double]::IsNaN($f) -or [double]::IsNaN($c) -or [double]::IsInfinity($f) -or [double]::IsInfinity($c)) { return $false }
    return ($c -ge $script:FrameLimits.CoarseFloor) -and ($f -le $script:FrameLimits.FineOverCoarseMax * $c)
  }
  if ($Legacy -and -not [double]::IsNaN($Threshold)) { return ([double]$Frame.Contrast -le $Threshold) }
  throw 'quadro sem FineRatio/CoarseRatio: o contraste medio sozinho nao distingue desfoque de tinta (use -Legacy so para dados historicos)'
}

# Devolve, em segundos contados a partir do primeiro quadro com a janela visivel,
# o instante em que o desfoque COMECOU E SE MANTEVE ate o fim da captura; $null se
# nunca ocorreu. "Se manteve" = todos os quadros visiveis dali em diante tem desfoque
# (Test-BlurFrame) e sao pelo menos $MinTail quadros. Uma queda transitoria seguida de
# volta a referencia NAO conta, e uma tinta (que reduz o contraste sem desfocar) tambem nao.
function Get-BlurOnset {
  param([object[]]$Frames, [double]$Threshold = [double]::NaN, [int]$MinTail = 20, [switch]$Legacy)
  $visible = @($Frames | Where-Object { $_.Visible })
  if (-not $visible.Count) { return $null }
  $start = -1
  for ($i = $visible.Count - 1; $i -ge 0; $i--) {
    if (Test-BlurFrame $visible[$i] -Threshold $Threshold -Legacy:$Legacy) { $start = $i } else { break }
  }
  if ($start -lt 0 -or ($visible.Count - $start) -lt $MinTail) { return $null }
  $visible[$start].T - $visible[0].T
}

# Identidade da janela em CADA quadro usado (B1.2). O recorder amostra a janela de topo (GA_ROOT de
# WindowFromPoint) nos pontos de cobertura (referencia e as tres faixas) ANTES e DEPOIS de cada captura; cada quadro
# traz Roots (int64[]) e RootPids (uint32[], paralelo). Um quadro com a lab visivel so vale se TODAS as entradas
# forem o HWND da lab. Qualquer outro HWND (ou 0 = nenhuma janela) ou a ausencia de Roots (dado antigo, sem a
# amostragem) torna o quadro nao confiavel: o chamador deve devolver Inconclusivo (REGIAO-COBERTA-NA-LINHA-DO-TEMPO).
# A lab nunca e identificada por pixels. Devolve os quadros afetados, e por HWND/PID quem cobriu.
function Test-TimelineCoverage {
  # -BackdropHwnd: HWND VALIDADO do fundo de teste. A lab tem de preceder o fundo na ordem Z, sem NENHUMA janela intermediaria
  # cruzando a regiao (uma janela entre os dois muda o que o desfoque le). Nao informado (0) = fundo ausente = falha fechada.
  # -SkipBackdropOrder so para dados historicos sem o registro do fundo (declarado em quem chama).
  param([object[]]$Frames, [int64]$LabHwnd, [int64]$BackdropHwnd = 0, [switch]$SkipZOrder, [switch]$SkipBackdropOrder)
  $visible = @($Frames | Where-Object { $_.Visible })
  $affected = New-Object System.Collections.Generic.List[object]
  $foreign = @{}
  $unidentified = 0; $zUnident = 0; $labMissing = 0; $zFrames = 0; $btwFrames = 0; $bdMissing = 0; $bdAbove = 0
  function Add-Foreign($Table, [int64]$H, [uint32]$ProcId, [string]$Cls, [string]$Src, $Frame) {
    if (-not $Table.ContainsKey($H)) { $Table[$H] = [pscustomobject]@{ Hwnd = $H; Pid = $ProcId; Class = $Cls; Wfp = $false; Z = $false; Btw = $false; Frames = 0; FirstT = $Frame.T; LastT = $Frame.T; Last = $null } }
    $g = $Table[$H]
    switch ($Src) { 'WindowFromPoint' { $g.Wfp = $true } 'ordem-Z' { $g.Z = $true } default { $g.Btw = $true } }
    if (-not $g.Class -and $Cls) { $g.Class = $Cls }
    if ($g.Pid -eq 0 -and $ProcId -ne 0) { $g.Pid = $ProcId }
    if ($g.Last -ne $Frame) { $g.Frames++; $g.Last = $Frame; $g.LastT = $Frame.T }
  }
  foreach ($f in $visible) {
    $isAff = $false
    # (1) WindowFromPoint nos pontos de cobertura (nao ve janelas WS_EX_TRANSPARENT)
    $has = $f.PSObject.Properties['Roots'] -and $null -ne $f.Roots -and @($f.Roots).Count -gt 0
    if (-not $has) { $unidentified++; $isAff = $true }
    else {
      $roots = @($f.Roots)
      $pids = if ($f.PSObject.Properties['RootPids'] -and $null -ne $f.RootPids) { @($f.RootPids) } else { @() }
      for ($i = 0; $i -lt $roots.Count; $i++) {
        if ([int64]$roots[$i] -ne $LabHwnd) { $isAff = $true; Add-Foreign $foreign ([int64]$roots[$i]) $(if ($i -lt $pids.Count) { [uint32]$pids[$i] } else { [uint32]0 }) '' 'WindowFromPoint' $f }
      }
    }
    # (2) ordem Z: janelas visiveis ACIMA da lab e ENTRE a lab e o fundo que cruzam a regiao, inclusive WS_EX_TRANSPARENT. SOMA ao (1).
    if (-not $SkipZOrder) {
      $z = Get-ZIntruders $f $LabHwnd $BackdropHwnd -SkipBackdropOrder:$SkipBackdropOrder
      if (-not $z.HasZ) { $zUnident++; $isAff = $true }
      else {
        if ($z.LabMissing) { $labMissing++; $isAff = $true }
        if ($z.Intruders.Count) { $zFrames++; $isAff = $true; foreach ($e in $z.Intruders) { Add-Foreign $foreign ([int64]$e.Hwnd) ([uint32]$e.Pid) ([string]$e.Cls) 'ordem-Z' $f } }
        if (-not $SkipBackdropOrder) {
          if ($z.BackdropMissing) { $bdMissing++; $isAff = $true }
          if ($z.BackdropAboveLab) { $bdAbove++; $isAff = $true }
          if ($z.Between.Count) { $btwFrames++; $isAff = $true; foreach ($e in $z.Between) { Add-Foreign $foreign ([int64]$e.Hwnd) ([uint32]$e.Pid) ([string]$e.Cls) 'entre-lab-e-fundo' $f } }
        }
      }
    }
    if ($isAff) { $affected.Add($f) }
  }
  [pscustomobject]@{
    Violation = ($affected.Count -gt 0); Checked = $visible.Count; AffectedFrames = $affected.Count; Unidentified = $unidentified
    ZUnidentified = $zUnident; LabMissingFrames = $labMissing; ZOrderFrames = $zFrames; ZOrderChecked = (-not $SkipZOrder)
    BetweenFrames = $btwFrames; BackdropMissingFrames = $bdMissing; BackdropAboveLabFrames = $bdAbove; BackdropOrderChecked = (-not $SkipZOrder -and -not $SkipBackdropOrder)
    FirstT = $(if ($affected.Count) { $affected[0].T } else { $null }); LastT = $(if ($affected.Count) { $affected[$affected.Count - 1].T } else { $null })
    Foreign = @($foreign.Values | Sort-Object Frames -Descending | ForEach-Object {
        $src = New-Object System.Collections.Generic.List[string]
        if ($_.Wfp) { $src.Add('WindowFromPoint') }; if ($_.Z) { $src.Add('ordem-Z') }; if ($_.Btw) { $src.Add('entre-lab-e-fundo') }
        [pscustomobject]@{ Hwnd = $_.Hwnd; Pid = $_.Pid; Class = $_.Class; Sources = $src.ToArray(); Frames = $_.Frames; FirstT = $_.FirstT; LastT = $_.LastT } })
  }
}

# UMA leitura da ordem Z (Px213.SampleZ: topo -> fundo, so janelas que cruzam a regiao). Regra: a lab aparece, o fundo aparece
# DEPOIS dela, e nada fica ACIMA da lab nem ENTRE a lab e o fundo. Usada por quadro (linha do tempo) e antes/depois de cada
# captura da assinatura. BackdropHwnd 0 = fundo nao informado = ausente (falha fechada).
function Test-ZStack($Entries, [int64]$LabHwnd, [int64]$BackdropHwnd) {
  $arr = @($Entries | Where-Object { $null -ne $_ })
  $li = -1; $bi = -1
  # Fundo nao informado (0) ou IGUAL a lab (erro de quem chama) = fundo invalido = ausente: nunca uma aprovacao vazia.
  $bdInvalid = ($BackdropHwnd -eq 0 -or $BackdropHwnd -eq $LabHwnd)
  for ($k = 0; $k -lt $arr.Count; $k++) {
    $h = [int64]$arr[$k].Hwnd
    if ($li -lt 0 -and $h -eq $LabHwnd) { $li = $k }
    if ($bi -lt 0 -and -not $bdInvalid -and $h -eq $BackdropHwnd) { $bi = $k }
  }
  $above = @(); $between = @()
  if ($li -ge 0) { $above = @($arr | Select-Object -First $li) }
  if ($li -ge 0 -and $bi -gt $li + 1) { $between = @($arr[($li + 1)..($bi - 1)]) }
  $labMissing = ($li -lt 0); $bdMissing = ($bi -lt 0); $bdAbove = ($li -ge 0 -and $bi -ge 0 -and $bi -lt $li)
  [pscustomobject]@{
    Violation = ($labMissing -or $bdMissing -or $bdAbove -or $above.Count -gt 0 -or $between.Count -gt 0)
    LabMissing = $labMissing; BackdropMissing = $bdMissing; BackdropAboveLab = $bdAbove; Above = $above; Between = $between; Count = $arr.Count
  }
}

# Ordem Z de UM quadro: nas duas leituras (antes e depois da captura), as janelas ACIMA da lab (Intruders) e ENTRE a lab e o
# fundo (Between). Sem as duas listas = nao amostrado (HasZ = false). Lab fora da lista = LabMissing; fundo fora da lista ou
# nao informado = BackdropMissing; fundo acima da lab = BackdropAboveLab.
function Get-ZIntruders($Frame, [int64]$LabHwnd, [int64]$BackdropHwnd = 0, [switch]$SkipBackdropOrder) {
  $hasZ = $Frame.PSObject.Properties['ZBefore'] -and $Frame.PSObject.Properties['ZAfter'] -and $null -ne $Frame.ZBefore -and $null -ne $Frame.ZAfter
  if (-not $hasZ) { return [pscustomobject]@{ HasZ = $false; LabMissing = $false; BackdropMissing = $false; BackdropAboveLab = $false; Intruders = @(); Between = @() } }
  $labMissing = $false; $bdMissing = $false; $bdAbove = $false
  $seen = @{}; $list = New-Object System.Collections.Generic.List[object]
  $seenB = @{}; $listB = New-Object System.Collections.Generic.List[object]
  foreach ($zl in @(, @($Frame.ZBefore)), @(, @($Frame.ZAfter))) {
    $s = Test-ZStack @($zl[0]) $LabHwnd $BackdropHwnd
    if ($s.LabMissing) { $labMissing = $true; continue }
    foreach ($e in $s.Above) { $h = [int64]$e.Hwnd; if ($h -eq $BackdropHwnd -and -not $SkipBackdropOrder) { continue }; if (-not $seen.ContainsKey($h)) { $seen[$h] = $true; $list.Add($e) } }
    if (-not $SkipBackdropOrder) {
      if ($s.BackdropMissing) { $bdMissing = $true }
      if ($s.BackdropAboveLab) { $bdAbove = $true }
      foreach ($e in $s.Between) { $h = [int64]$e.Hwnd; if (-not $seenB.ContainsKey($h)) { $seenB[$h] = $true; $listB.Add($e) } }
    }
  }
  [pscustomobject]@{ HasZ = $true; LabMissing = $labMissing; BackdropMissing = $bdMissing; BackdropAboveLab = $bdAbove; Intruders = $list.ToArray(); Between = $listB.ToArray() }
}

# Limite de inicio do desfoque. Em PowerShell `$null -le 0.5` e True (e '' -le 0.5 tambem): um desfoque que NUNCA ocorreu
# passaria no limite de 500 ms. Aqui so um numero finito dentro do limite passa; null, NaN, +-Infinity, texto e vazio nao.
function Test-OnsetWithinLimit($Onset, [double]$Limit) {
  if ($null -eq $Onset) { return $false }
  if ($Onset -isnot [double] -and $Onset -isnot [int] -and $Onset -isnot [long] -and $Onset -isnot [decimal]) { return $false }
  $d = [double]$Onset
  if ([double]::IsNaN($d) -or [double]::IsInfinity($d)) { return $false }
  $d -le $Limit
}

# Modo None (so a captura da fase 2): o app NAO pode ser o primeiro plano em NENHUM quadro, do
# primeiro ao ultimo (o filtro antigo olhava so os quadros depois da confirmacao do foco, e uma
# lab que ja tinha o foco desde a abertura passava). Devolve o resumo; Violation = $true se houve.
function Test-AppNeverForeground {
  param([object[]]$Frames, [uint32]$AppPid)
  $all = @($Frames)
  $bad = @($all | Where-Object { [uint32]$_.FgPid -eq $AppPid })
  [pscustomobject]@{
    Violation = ($bad.Count -gt 0); BadFrames = $bad.Count; TotalFrames = $all.Count
    FirstT = $(if ($bad.Count) { $bad[0].T } else { $null })
  }
}
