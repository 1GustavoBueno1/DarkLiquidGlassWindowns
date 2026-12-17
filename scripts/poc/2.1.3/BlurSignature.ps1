<#
  PoC 2.1.3 - assinatura do DESFOQUE (bloqueio B1 da revisao do Codex).

  Problema: uma tinta CSS de 60% SEM desfoque reduz o contraste das tres faixas a 40% e
  escurece a luminancia; o criterio antigo ("contraste <= 50% da referencia" e "luminancia
  <= 85%") aprovava. Uma tinta e um ganho (multiplicacao + soma): reduz TODAS as frequencias
  na mesma proporcao e preserva bordas abruptas. Um desfoque e um filtro passa-baixa:
  reduz muito mais as frequencias altas e ESPALHA as bordas.

  Limiares FIXADOS ANTES da medicao da correcao (nao ajustados depois), com a justificativa:

   (a) FREQUENCIA. razao(4 px) <= 0,5 * razao(32 px), e razao(32 px) >= 0,02.
       Tinta: razao(4)/razao(32) = 1,0 (qualquer alfa). Desfoque gaussiano de sigma s: a
       fundamental do periodo P e atenuada por exp(-2*pi^2*s^2/P^2); o fator entre P = 4 e
       P = 32 e exp(-2*pi^2*s^2*(1/16 - 1/1024)) < 0,5 ja para s >= 0,9 px. 0,5 = "a faixa
       fina perde pelo menos o dobro da grossa", metade do caminho entre tinta (1,0) e
       desfoque pronunciado (~0). Piso de 0,02: abaixo disso nao ha estrutura do fundo
       na faixa grossa (contraste < 0,32 de 15,9), ou seja, o que se ve nao e o fundo
       (janela opaca ou chapada), e a razao seria indefinida.

   (b) BORDA ABRUPTA (REDESENHADA antes de qualquer medicao com ela; ver docs/poc/2.1.3-acrylic.md,
       secao 14). O desenho inicial (7 bordas de listras de 32 px, amplitude minima 5) partia de
       um modelo errado: na primeira medicao ao vivo a referencia validou o instrumento (bordas de
       0,8 px, sinal correto), mas no Acrilico real a amplitude da borda de 32 px era ~1 de 255 (o
       desfoque grande apaga estruturas finas) e os "8%" de contraste da faixa grossa eram o
       GRANULADO do proprio Acrilico (~1,1 por pixel nas tres faixas). Novo desenho: UM degrau
       abrupto (azul | magenta) com patamares largos (63 px de cada lado): um desfoque preserva a
       amplitude do degrau e o ESPALHA; uma tinta preserva a nitidez; uma janela opaca nao tem degrau.
       Medida: largura 10-90% >= 8 px (10x a borda nitida de 0,8 px) e amplitude |A| >= 10
       (~4% da faixa; o granulado, apos media de 40 linhas, fica em ~0,2). Tem de valer nas DUAS
       polaridades (normal e invertido).

   (c) INVERSAO. O fundo e invertido (magenta <-> azul) com a lab no mesmo lugar. Em toda borda
       valida, o sinal da amplitude deve acompanhar o fundo (borda crescente no normal vira
       decrescente no invertido) e |A_invertido|/|A_normal| em [0,5; 2]. Prova que o que se
       ve e o fundo ATUAL desfocado, nao uma textura fixa.

   (d) PERFIL DIFERENCIAL (B1.1 da revisao do Codex). d(x) = (normal(x) - invertido(x)) / 2.
       O fundo troca de polaridade entre as duas medicoes e a janela fica no mesmo lugar, entao
       TUDO o que nao depende do fundo (textura fixa, reflexo, tinta como deslocamento aditivo,
       granulado correlacionado) e igual nos dois perfis e CANCELA; sobra so o que acompanha o
       fundo, filtrado pelo que a janela faz com ele. Tinta + textura/reflexo fixos deixam um
       degrau NITIDO no diferencial (a tinta so escala o fundo); um desfoque o deixa espalhado.
       Exigido: um degrau valido (amplitude >= EdgeMinAmp, sinal do fundo normal) com largura
       10-90% >= EdgeMinWidth. Os criterios (b) e (c) olham cada perfil sozinho e uma textura
       fixa os confunde; (d) so enxerga o que depende do fundo.

  Limite documentado (secao 9 de docs/poc/2.1.3-acrylic.md): um padrao FABRICADO para imitar,
  ao mesmo tempo, a resposta ao fundo E a largura de um desfoque (por exemplo, uma janela que
  inverte a propria textura junto com o fundo, ou que de fato suaviza o fundo por software) passa
  por (a)-(d). Isso nao e uma tinta, uma ausencia de efeito, uma janela coberta nem uma textura
  fixa; o instrumento mede "o fundo atual, espalhado", e nao "o DWM aplicou Acrilico".

  Funcoes puras (sem E/S): testadas por test-blur-signature.ps1.
#>
Set-StrictMode -Version 3.0

$script:SigLimits = [pscustomobject]@{
  FineOverCoarseMax = 0.5      # (a)
  CoarseFloor       = 0.02     # (a)
  EdgeMinAmp        = 10.0     # (b)
  EdgeMinWidth      = 8.0      # (b)
  EdgeMinValid      = 1        # (b) o degrau, em cada polaridade
  InvRatioMin       = 0.5      # (c)
  InvRatioMax       = 2.0      # (c)
  HalfWindow        = 40       # px de cada lado do degrau usados para os patamares
}

# Metricas das bordas de UM perfil (media de R por coluna). Edges: objetos com Index (coluna
# da fronteira no perfil) e Sign (+1 se R sobe da esquerda para a direita, -1 se desce).
function Get-EdgeMetrics {
  param([double[]]$Profile, [object[]]$Edges)
  $h = $script:SigLimits.HalfWindow
  foreach ($e in @($Edges)) {
    $i = [int]$e.Index
    $r = [pscustomobject]@{ Index = $i; Sign = [int]$e.Sign; Amp = 0.0; Width = $null }
    if ($i - $h - 1 -lt 0 -or $i + $h -ge $Profile.Count) { $r; continue }
    $left = ($Profile[$i - $h - 1] + $Profile[$i - $h]) / 2
    $right = ($Profile[$i + $h - 1] + $Profile[$i + $h]) / 2
    $amp = $right - $left
    $r.Amp = $amp
    if ([math]::Abs($amp) -ge $script:SigLimits.EdgeMinAmp) {
      $from = $i - $h - 1; $to = $i + $h
      $p = @{}; for ($j = $from; $j -le $to; $j++) { $p[$j] = ($Profile[$j] - $left) / $amp }
      $j90 = $null
      for ($j = $from; $j -le $to; $j++) { if ($p[$j] -ge 0.9) { $j90 = $j; break } }
      if ($null -ne $j90) {
        $j10 = $from
        for ($j = $j90 - 1; $j -ge $from; $j--) { if ($p[$j] -le 0.1) { $j10 = $j; break } }
        $x10 = if ($j10 -lt $j90 -and $p[$j10 + 1] -ne $p[$j10]) { $j10 + (0.1 - $p[$j10]) / ($p[$j10 + 1] - $p[$j10]) } else { $j10 }
        $x90 = if ($j90 -gt $from -and $p[$j90] -ne $p[$j90 - 1]) { ($j90 - 1) + (0.9 - $p[$j90 - 1]) / ($p[$j90] - $p[$j90 - 1]) } else { $j90 }
        $r.Width = [math]::Max(0.0, $x90 - $x10)
      }
    }
    $r
  }
}

function Get-ValidEdges($Edges) { @(@($Edges) | Where-Object { $_.Width -ne $null -and [math]::Abs($_.Amp) -ge $script:SigLimits.EdgeMinAmp }) }

# (normal - invertido) / 2, coluna a coluna. $null se os perfis faltam ou tem tamanhos diferentes.
function Get-DifferentialProfile {
  param([double[]]$Normal, [double[]]$Inverted)
  if ($null -eq $Normal -or $null -eq $Inverted -or $Normal.Count -eq 0 -or $Normal.Count -ne $Inverted.Count) { return $null }
  $d = New-Object double[] $Normal.Count
  for ($k = 0; $k -lt $Normal.Count; $k++) { $d[$k] = ($Normal[$k] - $Inverted[$k]) / 2 }
  , $d
}

function Test-BlurSignature {
  param([double[]]$Ratios, [double]$LumRatio, $EdgesNormal, $EdgesInverted, [double[]]$ProfileNormal, [double[]]$ProfileInverted)
  $s = $script:SigLimits; $why = New-Object System.Collections.Generic.List[string]

  # (a) frequencia
  $freqOk = $false; $freqText = 'razoes ausentes ou invalidas'
  if ($Ratios.Count -eq 3 -and -not (@($Ratios | Where-Object { [double]::IsNaN($_) -or [double]::IsInfinity($_) }).Count)) {
    $fine = $Ratios[0]; $coarse = $Ratios[2]
    $freqOk = ($coarse -ge $s.CoarseFloor) -and ($fine -le $s.FineOverCoarseMax * $coarse)
    $freqText = 'razao 4 px {0:P1}, 32 px {1:P1}; fina/grossa = {2}; exigido <= {3} e grossa >= {4:P0}' -f $fine, $coarse, $(if ($coarse -gt 0) { '{0:N2}' -f ($fine / $coarse) } else { 'indefinido' }), $s.FineOverCoarseMax, $s.CoarseFloor
  }
  if (-not $freqOk) { $why.Add("frequencia: $freqText") }

  # (b) borda espalhada
  $vn = @(Get-ValidEdges $EdgesNormal); $vi = @(Get-ValidEdges $EdgesInverted)
  $spreadOk = ($vn.Count -ge $s.EdgeMinValid) -and ($vi.Count -ge $s.EdgeMinValid) -and
              (@(@($vn) + @($vi) | Where-Object { $_.Width -lt $s.EdgeMinWidth }).Count -eq 0)
  $wn = if ($vn.Count) { ($vn | Measure-Object Width -Minimum).Minimum } else { $null }
  $wi = if ($vi.Count) { ($vi | Measure-Object Width -Minimum).Minimum } else { $null }
  $spreadText = 'degrau valido: {0} (normal) e {1} (invertido) de {2}; menor largura 10-90%: {3} px e {4} px; exigido >= {5} valido e largura >= {6} px' -f $vn.Count, $vi.Count, @($EdgesNormal).Count, $(if ($null -ne $wn) { '{0:N1}' -f $wn } else { 'n/d' }), $(if ($null -ne $wi) { '{0:N1}' -f $wi } else { 'n/d' }), $s.EdgeMinValid, $s.EdgeMinWidth
  if (-not $spreadOk) { $why.Add("borda: $spreadText") }

  # (c) inversao
  $bad = 0; $checked = 0
  foreach ($n in $vn) {
    $i = @($vi | Where-Object { $_.Index -eq $n.Index }) | Select-Object -First 1
    $checked++
    if ($null -eq $i) { $bad++; continue }
    $signOk = ([math]::Sign($n.Amp) -eq $n.Sign) -and ([math]::Sign($i.Amp) -eq -$n.Sign)
    $q = [math]::Abs($i.Amp) / [math]::Abs($n.Amp)
    if (-not $signOk -or $q -lt $s.InvRatioMin -or $q -gt $s.InvRatioMax) { $bad++ }
  }
  $invOk = ($checked -ge $s.EdgeMinValid) -and ($bad -eq 0)
  $invText = '{0} de {1} bordas validas nao acompanharam a inversao do fundo (sinal esperado e |A_inv|/|A| em [{2}; {3}])' -f $bad, $checked, $s.InvRatioMin, $s.InvRatioMax
  if (-not $invOk) { $why.Add("inversao: $invText") }

  # (d) perfil diferencial: so o que depende do fundo
  $diffOk = $false; $diffEdges = @()
  $dp = Get-DifferentialProfile $ProfileNormal $ProfileInverted
  if ($null -eq $dp) {
    $diffText = 'perfis normal/invertido ausentes ou de tamanhos diferentes: sem perfil diferencial'
  } else {
    $diffEdges = @(Get-EdgeMetrics $dp @($EdgesNormal))
    $vd = @(Get-ValidEdges $diffEdges)
    $okEdges = @($vd | Where-Object { [math]::Sign($_.Amp) -eq $_.Sign -and $_.Width -ge $s.EdgeMinWidth })
    $diffOk = ($okEdges.Count -ge $s.EdgeMinValid) -and ($okEdges.Count -eq $vd.Count)
    $wd = if ($vd.Count) { ($vd | Measure-Object Width -Minimum).Minimum } else { $null }
    $ad = if ($diffEdges.Count) { ($diffEdges | ForEach-Object { '{0:N1}' -f $_.Amp }) -join '/' } else { 'n/d' }
    $diffText = 'diferencial (normal - invertido)/2: degrau valido {0} de {1}; amplitude {2}; largura 10-90% {3} px; exigido >= {4} valido, amplitude >= {5} com o sinal do fundo e largura >= {6} px' -f $vd.Count, $diffEdges.Count, $ad, $(if ($null -ne $wd) { '{0:N1}' -f $wd } else { 'n/d' }), $s.EdgeMinValid, $s.EdgeMinAmp, $s.EdgeMinWidth
  }
  if (-not $diffOk) { $why.Add("diferencial: $diffText") }

  [pscustomobject]@{
    Pass = ($freqOk -and $spreadOk -and $invOk -and $diffOk)
    Frequency = [pscustomobject]@{ Ok = $freqOk; Detail = $freqText }
    Spread = [pscustomobject]@{ Ok = $spreadOk; Detail = $spreadText }
    Inversion = [pscustomobject]@{ Ok = $invOk; Detail = $invText }
    Differential = [pscustomobject]@{ Ok = $diffOk; Detail = $diffText; Edges = $diffEdges }
    Reason = ($why -join ' | ')
  }
}

# O degrau da faixa 3 no modo "step" do fundo: coluna do degrau no perfil (StepX - RegionX) e
# sinal (+1: R sobe da esquerda para a direita no fundo normal, azul -> magenta; -1 no invertido).
function Get-BackdropEdges {
  param([int]$RegionW = 126, [int]$RegionX = 120, [int]$StepX = 183, [switch]$Inverted)
  $idx = $StepX - $RegionX
  $h = $script:SigLimits.HalfWindow
  if ($idx - $h - 1 -lt 0 -or $idx + $h -ge $RegionW) { return }
  [pscustomobject]@{ Index = $idx; Sign = $(if ($Inverted) { -1 } else { 1 }) }
}
