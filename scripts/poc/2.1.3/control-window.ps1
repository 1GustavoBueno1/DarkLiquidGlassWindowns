<#
.SYNOPSIS
  PoC 2.1.3 - janela-CONTROLE NEGATIVO "somente tinta": faz o papel da Glass Lab, mas com uma
  tinta translucida (60%, #09090B) e NENHUM desfoque. E o falso sucesso apontado pelo Codex (B1).

.DESCRIPTION
  Janela sem borda, TopMost, mesma posicao/titulo da Glass Lab e fundo #09090B com opacidade
  de janela (WS_EX_LAYERED / LWA_ALPHA), que o DWM compoe como uma tinta uniforme. Nao chama
  nenhuma API de desfoque. Usada por test-acrylic-pixels.ps1 -Control SoTinta, que DEVE reprovar.
  Nao altera configuracoes do sistema. Encerre pelo processo.
#>
param(
  [int]$X = 96, [int]$Y = 96, [int]$Width = 640, [int]$Height = 240,
  [double]$Opacity = 0.6
)
Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
$form = New-Object System.Windows.Forms.Form
# Mesmo titulo da Glass Lab (copiado de test-acrylic-pixels.ps1): a identidade do teste e por HWND.
$form.Text = 'Glass Lab ' + [char]0x2014 + ' PoC 2.1.2 (experimental)'
$form.FormBorderStyle = 'None'
$form.StartPosition = 'Manual'
$form.ShowInTaskbar = $false
$form.TopMost = $true
$form.Location = New-Object System.Drawing.Point($X, $Y)
$form.Size = New-Object System.Drawing.Size($Width, $Height)
$form.BackColor = [System.Drawing.Color]::FromArgb(0x09, 0x09, 0x0B)
$form.Opacity = $Opacity
[System.Windows.Forms.Application]::Run($form)
