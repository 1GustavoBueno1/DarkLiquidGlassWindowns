<#
.SYNOPSIS
  Regressão do bloqueio B1 (revisão do Codex): uma tinta CSS de 60% SEM desfoque passou 14/14.
  A assinatura do desfoque (BlurSignature.ps1) precisa REPROVAR os controles negativos
  ("sem efeito", "somente tinta", "opaco", "opaco com granulado", "textura congelada") e APROVAR
  o desfoque. Também reavalia, com a MESMA função, as execuções reais versionadas.

  Perfis sintéticos: gerados aqui a partir do MESMO fundo do teste de pixels (listras de período
  4, 12 e 32 px em R = 0/255 para as razões; um degrau 0 -> 255 em x = 183 para a borda; região
  a partir de x = 120, 126 colunas), com tinta (alfa) e/ou desfoque gaussiano e/ou granulado.
  Código de saída: 0 = aprovado; 1 = alguma expectativa falhou.
#>
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'BlurSignature.ps1')
$fail = 0
function Assert-Verdict([string]$Name, $Verdict, [bool]$ExpectPass) {
  $ok = ($Verdict.Pass -eq $ExpectPass)
  if (-not $ok) { $script:fail++ }
  $extra = if ($Verdict.PSObject.Properties['Reason'] -and $Verdict.Reason) { ' | ' + $Verdict.Reason } else { '' }
  Write-Host ('  [{0}] {1}: {2}, esperado {3}{4}' -f $(if ($ok) { 'OK ' } else { 'ERRO' }), $Name, $(if ($Verdict.Pass) { 'APROVA' } else { 'REPROVA' }), $(if ($ExpectPass) { 'APROVA' } else { 'REPROVA' }), $extra)
}

# --- gerador sintético ---------------------------------------------------------
$RegionX = 120; $RegionW = 126; $Origin = 40; $StepX = 183
function Get-Stripe([int]$X, [int]$Period, [bool]$Inv) {
  $on = ((($X - $Origin) % $Period) + $Period) % $Period -lt ($Period / 2)
  if ($Inv) { $on = -not $on }
  if ($on) { 255.0 } else { 0.0 }
}
function Get-Step([int]$X, [bool]$Inv) { $on = $X -ge $StepX; if ($Inv) { $on = -not $on }; if ($on) { 255.0 } else { 0.0 } }
function Get-Effect([double]$V, [double]$Alpha) { $V * (1 - $Alpha) + 9.0 * $Alpha }
# Uma linha de Count colunas a partir de From. Kind = 'stripe:<periodo>' ou 'step'.
# Textura FIXA (B1.1, minha leitura do caso do Codex; nao tenho o arquivo dele): listras alternadas de periodo
# 32 px e amplitude 40 nas faixas de frequencia (faz a razao fina/grossa de (a) parecer boa) e um reflexo (degrau
# largo de amplitude 10, escala 10 px, em torno do degrau do fundo) no perfil de borda. Nao dependem do fundo:
# iguais nas duas polaridades. LIMITE: nao consegui montar, neste modelo aditivo (textura fixa + degrau do fundo),
# um caso em que (a), (b) e (c) aprovem e so o diferencial reprove: em um dos dois perfis o degrau do fundo (maior
# que o reflexo, senao o sinal nao inverte) ultrapassa a amplitude total e o degrau fica estreito, que (b) pega.
# (d) reprova o caso por conta propria (largura 0,8 px) e cobre o que (b) e (c) nao veem por perfil, mas a
# afirmacao "so o diferencial desmascara" NAO foi demonstrada com este gerador. Sem o arquivo do Codex, nao sei se o
# caso dele tinha outra forma.
function Get-Fixed([int]$X, [string]$Kind) {
  $stripes = if (((($X - $Origin - 8) % 32) + 32) % 32 -lt 16) { 40.0 } else { 0.0 }
  if ($Kind -eq 'step') { 10.0 / (1 + [math]::Exp(-($X - $StepX) / 10.0)) } else { $stripes }
}
function Get-Row([int]$From, [int]$Count, [string]$Kind, [bool]$Inv, [double]$Sigma, [double]$Alpha, [bool]$Frozen, [double]$Grain, [bool]$Tex = $false) {
  $invUse = if ($Frozen) { $false } else { $Inv }
  $pad = 70
  $bg = for ($x = $From - $pad; $x -lt $From + $Count + $pad; $x++) { if ($Kind -eq 'step') { Get-Step $x $invUse } else { Get-Stripe $x ([int]$Kind.Substring(7)) $invUse } }
  $rng = New-Object System.Random 12345
  $out = New-Object double[] $Count
  for ($i = 0; $i -lt $Count; $i++) {
    $c = $i + $pad
    if ($Sigma -le 0) { $v = $bg[$c] }
    else {
      $sum = 0.0; $wsum = 0.0
      for ($k = -$pad; $k -le $pad; $k++) { $w = [math]::Exp(-($k * $k) / (2 * $Sigma * $Sigma)); $sum += $w * $bg[$c + $k]; $wsum += $w }
      $v = $sum / $wsum
    }
    $out[$i] = (Get-Effect $v $Alpha) + $Grain * ($rng.NextDouble() * 2 - 1)
    if ($Tex) { $out[$i] += Get-Fixed ($From + $i) $Kind }
  }
  $out
}
function Get-Contrast([double[]]$Row) { $s = 0.0; for ($i = 0; $i -lt $Row.Count - 1; $i++) { $s += [math]::Abs($Row[$i] - $Row[$i + 1]) }; $s / ($Row.Count - 1) }
# Sigma = desfoque (px); Alpha = tinta; Frozen = textura que nao acompanha a inversao; Grain = amplitude do granulado;
# Opaque = a janela NAO mostra o fundo (so tinta e granulado).
function New-Measurement([double]$Sigma, [double]$Alpha, [bool]$Frozen = $false, [double]$Grain = 0.0, [bool]$Opaque = $false, [bool]$Tex = $false) {
  $ratios = foreach ($p in 4, 12, 32) {
    $ref = Get-Contrast (Get-Row 200 256 "stripe:$p" $false 0 0 $false 0)
    $row = if ($Opaque) { Get-Row 200 256 "stripe:$p" $false 0 1.0 $false $Grain $Tex } else { Get-Row 200 256 "stripe:$p" $false $Sigma $Alpha $Frozen $Grain $Tex }
    (Get-Contrast $row) / $ref
  }
  $alphaUse = if ($Opaque) { 1.0 } else { $Alpha }
  $lum = (Get-Effect 127.5 $alphaUse) / 127.5
  $mkRow = { param([bool]$inv)
    $sigU = if ($Opaque) { 0 } else { $Sigma }
    $alU = if ($Opaque) { 1.0 } else { $Alpha }
    , [double[]](Get-Row $RegionX $RegionW 'step' $inv $sigU $alU $Frozen $Grain $Tex)
  }
  $rn = & $mkRow $false; $ri = & $mkRow $true
  [pscustomobject]@{
    Ratios = @($ratios); LumRatio = $lum
    ProfileNormal = [double[]]$rn; ProfileInverted = [double[]]$ri
    EdgesNormal = @(Get-EdgeMetrics $rn @(Get-BackdropEdges -RegionW $RegionW -RegionX $RegionX -StepX $StepX))
    EdgesInverted = @(Get-EdgeMetrics $ri @(Get-BackdropEdges -RegionW $RegionW -RegionX $RegionX -StepX $StepX -Inverted))
  }
}
function Test-M($M) { Test-BlurSignature -Ratios $M.Ratios -LumRatio $M.LumRatio -EdgesNormal $M.EdgesNormal -EdgesInverted $M.EdgesInverted -ProfileNormal $M.ProfileNormal -ProfileInverted $M.ProfileInverted }

Write-Host 'B1: assinatura do desfoque (sinteticos)'
Assert-Verdict 'desfoque sigma=15 + tinta 60% + granulado 1,5 (tipo Acrilico)' (Test-M (New-Measurement 15 0.6 $false 1.5)) $true
Assert-Verdict 'desfoque sigma=6 sem tinta (tipo blur, estado 3)' (Test-M (New-Measurement 6 0.0)) $true
Assert-Verdict 'CONTROLE sem efeito' (Test-M (New-Measurement 0 0.0)) $false
Assert-Verdict 'CONTROLE somente tinta 60% (o falso sucesso do Codex)' (Test-M (New-Measurement 0 0.6)) $false
Assert-Verdict 'CONTROLE somente tinta 60% + granulado' (Test-M (New-Measurement 0 0.6 $false 1.5)) $false
Assert-Verdict 'CONTROLE somente tinta 90%' (Test-M (New-Measurement 0 0.9)) $false
Assert-Verdict 'CONTROLE tinta opaca 100%' (Test-M (New-Measurement 0 1.0 $false 0.0 $true)) $false
# O granulado (~constante por pixel) faz a razao fina/grossa parecer boa: so a borda/inversao desmascara.
$op = New-Measurement 0 1.0 $false 1.5 $true
Assert-Verdict 'CONTROLE opaco com granulado (ignora o fundo)' (Test-M $op) $false
Write-Host ('      (a) sozinha aprovaria o opaco com granulado? razoes {0}' -f (($op.Ratios | ForEach-Object { '{0:P1}' -f $_ }) -join ' / '))
Assert-Verdict 'CONTROLE desfoque congelado (nao inverte)' (Test-M (New-Measurement 15 0.6 $true 1.5)) $false
# B1.1 (Codex): tinta 85% com textura alternada e reflexo FIXOS (minha reconstrucao; ver Get-Fixed). Deve REPROVAR;
# o teste imprime quais criterios o reprovam, sem afirmar que o diferencial seja o unico.
$cx = New-Measurement 0 0.85 $false 0.0 $false $true
$vx = Test-M $cx
Assert-Verdict 'CONTROLE B1.1: tinta 85% + textura alternada + reflexo fixo (caso do Codex)' $vx $false
Write-Host ('      (a) {0} | (b) {1} | (c) {2} | (d) {3}' -f $vx.Frequency.Ok, $vx.Spread.Ok, $vx.Inversion.Ok, $vx.Differential.Ok)
Write-Host ('      (a)-(c) sem (d) aprovariam este caso? {0}  (se "False", a reconstrucao ja cai em (b)/(c): ver limite em Get-Fixed)' -f ($vx.Frequency.Ok -and $vx.Spread.Ok -and $vx.Inversion.Ok))
if ($vx.Differential.Ok) { $script:fail++; Write-Host '  [ERRO] o diferencial deveria reprovar o caso do Codex' }
Assert-Verdict 'CONTROLE B1.1: textura fixa SEM tinta' (Test-M (New-Measurement 0 0.0 $false 0.0 $false $true)) $false
Assert-Verdict 'CONTROLE B1.1: tinta 60% + textura fixa + granulado' (Test-M (New-Measurement 0 0.6 $false 1.5 $false $true)) $false
# O desfoque real continua aprovado com a mesma textura fixa por cima (o diferencial a cancela).
Assert-Verdict 'desfoque sigma=15 + tinta 60% + granulado + textura fixa (diferencial cancela a textura)' (Test-M (New-Measurement 15 0.6 $false 1.5 $false $true)) $true
$dp = Get-DifferentialProfile $cx.ProfileNormal $cx.ProfileInverted
Write-Host ('      diferencial do caso do Codex: largura 10-90% = {0:N1} px (limiar {1} px)' -f (Get-EdgeMetrics $dp @($cx.EdgesNormal))[0].Width, $script:SigLimits.EdgeMinWidth)
$m = New-Measurement 15 0.6 $false 1.5; $m.ProfileNormal = $null; $m.ProfileInverted = $null
Assert-Verdict 'sem perfis (sem diferencial)' (Test-M $m) $false
$m = New-Measurement 15 0.6 $false 1.5; $m.EdgesNormal = @(); $m.EdgesInverted = @()
Assert-Verdict 'sem degrau medido' (Test-M $m) $false
$m = New-Measurement 15 0.6 $false 1.5; $m.Ratios = @([double]::NaN, 0.01, 0.1)
Assert-Verdict 'razao NaN' (Test-M $m) $false

# --- reavaliacao das execucoes REAIS versionadas (mesma funcao) -------------------------
$real = Join-Path $PSScriptRoot '..\..\..\docs\poc\2.1.3-dados\correcao-codex'
function Read-Real([string]$Dir) {
  $p = Join-Path $real "$Dir\result.json"
  if (-not (Test-Path -LiteralPath $p)) { return $null }
  $r = Get-Content -LiteralPath $p -Raw -Encoding UTF8 | ConvertFrom-Json
  $mk = { param($list, [double[]]$prof) @(foreach ($e in $list) { [pscustomobject]@{ Index = [int]$e.index; Sign = [int]$e.sign } }) }
  $en = Get-EdgeMetrics ([double[]]$r.profileNormal) (& $mk $r.edgesNormal)
  $ei = Get-EdgeMetrics ([double[]]$r.profileInverted) (& $mk $r.edgesInverted)
  [pscustomobject]@{ Ratios = [double[]]$r.ratios; LumRatio = [double]$r.lumRatio; EdgesNormal = $en; EdgesInverted = $ei; ProfileNormal = [double[]]$r.profileNormal; ProfileInverted = [double[]]$r.profileInverted }
}
Write-Host 'Reais (docs/poc/2.1.3-dados/correcao-codex): mesma funcao sobre os perfis medidos'
foreach ($c in @(@('Lab', $true), @('OtherApp', $true), @('Taskbar', $true), @('Controle-SemEfeito', $false), @('Controle-SoTinta', $false))) {
  $d = Read-Real $c[0]
  if ($null -eq $d) { Write-Host ('  [----] {0}: dados nao versionados (ignorado)' -f $c[0]); continue }
  Assert-Verdict ('REAL ' + $c[0]) (Test-M $d) $c[1]
}

if ($fail) { Write-Host "REPROVADO: $fail expectativa(s)"; exit 1 } else { Write-Host 'APROVADO'; exit 0 }
