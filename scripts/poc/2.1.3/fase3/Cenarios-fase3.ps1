<#
  PoC 2.1.3, fase 3 - tabela de cenarios (so dados). Dot-sourced por fase3-experimentos.ps1 e por
  reclassificar-fase3.ps1, para que o experimento e a reclassificacao dos CSVs historicos usem a MESMA
  definicao de "quando o efeito foi aplicado" (Steps; LabArgs '--glass-lab-acrylic' aplica o acrilico ANTES de exibir).
  Passo prefixado por '~' = executado sem medicao. Nenhuma logica aqui.
#>
$S = @(
  # Janela estilo barra (WS_EX_NOACTIVATE), nunca no primeiro plano.
  @{ Name = 'B1 barra,  aplica OCULTA acrilico4';   Kind = 'Bar'; NoAct = $true;  Steps = '~apply4', 'show', 'fg-other', 'fg-taskbar', 'fg-other' },
  @{ Name = 'B2 barra,  aplica VISIVEL acrilico4';  Kind = 'Bar'; NoAct = $true;  Steps = '~show', 'apply4', 'fg-other', 'fg-taskbar', 'fg-other' },
  @{ Name = 'B3 barra,  aplica OCULTA blur3';       Kind = 'Bar'; NoAct = $true;  Steps = '~apply3', 'show', 'fg-other', 'fg-taskbar', 'fg-other' },
  @{ Name = 'B4 barra,  aplica VISIVEL blur3';      Kind = 'Bar'; NoAct = $true;  Steps = '~show', 'apply3', 'fg-other', 'fg-taskbar', 'fg-other' },
  # Janela comum (ativavel): ativada no show e depois desativada.
  @{ Name = 'N1 comum,  OCULTA acrilico4, ativa->desativa'; Kind = 'Bar'; NoAct = $false; Steps = '~apply4', 'showact', 'fg-other', 'fg-self', 'fg-taskbar' },
  @{ Name = 'N2 comum,  VISIVEL acrilico4, ativa->desativa'; Kind = 'Bar'; NoAct = $false; Steps = '~show', 'fg-self', 'apply4', 'fg-other', 'fg-self', 'fg-taskbar' },
  @{ Name = 'N3 comum,  OCULTA acrilico4, nunca ativa';      Kind = 'Bar'; NoAct = $false; Steps = '~apply4', 'show', 'fg-other', 'fg-taskbar' },
  @{ Name = 'N4 comum,  OCULTA blur3, ativa->desativa';      Kind = 'Bar'; NoAct = $false; Steps = '~apply3', 'showact', 'fg-other', 'fg-self', 'fg-taskbar' },
  @{ Name = 'N5 comum,  VISIVEL blur3, ativa->desativa';     Kind = 'Bar'; NoAct = $false; Steps = '~show', 'fg-self', 'apply3', 'fg-other', 'fg-self', 'fg-taskbar' },
  # Hipotese H_CAPTION: o tao cria TODA janela com WS_CAPTION|WS_SYSMENU (a legenda e escondida em WM_NCCALCSIZE).
  # Janelas proprias COM legenda (estilo 0x14CA0000 + SS_BLACKRECT, ex APPWINDOW|TOPMOST), sem WS_POPUP.
  @{ Name = 'C1 legenda, VISIVEL acrilico4, ativa->desativa'; Kind = 'Bar'; Caption = $true; NoAct = $false; Steps = '~show', 'fg-self', 'apply4', 'fg-other', 'fg-self', 'fg-taskbar', 'fg-other' },
  @{ Name = 'C2 legenda, VISIVEL acrilico4, nunca ativa';     Kind = 'Bar'; Caption = $true; NoAct = $false; Steps = '~show', 'fg-other', 'apply4', 'fg-taskbar', 'fg-other' },
  @{ Name = 'C3 legenda, OCULTA acrilico4, ativa->desativa';  Kind = 'Bar'; Caption = $true; NoAct = $false; Steps = '~apply4', 'showact', 'fg-other', 'fg-self', 'fg-taskbar' },
  @{ Name = 'C4 legenda, VISIVEL blur3, ativa->desativa';     Kind = 'Bar'; Caption = $true; NoAct = $false; Steps = '~show', 'fg-self', 'apply3', 'fg-other', 'fg-self', 'fg-taskbar' },
  @{ Name = 'C5 legenda + NOACTIVATE, VISIVEL acrilico4';     Kind = 'Bar'; Caption = $true; NoAct = $true;  Steps = '~show', 'fg-other', 'apply4', 'fg-taskbar', 'fg-other' },
  # Hipotese H_DWMBB: o tao chama DwmEnableBlurBehindWindow (regiao vazia) em toda janela transparente; testa a combinacao com SWCA.
  @{ Name = 'D1 dwmBB + acrilico4 VISIVEL, ativa->desativa'; Kind = 'Bar'; NoAct = $false; Steps = '~dwmbb', '~show', 'fg-self', 'apply4', 'fg-other', 'fg-self', 'fg-taskbar', 'fg-other' },
  @{ Name = 'D2 dwmBB + acrilico4 VISIVEL, nunca ativa';     Kind = 'Bar'; NoAct = $false; Steps = '~dwmbb', '~show', 'fg-other', 'apply4', 'fg-taskbar', 'fg-other' },
  @{ Name = 'D3 dwmBB + acrilico4 OCULTA, ativa->desativa';  Kind = 'Bar'; NoAct = $false; Steps = '~dwmbb', '~apply4', 'showact', 'fg-other', 'fg-self', 'fg-taskbar' },
  @{ Name = 'D4 dwmBB + blur3 VISIVEL, nunca ativa';         Kind = 'Bar'; NoAct = $false; Steps = '~dwmbb', '~show', 'fg-other', 'apply3', 'fg-taskbar', 'fg-other' },
  # Janela principal do MESMO processo em primeiro plano (a principal e a lab compartilham a thread de interface do tao).
  @{ Name = 'M1 lab set_effects, foco na principal do mesmo app'; Kind = 'Lab'; LabArgs = @('--glass-lab-acrylic'); Steps = 'fg-main', 'fg-other', 'fg-main', 'fg-self', 'fg-main' },
  @{ Name = 'M2 lab SWCA de fora, foco na principal do mesmo app'; Kind = 'Lab'; LabArgs = @('--glass-lab'); Steps = 'fg-main', 'apply4', 'fg-other', 'fg-main' },
  # Janela do Tauri com WS_EX_NOACTIVATE (como focusable(false)), como uma barra: nunca recebe foco.
  @{ Name = 'N6 lab set_effects + NOACTIVATE, foco fora'; Kind = 'Lab'; LabArgs = @('--glass-lab-acrylic'); Steps = 'noact', 'fg-other', 'fg-taskbar', 'fg-other' },
  @{ Name = 'N7 lab SWCA de fora + NOACTIVATE, nunca ativa'; Kind = 'Lab'; LabArgs = @('--glass-lab'); Steps = 'noact', 'fg-other', 'apply4', 'fg-taskbar', 'fg-other' },
  @{ Name = 'N8 lab blur3 de fora + NOACTIVATE, nunca ativa'; Kind = 'Lab'; LabArgs = @('--glass-lab'); Steps = 'noact', 'fg-other', 'apply3', 'fg-taskbar', 'fg-other' },
  # Janela principal do app MINIMIZADA (como na sonda 4 da fase 1) em vez de enviada ao fundo.
  @{ Name = 'Q1 lab set_effects, principal minimizada, foco -> outro'; Kind = 'Lab'; MinMain = $true; LabArgs = @('--glass-lab-acrylic'); Steps = 'fg-other', 'fg-taskbar', 'fg-other' },
  @{ Name = 'Q2 lab SWCA de fora (ativa), principal minimizada, sai'; Kind = 'Lab'; MinMain = $true; LabArgs = @('--glass-lab'); Steps = 'fg-self', 'apply4', 'fg-other', 'fg-taskbar', 'fg-other' },
  @{ Name = 'Q3 lab SWCA de fora (nunca ativa), principal minimizada'; Kind = 'Lab'; MinMain = $true; LabArgs = @('--glass-lab'); Steps = 'fg-other', 'apply4', 'fg-taskbar', 'fg-other' },
  # Blur (estado 3) na janela do Tauri (item 5).
  @{ Name = 'L3 lab blur3 aplicado ativa, depois sai';    Kind = 'Lab'; LabArgs = @('--glass-lab'); Steps = 'fg-self', 'apply3', 'fg-other', 'fg-self', 'fg-taskbar' },
  @{ Name = 'L4 lab blur3 aplicado nunca ativa';          Kind = 'Lab'; LabArgs = @('--glass-lab'); Steps = 'fg-other', 'apply3', 'fg-taskbar', 'fg-other' },
  # Reaplicação em evento de foco (item 6): barra, aplicada oculta; gancho reaplica a cada troca de primeiro plano.
  @{ Name = 'R1 barra, OCULTA acrilico4 + reaplica em foco'; Kind = 'Bar'; NoAct = $true; Reapply = @(4, 0); Steps = '~apply4', 'show', 'fg-other', 'fg-taskbar', 'fg-other' },
  @{ Name = 'R2 comum, OCULTA acrilico4 + reaplica em foco'; Kind = 'Bar'; NoAct = $false; Reapply = @(4, 0); Steps = '~apply4', 'showact', 'fg-other', 'fg-self', 'fg-taskbar', 'fg-other' },
  # Janela do Tauri (Glass Lab). Caminho A: set_effects de dentro (--glass-lab-acrylic). Caminho B: SWCA de fora.
  @{ Name = 'TA1 lab set_effects (caminho A), foco -> outro';  Kind = 'Lab'; LabArgs = @('--glass-lab-acrylic'); Steps = 'fg-other', 'fg-taskbar', 'fg-other' },
  @{ Name = 'TA2 lab set_effects, ativa, depois desativa';     Kind = 'Lab'; LabArgs = @('--glass-lab-acrylic'); Steps = 'fg-self', 'fg-other', 'fg-self', 'fg-taskbar' },
  @{ Name = 'TB1 lab SWCA de fora (caminho B) com foco fora';  Kind = 'Lab'; LabArgs = @('--glass-lab'); Steps = 'fg-other', 'apply4', 'fg-taskbar', 'fg-other' },
  @{ Name = 'TB2 lab SWCA de fora com a lab ativa, depois sai'; Kind = 'Lab'; LabArgs = @('--glass-lab'); Steps = 'fg-self', 'apply4', 'fg-other', 'fg-self', 'fg-taskbar' },
  @{ Name = 'TC1 lab set_effects + reaplica de fora apos sumir'; Kind = 'Lab'; LabArgs = @('--glass-lab-acrylic'); Steps = 'fg-other', 'apply4', 'fg-taskbar', 'fg-other' }
)
