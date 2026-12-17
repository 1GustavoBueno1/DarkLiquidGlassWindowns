<#
.SYNOPSIS
  PoC 2.1.3 - copia e SANITIZA a saida de uma execucao de teste para docs/poc/2.1.3-dados/ e regera o SHA256SUMS.
  So ASCII (PowerShell 5.1 le arquivo sem BOM como ANSI).

.DESCRIPTION
  Motivo (revisao do Codex, B3): a sanitizacao anterior trocou o nome do usuario por <usuario> editando o TEXTO ja
  escapado do result.json, e a primeira barra invertida ficou sem escape (JSON invalido). Aqui o result.json e
  PARSEADO, so os VALORES de string sao alterados, e o texto e reescrito com o escape correto; o resultado e
  parseado de novo e a copia FALHA (nada e gravado) se nao for JSON valido. Os demais arquivos (csv, log) sao texto:
  troca simples do caminho do perfil.

  Modos:
    -Source <pasta> -Dest <pasta>   copia result.json, fase2-quadros.csv e test.log, sanitizando.
    -Repair <pasta>                 repara, no lugar, result.json ja sanitizados com a primeira barra sem escape
                                    (C:\Users\<usuario>\\ -> C:\\Users\\<usuario>\\) e exige JSON valido depois.
    -Manifest                       so regera o SHA256SUMS de -DataRoot ('hash *./caminho', ordem ordinal, LF, ASCII).
    -Verify                         confere o SHA256SUMS contra os arquivos e valida TODOS os .json de -DataRoot.
#>
param(
  [string]$Source = '',
  [string]$Dest = '',
  [string]$Repair = '',
  [switch]$Manifest,
  [switch]$Verify,
  [string]$DataRoot = (Join-Path $PSScriptRoot '..\..\..\docs\poc\2.1.3-dados')
)
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 3.0
Add-Type -AssemblyName System.Web.Extensions
. (Join-Path $PSScriptRoot 'EvidenceJson.ps1')
$DataRoot = (Resolve-Path -LiteralPath $DataRoot).Path
$Placeholder = 'C:\Users\<usuario>'
$Profile = [Environment]::GetEnvironmentVariable('USERPROFILE')
$UserName = Split-Path -Leaf $Profile
$utf8Bom = New-Object System.Text.UTF8Encoding($true)

function Protect-String([string]$s) {
  $r = $s.Replace($Profile, $Placeholder).Replace($Profile.Replace('\', '/'), $Placeholder.Replace('\', '/'))
  # qualquer outra ocorrencia do nome (ex.: em um caminho de outra unidade) tambem sai
  $r = [regex]::Replace($r, [regex]::Escape($UserName), '<usuario>', 'IgnoreCase')
  $r
}

function ConvertTo-JsonString([string]$s) {
  $sb = New-Object System.Text.StringBuilder
  [void]$sb.Append('"')
  foreach ($ch in $s.ToCharArray()) {
    switch ($ch) {
      '"' { [void]$sb.Append('\"') }
      '\' { [void]$sb.Append('\\') }
      "`n" { [void]$sb.Append('\n') }
      "`r" { [void]$sb.Append('\r') }
      "`t" { [void]$sb.Append('\t') }
      default { if ([int]$ch -lt 32) { [void]$sb.AppendFormat('\u{0:x4}', [int]$ch) } else { [void]$sb.Append($ch) } }
    }
  }
  [void]$sb.Append('"')
  $sb.ToString()
}
# Escritor JSON proprio (recuo de 2 espacos): preserva a ordem das chaves e escapa as barras invertidas.
function ConvertTo-JsonText($v, [int]$Level = 0) {
  $pad = '  ' * $Level; $pad1 = '  ' * ($Level + 1)
  if ($null -eq $v) { return 'null' }
  if ($v -is [bool]) { return $(if ($v) { 'true' } else { 'false' }) }
  if ($v -is [string]) { return (ConvertTo-JsonString (Protect-String $v)) }
  if ($v -is [double] -or $v -is [single] -or $v -is [decimal]) { return ([Convert]::ToString($v, [Globalization.CultureInfo]::InvariantCulture)) }
  if ($v -is [int] -or $v -is [long] -or $v -is [int16] -or $v -is [byte] -or $v -is [uint32] -or $v -is [uint64]) { return ([Convert]::ToString($v, [Globalization.CultureInfo]::InvariantCulture)) }
  if ($v -is [System.Collections.IDictionary]) {
    if ($v.Count -eq 0) { return '{}' }
    $items = foreach ($k in $v.Keys) { '{0}{1}: {2}' -f $pad1, (ConvertTo-JsonString ([string]$k)), (ConvertTo-JsonText $v[$k] ($Level + 1)) }
    return "{`n" + ($items -join ",`n") + "`n$pad}"
  }
  if ($v -is [System.Collections.IEnumerable]) {
    $arr = @($v)
    if ($arr.Count -eq 0) { return '[]' }
    $items = foreach ($e in $arr) { $pad1 + (ConvertTo-JsonText $e ($Level + 1)) }
    return "[`n" + ($items -join ",`n") + "`n$pad]"
  }
  throw ('tipo nao suportado no JSON: ' + $v.GetType().FullName)
}
function Read-Json([string]$Text, [string]$What) {
  # Varredura estrita ANTES do parser do .NET (o JavaScriptSerializer aceita Infinity e NaN).
  Test-StrictJsonText $Text $What
  try { $ser = New-Object System.Web.Script.Serialization.JavaScriptSerializer; $ser.MaxJsonLength = [int]::MaxValue; $ser.DeserializeObject($Text) }
  catch { throw ("JSON invalido em {0}: {1}" -f $What, $_.Exception.Message) }
}
function Save-Sanitized([string]$Src, [string]$Dst) {
  $name = Split-Path -Leaf $Src
  if ($name -like '*.json') {
    $obj = Read-Json ([IO.File]::ReadAllText($Src)) $Src
    $text = (ConvertTo-JsonText $obj) + "`n"
    [void](Read-Json $text ($Dst + ' (saida)'))      # a saida TEM de ser JSON valido; senao nada e gravado
    [IO.File]::WriteAllText($Dst, $text, $utf8Bom)
  } else {
    $enc = New-Object System.Text.UTF8Encoding($false)
    [IO.File]::WriteAllText($Dst, (Protect-String ([IO.File]::ReadAllText($Src))), $enc)
  }
}

function Write-Manifest {
  $files = Get-ChildItem -LiteralPath $DataRoot -Recurse -File | Where-Object { $_.Name -ne 'SHA256SUMS' }
  $byRel = @{}
  foreach ($f in $files) {
    $rel = './' + $f.FullName.Substring($DataRoot.Length + 1).Replace('\', '/')
    $sha = [Security.Cryptography.SHA256]::Create()
    $fs = [IO.File]::OpenRead($f.FullName)
    try { $h = ($sha.ComputeHash($fs) | ForEach-Object { $_.ToString('x2') }) -join '' } finally { $fs.Dispose(); $sha.Dispose() }
    $byRel[$rel] = ('{0} *{1}' -f $h, $rel)
  }
  $rels = [string[]]@($byRel.Keys)
  [Array]::Sort($rels, [StringComparer]::Ordinal)
  $sorted = @($rels | ForEach-Object { $byRel[$_] })
  [IO.File]::WriteAllText((Join-Path $DataRoot 'SHA256SUMS'), (($sorted -join "`n") + "`n"), (New-Object System.Text.ASCIIEncoding))
  Write-Host ('SHA256SUMS regerado: {0} arquivos' -f $sorted.Count)
}

function Test-Evidence {
  $bad = 0
  $manifest = Join-Path $DataRoot 'SHA256SUMS'
  $listed = @{}
  foreach ($ln in [IO.File]::ReadAllLines($manifest)) {
    if (-not $ln.Trim()) { continue }
    $h = $ln.Substring(0, 64); $rel = $ln.Substring(66)
    $listed[$rel] = $true
    $p = Join-Path $DataRoot $rel.Substring(2).Replace('/', '\')
    if (-not (Test-Path -LiteralPath $p)) { Write-Host "FALTA: $rel"; $bad++; continue }
    $sha = [Security.Cryptography.SHA256]::Create(); $fs = [IO.File]::OpenRead($p)
    try { $got = ($sha.ComputeHash($fs) | ForEach-Object { $_.ToString('x2') }) -join '' } finally { $fs.Dispose(); $sha.Dispose() }
    if ($got -ne $h) { Write-Host "HASH DIFERENTE: $rel"; $bad++ }
  }
  foreach ($f in (Get-ChildItem -LiteralPath $DataRoot -Recurse -File | Where-Object { $_.Name -ne 'SHA256SUMS' })) {
    $rel = './' + $f.FullName.Substring($DataRoot.Length + 1).Replace('\', '/')
    if (-not $listed.ContainsKey($rel)) { Write-Host "FORA DO MANIFESTO: $rel"; $bad++ }
  }
  $json = @(Get-ChildItem -LiteralPath $DataRoot -Recurse -File -Filter *.json)
  foreach ($j in $json) { try { [void](Read-Json ([IO.File]::ReadAllText($j.FullName)) $j.FullName) } catch { Write-Host $_.Exception.Message; $bad++ } }
  Write-Host ('conferidos: {0} arquivos no manifesto, {1} arquivos .json validos/invalidos verificados; problemas: {2}' -f $listed.Count, $json.Count, $bad)
  if ($bad) { exit 1 }
}

if ($Repair) {
  $dir = (Resolve-Path -LiteralPath $Repair).Path
  $n = 0
  foreach ($f in (Get-ChildItem -LiteralPath $dir -Recurse -File -Filter result.json)) {
    $t = [IO.File]::ReadAllText($f.FullName)
    try { [void](Read-Json $t $f.FullName); continue } catch { }
    $fixed = $t.Replace('"C:\Users\<usuario>\\', '"C:\\Users\\<usuario>\\')
    [void](Read-Json $fixed ($f.FullName + ' (reparado)'))   # ainda invalido = erro, nada e gravado
    [IO.File]::WriteAllText($f.FullName, $fixed, $utf8Bom)
    $n++; Write-Host ('reparado: ' + $f.FullName.Substring($DataRoot.Length + 1))
  }
  Write-Host "reparados: $n"
}
elseif ($Source) {
  if (-not $Dest) { throw '-Dest e obrigatorio com -Source' }
  $src = (Resolve-Path -LiteralPath $Source).Path
  New-Item -ItemType Directory -Force $Dest | Out-Null
  foreach ($name in 'result.json', 'fase2-quadros.csv', 'test.log') {
    $p = Join-Path $src $name
    if (Test-Path -LiteralPath $p) { Save-Sanitized $p (Join-Path (Resolve-Path -LiteralPath $Dest).Path $name) }
  }
  Write-Host "copiado e sanitizado: $Source -> $Dest"
}
if ($Manifest -or $Repair -or $Source) { Write-Manifest }
if ($Verify) { Test-Evidence }
