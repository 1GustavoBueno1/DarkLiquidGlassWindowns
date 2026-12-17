<#
.SYNOPSIS
  PoC 2.1.3 — sonda do cenário C: mantém a Glass Lab em primeiro plano (premissa
  do teste: o usuário abriu o app) e registra, em instantes fixos, se há
  desfoque na região "1 · Transparente", SEM alterar os instrumentos da 2.1.2.

.DESCRIPTION
  Roda em paralelo ao run-baseline.ps1 (cenário C). Não altera o app nem o
  executor; só lê pixels da tela e ativa a janela da lab (AttachThreadInput na
  thread do primeiro plano; nenhuma tecla é simulada).

  No cenário C a lab fica sobre a janela principal, então a região transparente
  da lab mostra o conteúdo (estático) da janela principal. A comparação é entre
  execuções com e sem Acrylic, nos mesmos instantes: o contraste do mesmo
  conteúdo cai quando há desfoque. A sonda faz poucas capturas pequenas
  (126 x 140 px, alguns ms cada); os horários ficam no CSV para que o efeito
  nas amostras de 2 s do coletor possa ser auditado.

  Saída: CSV (-OutFile) com t_desde_lab_s, contraste, luminancia, lab_em_primeiro_plano.
#>
param(
  [Parameter(Mandatory)] [string]$OutFile,
  [double[]]$SampleAtSec = @(30, 120, 360, 640),
  [double]$WaitForLabSec = 240
)
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Drawing
. (Join-Path $PSScriptRoot 'PocPixels.ps1')

$LabTitle = 'Glass Lab ' + [char]0x2014 + ' PoC 2.1.2 (experimental)'
$lines = New-Object System.Collections.Generic.List[string]
$lines.Add('amostra,hora_utc,t_desde_lab_s,contraste,luminancia,lab_em_primeiro_plano,lab_visivel')

function Find-Lab { [Px213]::FindTitle($LabTitle) }

$deadline = [DateTime]::UtcNow.AddSeconds($WaitForLabSec)
$lab = [IntPtr]::Zero
while ([DateTime]::UtcNow -lt $deadline) {
  $lab = Find-Lab
  if ($lab -ne [IntPtr]::Zero -and [Px213]::IsVisible($lab)) { break }
  Start-Sleep -Milliseconds 100
}
if ($lab -eq [IntPtr]::Zero) { Set-Content -LiteralPath $OutFile -Value 'lab nao encontrada' -Encoding UTF8; exit 1 }

$t0 = [DateTime]::UtcNow
Start-Sleep -Milliseconds 500
[void][Px213]::Activate($lab)

$i = 0
foreach ($at in $SampleAtSec) {
  $wait = $at - ([DateTime]::UtcNow - $t0).TotalSeconds
  if ($wait -gt 0) { Start-Sleep -Milliseconds ([int]($wait * 1000)) }
  $lab = Find-Lab
  if ($lab -eq [IntPtr]::Zero) { $lines.Add("$i,,,,,,0"); break }
  $r = New-Object Px213+RECT
  [void][Px213]::GetWindowRect($lab, [ref]$r)
  $a = [Px213]::Capture($r.L + 24, $r.T + 50, 126, 140)
  $fg = ([Px213]::ForegroundHwnd() -eq $lab)
  $i++
  $lines.Add(('{0},{1},{2},{3},{4},{5},{6}' -f $i, [DateTime]::UtcNow.ToString('o'), ([DateTime]::UtcNow - $t0).TotalSeconds.ToString('F1', [cultureinfo]::InvariantCulture),
      $a[0].ToString('F2', [cultureinfo]::InvariantCulture), $a[4].ToString('F1', [cultureinfo]::InvariantCulture), [int]$fg, [int][Px213]::IsVisible($lab)))
  Set-Content -LiteralPath $OutFile -Value $lines -Encoding UTF8
}
Set-Content -LiteralPath $OutFile -Value $lines -Encoding UTF8
