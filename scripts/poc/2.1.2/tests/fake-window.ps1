<#
.SYNOPSIS
  Janela artificial para os testes de identidade (PoC 2.1.2). Não é usada no benchmark.

.DESCRIPTION
  Abre -Count janelas WinForms com o título informado. Cada WM_CLOSE recebido é
  registrado em -LogPath ("WM_CLOSE <título>"), o que permite provar que uma
  janela não autorizada NÃO recebeu a mensagem. Com -CancelClose, a janela
  recusa o fechamento (simula um app que não responde ao WM_CLOSE).

  O processo encerra sozinho após -LifetimeSec (sem disparar FormClosing),
  para que nenhuma janela de teste fique aberta caso o teste seja interrompido.

  Opções usadas pelos testes de ordem Z e de GPU:
    -ExTransparent       aplica WS_EX_TRANSPARENT à janela (que continua opaca).
    -CloakAfterSec n     o próprio processo oculta a janela pelo DWM
                         (DWMWA_CLOAK; só o dono da janela pode fazê-lo).
    -SecondTitle t       abre também uma segunda janela, com outro título.
    -GpuChildAfterSec n  inicia um processo filho (gpu-child.ps1) que abre uma
                         janela WPF após n s (cria motores de GPU) e termina após
                         -GpuChildLifetimeSec s.
#>
param(
  [Parameter(Mandatory)] [string]$Title,
  [string]$LogPath = '',
  [switch]$CancelClose,
  [switch]$TopMost,
  [int]$Count = 1,
  [int]$X = 1100,
  [int]$Y = 500,
  [int]$Width = 320,
  [int]$Height = 180,
  [int]$LifetimeSec = 180,
  [int]$RenameAfterSec = 0,
  [switch]$ExTransparent,
  [int]$CloakAfterSec = 0,
  [string]$SecondTitle = '',
  [int]$GpuChildAfterSec = 0,
  [int]$GpuChildLifetimeSec = 0
)

Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
# Form.TopMost não chega à janela (WS_EX_TOPMOST ausente) quando o formulário
# é exibido por Application.Run com ShowInTaskbar = $false; aplica-se direto.
Add-Type -Namespace PocFake -Name Native -MemberDefinition @'
[DllImport("user32.dll")] public static extern bool SetWindowPos(System.IntPtr h, System.IntPtr after, int x, int y, int cx, int cy, uint flags);
[DllImport("user32.dll", EntryPoint = "GetWindowLongW")] public static extern int GetWindowLong(System.IntPtr h, int idx);
[DllImport("user32.dll", EntryPoint = "SetWindowLongW")] public static extern int SetWindowLong(System.IntPtr h, int idx, int value);
[DllImport("dwmapi.dll")] public static extern int DwmSetWindowAttribute(System.IntPtr h, int attr, ref int value, int size);
'@

if ($GpuChildAfterSec -gt 0) {
  # Filho no mesmo console (sem conhost novo): existe desde o início, então já
  # faz parte da árvore quando a coleta começa.
  Start-Process -FilePath (Join-Path $PSHOME 'powershell.exe') -NoNewWindow -ArgumentList @(
    '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', (Join-Path $PSScriptRoot 'gpu-child.ps1'),
    '-ShowAfterSec', $GpuChildAfterSec, '-LifetimeSec', $GpuChildLifetimeSec) | Out-Null
}

$forms = @()
for ($i = 0; $i -lt $Count; $i++) {
  $f = New-Object System.Windows.Forms.Form
  $f.Text = $Title
  $f.StartPosition = 'Manual'
  $f.Location = New-Object System.Drawing.Point(($X + 24 * $i), ($Y + 24 * $i))
  $f.Size = New-Object System.Drawing.Size($Width, $Height)
  $f.TopMost = [bool]$TopMost
  $f.ShowInTaskbar = $false
  $f.BackColor = [System.Drawing.Color]::FromArgb(40, 40, 48)
  $f.Add_FormClosing({
    param($sender, $e)
    if ($LogPath) { [IO.File]::AppendAllText($LogPath, "WM_CLOSE $($sender.Text) $($e.CloseReason)`r`n") }
    if ($CancelClose) { $e.Cancel = $true }
  })
  if ($TopMost) {
    # HWND_TOPMOST = -1; SWP_NOSIZE | SWP_NOMOVE | SWP_NOACTIVATE = 0x13
    $f.Add_Shown({ param($sender, $e) [void][PocFake.Native]::SetWindowPos($sender.Handle, [IntPtr]::new(-1), 0, 0, 0, 0, 0x13) })
  }
  if ($ExTransparent) {
    # GWL_EXSTYLE = -20; WS_EX_TRANSPARENT = 0x20. A janela continua pintando um fundo opaco.
    $f.Add_Shown({ param($sender, $e) [void][PocFake.Native]::SetWindowLong($sender.Handle, -20, ([PocFake.Native]::GetWindowLong($sender.Handle, -20) -bor 0x20)) })
  }
  $forms += $f
}
if ($SecondTitle) {
  $s = New-Object System.Windows.Forms.Form
  $s.Text = $SecondTitle; $s.StartPosition = 'Manual'; $s.ShowInTaskbar = $false
  $s.Location = New-Object System.Drawing.Point(($X + 40), ($Y + 40)); $s.Size = New-Object System.Drawing.Size($Width, $Height)
  $forms += $s
}
if ($CloakAfterSec -gt 0) {
  $cloak = New-Object System.Windows.Forms.Timer
  $cloak.Interval = $CloakAfterSec * 1000
  # DWMWA_CLOAK = 13
  $cloak.Add_Tick({ $cloak.Stop(); foreach ($f in $forms) { $v = 1; [void][PocFake.Native]::DwmSetWindowAttribute($f.Handle, 13, [ref]$v, 4) } })
  $cloak.Start()
}

$life = New-Object System.Windows.Forms.Timer
$life.Interval = [math]::Max(1, $LifetimeSec) * 1000
$life.Add_Tick({ [Environment]::Exit(0) })
$life.Start()

if ($RenameAfterSec -gt 0) {
  $rename = New-Object System.Windows.Forms.Timer
  $rename.Interval = $RenameAfterSec * 1000
  $rename.Add_Tick({ foreach ($f in $forms) { $f.Text = "$Title (renomeada)" }; $rename.Stop() })
  $rename.Start()
}

for ($i = 1; $i -lt $forms.Count; $i++) { $forms[$i].Show() }
[System.Windows.Forms.Application]::Run($forms[0])
