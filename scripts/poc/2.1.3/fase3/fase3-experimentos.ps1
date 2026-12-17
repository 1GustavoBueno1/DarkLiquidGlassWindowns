<#
.SYNOPSIS
  PoC 2.1.3, fase 3 — experimentos sobre a dependência do primeiro plano do
  acrílico/blur (SWCA) no Windows 10 19045. EXPERIMENTAL: usa chamadas nativas
  diretas (Fx3.ps1). Janelas: só as criadas pelo próprio experimento e o app
  iniciado por ele (identidade validada pelo PocNative.psm1 da 2.1.2, importado
  sem alterações). Só OBSERVA o restante do sistema (leitura de pixels e do
  primeiro plano); o primeiro plano é movido apenas para o fundo de teste e para a
  barra de tarefas (o que um clique do usuário faria); nenhuma janela de terceiros
  é alterada e nenhuma configuração global é tocada.

  Cada cenário = lista de passos, com medição de pixels depois de cada passo
  (exceto os prefixados por '~'):
    show | showact                 mostra a janela do experimento (sem ativar | e ativa)
    apply4 | apply3 | apply0       SWCA acrílico(4) | blur(3) | desativado(0), cor #09090B alfa 0x99
    fg-other | fg-taskbar | fg-self  move o primeiro plano (fundo de teste | barra | a janela)
    wait                           2 s
  Cada medição registra o primeiro plano confirmado (GetForegroundWindow).
  Deixe a região (40,40)-(800,400) livre e não use o computador durante a execução.
#>
param(
  [string]$Exe = '',
  [string]$OutDir = '',
  [string[]]$Only = @(),
  [string]$Group = '',     # 'bar' | 'lab' | '' (todos)
  [switch]$LabTopmost      # coloca a lab em TOPMOST (como uma barra), para o fundo de teste nao cobri-la
)
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 3.0
Import-Module (Join-Path $PSScriptRoot '..\..\2.1.2\PocNative.psm1') -Force
Add-Type -AssemblyName System.Drawing
if (-not $Exe) { $Exe = Join-Path $PSScriptRoot '..\..\..\..\src-tauri\target\release\liquid-glass-windows.exe' }
$Exe = (Resolve-Path -LiteralPath $Exe).Path
if (-not $OutDir) { $OutDir = Join-Path ([IO.Path]::GetTempPath()) ('poc213-fase3-' + (Get-Date -Format 'yyyyMMdd-HHmmss')) }
New-Item -ItemType Directory -Force $OutDir | Out-Null
$OutDir = (Resolve-Path -LiteralPath $OutDir).Path
Set-PocLog (Join-Path $OutDir 'test.log')
. (Join-Path $PSScriptRoot '..\PocPixels.ps1')
. (Join-Path $PSScriptRoot 'Fx3.ps1')
. (Join-Path $PSScriptRoot 'Grupos-fase3.ps1')

$MainTitle = 'Dark Liquid Glass Windows'
$LabTitle = 'Glass Lab ' + [char]0x2014 + ' PoC 2.1.2 (experimental)'
$BackdropTitle = 'PoC 2.1.3 - fundo em bandas'
$BarTitle = 'PoC 2.1.3 fase 3 - janela de experimento'
$Color = [Convert]::ToUInt32('990B0909', 16)    # ABGR: #09090B, alfa 0x99
$LabX = 96; $LabY = 96; $RegionX = $LabX + 24; $RegionW = 126
$Bands = @(
  [pscustomobject]@{ Name = '4px';  Y = $LabY + 50;  H = 40 },
  [pscustomobject]@{ Name = '12px'; Y = $LabY + 100; H = 40 },
  [pscustomobject]@{ Name = '32px'; Y = $LabY + 150; H = 40 })
$RegionY = $Bands[0].Y; $RegionH = ($Bands[2].Y + $Bands[2].H) - $RegionY
$owned = New-Object System.Collections.Generic.List[object]

# ---------- cenários ----------
# Tabela de cenarios em Cenarios-fase3.ps1 (compartilhada com reclassificar-fase3.ps1).
. (Join-Path $PSScriptRoot 'Cenarios-fase3.ps1')
if ($Group -eq 'bar') { $S = @($S | Where-Object { $_.Kind -eq 'Bar' }) }
if ($Group -eq 'lab') { $S = @($S | Where-Object { $_.Kind -eq 'Lab' }) }
if ($Only.Count) { $S = @($S | Where-Object { $n = $_.Name; @($Only | Where-Object { $n -like "$_*" }).Count }) }

function Get-Bands {
  $o = @(); foreach ($b in $Bands) { $a = [Px213]::Capture($RegionX, $b.Y, $RegionW, $b.H); $o += [pscustomobject]@{ C = $a[0]; Lum = $a[4] } }; $o
}
function Get-Class($ratios, [double]$lum) {
  if ($lum -lt 5) { return 'PRETO (opaco)' }
  if (@($ratios | Where-Object { $_ -ge 0.004 }).Count -eq 0) { return 'PLANO (opaco)' }
  if (@($ratios | Where-Object { $_ -gt 0.5 }).Count -eq 0) { return 'DESFOQUE' }
  if (@($ratios | Where-Object { $_ -lt 0.8 }).Count -eq 0) { return 'SEM EFEITO' }
  'PARCIAL'
}
function Move-Foreground([string]$To, $Self) {
  # Até 4 tentativas; o chamador confirma com GetForegroundWindow (fgOk).
  for ($k = 0; $k -lt 4; $k++) {
    switch ($To) {
      'other'   { [void][Fx3]::Activate([IntPtr]$script:bdWin.Hwnd) }
      'taskbar' { [void][Fx3]::Activate([Px213]::FindTop('Shell_TrayWnd')) }
      'self'    { [void][Fx3]::Activate([IntPtr]$Self) }
      'main'    { [void][Fx3]::Activate([IntPtr]$script:mainHwnd) }
    }
    Start-Sleep -Milliseconds 100
    if ([Px213]::ForegroundHwnd() -eq (Expected-Fg $To $Self)) { break }
  }
  if ($Self -and $script:curKind -eq 'Lab') { $after = if ($LabTopmost) { [IntPtr](-1) } else { [IntPtr]::Zero }; $script:lastRaise = [Px213]::SetWindowPos([IntPtr]$Self, $after, 0, 0, 0, 0, 0x13) }
}
function Expected-Fg([string]$To, $Self) {
  switch ($To) { 'other' { [IntPtr]$script:bdWin.Hwnd } 'taskbar' { [Px213]::FindTop('Shell_TrayWnd') } 'self' { [IntPtr]$Self } 'main' { [IntPtr]$script:mainHwnd } }
}

$rows = New-Object System.Collections.Generic.List[object]
function Invoke-Scenario($sc) {
  Write-Host ("== {0}" -f $sc.Name)
  $script:curKind = $sc.Kind; $script:lastRaise = $null
  $title = if ($sc.Kind -eq 'Bar') { $BarTitle } else { $LabTitle }
  Move-Foreground 'other' ([IntPtr]::Zero)
  if ([Px213]::ForegroundHwnd() -ne [IntPtr]$script:bdWin.Hwnd) { throw ('foco inicial nao confirmado: ' + [Px213]::Foreground()) }
  Start-Sleep -Milliseconds 500
  $refB = Get-Bands; $refC = @($refB | ForEach-Object { $_.C }); $refMean = ($refC | Measure-Object -Average).Average; $refLum = ($refB | Measure-Object Lum -Average).Average
  $rec = New-Object Recorder213 $RegionX, $RegionY, $RegionW, $RegionH, $title
  $rec.Start(); Start-Sleep -Milliseconds 300
  $bar = $null; $app = $null; $push = $null; $hwnd = [IntPtr]::Zero
  # B3: o efeito so conta como APLICADO depois que a aplicacao tem sucesso (retorno do SWCA diferente de 0, ou set_effects
  # antes de exibir, com '--glass-lab-acrylic'). Antes disso a medicao e ANTES-DA-APLICACAO e nunca DESFOQUE/PARCIAL.
  $applied = ($sc.ContainsKey('LabArgs') -and (@($sc.LabArgs) -contains '--glass-lab-acrylic'))
  $confirmedOthers = New-Object System.Collections.Generic.List[int64]; $confirmedOthers.Add([int64]$script:bdWin.Hwnd)   # foco inicial no fundo: confirmado acima
  try {
    if ($sc.Kind -eq 'Bar') {
      if ($sc.ContainsKey('Caption') -and $sc.Caption) {
        $bar = New-Object BarWin $BarTitle, $LabX, $LabY, 640, 240, ([uint32]0x14CA0004), ([uint32]0x40008), ([bool]$sc.NoAct)
      } else { $bar = New-Object BarWin $BarTitle, $LabX, $LabY, 640, 240, ([bool]$sc.NoAct) }
      $bar.Start(); $hwnd = $bar.Hwnd
      if ($sc.ContainsKey('Reapply')) { $bar.ReState = $sc.Reapply[0]; $bar.ReFlags = $sc.Reapply[1]; $bar.ReColor = $Color }
    } else {
      $app = Start-OwnedProcess -FilePath $Exe -ArgumentList $sc.LabArgs -Label ('fase3-' + ($sc.Name -split ' ')[0]) -OutputPath (Join-Path $OutDir (($sc.Name -split ' ')[0] + '.log')); $owned.Add($app)
      $push = New-Object MainPusher213 ([uint32]$app.Pid), $MainTitle; $push.Start()
      $lab = Find-OwnedWindow -Owner $app -Title $LabTitle -TimeoutSec 30; $hwnd = [IntPtr]$lab.Hwnd
      $mw = Find-OwnedWindow -Owner $app -Title $MainTitle -TimeoutSec 15; $script:mainHwnd = [IntPtr]$mw.Hwnd
      if ($sc.ContainsKey('MinMain') -and $sc.MinMain) { $push.Stop(); $push = $null; [void][Fx3]::ShowWindow($script:mainHwnd, 6); Start-Sleep -Milliseconds 500 }
      foreach ($w in @($script:bdWin, $lab)) { Assert-WindowIdentity $w; [void][Px213]::SetWindowPos([IntPtr]$w.Hwnd, [IntPtr]::Zero, 0, 0, 0, 0, 0x13) }
      if ($LabTopmost) { $tm = [Px213]::SetWindowPos($hwnd, [IntPtr](-1), 0, 0, 0, 0, 0x13); Write-Host ('   lab em TOPMOST: SetWindowPos retornou {0}' -f $tm) }
    }
    $stage = 0
    foreach ($raw in $sc.Steps) {
      $quiet = $raw.StartsWith('~'); $step = $raw.TrimStart('~'); $stage++
      $t0 = [Px213]::Clock.Elapsed.TotalSeconds
      $callMs = $null; $apiRet = $null; $fgOk = $null
      switch -Regex ($step) {
        '^dwmbb$'   { $apiRet = [Fx3]::DwmTransparent($hwnd) }
        '^show$'    { [void][Fx3]::ShowWindow($hwnd, 4) }
        '^showact$' { [void][Fx3]::ShowWindow($hwnd, 5); [void][Fx3]::Activate($hwnd) }
        '^apply(\d)$' {
          $st = [int]$Matches[1]; $fl = if ($st -eq 4) { 0 } else { 2 }
          $sw = [Diagnostics.Stopwatch]::StartNew(); $apiRet = [Fx3]::Swca($hwnd, $st, $fl, $(if ($st -eq 0) { 0 } else { $Color })); $sw.Stop(); $callMs = $sw.Elapsed.TotalMilliseconds
          $applied = ($st -ne 0 -and [int]$apiRet -ne 0)
        }
        '^fg-(other|taskbar|self|main)$' {
          $to = $Matches[1]; Move-Foreground $to $hwnd; $fgOk = ([Px213]::ForegroundHwnd() -eq (Expected-Fg $to $hwnd))
          if ($fgOk -and $to -ne 'self') { $confirmedOthers.Add([int64](Expected-Fg $to $hwnd)) }
        }
        '^noact$'   { $apiRet = '0x{0:X}' -f [Fx3]::AddNoActivate($hwnd) }
        '^wait$'    { Start-Sleep -Seconds 2 }
        '^min-main$' { [void][Fx3]::ShowWindow([IntPtr]$script:mainHwnd, 6) }   # SW_MINIMIZE, janela principal do app iniciado pelo teste
      }
      if ($quiet) { continue }
      Start-Sleep -Milliseconds 1200
      $b = Get-Bands; $ratios = @(); for ($i = 0; $i -lt 3; $i++) { $ratios += $b[$i].C / $refC[$i] }
      $lum = ($b | Measure-Object Lum -Average).Average
      $clsPixels = Get-Class $ratios $lum
      $cls = if ($applied) { $clsPixels } else { 'ANTES-DA-APLICACAO' }   # nunca DESFOQUE/PARCIAL antes de aplicar
      $t1 = [Px213]::Clock.Elapsed.TotalSeconds
      $iv = @($rec.Frames.ToArray() | Where-Object { $_.Visible -and $_.T -ge $t0 -and $_.T -le $t1 })
      $nb = @($iv | Where-Object { $_.Contrast -le 0.5 * $refMean -and $_.Lum -gt 5 }).Count
      $pct = if ($iv.Count) { [math]::Round(100.0 * $nb / $iv.Count) } else { $null }
      $accent = [Fx3]::ReadState($hwnd)
      $fgNow = [Px213]::Foreground()
      $topAt = [Fx3]::TopAt($RegionX + 60, $RegionY + 60)
      $topParsed = ConvertFrom-Fase3Top $topAt
      $grupo = Get-Fase3Group -Applied $applied -FgHwnd (ConvertFrom-Fase3Fg $fgNow) -SelfHwnds ([int64[]]@([int64]$hwnd)) -ConfirmedOthers ([int64[]]@($confirmedOthers)) -TopHwnd $(if ($topParsed) { $topParsed.Hwnd } else { $null })
      $row = [pscustomobject]@{ cenario = ($sc.Name -split ' ')[0]; passo = $step; classe = $cls; razoes = (($ratios | ForEach-Object { '{0:P0}' -f $_ }) -join '/'); lum_rel = ('{0:P0}' -f ($lum / $refLum)); accent_lido = $accent; fg_confirmado = $fgOk; quadros = $iv.Count; quadros_desfocados_pct = $pct; chamada_ms = $(if ($null -ne $callMs) { [math]::Round($callMs, 2) } else { $null }); ret_api = $apiRet; fg = $fgNow; topo_no_ponto = $topAt; ultimo_raise = $(if ($script:curKind -eq 'Lab') { $script:lastRaise } else { '' }); aplicado = $applied; grupo = $grupo; grupo_nome = $script:Fase3Grupos[[int]$grupo]; classe_pixels = $clsPixels }
      $rows.Add($row)
      Write-Host ('   {0,-12} {1,-14} razoes {2,-14} lum {3,-5} topo={9} fgOk={5} grupo={10} quadros {6} desfocados {7}% {8}' -f $step, $cls, $row.razoes, $row.lum_rel, $accent, $fgOk, $iv.Count, $pct, $(if ($null -ne $callMs) { "(SWCA $([math]::Round($callMs,2)) ms ret=$apiRet)" } else { '' }), $topAt, $grupo)
    }
    if ($bar -and $bar.ReState -ge 0) {
      $avg = if ($bar.ReCount) { $bar.ReSumMs / $bar.ReCount } else { 0 }
      Write-Host ('   reaplicacoes em evento de foco: {0} chamadas, media {1:N2} ms, max {2:N2} ms' -f $bar.ReCount, $avg, $bar.ReMaxMs)
      $rows.Add([pscustomobject]@{ cenario = ($sc.Name -split ' ')[0]; passo = 'reaplicacao'; classe = ''; razoes = ''; lum_rel = ''; accent_lido = ''; fg_confirmado = ''; quadros = $bar.ReCount; quadros_desfocados_pct = ''; chamada_ms = [math]::Round($avg, 2); ret_api = ('max {0:N2}' -f $bar.ReMaxMs); fg = '' })
    }
    # piscada: maior sequência contínua de quadros visíveis sem desfoque DEPOIS do primeiro desfoque
    $vis = @($rec.Frames.ToArray() | Where-Object { $_.Visible })
    $seen = $false; $run = 0; $maxRun = 0; $lastT = 0
    foreach ($f in $vis) {
      $isB = ($f.Contrast -le 0.5 * $refMean -and $f.Lum -gt 5)
      if ($isB) { if ($seen -and $run -gt $maxRun) { $maxRun = $run }; $seen = $true; $run = 0 } elseif ($seen) { $run++ }
    }
    if ($run -gt $maxRun) { $maxRun = $run }
    $rate = if ($vis.Count -gt 1) { $vis.Count / ($vis[-1].T - $vis[0].T) } else { 0 }
    Write-Host ('   quadros visiveis {0} (~{1:N0}/s); maior sequencia SEM desfoque depois do 1o desfoque: {2} quadros (~{3:N0} ms)' -f $vis.Count, $rate, $maxRun, $(if ($rate) { 1000 * $maxRun / $rate } else { 0 }))
    $rows.Add([pscustomobject]@{ cenario = ($sc.Name -split ' ')[0]; passo = 'piscada'; classe = ''; razoes = ''; lum_rel = ''; accent_lido = ''; fg_confirmado = ''; quadros = $maxRun; quadros_desfocados_pct = ''; chamada_ms = $(if ($rate) { [math]::Round(1000 * $maxRun / $rate) } else { 0 }); ret_api = ''; fg = '' })
  }
  finally {
    $rec.Stop()
    if ($push) { $push.Stop() }
    if ($bar) { $bar.Stop() }
    if ($app) { try { [void](Stop-OwnedProcess $app -MainTitle $MainTitle) } catch { Write-Host "limpeza: $($_.Exception.Message)" } }
    Start-Sleep -Milliseconds 800
  }
}

try {
  if (@(Get-Process liquid-glass-windows -ErrorAction SilentlyContinue).Count) { throw 'ha uma instancia do app aberta; o teste nao encerra processos que nao iniciou' }
  if (@(Get-Process TranslucentTB -ErrorAction SilentlyContinue).Count) { throw 'TranslucentTB esta aberto; feche-o antes (regra da fase 3)' }
  $build = (Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion').CurrentBuildNumber
  $transp = (Get-ItemProperty 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize').EnableTransparency
  Write-Host "fase 3: build=$build EnableTransparency=$transp; saida em $OutDir"
  $bd = Start-OwnedProcess -FilePath (Join-Path $PSHOME 'powershell.exe') -Label 'fundo-bandas' -NoWindow -ArgumentList @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', (Join-Path $PSScriptRoot '..\backdrop-bands.ps1'))
  $owned.Add($bd)
  $script:bdWin = Find-OwnedWindow -Owner $bd -Title $BackdropTitle -TimeoutSec 30
  [void][Px213]::SetWindowPos([IntPtr]$script:bdWin.Hwnd, [IntPtr]::Zero, 0, 0, 0, 0, 0x13)
  foreach ($sc in $S) { Invoke-Scenario $sc }
}
finally {
  foreach ($o in $owned) { try { [void](Stop-OwnedProcess $o -MainTitle $MainTitle) } catch { Write-Host "limpeza: $($_.Exception.Message)" } }
  $rows | Export-Csv -LiteralPath (Join-Path $OutDir 'fase3-resultados.csv') -NoTypeInformation -Encoding UTF8
  Write-Host ('processos do app restantes: {0}. Resultados: {1}' -f @(Get-Process liquid-glass-windows -ErrorAction SilentlyContinue).Count, (Join-Path $OutDir 'fase3-resultados.csv'))
}
