<#
.SYNOPSIS
  PoC 2.1.2 — executa em sequência os cenários de baseline de desempenho.

.DESCRIPTION
  Cenários (cada um: aquecimento de -WarmupSec, depois -DurationSec de coleta):

    A     Aplicação encerrada (só dwm.exe e GPU do sistema).
    Bpre  Executável ANTERIOR à PoC, sem janela experimental (opcional, -BaselineExe).
    B     Executável atual, sem a flag --glass-lab.
    C     Executável atual com --glass-lab (janela experimental aberta).
    D     Como C, mas a glass-lab é fechada (WM_CLOSE) antes do aquecimento.
    E0    Controle de E: executável atual sem a lab + fundo animado.
    E     Executável atual com a lab aberta sobre o fundo animado.

  Use somente a versão de produção (target\release), sem o servidor Vite.
  Deixe o computador ocioso durante a execução.

.EXAMPLE
  .\run-baseline.ps1 -OutDir .\resultados
  .\run-baseline.ps1 -OutDir .\resultados -Scenarios B,C -DurationSec 180
#>
param(
  [Parameter(Mandatory)] [string]$OutDir,
  [string]$Exe = '',
  [string]$BaselineExe = '',
  [string[]]$Scenarios = @('A', 'Bpre', 'B', 'C', 'D', 'E0', 'E'),
  [int]$DurationSec = 600,
  [int]$WarmupSec = 60,
  [int]$IntervalSec = 2
)

$ErrorActionPreference = 'Stop'
# No PowerShell 5.1, $PSScriptRoot fica vazio nos padrões do bloco param com -File.
if (-not $Exe) { $Exe = Join-Path $PSScriptRoot '..\..\..\src-tauri\target\release\liquid-glass-windows.exe' }
$Exe = (Resolve-Path $Exe).Path
# Com -File, "-Scenarios B,C" chega como uma única string.
$Scenarios = @($Scenarios -split ',' | ForEach-Object { $_.Trim() } | Where-Object { $_ })
$measure = Join-Path $PSScriptRoot 'measure.ps1'
$backdrop = Join-Path $PSScriptRoot 'backdrop.ps1'
New-Item -ItemType Directory -Force $OutDir | Out-Null

if (-not ('PocWin' -as [type])) {
  Add-Type @'
using System; using System.Text; using System.Runtime.InteropServices;
public static class PocWin {
  delegate bool EnumProc(IntPtr h, IntPtr l);
  [DllImport("user32.dll")] static extern bool EnumWindows(EnumProc p, IntPtr l);
  [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern int GetWindowText(IntPtr h, StringBuilder s, int n);
  [DllImport("user32.dll")] static extern bool IsWindowVisible(IntPtr h);
  [DllImport("user32.dll")] public static extern bool PostMessage(IntPtr h, uint m, IntPtr w, IntPtr l);
  [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr h);
  [DllImport("user32.dll")] public static extern void keybd_event(byte vk, byte s, uint f, UIntPtr e);
  public static IntPtr Find(string prefix) {
    IntPtr found = IntPtr.Zero;
    EnumWindows((h, l) => {
      var sb = new StringBuilder(256); GetWindowText(h, sb, 256);
      if (IsWindowVisible(h) && sb.ToString().StartsWith(prefix)) { found = h; return false; }
      return true;
    }, IntPtr.Zero);
    return found;
  }
  // Ativa uma janela. O toque em Alt contorna a restrição de foreground do Windows.
  public static void Front(IntPtr h) { keybd_event(0x12, 0, 0, UIntPtr.Zero); keybd_event(0x12, 0, 2, UIntPtr.Zero); SetForegroundWindow(h); }
}
'@
}
$WM_CLOSE = 0x10

function Log([string]$msg) { "[{0}] {1}" -f (Get-Date -Format 'HH:mm:ss'), $msg | Tee-Object -Append (Join-Path $OutDir 'run.log') }

function Stop-App([System.Diagnostics.Process]$p) {
  if (-not $p) { return }
  for ($i = 0; $i -lt 3 -and -not $p.HasExited; $i++) {
    $main = [PocWin]::Find('Dark Liquid Glass Windows')
    if ($main -ne [IntPtr]::Zero) { [void][PocWin]::PostMessage($main, $WM_CLOSE, [IntPtr]::Zero, [IntPtr]::Zero) }
    $p.WaitForExit(5000) | Out-Null
  }
  if (-not $p.HasExited) { Log 'AVISO: app não encerrou com WM_CLOSE; finalizando.'; $p.Kill() }
  Start-Sleep 3
}

function Start-App([string]$path, [switch]$Lab) {
  if ($Lab) { Start-Process $path -ArgumentList '--glass-lab' -PassThru } else { Start-Process $path -PassThru }
}

function Measure-Scenario([string]$name, [int]$appPid) {
  Log "$name aquecimento ${WarmupSec}s"
  Start-Sleep $WarmupSec
  if ($appPid -gt 0) {
    $alive = Get-Process -Id $appPid -ErrorAction SilentlyContinue
    Log ("$name PID $appPid " + $(if ($alive) { "ativo ($($alive.Path))" } else { 'NÃO está em execução' }))
  }
  Log "$name coleta ${DurationSec}s (intervalo ${IntervalSec}s)"
  # Cada coleta roda em um processo PowerShell novo: dentro do mesmo processo, o
  # PDH reaproveita a lista de instâncias de uma consulta anterior e não enxerga
  # processos criados depois dela.
  powershell.exe -NoProfile -ExecutionPolicy Bypass -File $measure -Scenario $name -AppPid $appPid `
    -DurationSec $DurationSec -IntervalSec $IntervalSec -OutDir $OutDir 2>&1 |
    Out-File -Append -Encoding utf8 (Join-Path $OutDir 'summary.txt')
  Log "$name concluído"
}

if (Get-Process liquid-glass-windows -ErrorAction SilentlyContinue) { throw 'Encerre a aplicação antes de iniciar.' }

foreach ($sc in $Scenarios) {
  $app = $null; $bd = $null
  try {
    switch ($sc) {
      'A'    { Measure-Scenario 'A' 0 }
      'Bpre' {
        if (-not $BaselineExe) { Log 'Bpre ignorado: -BaselineExe não informado'; break }
        $app = Start-App $BaselineExe; Measure-Scenario 'Bpre' $app.Id
      }
      'B'    { $app = Start-App $Exe; Measure-Scenario 'B' $app.Id }
      'C'    { $app = Start-App $Exe -Lab; Measure-Scenario 'C' $app.Id }
      'D'    {
        $app = Start-App $Exe -Lab; Start-Sleep 10
        $lab = [PocWin]::Find('Glass Lab')
        if ($lab -eq [IntPtr]::Zero) { throw 'glass-lab não encontrada' }
        [void][PocWin]::PostMessage($lab, $WM_CLOSE, [IntPtr]::Zero, [IntPtr]::Zero); Start-Sleep 2
        if ([PocWin]::Find('Glass Lab') -ne [IntPtr]::Zero) { throw 'glass-lab não fechou' }
        Log 'D: glass-lab fechada via WM_CLOSE'
        Measure-Scenario 'D' $app.Id
      }
      { $_ -in 'E0', 'E' } {
        $bd = Start-Process powershell -PassThru -WindowStyle Hidden -ArgumentList '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $backdrop, '-Animate'
        Start-Sleep 3
        $app = Start-App $Exe -Lab:($sc -eq 'E'); Start-Sleep 8
        # Mesma ordem Z nos dois cenários: principal < fundo animado < lab.
        [PocWin]::Front([PocWin]::Find('PoC 2.1.2 - fundo real')); Start-Sleep 1
        if ($sc -eq 'E') { [PocWin]::Front([PocWin]::Find('Glass Lab')) }
        Measure-Scenario $sc $app.Id
      }
    }
  } catch {
    Log "ERRO em ${sc}: $_"
  } finally {
    Stop-App $app
    if ($bd -and -not $bd.HasExited) { $bd.Kill() }
  }
}
Log 'Fim.'
