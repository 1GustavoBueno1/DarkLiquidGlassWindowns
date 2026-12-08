<#
.SYNOPSIS
  Processo ARTIFICIAL dos testes de GPU (PoC 2.1.2). Não é usado no benchmark.

.DESCRIPTION
  Iniciado por fake-window.ps1 (-GpuChildAfterSec). Após -ShowAfterSec abre uma
  pequena janela WPF; o WPF cria um dispositivo Direct3D, o que faz surgir
  instâncias do contador "GPU Engine" para este PID. As instâncias permanecem
  até o processo terminar, o que acontece após -LifetimeSec (contado desde o
  início). Simula um processo da árvore do app que usa a GPU somente durante
  parte da coleta.
#>
param([int]$ShowAfterSec = 5, [int]$LifetimeSec = 15)
Add-Type -AssemblyName PresentationFramework
$start = [DateTime]::UtcNow
Start-Sleep -Seconds $ShowAfterSec
$w = New-Object System.Windows.Window
$w.Title = 'PoC 2.1.2 - filho GPU (teste)'; $w.Width = 160; $w.Height = 80; $w.Left = 1700; $w.Top = 20
$w.ShowInTaskbar = $false; $w.ShowActivated = $false
$timer = New-Object System.Windows.Threading.DispatcherTimer
$timer.Interval = [TimeSpan]::FromMilliseconds(200)
$timer.Add_Tick({ if (([DateTime]::UtcNow - $start).TotalSeconds -ge $LifetimeSec) { [Environment]::Exit(0) } })
$timer.Start()
[void]$w.ShowDialog()
