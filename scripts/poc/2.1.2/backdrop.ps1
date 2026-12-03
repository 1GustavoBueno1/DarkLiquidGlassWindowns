<#
.SYNOPSIS
  PoC 2.1.2 — janela de fundo real para testar a transparência da `glass-lab`.

.DESCRIPTION
  Abre uma janela WinForms comum (outra aplicação real, não uma imagem) com
  fundo magenta puro (255, 0, 255) e um texto de referência. Posicione-a atrás
  da `glass-lab` para verificar visualmente e por amostragem de pixels:

    - Região transparente  -> deve mostrar exatamente (255, 0, 255).
    - Região semi (α 0,45) -> aproximadamente (144, 4, 145).
    - Região opaca         -> exatamente (9, 9, 11).

  Com -Animate, uma barra branca atravessa a janela continuamente
  (cenário E: conteúdo em movimento atrás da janela experimental).

  Feche a janela com Alt+F4 ou encerrando o processo do PowerShell.
  Não depende do código da aplicação e não altera configurações do sistema.

.EXAMPLE
  powershell -NoProfile -ExecutionPolicy Bypass -File scripts\poc\2.1.2\backdrop.ps1
  powershell -NoProfile -ExecutionPolicy Bypass -File scripts\poc\2.1.2\backdrop.ps1 -Animate
#>
param(
  [switch]$Animate,
  [int]$X = 40,
  [int]$Y = 40,
  [int]$Width = 760,
  [int]$Height = 360
)

Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing

$form = New-Object System.Windows.Forms.Form
$form.Text = 'PoC 2.1.2 - fundo real'
$form.FormBorderStyle = 'None'
$form.StartPosition = 'Manual'
$form.Location = New-Object System.Drawing.Point($X, $Y)
$form.Size = New-Object System.Drawing.Size($Width, $Height)
$form.BackColor = [System.Drawing.Color]::FromArgb(255, 0, 255)

# Double buffering evita flicker na animação.
$doubleBuffered = [System.Windows.Forms.Control].GetProperty(
  'DoubleBuffered', [System.Reflection.BindingFlags]'Instance,NonPublic')
$doubleBuffered.SetValue($form, $true, $null)

$script:barX = 0
$font = New-Object System.Drawing.Font('Segoe UI', 14, [System.Drawing.FontStyle]::Bold)

$form.Add_Paint({
  param($sender, $e)
  $e.Graphics.DrawString('FUNDO REAL (WinForms) - PoC 2.1.2', $font,
    [System.Drawing.Brushes]::White, 12, ($Height - 34))
  if ($Animate) {
    $e.Graphics.FillRectangle([System.Drawing.Brushes]::White, $script:barX, 0, 24, $Height - 40)
  }
})

if ($Animate) {
  $timer = New-Object System.Windows.Forms.Timer
  $timer.Interval = 16   # ~60 atualizações por segundo
  $timer.Add_Tick({
    $script:barX = ($script:barX + 6) % $Width
    $form.Invalidate()
  })
  $timer.Start()
}

[System.Windows.Forms.Application]::Run($form)
