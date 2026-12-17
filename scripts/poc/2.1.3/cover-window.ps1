<#
.SYNOPSIS
  PoC 2.1.3 - janela-CONTROLE NEGATIVO "cobertura da linha do tempo" (B1.2 da revisao do Codex):
  uma janela PROPRIA, OPACA, que cobre a regiao medida logo que a Glass Lab fica visivel e some depois
  de -ShowMs, exibindo um recorte SUAVE (um degrade parecido com um recorte do papel de parede).

.DESCRIPTION
  Um degrade suave tem razao fina/grossa de 0,125 e grossa >= 2% (BlurTimeline.ps1): satisfaz o criterio POR QUADRO
  sem desfoque nenhum. Se o teste medisse so pixels, o inicio do desfoque seria aprovado em 0 ms. O teste deve
  reconhecer, pelo HWND, que a regiao nao e da lab e devolver INCONCLUSIVO (REGIAO-COBERTA-NA-LINHA-DO-TEMPO).

  Sem borda, TOPMOST, WS_EX_NOACTIVATE|TOOLWINDOW (nunca toma o primeiro plano: a lab continua em foco). Sem
  -ClickThrough e uma janela comum. Com -ClickThrough a janela e WS_EX_LAYERED|WS_EX_TRANSPARENT: o
  WindowFromPoint a IGNORA, entao o teste NAO a detecta pelo HWND (limitacao documentada; este e o modo que
  mostra o limite). Espera a janela da lab ficar visivel, cobre por -ShowMs e encerra sozinho.
  Nao altera configuracoes do sistema.
#>
param(
  # Mesmo titulo da Glass Lab, montado aqui (o travessao nao sobrevive de forma confiavel a linha de comando).
  [string]$WatchTitle = ('Glass Lab ' + [char]0x2014 + ' PoC 2.1.2 (experimental)'),
  [int]$X = 96, [int]$Y = 96, [int]$Width = 640, [int]$Height = 240,
  [int]$ShowMs = 1500,
  [int]$WaitSec = 60,
  [switch]$ClickThrough,
  # Em vez do degrade, desenha o RECORTE do papel de parede real (arquivo de SPI_GETDESKWALLPAPER, esticado na tela principal)
  [switch]$Wallpaper,
  # Cor SOLIDA em vez do degrade (ex.: 'Black'); combinada com -Opacity faz uma tinta escura sobreposta.
  [string]$Solid = '',
  # Opacidade da janela (0..1). Padrao: 1 (0,995 com -ClickThrough, que precisa de camada).
  [double]$Opacity = -1,
  # Nao TOPMOST: a janela fica na faixa comum, logo ACIMA do fundo de teste (e abaixo de uma lab TOPMOST).
  [switch]$NotTopmost,
  # Arquivo criado DEPOIS que a janela foi exibida (o teste espera por ele para provar que a falha foi aplicada).
  [string]$ReadyFile = ''
)
Add-Type -ReferencedAssemblies System.Windows.Forms, System.Drawing -TypeDefinition @'
using System;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.Runtime.InteropServices;
using System.Windows.Forms;

public class CoverForm213 : Form {
  public bool ClickThrough;
  public Image Wall;   // recorte do papel de parede (null = degrade)
  public bool UseSolid; // pinta so BackColor
  protected override bool ShowWithoutActivation { get { return true; } }
  protected override CreateParams CreateParams {
    get {
      CreateParams cp = base.CreateParams;
      cp.ExStyle |= 0x08000000 | 0x80;                 // WS_EX_NOACTIVATE | WS_EX_TOOLWINDOW
      if (ClickThrough) cp.ExStyle |= 0x20;            // WS_EX_TRANSPARENT (o WinForms soma WS_EX_LAYERED ao usar Opacity < 1)
      return cp;
    }
  }
  protected override void OnPaint(PaintEventArgs e) {
    if (UseSolid) { using (SolidBrush sb = new SolidBrush(BackColor)) e.Graphics.FillRectangle(sb, 0, 0, Width, Height); return; }
    if (Wall != null) { Rectangle scr = Screen.PrimaryScreen.Bounds; e.Graphics.DrawImage(Wall, new Rectangle(-Location.X, -Location.Y, scr.Width, scr.Height)); return; }
    // Degrade horizontal suave e OPACO (R 60 -> 160 em 150 px, G 70, B 90): ~0,67 nivel por pixel na regiao medida (x 24..150),
    // sem verde alto nem azul baixo. Fina 0,52% e grossa 4,2% da referencia: passa o criterio por quadro sem desfoque.
    using (LinearGradientBrush b = new LinearGradientBrush(new Rectangle(0, 0, 150, Height), Color.FromArgb(60, 70, 90), Color.FromArgb(160, 70, 90), LinearGradientMode.Horizontal))
      e.Graphics.FillRectangle(b, 0, 0, Width, Height);
  }
  [DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern IntPtr FindWindowW(string cls, string title);
  [DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern bool SystemParametersInfo(uint action, uint param, System.Text.StringBuilder s, uint ini);
  public static string WallpaperPath() { System.Text.StringBuilder sb = new System.Text.StringBuilder(520); SystemParametersInfo(0x73, 520, sb, 0); return sb.ToString(); }
  [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr h);
  [DllImport("user32.dll")] public static extern bool SetWindowPos(IntPtr h, IntPtr after, int x, int y, int cx, int cy, uint flags);
}
'@
$sw = [Diagnostics.Stopwatch]::StartNew()
$found = $false
while ($sw.Elapsed.TotalSeconds -lt $WaitSec) {
  $h = [CoverForm213]::FindWindowW([NullString]::Value, $WatchTitle)
  if ($h -ne [IntPtr]::Zero -and [CoverForm213]::IsWindowVisible($h)) { $found = $true; break }
  Start-Sleep -Milliseconds 1
}
if (-not $found) { exit 3 }
$form = New-Object CoverForm213
$form.ClickThrough = [bool]$ClickThrough
if ($Wallpaper) {
  $wp = [CoverForm213]::WallpaperPath()
  if (-not $wp -or -not (Test-Path -LiteralPath $wp)) { Write-Error 'papel de parede sem arquivo (cor solida): nao ha recorte para desenhar'; exit 4 }
  $form.Wall = [System.Drawing.Image]::FromFile($wp)
}
$form.FormBorderStyle = 'None'
$form.StartPosition = 'Manual'
$form.ShowInTaskbar = $false
$form.TopMost = (-not $NotTopmost)
if ($Solid) { $form.UseSolid = $true; $form.BackColor = [System.Drawing.Color]::FromName($Solid) }
$form.Location = New-Object System.Drawing.Point($X, $Y)
$form.Size = New-Object System.Drawing.Size($Width, $Height)
if ($Opacity -ge 0) { $form.Opacity = $Opacity }
elseif ($ClickThrough) { $form.Opacity = 0.995 }   # camada (layered) quase opaca: 0,5% do fundo aparece, o resto e o degrade
$form.Show()
# Nao TOPMOST: sobe ao topo da faixa comum SEM ativar (HWND_TOP, SWP_NOMOVE|SWP_NOSIZE|SWP_NOACTIVATE), isto e, acima do fundo de teste.
if ($NotTopmost) { [void][CoverForm213]::SetWindowPos($form.Handle, [IntPtr]::Zero, 0, 0, 0, 0, 0x13) }
[System.Windows.Forms.Application]::DoEvents()
# Escrita atomica: grava num temporario e renomeia, para o leitor nunca ver o arquivo vazio.
if ($ReadyFile) { $tmpRf = $ReadyFile + '.tmp'; [IO.File]::WriteAllText($tmpRf, ('0x{0:X}' -f $form.Handle.ToInt64())); Move-Item -LiteralPath $tmpRf -Destination $ReadyFile -Force }
$t = [Diagnostics.Stopwatch]::StartNew()
while ($t.ElapsedMilliseconds -lt $ShowMs) { [System.Windows.Forms.Application]::DoEvents(); Start-Sleep -Milliseconds 5 }
$form.Close()
