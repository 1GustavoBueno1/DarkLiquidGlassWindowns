<#
.SYNOPSIS
  PoC 2.1.3 — fundo real com MAIS DE UMA frequência espacial, para comprovar
  desfoque por leitura de pixels.

.DESCRIPTION
  Janela WinForms sem borda, fundo azul (0, 0, 255), com três faixas horizontais
  de 50 px de altura, cada uma com listras verticais magenta (255, 0, 255):

    faixa 1: período  4 px (2 px magenta + 2 px azul)
    faixa 2: período 12 px (6 + 6)
    faixa 3: período 32 px (16 + 16)

  Com -ModeFile, o conteúdo do arquivo escolhe o modo: normal, inverted (magenta <-> azul), step
  (a faixa de 32 px vira um único degrau abrupto em StepX) ou step-inverted.

  Só o canal vermelho varia (255 nas listras, 0 no fundo); verde = 0 e azul = 255
  em todo o fundo. Isso permite detectar um flash branco (verde alto) ou
  escuro/opaco (azul baixo) sobre a janela experimental.

  As faixas ficam em Y + 100 .. Y + 250 (coordenadas de tela), alinhadas com a
  região "1 · Transparente" da Glass Lab quando ela está em (96, 96) e o fundo em
  (40, 40).

  Não depende do app e não altera configurações do sistema. Feche com Alt+F4 ou
  encerrando o processo.
#>
param(
  [int]$X = 40,
  [int]$Y = 40,
  [int]$Width = 760,
  [int]$Height = 360,
  # Se informado, o CONTEUDO deste arquivo escolhe o modo (sem reiniciar a janela):
  #   normal | inverted | step | step-inverted   (ausente/vazio = normal)
  # inverted: magenta <-> azul. step: a faixa 3 vira UM degrau (azul | magenta) em x = StepX.
  # Usado pelo teste de pixels para provar que o desfoque acompanha o fundo ATUAL.
  [string]$ModeFile = '',
  [int]$StepX = 183
)

Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing

$form = New-Object System.Windows.Forms.Form
$form.Text = 'PoC 2.1.3 - fundo em bandas'
$form.FormBorderStyle = 'None'
$form.StartPosition = 'Manual'
$form.ShowInTaskbar = $false
$form.Location = New-Object System.Drawing.Point($X, $Y)
$form.Size = New-Object System.Drawing.Size($Width, $Height)
$form.BackColor = [System.Drawing.Color]::FromArgb(0, 0, 255)

$bands = @(
  @{ Top = 100; Period = 4 },
  @{ Top = 150; Period = 12 },
  @{ Top = 200; Period = 32 }
)
$magenta = New-Object System.Drawing.SolidBrush ([System.Drawing.Color]::FromArgb(255, 0, 255))
$blue = New-Object System.Drawing.SolidBrush ([System.Drawing.Color]::FromArgb(0, 0, 255))
$script:inverted = $false
$script:step = $false
# Copia fixa de X: o laco `for ($x ...)` do Paint sobrescreveria $X (o PowerShell ignora maiusculas).
$script:formX = $X

$form.Add_Paint({
  param($sender, $e)
  $brush = if ($script:inverted) { $blue } else { $magenta }
  foreach ($b in $bands) {
    if ($script:step -and $b.Period -eq 32) {
      # Um unico degrau abrupto: patamares largos (>= 60 px) de cada lado.
      $sx = $StepX - $script:formX
      $e.Graphics.FillRectangle($brush, $sx, $b.Top, $Width - $sx, 50)
      continue
    }
    $half = [int]($b.Period / 2)
    for ($x = 0; $x -lt $Width; $x += $b.Period) {
      $e.Graphics.FillRectangle($brush, $x, $b.Top, $half, 50)
    }
  }
})

if ($ModeFile) {
  $timer = New-Object System.Windows.Forms.Timer
  $timer.Interval = 40
  $timer.Add_Tick({
    $mode = 'normal'
    try {
      if (Test-Path -LiteralPath $ModeFile) {
        # Abre com compartilhamento total: o teste pode estar escrevendo no mesmo instante.
        $fs = [IO.File]::Open($ModeFile, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::ReadWrite)
        try { $mode = (New-Object IO.StreamReader($fs)).ReadToEnd().Trim() } finally { $fs.Dispose() }
        if (-not $mode) { return }   # arquivo no meio da escrita: mantem o modo atual
      }
    } catch { return }
    $inv = $mode -like '*inverted'; $stp = $mode -like 'step*'
    if ($inv -ne $script:inverted -or $stp -ne $script:step) {
      $script:inverted = $inv; $script:step = $stp
      $form.BackColor = if ($inv) { [System.Drawing.Color]::FromArgb(255, 0, 255) } else { [System.Drawing.Color]::FromArgb(0, 0, 255) }
      $form.Invalidate()
    }
  })
  $timer.Start()
}

[System.Windows.Forms.Application]::Run($form)
