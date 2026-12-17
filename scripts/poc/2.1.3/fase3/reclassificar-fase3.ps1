<#
.SYNOPSIS
  PoC 2.1.3, fase 3 - reclassifica as medicoes dos CSVs historicos em quatro grupos (B3 da revisao do Codex) e
  recalcula as contagens. Somente leitura dos CSVs de entrada; escreve fase3-reclassificado.csv e fase3-contagens.txt.

.DESCRIPTION
  Grupos (Grupos-fase3.ps1): 1 antes da aplicacao do efeito; 2 janela medida em foco; 3 OUTRO HWND confirmado em
  foco com a regiao descoberta (HWND no ponto = a propria janela); 4 coberta ou nao identificada. So o grupo 3
  sustenta "persiste fora do foco".

  Como cada medicao e associada ao passo: a sequencia de passos MEDIDOS de cada cenario (Cenarios-fase3.ps1, sem os
  prefixados por '~') tem de coincidir com as linhas do CSV (menos 'piscada' e 'reaplicacao'). Se nao coincidir, a
  execucao inteira e marcada NAO-CONFERE e suas linhas vao para o grupo 4 (nada se afirma).
  Limites: (a) "efeito aplicado" vem da tabela de cenarios (apply3/apply4 ou '--glass-lab-acrylic'); o retorno da
  chamada so esta no CSV nos passos medidos (coluna ret_api) e NAO nos passos '~apply'; (b) o HWND no ponto so foi
  registrado a partir da run7; antes disso o grupo 3 e impossivel por definicao; (c) a janela medida (SelfHwnds) e
  inferida dos passos fg-self confirmados e do HWND no ponto cujo titulo e o da janela.
#>
param(
  [string]$DataDir = (Join-Path $PSScriptRoot '..\..\..\..\docs\poc\2.1.3-dados\fase3'),
  [string]$OutDir = ''
)
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 3.0
. (Join-Path $PSScriptRoot 'Cenarios-fase3.ps1')
. (Join-Path $PSScriptRoot 'Grupos-fase3.ps1')
$DataDir = (Resolve-Path -LiteralPath $DataDir).Path
if (-not $OutDir) { $OutDir = $DataDir }
$BarTitle = 'PoC 2.1.3 fase 3 - janela de experimento'
$LabTitle = 'Glass Lab ' + [char]0x2014 + ' PoC 2.1.2 (experimental)'
$byName = @{}; foreach ($sc in $S) { $byName[($sc.Name -split ' ')[0]] = $sc }

$all = New-Object System.Collections.Generic.List[object]
$notes = New-Object System.Collections.Generic.List[string]
foreach ($file in (Get-ChildItem -LiteralPath $DataDir -Filter 'run*.csv' | Sort-Object Name)) {
  $run = $file.BaseName
  $rows = @(Import-Csv -LiteralPath $file.FullName -Encoding UTF8)
  $hasTop = ($rows.Count -gt 0) -and ($null -ne $rows[0].PSObject.Properties['topo_no_ponto'])
  foreach ($grp in ($rows | Group-Object cenario)) {
    $name = $grp.Name
    $meas = @($grp.Group | Where-Object { $_.passo -notin 'piscada', 'reaplicacao' })
    $sc = if ($byName.ContainsKey($name)) { $byName[$name] } else { $null }
    $steps = @(); if ($sc) { $steps = @(@($sc.Steps) | Where-Object { -not $_.StartsWith('~') } | ForEach-Object { $_ }) }
    $allSteps = @(); if ($sc) { $allSteps = @($sc.Steps) }
    $ok = $sc -and ($steps.Count -eq $meas.Count)
    if ($ok) { for ($i = 0; $i -lt $steps.Count; $i++) { if ($steps[$i] -ne $meas[$i].passo) { $ok = $false } } }
    if (-not $ok) { $notes.Add(("{0} {1}: NAO-CONFERE (CSV: {2}; tabela: {3})" -f $run, $name, (($meas | ForEach-Object { $_.passo }) -join ','), ($steps -join ','))) }
    # Indice do passo (em Steps, contando os '~') de cada linha medida, na ordem.
    $idx = @(); if ($ok) { for ($i = 0; $i -lt $allSteps.Count; $i++) { if (-not $allSteps[$i].StartsWith('~')) { $idx += $i } } }
    # ret_api de cada passo medido (coluna presente? valor?), indexado pelo indice do passo na tabela.
    $retBy = @{}
    if ($ok) { for ($k = 0; $k -lt $meas.Count; $k++) { $has = $null -ne $meas[$k].PSObject.Properties['ret_api']; $retBy[$idx[$k]] = @{ Has = $has; Value = $(if ($has) { [string]$meas[$k].ret_api } else { '' }) } } }
    $selfH = New-Object System.Collections.Generic.HashSet[int64]; $othH = New-Object System.Collections.Generic.HashSet[int64]
    $winTitle = if ($sc -and $sc.Kind -eq 'Lab') { $LabTitle } else { $BarTitle }
    foreach ($m in $meas) {
      $fg = ConvertFrom-Fase3Fg $m.fg
      if ($null -ne $fg -and $m.fg_confirmado -eq 'True') { if ($m.passo -eq 'fg-self') { [void]$selfH.Add($fg) } else { [void]$othH.Add($fg) } }
      if ($hasTop) { $tp = ConvertFrom-Fase3Top $m.topo_no_ponto; if ($tp -and $tp.Title -eq $winTitle) { [void]$selfH.Add($tp.Hwnd) } }
    }
    for ($k = 0; $k -lt $meas.Count; $k++) {
      $m = $meas[$k]
      $fg = ConvertFrom-Fase3Fg $m.fg
      $tp = if ($hasTop) { ConvertFrom-Fase3Top $m.topo_no_ponto } else { $null }
      # Sequencia incompleta, divergente ou cenario fora da tabela = aplicacao DESCONHECIDA (nunca $true).
      $state = if ($ok) { Get-Fase3AppliedState $sc $idx[$k] $retBy } else { 'desconhecido' }
      $applied = switch ($state) { 'sim' { $true } 'nao' { $false } default { 'desconhecido' } }
      $g = if ($state -eq 'desconhecido') { 4 } else { Get-Fase3Group -Applied ($state -eq 'sim') -FgHwnd $fg -SelfHwnds ([int64[]]@($selfH)) -ConfirmedOthers ([int64[]]@($othH)) -TopHwnd $(if ($tp) { $tp.Hwnd } else { $null }) }
      $corr = if ($state -eq 'desconhecido') { 'APLICACAO-DESCONHECIDA' } elseif ($g -eq 1) { 'ANTES-DA-APLICACAO' } else { $m.classe }
      $all.Add([pscustomobject]@{ run = $run; cenario = $name; passo = $m.passo; classe_original = $m.classe; classe_corrigida = $corr; aplicado = $applied; grupo = $g; grupo_nome = $script:Fase3Grupos[[int]$g]
          fg_hwnd = $fg; topo_hwnd = $(if ($tp) { $tp.Hwnd } else { $null }); janela_hwnds = (@($selfH) -join ';'); outros_confirmados = (@($othH) -join ';'); fg_confirmado = $m.fg_confirmado; razoes = $m.razoes; lum_rel = $m.lum_rel; registro_topo = $hasTop; csv_confere = [bool]$ok })
    }
  }
}

$all | Export-Csv -LiteralPath (Join-Path $OutDir 'fase3-reclassificado.csv') -NoTypeInformation -Encoding UTF8

# Contagens: por execucao, grupo e classe corrigida.
$lines = New-Object System.Collections.Generic.List[string]
$lines.Add('Fase 3 reclassificada: contagens por execucao (cada linha do CSV = UMA medicao em UM instante).')
$lines.Add('Grupos: 1 antes da aplicacao | 2 janela em foco | 3 outro HWND confirmado em foco E regiao descoberta | 4 coberta ou nao identificada')
$lines.Add('')
$lines.Add(('{0,-52} {1,5} {2,4} {3,4} {4,4} {5,4}   {6}' -f 'execucao (arquivo)', 'total', 'g1', 'g2', 'g3', 'g4', 'classes do grupo 3 (corrigidas)'))
foreach ($r in ($all | Group-Object run)) {
  $c = @{ 1 = 0; 2 = 0; 3 = 0; 4 = 0 }; foreach ($x in $r.Group) { $c[[int]$x.grupo]++ }
  $g3 = (@($r.Group | Where-Object { $_.grupo -eq 3 }) | Group-Object classe_corrigida | Sort-Object Name | ForEach-Object { '{0} {1}' -f $_.Name, $_.Count }) -join ', '
  $lines.Add(('{0,-52} {1,5} {2,4} {3,4} {4,4} {5,4}   {6}' -f $r.Name, $r.Count, $c[1], $c[2], $c[3], $c[4], $g3))
}
$lines.Add('')
$lines.Add('Classes (corrigidas) dentro de cada grupo, por execucao:')
foreach ($r in ($all | Group-Object run)) {
  foreach ($gn in 1..4) {
    $cl = @($r.Group | Where-Object { $_.grupo -eq $gn } | Group-Object classe_corrigida | Sort-Object Name | ForEach-Object { '{0} {1}' -f $_.Name, $_.Count })
    if ($cl.Count) { $lines.Add(('  {0} g{1}: {2}' -f $r.Name, $gn, ($cl -join ', '))) }
  }
}
$lines.Add('')
$lines.Add('Classe original -> grupo (todas as execucoes): onde o classificador antigo dizia DESFOQUE/PARCIAL e o grupo NAO e 3')
foreach ($x in ($all | Where-Object { $_.classe_original -in 'DESFOQUE', 'PARCIAL' -and $_.grupo -ne 3 } | Group-Object run, grupo_nome, classe_original)) { $lines.Add(('  {0}: {1}' -f $x.Name, $x.Count)) }
$lines.Add('')
$lines.Add('Medicoes ANTES da aplicacao que o classificador antigo chamava de DESFOQUE ou PARCIAL:')
$pre = @($all | Where-Object { $_.grupo -eq 1 -and $_.classe_original -in 'DESFOQUE', 'PARCIAL' })
if ($pre.Count) { foreach ($x in $pre) { $lines.Add(('  {0} {1} passo {2}: {3} ({4})' -f $x.run, $x.cenario, $x.passo, $x.classe_original, $x.razoes)) } } else { $lines.Add('  nenhuma') }
$lines.Add('')
$unknownN = @($all | Where-Object { [string]$_.aplicado -ceq 'desconhecido' }).Count
if ($unknownN) { $lines.Add(('Aplicacao DESCONHECIDA (sequencia incompleta/divergente ou ret_api ausente/vazio): {0} medicoes, todas no G4 como APLICACAO-DESCONHECIDA.' -f $unknownN)); $lines.Add('') }
$lines.Add(('Total geral: {0} medicoes; g1 {1}, g2 {2}, g3 {3}, g4 {4}' -f $all.Count, @($all | Where-Object grupo -eq 1).Count, @($all | Where-Object grupo -eq 2).Count, @($all | Where-Object grupo -eq 3).Count, @($all | Where-Object grupo -eq 4).Count))
if ($notes.Count) { $lines.Add(''); $lines.Add('Avisos de conferencia:'); foreach ($n in $notes) { $lines.Add('  ' + $n) } }
$lines | Set-Content -LiteralPath (Join-Path $OutDir 'fase3-contagens.txt') -Encoding UTF8
$lines | ForEach-Object { Write-Host $_ }
