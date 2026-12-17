<#
.SYNOPSIS
  Regressao do item 3 da revisao de encerramento: Infinity/NaN no JSON de evidencia e o perigo de
  `$null -le 0.5` ser True em PowerShell. So ASCII. Saida 0 = aprovado; 1 = falhou.
  Usa um parser ESTRITO (Python com parse_constant que lanca erro; Node JSON.parse se existir), porque o
  JavaScriptSerializer do .NET aceita Infinity e por isso o -Verify antigo nao via o problema.
#>
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 3.0
. (Join-Path $PSScriptRoot 'BlurTimeline.ps1')
. (Join-Path $PSScriptRoot 'EvidenceJson.ps1')
$San = Join-Path $PSScriptRoot 'sanitize-evidence.ps1'
$Data = (Resolve-Path (Join-Path $PSScriptRoot '..\..\..\docs\poc\2.1.3-dados')).Path
$fail = 0
function Assert-True([string]$Name, [bool]$Cond, [string]$Info) {
  if (-not $Cond) { $script:fail++ }
  Write-Host ('  [{0}] {1}: {2}' -f $(if ($Cond) { 'OK ' } else { 'ERRO' }), $Name, $Info)
}
$py = Get-Command python -ErrorAction SilentlyContinue
$node = Get-Command node -ErrorAction SilentlyContinue
function Test-StrictPython([string]$Path) {
  if (-not $py) { return $null }
  $code = "import json,sys`ndef b(c): raise ValueError(c)`njson.load(open(sys.argv[1],encoding='utf-8-sig'),parse_constant=b)"
  $tmp = Join-Path ([IO.Path]::GetTempPath()) ('strict-' + [guid]::NewGuid().ToString('N') + '.py')
  [IO.File]::WriteAllText($tmp, $code)
  try { & $py.Source -I $tmp $Path 2>$null; return ($LASTEXITCODE -eq 0) } finally { Remove-Item $tmp -ErrorAction SilentlyContinue }
}
function Test-StrictNode([string]$Path) {
  if (-not $node) { return $null }
  $tmp = Join-Path ([IO.Path]::GetTempPath()) ('strict-' + [guid]::NewGuid().ToString('N') + '.js')
  [IO.File]::WriteAllText($tmp, "const s = require('fs').readFileSync(process.argv[2], 'utf8'); JSON.parse(s.charCodeAt(0) === 65279 ? s.slice(1) : s);")
  try { & $node.Source $tmp $Path 2>$null; return ($LASTEXITCODE -eq 0) } finally { Remove-Item $tmp -ErrorAction SilentlyContinue }
}

Write-Host 'Gerador: nunca escreve Infinity/NaN; o desfoque nao atingido vira null com motivo'
$obj = [ordered]@{ a = [double]::PositiveInfinity; b = [double]::NaN; c = [double]::NegativeInfinity; d = 1.5; e = @(1.0, [double]::PositiveInfinity); f = [ordered]@{ g = [double]::NaN } }
$text = ConvertTo-ResultJson $obj
Assert-True 'sem Infinity/NaN no texto' ($text -notmatch '(?i)\b-?(infinity|nan)\b') 'texto gerado'
$tmpj = Join-Path ([IO.Path]::GetTempPath()) ('gen-' + [guid]::NewGuid().ToString('N') + '.json')
try {
  [IO.File]::WriteAllText($tmpj, $text)
  $sp = Test-StrictPython $tmpj; $sn = Test-StrictNode $tmpj
  Assert-True 'parser estrito (Python) aceita' ($sp -eq $true) "$sp"
  Assert-True 'parser estrito (Node) aceita' ($sn -eq $true) "$sn"
  Assert-True 'valores nao finitos viraram null' (([regex]::Matches($text, 'null')).Count -eq 5) '5 nulls (a, b, c, e[1], f.g)'
  Assert-True 'valores finitos preservados' ($text -match '1\.5') '1.5'
} finally { Remove-Item $tmpj -ErrorAction SilentlyContinue }
$r = New-BlurOnsetFields $null
Assert-True 'campos do desfoque nao atingido: null + indicador + motivo' ($null -eq $r.visibleToBlurSec -and $r.blurReached -eq $false -and $r.blurNotReachedReason -match 'nunca se manteve') ($r | ConvertTo-Json -Compress)
$r2 = New-BlurOnsetFields 0.273
Assert-True 'campos com inicio medido' ($r2.visibleToBlurSec -eq 0.273 -and $r2.blurReached -eq $true -and $null -eq $r2.blurNotReachedReason) ($r2 | ConvertTo-Json -Compress)

Write-Host 'null NUNCA passa numa comparacao de limite (em PowerShell, $null -le 0.5 e True)'
Assert-True 'a armadilha existe' (($null -le 0.5) -eq $true) '$null -le 0.5 = True'
Assert-True 'Test-OnsetWithinLimit $null = False' ((Test-OnsetWithinLimit $null 0.5) -eq $false) 'null'
Assert-True 'Test-OnsetWithinLimit NaN = False' ((Test-OnsetWithinLimit ([double]::NaN) 0.5) -eq $false) 'NaN'
Assert-True 'Test-OnsetWithinLimit +Inf = False' ((Test-OnsetWithinLimit ([double]::PositiveInfinity) 0.5) -eq $false) '+Inf'
Assert-True 'Test-OnsetWithinLimit string vazia = False' ((Test-OnsetWithinLimit '' 0.5) -eq $false) 'vazio'
Assert-True 'Test-OnsetWithinLimit 0,273 = True' ((Test-OnsetWithinLimit 0.273 0.5) -eq $true) 'dentro'
Assert-True 'Test-OnsetWithinLimit 0,6 = False' ((Test-OnsetWithinLimit 0.6 0.5) -eq $false) 'fora'
Assert-True 'Test-OnsetWithinLimit exatamente no limite = True' ((Test-OnsetWithinLimit 0.5 0.5) -eq $true) '0,5'
# O JSON lido de volta (visibleToBlurSec null) tambem nao pode passar.
$back = '{"visibleToBlurSec": null}' | ConvertFrom-Json
Assert-True 'null lido de um result.json nao passa' ((Test-OnsetWithinLimit $back.visibleToBlurSec 0.5) -eq $false) 'ConvertFrom-Json'

Write-Host 'Sanitizador: rejeita NaN, Infinity e -Infinity (parser estrito)'
function Invoke-San([string[]]$SanArgs) {
  $old = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
  try { & powershell -NoProfile -ExecutionPolicy Bypass -File $San @SanArgs *> $null } finally { $ErrorActionPreference = $old }
}
function New-Tree([string]$Json) {
  $d = Join-Path ([IO.Path]::GetTempPath()) ('san-' + [guid]::NewGuid().ToString('N'))
  New-Item -ItemType Directory $d | Out-Null
  [IO.File]::WriteAllText((Join-Path $d 'result.json'), $Json)
  $d
}
foreach ($bad in 'Infinity', 'NaN', '-Infinity') {
  $src = New-Tree ('{"visibleToBlurSec": ' + $bad + ', "x": "Infinity no texto e valido"}')
  $dst = Join-Path ([IO.Path]::GetTempPath()) ('sand-' + [guid]::NewGuid().ToString('N'))
  $root = New-Item -ItemType Directory (Join-Path ([IO.Path]::GetTempPath()) ('root-' + [guid]::NewGuid().ToString('N')))
  try {
    Invoke-San @('-Source', $src, '-Dest', $dst, '-DataRoot', $root.FullName)
    $wrote = Test-Path -LiteralPath (Join-Path $dst 'result.json')
    Assert-True "-Source rejeita $bad (exit 1, nada gravado)" ($LASTEXITCODE -ne 0 -and -not $wrote) ("exit=$LASTEXITCODE, gravou=$wrote")
    # -Verify sobre uma arvore que contem o arquivo ruim
    Copy-Item (Join-Path $src 'result.json') (Join-Path $root.FullName 'result.json')
    Invoke-San @('-Manifest', '-DataRoot', $root.FullName)
    Invoke-San @('-Verify', '-DataRoot', $root.FullName)
    Assert-True "-Verify rejeita uma arvore com $bad" ($LASTEXITCODE -ne 0) "exit=$LASTEXITCODE"
  } finally { Remove-Item $src, $dst, $root.FullName -Recurse -Force -ErrorAction SilentlyContinue }
}
$okSrc = New-Tree '{"visibleToBlurSec": null, "t": "texto com Infinity e NaN entre aspas"}'
$okDst = Join-Path ([IO.Path]::GetTempPath()) ('sand-' + [guid]::NewGuid().ToString('N'))
$okRoot = New-Item -ItemType Directory (Join-Path ([IO.Path]::GetTempPath()) ('root-' + [guid]::NewGuid().ToString('N')))
try {
  Invoke-San @('-Source', $okSrc, '-Dest', $okDst, '-DataRoot', $okRoot.FullName)
  Assert-True 'CONTROLE: null e a palavra Infinity dentro de string sao aceitos' ($LASTEXITCODE -eq 0 -and (Test-Path -LiteralPath (Join-Path $okDst 'result.json'))) "exit=$LASTEXITCODE"
} finally { Remove-Item $okSrc, $okDst, $okRoot.FullName -Recurse -Force -ErrorAction SilentlyContinue }

Write-Host 'Evidencias publicadas: todo .json passa no parser estrito'
$all = @(Get-ChildItem -LiteralPath $Data -Recurse -File -Filter *.json)
$badFiles = @($all | Where-Object { (Test-StrictPython $_.FullName) -eq $false })
Assert-True 'Python estrito: nenhum .json invalido' ($badFiles.Count -eq 0) ('{0} arquivos; invalidos: {1}' -f $all.Count, (($badFiles | ForEach-Object { $_.FullName.Substring($Data.Length + 1) }) -join ', '))
if ($node) {
  $badN = @($all | Where-Object { (Test-StrictNode $_.FullName) -eq $false })
  Assert-True 'Node estrito: nenhum .json invalido' ($badN.Count -eq 0) ('{0} arquivos; invalidos: {1}' -f $all.Count, (($badN | ForEach-Object { $_.FullName.Substring($Data.Length + 1) }) -join ', '))
}

if ($fail) { Write-Host "REPROVADO: $fail caso(s)"; exit 1 } else { Write-Host 'APROVADO'; exit 0 }
