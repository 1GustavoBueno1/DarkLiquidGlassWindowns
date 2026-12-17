<#
.SYNOPSIS
  Regressao do agrupamento das medicoes da fase 3 (B3 da revisao do Codex). So ASCII. Codigo de saida: 0 aprovado; 1 falhou.
  Casos sinteticos (controles negativos: o que NAO pode ir para o grupo 3) e os CSVs historicos versionados.
#>
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 3.0
. (Join-Path $PSScriptRoot 'Cenarios-fase3.ps1')
. (Join-Path $PSScriptRoot 'Grupos-fase3.ps1')
$fail = 0
function Assert-True([string]$Name, [bool]$Cond, [string]$Info) {
  if (-not $Cond) { $script:fail++ }
  Write-Host ('  [{0}] {1}: {2}' -f $(if ($Cond) { 'OK ' } else { 'ERRO' }), $Name, $Info)
}
$self = [int64]0x440582; $bd = [int64]0x1902F2; $tray = [int64]131216; $main = [int64]0x2A0001; $other = [int64]0x7B0002
$oth = [int64[]]@($bd, $tray, $main)

Write-Host 'Get-Fase3Group: so o grupo 3 sustenta "persiste fora do foco"'
Assert-True 'antes da aplicacao e grupo 1, mesmo com tudo "perfeito"' ((Get-Fase3Group -Applied $false -FgHwnd $bd -SelfHwnds @($self) -ConfirmedOthers $oth -TopHwnd $self) -eq 1) 'outro em foco, regiao descoberta, mas o efeito ainda nao tinha sido aplicado'
Assert-True 'a propria janela em foco e grupo 2 (nao e "fora do foco")' ((Get-Fase3Group -Applied $true -FgHwnd $self -SelfHwnds @($self) -ConfirmedOthers $oth -TopHwnd $self) -eq 2) 'fg = janela medida'
Assert-True 'outro HWND confirmado + regiao descoberta = grupo 3' ((Get-Fase3Group -Applied $true -FgHwnd $bd -SelfHwnds @($self) -ConfirmedOthers $oth -TopHwnd $self) -eq 3) 'fundo de teste em foco, HWND no ponto = a janela'
Assert-True 'CONTROLE: barra de tarefas em foco + descoberta = grupo 3' ((Get-Fase3Group -Applied $true -FgHwnd $tray -SelfHwnds @($self) -ConfirmedOthers $oth -TopHwnd $self) -eq 3) 'Shell_TrayWnd'
Assert-True 'CONTROLE: outro HWND em foco mas regiao COBERTA (HWND no ponto = o fundo) = grupo 4' ((Get-Fase3Group -Applied $true -FgHwnd $bd -SelfHwnds @($self) -ConfirmedOthers $oth -TopHwnd $bd) -eq 4) 'o caso TA1 da run7: SEM EFEITO medido sob o fundo de teste'
Assert-True 'CONTROLE: HWND no ponto nao registrado (CSVs antigos) = grupo 4' ((Get-Fase3Group -Applied $true -FgHwnd $bd -SelfHwnds @($self) -ConfirmedOthers $oth -TopHwnd $null) -eq 4) 'sem registro nao ha identidade'
Assert-True 'CONTROLE: primeiro plano nao confirmado como outra janela = grupo 4' ((Get-Fase3Group -Applied $true -FgHwnd $other -SelfHwnds @($self) -ConfirmedOthers $oth -TopHwnd $self) -eq 4) 'HWND desconhecido em foco'
Assert-True 'CONTROLE: primeiro plano nao registrado = grupo 4' ((Get-Fase3Group -Applied $true -FgHwnd $null -SelfHwnds @($self) -ConfirmedOthers $oth -TopHwnd $self) -eq 4) 'sem fg'
Assert-True 'CONTROLE: janela medida desconhecida (SelfHwnds vazio) nunca e grupo 3' ((Get-Fase3Group -Applied $true -FgHwnd $bd -SelfHwnds ([int64[]]@()) -ConfirmedOthers $oth -TopHwnd $self) -eq 4) 'sem identidade da janela'

Write-Host 'Test-Fase3Applied: medicoes anteriores a aplicacao'
function Get-Cenario([string]$n) { $S | Where-Object { ($_.Name -split ' ')[0] -eq $n } | Select-Object -First 1 }
$b1 = Get-Cenario 'B1'; $b2 = Get-Cenario 'B2'; $n2 = Get-Cenario 'N2'; $ta1 = Get-Cenario 'TA1'; $tb1 = Get-Cenario 'TB1'; $d2 = Get-Cenario 'D2'
Assert-True 'B1 (~apply4 antes de exibir): aplicado ja no primeiro passo medido (show)' (Test-Fase3Applied $b1 1) 'steps: ~apply4, show'
Assert-True 'B2 (~show, apply4): o passo apply4 medido, com ret_api=1, ja e DEPOIS de aplicar' (Test-Fase3Applied $b2 1 @{ 1 = @{ Has = $true; Value = '1' } }) 'apply4 ret_api=1'
Assert-True 'B2: o mesmo passo SEM ret_api nao e aplicado (desconhecido)' (-not (Test-Fase3Applied $b2 1)) 'sem retorno'
Assert-True 'N2: fg-self ANTES do apply4 = nao aplicado' (-not (Test-Fase3Applied $n2 1)) 'steps: ~show, fg-self, apply4'
Assert-True 'N2: depois do apply4 (ret_api=1) = aplicado' (Test-Fase3Applied $n2 2 @{ 2 = @{ Has = $true; Value = '1' } }) 'apply4 ret_api=1'
Assert-True 'TA1 (--glass-lab-acrylic): aplicado desde a criacao' (Test-Fase3Applied $ta1 0) 'set_effects antes de exibir'
Assert-True 'TB1 (--glass-lab, SWCA de fora): fg-other ANTES do apply4 = nao aplicado' (-not (Test-Fase3Applied $tb1 0)) 'steps: fg-other, apply4'
Assert-True 'D2: fg-other antes do apply4 (so dwmbb) = nao aplicado' (-not (Test-Fase3Applied $d2 0)) 'DwmEnableBlurBehindWindow nao e o efeito pedido'

Write-Host 'Analise dos CSVs historicos (fase3-reclassificado.csv gerado em pasta temporaria)'
$tmp = Join-Path ([IO.Path]::GetTempPath()) ('fase3-grupos-' + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory $tmp | Out-Null
try {
  & (Join-Path $PSScriptRoot 'reclassificar-fase3.ps1') -OutDir $tmp *> $null
  $r = @(Import-Csv -LiteralPath (Join-Path $tmp 'fase3-reclassificado.csv'))
  Assert-True 'todas as sequencias de passos conferem com a tabela de cenarios' (@($r | Where-Object { $_.csv_confere -ne 'True' }).Count -eq 0) ('{0} medicoes' -f $r.Count)
  $pubDir = Join-Path $PSScriptRoot '..\..\..\..\docs\poc\2.1.3-dados\fase3'
  foreach ($f in 'fase3-reclassificado.csv', 'fase3-contagens.txt') {
    $a = (Get-FileHash -LiteralPath (Join-Path $tmp $f) -Algorithm SHA256).Hash; $b = (Get-FileHash -LiteralPath (Join-Path $pubDir $f) -Algorithm SHA256).Hash
    Assert-True "$f regenerado e IDENTICO byte a byte ao publicado" ($a -eq $b) ($a.Substring(0, 16))
  }
  Assert-True 'nenhuma medicao historica com aplicacao desconhecida' (@($r | Where-Object { $_.aplicado -ceq 'desconhecido' }).Count -eq 0) '0 de 295'
  $cnt = @{ 1 = 0; 2 = 0; 3 = 0; 4 = 0 }; foreach ($x in $r) { $cnt[[int]$x.grupo]++ }
  Assert-True 'contagens historicas 33/46/57/159' ($cnt[1] -eq 33 -and $cnt[2] -eq 46 -and $cnt[3] -eq 57 -and $cnt[4] -eq 159) ('{0}/{1}/{2}/{3}' -f $cnt[1], $cnt[2], $cnt[3], $cnt[4])
  $pre = @($r | Where-Object { $_.grupo -eq '1' })
  Assert-True 'nenhuma medicao anterior a aplicacao aparece como DESFOQUE ou PARCIAL' (@($pre | Where-Object { $_.classe_corrigida -in 'DESFOQUE', 'PARCIAL' }).Count -eq 0) ('{0} medicoes no grupo 1, todas ANTES-DA-APLICACAO' -f $pre.Count)
  $was = @($pre | Where-Object { $_.classe_original -in 'DESFOQUE', 'PARCIAL' })
  Assert-True 'o classificador antigo chamava 11 delas de DESFOQUE/PARCIAL (defeito reproduzido)' ($was.Count -eq 11 -and @($was | Where-Object classe_original -eq 'DESFOQUE').Count -eq 8 -and @($was | Where-Object classe_original -eq 'PARCIAL').Count -eq 3) ('{0} (DESFOQUE {1}, PARCIAL {2})' -f $was.Count, @($was | Where-Object classe_original -eq 'DESFOQUE').Count, @($was | Where-Object classe_original -eq 'PARCIAL').Count)
  $g3 = @($r | Where-Object { $_.grupo -eq '3' })
  Assert-True 'grupo 3 so existe onde o HWND no ponto foi registrado (run7 em diante)' (@($g3 | Where-Object { $_.registro_topo -ne 'True' }).Count -eq 0 -and @($g3 | Where-Object { $_.run -match '^run[2-6]' }).Count -eq 0) ('{0} medicoes; runs: {1}' -f $g3.Count, (($g3 | Group-Object run | ForEach-Object { $_.Name }) -join ', '))
  Assert-True 'todo grupo 3 tem o HWND no ponto = a janela medida e o primeiro plano = outro HWND' (@($g3 | Where-Object { $ids = @($_.janela_hwnds -split ';'); $ids -notcontains $_.topo_hwnd -or $ids -contains $_.fg_hwnd -or (@($_.outros_confirmados -split ';') -notcontains $_.fg_hwnd) }).Count -eq 0) 'conferido linha a linha'
  Assert-True 'nenhum SEM EFEITO no grupo 3 e todos os SEM EFEITO fora do grupo 3 sao nao-afirmaveis' (@($g3 | Where-Object { $_.classe_corrigida -ne 'DESFOQUE' }).Count -eq 0) ('grupo 3: {0}' -f ((($g3 | Group-Object classe_corrigida) | ForEach-Object { '{0} {1}' -f $_.Name, $_.Count }) -join ', '))
  $ta1r7 = @($r | Where-Object { $_.run -eq 'run7-prova-de-cobertura' -and $_.cenario -eq 'TA1' -and $_.passo -eq 'fg-other' })
  Assert-True 'CONTROLE: TA1 da run7 (lab coberta pelo fundo) NAO e grupo 3' ($ta1r7.Count -eq 2 -and @($ta1r7 | Where-Object { $_.grupo -eq '3' }).Count -eq 0) ('grupos: ' + (($ta1r7 | ForEach-Object { $_.grupo }) -join ','))
  $nat = @($r | Where-Object { $_.run -in 'run2-matriz-foco-confirmado-lab-nao-topmost', 'run3-janela-com-legenda', 'run4-dwm-blur-behind' -and $_.cenario -match '^[BNCD]' })
  Assert-True 'CONTROLE: as janelas nativas de run2/run3/run4 (sem HWND no ponto) nao sustentam "persiste fora do foco"' ($nat.Count -gt 0 -and @($nat | Where-Object { $_.grupo -eq '3' }).Count -eq 0) ('{0} medicoes, 0 no grupo 3' -f $nat.Count)
}
finally { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }

Write-Host 'ret_api: o retorno da aplicacao e respeitado; sequencia incompleta/divergente = aplicacao DESCONHECIDA'
# CSVs sinteticos do cenario D2 (steps: ~dwmbb, ~show, fg-other, apply4, fg-taskbar, fg-other). Cenario real da tabela.
$cols = 'cenario', 'passo', 'classe', 'razoes', 'lum_rel', 'accent_lido', 'fg_confirmado', 'quadros', 'quadros_desfocados_pct', 'chamada_ms', 'ret_api', 'fg', 'topo_no_ponto', 'ultimo_raise'
$fgBd = 'hwnd=1705564 classe=WindowsForms10.Window.8.app.0.18f0a59_r10_ad1 pid=11152'; $fgTray = 'hwnd=131216 classe=Shell_TrayWnd pid=10620'
$topSelf = 'PoC 2.1.3 fase 3 - janela de experimento [0x400534]'
function New-D2Row([string]$Passo, [string]$Classe, [string]$Fg, [string]$Conf, [string]$Ret) {
  $o = [ordered]@{}; foreach ($c in $cols) { $o[$c] = '' }
  $o.cenario = 'D2'; $o.passo = $Passo; $o.classe = $Classe; $o.razoes = '1%/3%/8%'; $o.lum_rel = '309%'; $o.fg = $Fg; $o.fg_confirmado = $Conf; $o.ret_api = $Ret; $o.topo_no_ponto = $topSelf
  [pscustomobject]$o
}
function Invoke-Reclass($Rows, [switch]$DropRetColumn) {
  $d = Join-Path ([IO.Path]::GetTempPath()) ('fase3-sint-' + [guid]::NewGuid().ToString('N')); New-Item -ItemType Directory $d | Out-Null
  $o = Join-Path $d 'out'; New-Item -ItemType Directory $o | Out-Null
  $r = @($Rows); if ($DropRetColumn) { $r = @($r | Select-Object -Property ($cols | Where-Object { $_ -ne 'ret_api' })) }
  $r | Export-Csv -LiteralPath (Join-Path $d 'run-sint.csv') -NoTypeInformation -Encoding UTF8
  try { & (Join-Path $PSScriptRoot 'reclassificar-fase3.ps1') -DataDir $d -OutDir $o *> $null; return , @(Import-Csv -LiteralPath (Join-Path $o 'fase3-reclassificado.csv')) }
  finally { Remove-Item $d -Recurse -Force -ErrorAction SilentlyContinue }
}
function New-D2([string]$Ret, [int]$Take = 4) {
  @((New-D2Row 'fg-other' 'PARCIAL' $fgBd 'True' ''), (New-D2Row 'apply4' 'DESFOQUE' $fgBd '' $Ret), (New-D2Row 'fg-taskbar' 'DESFOQUE' $fgTray 'True' ''), (New-D2Row 'fg-other' 'DESFOQUE' $fgBd 'True' '')) | Select-Object -First $Take
}
$ctl = Invoke-Reclass (New-D2 '1')
Assert-True 'CONTROLE: apply4 com ret_api=1 -> G1, G3, G3, G3' ((($ctl | ForEach-Object { $_.grupo }) -join ',') -eq '1,3,3,3') (($ctl | ForEach-Object { $_.grupo }) -join ',')
$z = Invoke-Reclass (New-D2 '0')
Assert-True 'CODEX: apply4 com ret_api=0 = nao aplicado: nada vira G3 nem DESFOQUE' (@($z | Where-Object { $_.grupo -eq '3' -or $_.classe_corrigida -in 'DESFOQUE', 'PARCIAL' }).Count -eq 0 -and @($z | Where-Object { $_.aplicado -eq 'False' }).Count -eq 4) (($z | ForEach-Object { '{0}/{1}/{2}' -f $_.grupo, $_.classe_corrigida, $_.aplicado }) -join ' ')
$inc = Invoke-Reclass (New-D2 '1' 1)
Assert-True 'CODEX: CSV interrompido de D2 = aplicacao desconhecida, nunca DESFOQUE/PARCIAL nem G3' ($inc.Count -eq 1 -and $inc[0].aplicado -eq 'desconhecido' -and $inc[0].grupo -eq '4' -and $inc[0].classe_corrigida -eq 'APLICACAO-DESCONHECIDA') (($inc | ForEach-Object { '{0}/{1}/{2}' -f $_.grupo, $_.classe_corrigida, $_.aplicado }) -join ' ')
$inc3 = Invoke-Reclass (New-D2 '1' 3)
Assert-True 'CSV interrompido em 3 de 4 linhas: todas desconhecidas' (@($inc3 | Where-Object { $_.aplicado -eq 'desconhecido' -and $_.grupo -ne '3' -and $_.classe_corrigida -eq 'APLICACAO-DESCONHECIDA' }).Count -eq 3) '3 linhas'
$emp = Invoke-Reclass (New-D2 '')
Assert-True 'coluna ret_api VAZIA numa linha apply: desconhecida (nao e retorno 0 nem 1)' (@($emp | Where-Object { $_.aplicado -eq 'desconhecido' -and $_.grupo -ne '3' }).Count -eq 3 -and $emp[0].aplicado -eq 'False') (($emp | ForEach-Object { '{0}/{1}/{2}' -f $_.grupo, $_.classe_corrigida, $_.aplicado }) -join ' ')
$abs = Invoke-Reclass (New-D2 '1') -DropRetColumn
Assert-True 'coluna ret_api AUSENTE: linhas do apply em diante desconhecidas' (@($abs | Where-Object { $_.aplicado -eq 'desconhecido' -and $_.grupo -ne '3' }).Count -eq 3) (($abs | ForEach-Object { '{0}/{1}/{2}' -f $_.grupo, $_.classe_corrigida, $_.aplicado }) -join ' ')
$txt = Invoke-Reclass (New-D2 'erro')
Assert-True 'ret_api nao numerico: desconhecida' (@($txt | Where-Object { $_.aplicado -eq 'desconhecido' -and $_.grupo -ne '3' }).Count -eq 3) 'erro'
Assert-True 'a armadilha do PowerShell existe: 0 -eq "" e True' ((0 -eq '') -eq $true) '0 -eq "" = True (por isso a vacuidade e testada com IsNullOrWhiteSpace)'
$div = New-D2 '1'; $div[2].passo = 'fg-self'
$dv = Invoke-Reclass $div
Assert-True 'sequencia DIVERGENTE da tabela: aplicacao desconhecida' (@($dv | Where-Object { $_.aplicado -eq 'desconhecido' -and $_.grupo -ne '3' -and $_.classe_corrigida -eq 'APLICACAO-DESCONHECIDA' }).Count -eq 4) (($dv | ForEach-Object { $_.aplicado }) -join ',')
$ghost = New-D2 '1'; foreach ($g in $ghost) { $g.cenario = 'ZZ9' }
$gh = Invoke-Reclass $ghost
Assert-True 'cenario fora da tabela: desconhecida, nunca G3' (@($gh | Where-Object { $_.aplicado -eq 'desconhecido' -and $_.grupo -ne '3' }).Count -eq 4) (($gh | ForEach-Object { $_.aplicado }) -join ',')

if ($fail) { Write-Host "REPROVADO: $fail caso(s)"; exit 1 } else { Write-Host 'APROVADO'; exit 0 }
