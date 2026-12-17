<#
  PoC 2.1.3, fase 3 - agrupamento das medicoes (B3 da revisao do Codex). Funcoes PURAS, sem E/S.
  Dot-sourced por fase3-experimentos.ps1 (em tempo de execucao) e por reclassificar-fase3.ps1 (CSVs historicos).

  Cada medicao cai em UM de quatro grupos. SO o grupo 3 sustenta "o efeito persiste fora do foco":
    1 ANTES-DA-APLICACAO     o efeito ainda nao tinha sido aplicado quando a medicao foi feita (nada a dizer sobre o efeito);
    2 FOCO-NA-JANELA         a propria janela medida era o primeiro plano (nao e "fora do foco");
    3 FORA-DO-FOCO-DESCOBERTA  efeito aplicado, OUTRO HWND confirmado em primeiro plano E a janela de topo no ponto medido
                             era a propria janela (regiao descoberta, identidade registrada);
    4 COBERTA-OU-NAO-IDENTIFICADA  tudo o mais: a regiao pode estar coberta, ou o HWND no ponto nao foi registrado, ou o
                             primeiro plano nao e um outro HWND confirmado. Nada se afirma sobre o efeito.
#>

$script:Fase3Grupos = @{ 1 = 'ANTES-DA-APLICACAO'; 2 = 'FOCO-NA-JANELA'; 3 = 'FORA-DO-FOCO-DESCOBERTA'; 4 = 'COBERTA-OU-NAO-IDENTIFICADA' }

# 'hwnd=7341370 classe=... pid=13476' -> 7341370 ($null se nao ha)
function ConvertFrom-Fase3Fg([string]$Text) {
  if ($Text -match 'hwnd=(\d+)') { [int64]$Matches[1] } else { $null }
}
# 'Titulo [0x440582]' -> @{ Title; Hwnd } ($null se nao ha registro, como nos CSVs anteriores a run7)
function ConvertFrom-Fase3Top([string]$Text) {
  if ([string]::IsNullOrWhiteSpace($Text)) { return $null }
  if ($Text -match '^(?<t>.*) \[0x(?<h>[0-9A-Fa-f]+)\]$') { [pscustomobject]@{ Title = $Matches['t']; Hwnd = [Convert]::ToInt64($Matches['h'], 16) } } else { $null }
}

# O efeito ja tinha sido aplicado QUANDO a medicao do passo $StepIndex (0-based, em $Scenario.Steps) foi feita?
# Aplicado = '--glass-lab-acrylic' (set_effects, antes de exibir a janela) ou um passo apply3/apply4 em indice <= $StepIndex
# (a medicao vem DEPOIS do passo); apply0 desfaz. Nao ha como saber, so pela tabela, se a chamada retornou sucesso: o
# experimento em tempo de execucao usa o retorno real (ver fase3-experimentos.ps1).
function Test-Fase3Applied($Scenario, [int]$StepIndex, $RetByStep = @{}) {
  (Get-Fase3AppliedState $Scenario $StepIndex $RetByStep) -eq 'sim'   # so 'sim' e verdadeiro; 'desconhecido' NAO e aplicado
}

# Estado da aplicacao ('sim' | 'nao' | 'desconhecido') quando a medicao do passo $StepIndex foi feita.
#   $RetByStep[indice do passo] = @{ Has = a coluna ret_api existe no CSV; Value = o texto da celula }, so para os passos
#   medidos. Regras (revisao de encerramento):
#   - passo apply medido: o retorno MANDA. Coluna ausente, celula vazia ou nao numerica = 'desconhecido' (nunca 'sim');
#     retorno 0 = nao aplicou (o estado anterior continua); retorno diferente de 0 = 'sim'. ATENCAO: em PowerShell
#     `0 -eq ''` e True, por isso a vacuidade e testada com IsNullOrWhiteSpace ANTES de converter para numero;
#   - passo ~apply (sem linha no CSV): so a tabela de cenarios (inferencia, documentada);
#   - '--glass-lab-acrylic' = 'sim' desde a criacao (set_effects antes de exibir).
function Get-Fase3AppliedState($Scenario, [int]$StepIndex, $RetByStep = @{}) {
  $state = 'nao'
  if ($Scenario.ContainsKey('LabArgs') -and (@($Scenario.LabArgs) -contains '--glass-lab-acrylic')) { $state = 'sim' }
  for ($i = 0; $i -le $StepIndex -and $i -lt @($Scenario.Steps).Count; $i++) {
    $raw = [string]@($Scenario.Steps)[$i]
    $s = $raw.TrimStart('~')
    if ($s -notmatch '^apply(\d)$') { continue }
    $st = [int]$Matches[1]
    if ($raw.StartsWith('~')) { $state = $(if ($st -ne 0) { 'sim' } else { 'nao' }); continue }
    $r = if ($RetByStep.ContainsKey($i)) { $RetByStep[$i] } else { $null }
    if ($null -eq $r -or -not $r.Has -or [string]::IsNullOrWhiteSpace([string]$r.Value)) { $state = 'desconhecido'; continue }
    $n = 0
    if (-not [int]::TryParse(([string]$r.Value).Trim(), [Globalization.NumberStyles]::Integer, [Globalization.CultureInfo]::InvariantCulture, [ref]$n)) { $state = 'desconhecido'; continue }
    if ($n -eq 0) { continue }                       # a chamada falhou: o estado anterior continua
    $state = $(if ($st -ne 0) { 'sim' } else { 'nao' })
  }
  $state
}

# Grupo (1..4) de uma medicao. -Applied: $true | $false | $null/'desconhecido' (desconhecido = G4, nunca G1/G3).
#   Applied          o efeito ja tinha sido aplicado?
#   FgHwnd           primeiro plano lido junto da medicao ($null = nao registrado)
#   SelfHwnds        HWNDs da janela medida
#   ConfirmedOthers  HWNDs confirmados (fg_confirmado) como OUTRAS janelas nesta execucao do cenario (fundo de teste, barra, principal)
#   TopHwnd          janela de topo no ponto medido ($null = nao registrada)
function Get-Fase3Group {
  param($Applied, $FgHwnd, [int64[]]$SelfHwnds, [int64[]]$ConfirmedOthers, $TopHwnd)
  if ($null -eq $Applied -or ($Applied -is [string] -and $Applied -eq 'desconhecido')) { return 4 }
  if (-not [bool]$Applied) { return 1 }
  if ($null -ne $FgHwnd -and $SelfHwnds -contains [int64]$FgHwnd) { return 2 }
  $otherInFocus = ($null -ne $FgHwnd) -and ($ConfirmedOthers -contains [int64]$FgHwnd)
  $uncovered = ($null -ne $TopHwnd) -and ($SelfHwnds -contains [int64]$TopHwnd)
  if ($otherInFocus -and $uncovered) { return 3 }
  4
}
