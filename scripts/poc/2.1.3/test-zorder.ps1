<#
.SYNOPSIS
  Teste AO VIVO da amostragem da ordem Z (Px213.SampleZ / Px213.CountsAsCover, PocPixels.ps1), com janelas reais criadas
  pelo proprio teste, pequenas e transitorias. So ASCII. Saida 0 = aprovado; 1 = falhou.
  Prova, com janelas de verdade, o que o WindowFromPoint NAO ve (WS_EX_TRANSPARENT) e o que NAO deve contar como cobertura
  (abaixo da lab, fora da regiao, oculta, tamanho zero, cloaked).
#>
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 3.0
Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
. (Join-Path $PSScriptRoot 'PocPixels.ps1')
$fail = 0
function Assert-True([string]$Name, [bool]$Cond, [string]$Info) {
  if (-not $Cond) { $script:fail++ }
  Write-Host ('  [{0}] {1}: {2}' -f $(if ($Cond) { 'OK ' } else { 'ERRO' }), $Name, $Info)
}
Add-Type -ReferencedAssemblies System.Windows.Forms -TypeDefinition @'
using System; using System.Windows.Forms; using System.Runtime.InteropServices;
public class ZTestForm : Form {
  public bool ClickThrough;
  protected override bool ShowWithoutActivation { get { return true; } }
  protected override CreateParams CreateParams { get { CreateParams cp = base.CreateParams; cp.ExStyle |= 0x08000000 | 0x80; if (ClickThrough) cp.ExStyle |= 0x20; return cp; } }
  [DllImport("dwmapi.dll")] public static extern int DwmSetWindowAttribute(IntPtr h, int attr, ref int v, int size);
}
'@
# Regiao de teste (longe das bordas, em coordenadas de tela)
$RL = 300; $RT = 300; $RR = 500; $RB = 450
$forms = New-Object System.Collections.Generic.List[object]
function New-ZForm([string]$Name, [int]$X, [int]$Y, [int]$W, [int]$H, [bool]$ClickThrough = $false, [double]$Opacity = 1.0, [bool]$Show = $true) {
  $f = New-Object ZTestForm
  $f.ClickThrough = $ClickThrough; $f.FormBorderStyle = 'None'; $f.StartPosition = 'Manual'; $f.ShowInTaskbar = $false; $f.TopMost = $true
  $f.Text = "zt-$Name"; $f.Location = New-Object System.Drawing.Point($X, $Y); $f.Size = New-Object System.Drawing.Size($W, $H)
  $f.BackColor = [System.Drawing.Color]::FromArgb(40, 40, 40); if ($Opacity -lt 1.0) { $f.Opacity = $Opacity }
  if ($Show) { $f.Show(); [System.Windows.Forms.Application]::DoEvents(); Start-Sleep -Milliseconds 80; [System.Windows.Forms.Application]::DoEvents() }
  $forms.Add($f); $f
}
function Get-Z() { @([Px213]::SampleZ($RL, $RT, $RR, $RB)) }
function Get-Above([int64]$LabH) {
  $z = Get-Z; $i = -1; for ($k = 0; $k -lt $z.Count; $k++) { if ($z[$k].Hwnd -eq $LabH) { $i = $k; break } }
  if ($i -lt 0) { return $null }
  if ($i -eq 0) { return , @() }   # 0..-1 em PowerShell e @(0,-1): sem isto a lab "estaria acima de si mesma"
  , @($z[0..($i - 1)] | Where-Object { $null -ne $_ })
}
try {
  Write-Host 'CountsAsCover (predicado puro): cloaked, tamanho zero, oculta e fora da regiao nao contam'
  Assert-True 'visivel e cruzando conta' ([Px213]::CountsAsCover($true, 0, 350, 350, 450, 400, $RL, $RT, $RR, $RB)) 'cruza'
  Assert-True 'cloaked (DWMWA_CLOAKED != 0) nao conta' (-not [Px213]::CountsAsCover($true, 1, 350, 350, 450, 400, $RL, $RT, $RR, $RB)) 'cloaked=1'
  Assert-True 'cloaked 2 e 4 (shell/herdado) tambem nao contam' (-not [Px213]::CountsAsCover($true, 2, 350, 350, 450, 400, $RL, $RT, $RR, $RB) -and -not [Px213]::CountsAsCover($true, 4, 350, 350, 450, 400, $RL, $RT, $RR, $RB)) 'cloaked=2,4'
  Assert-True 'tamanho zero (largura) nao conta' (-not [Px213]::CountsAsCover($true, 0, 350, 350, 350, 400, $RL, $RT, $RR, $RB)) 'w=0'
  Assert-True 'tamanho zero (altura) nao conta' (-not [Px213]::CountsAsCover($true, 0, 350, 350, 450, 350, $RL, $RT, $RR, $RB)) 'h=0'
  Assert-True 'oculta nao conta' (-not [Px213]::CountsAsCover($false, 0, 350, 350, 450, 400, $RL, $RT, $RR, $RB)) 'invisivel'
  Assert-True 'retangulo que apenas TOCA a borda da regiao nao conta' (-not [Px213]::CountsAsCover($true, 0, 500, 300, 600, 450, $RL, $RT, $RR, $RB) -and -not [Px213]::CountsAsCover($true, 0, 100, 450, 400, 500, $RL, $RT, $RR, $RB)) 'encosta'
  Assert-True 'retangulo 1 px dentro conta' ([Px213]::CountsAsCover($true, 0, 499, 449, 600, 600, $RL, $RT, $RR, $RB)) 'cruza por 1 px'
  Assert-True 'retangulo totalmente fora nao conta' (-not [Px213]::CountsAsCover($true, 0, 900, 900, 1000, 1000, $RL, $RT, $RR, $RB)) 'fora'

  Write-Host 'SampleZ com janelas reais (todas TOPMOST, criadas na ordem: below, lab, depois as de cima)'
  $below = New-ZForm 'below' 320 320 100 80
  $lab = New-ZForm 'lab' 300 300 200 150
  $labH = $lab.Handle.ToInt64()
  $opaque = New-ZForm 'opaque' 340 340 60 60
  $ct = New-ZForm 'clickthrough' 400 360 60 60 $true 0.995
  $alpha0 = New-ZForm 'alpha0' 310 310 40 40 $false 0.0
  $outside = New-ZForm 'outside' 900 900 80 80
  $hidden = New-ZForm 'hidden' 330 330 60 60 $false 1.0 $false
  $touch = New-ZForm 'touch' 500 300 60 60
  $above = Get-Above $labH
  Assert-True 'a lab aparece na lista da ordem Z' ($null -ne $above) 'lab encontrada'
  $ah = @($above | ForEach-Object { $_.Hwnd })
  Assert-True 'janela opaca acima da lab, cruzando: listada' ($ah -contains $opaque.Handle.ToInt64()) ('HWND 0x{0:X}' -f $opaque.Handle.ToInt64())
  Assert-True 'janela CLICK-THROUGH acima da lab: listada' ($ah -contains $ct.Handle.ToInt64()) ('HWND 0x{0:X}' -f $ct.Handle.ToInt64())
  # Prova do motivo: o WindowFromPoint ignora a janela WS_EX_TRANSPARENT; o ponto (430,390) esta so nela e na lab.
  $root = [Px213]::RootHwndAt(430, 390).ToInt64()
  Assert-True 'PROVA: o WindowFromPoint NAO ve a click-through (devolve a lab ou outra abaixo)' ($root -ne $ct.Handle.ToInt64()) ('no ponto 430,390: 0x{0:X} (a click-through e 0x{1:X})' -f $root, $ct.Handle.ToInt64())
  Assert-True 'janela em camada com ALFA 0 acima da lab: listada (conservador)' ($ah -contains $alpha0.Handle.ToInt64()) 'Opacity=0'
  Assert-True 'janela FORA da regiao: nao listada' ($ah -notcontains $outside.Handle.ToInt64()) 'fora'
  Assert-True 'janela oculta: nao listada' ($ah -notcontains $hidden.Handle.ToInt64()) 'invisivel'
  Assert-True 'janela que so TOCA a borda da regiao: nao listada' ($ah -notcontains $touch.Handle.ToInt64()) 'encosta em x=500'
  Assert-True 'janela ABAIXO da lab: nao esta entre as de cima' ($ah -notcontains $below.Handle.ToInt64()) 'abaixo'
  $zAll = Get-Z
  Assert-True 'a janela abaixo continua na lista completa, depois da lab' (@($zAll | Where-Object { $_.Hwnd -eq $below.Handle.ToInt64() }).Count -eq 1) 'lista completa'
  $e = @($above | Where-Object { $_.Hwnd -eq $ct.Handle.ToInt64() })[0]
  Assert-True 'a entrada traz PID, classe e estilo estendido' ($e.Pid -eq [uint32][Diagnostics.Process]::GetCurrentProcess().Id -and $e.Cls.Length -gt 0 -and ($e.Ex -band 0x20) -ne 0) ('pid {0}, classe {1}, ex 0x{2:X}' -f $e.Pid, $e.Cls, $e.Ex)
  Assert-True 'o retangulo e o REAL (extended frame bounds), dentro de 1 px do pedido' ([math]::Abs($e.L - 400) -le 1 -and [math]::Abs($e.R - 460) -le 1) ('L={0} R={1}' -f $e.L, $e.R)

  Write-Host 'Cloaked real (DWMWA_CLOAK em janela propria; pode ser recusado pelo sistema)'
  $v = 1; $hr = [ZTestForm]::DwmSetWindowAttribute($opaque.Handle, 13, [ref]$v, 4)
  if ($hr -eq 0) {
    Start-Sleep -Milliseconds 100
    $ah2 = @((Get-Above $labH) | ForEach-Object { $_.Hwnd })
    Assert-True 'janela cloaked de verdade: nao listada' ($ah2 -notcontains $opaque.Handle.ToInt64()) 'cloaked'
    $v = 0; [void][ZTestForm]::DwmSetWindowAttribute($opaque.Handle, 13, [ref]$v, 4)
  } else { Write-Host ('  [N/D] cloaked real nao testavel aqui: DwmSetWindowAttribute(DWMWA_CLOAK) devolveu 0x{0:X}; so o predicado foi testado' -f $hr) }

  Write-Host 'HRESULT de DWMWA_CLOAKED: leitura que FALHA = janela potencialmente cobrindo (conservador)'
  $EFAIL = -2147467259   # 0x80004005
  try {
    # Falha com lixo "cloaked" no parametro de saida: o codigo antigo usava o lixo e EXCLUIA a janela (falso sucesso).
    [Px213]::InjectCloakHr = $EFAIL; [Px213]::InjectCloakValue = 1
    $zf = Get-Z; $ef = @($zf | Where-Object { $_.Hwnd -eq $opaque.Handle.ToInt64() })
    Assert-True 'FALHA INJETADA (hr=E_FAIL, valor lixo 1): a janela opaca acima da lab CONTINUA listada' ($ef.Count -eq 1) ('{0} entrada(s)' -f $ef.Count)
    Assert-True 'FALHA INJETADA: a entrada marca a leitura de cloaked como desconhecida' ($ef.Count -eq 1 -and $null -ne $ef[0].PSObject.Properties['CloakUnknown'] -and $ef[0].CloakUnknown) ('CloakUnknown={0}' -f $(if ($ef.Count -and $null -ne $ef[0].PSObject.Properties['CloakUnknown']) { $ef[0].CloakUnknown } else { 'ausente' }))
    $labStill = @($zf | Where-Object { $_.Hwnd -eq $labH }).Count -eq 1
    Assert-True 'FALHA INJETADA: a lab continua na lista (a regra so amplia a cobertura)' $labStill 'lab'
    [Px213]::InjectCloakValue = 0
    $zf0 = Get-Z
    Assert-True 'FALHA INJETADA com valor 0: listada e marcada como desconhecida' (@($zf0 | Where-Object { $_.Hwnd -eq $opaque.Handle.ToInt64() -and $null -ne $_.PSObject.Properties['CloakUnknown'] -and $_.CloakUnknown }).Count -eq 1) 'valor 0'
    # Uma janela REALMENTE cloaked tambem passa a contar se a leitura falha (o lado conservador).
    $v = 1; $hr2 = [ZTestForm]::DwmSetWindowAttribute($ct.Handle, 13, [ref]$v, 4)
    if ($hr2 -eq 0) {
      Start-Sleep -Milliseconds 100
      [Px213]::InjectCloakValue = 1
      Assert-True 'FALHA INJETADA sobre janela realmente cloaked: listada (nao se sabe que esta oculta)' (@((Get-Z) | Where-Object { $_.Hwnd -eq $ct.Handle.ToInt64() }).Count -eq 1) 'cloaked + leitura falhando'
      [Px213]::InjectCloakHr = 0
      Assert-True 'CONTROLE: a mesma janela cloaked, leitura OK: nao listada' (@((Get-Z) | Where-Object { $_.Hwnd -eq $ct.Handle.ToInt64() }).Count -eq 0) 'cloaked'
      $v = 0; [void][ZTestForm]::DwmSetWindowAttribute($ct.Handle, 13, [ref]$v, 4)
    } else { Write-Host ('  [N/D] DWMWA_CLOAK recusado (0x{0:X})' -f $hr2) }
    [Px213]::InjectCloakHr = 0
    $zn = Get-Z
    Assert-True 'CONTROLE sem injecao: nenhuma entrada marcada como desconhecida' (@($zn | Where-Object { $null -ne $_.PSObject.Properties['CloakUnknown'] -and $_.CloakUnknown }).Count -eq 0) ('{0} entradas' -f $zn.Count)
  } finally { [Px213]::InjectCloakHr = 0; [Px213]::InjectCloakValue = 1 }

  Write-Host 'Custo por chamada da amostragem'
  $sw = [Diagnostics.Stopwatch]::StartNew(); for ($i = 0; $i -lt 200; $i++) { [void][Px213]::SampleZ($RL, $RT, $RR, $RB) }; $sw.Stop()
  $per = $sw.Elapsed.TotalMilliseconds / 200
  Assert-True 'uma amostragem custa bem menos que um quadro (~5,6 ms)' ($per -lt 2.0) ('{0:N3} ms por chamada ({1} janelas de topo na lista)' -f $per, @([Px213]::SampleZ($RL, $RT, $RR, $RB)).Count)
}
finally { foreach ($f in $forms) { try { $f.Close(); $f.Dispose() } catch { } } }

if ($fail) { Write-Host "REPROVADO: $fail caso(s)"; exit 1 } else { Write-Host 'APROVADO'; exit 0 }
