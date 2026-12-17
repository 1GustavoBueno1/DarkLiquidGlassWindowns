<#
  PoC 2.1.3 - JSON de evidencia: nunca Infinity/NaN, e o desfoque nao atingido e null COM motivo. So ASCII.
  Dot-sourced por test-acrylic-pixels.ps1, sanitize-evidence.ps1 e test-evidence-json.ps1.
  JSON nao tem Infinity/NaN; o ConvertTo-Json do PowerShell 5.1 os escreve como texto puro (invalido), e o
  JavaScriptSerializer do .NET os aceita na leitura, por isso a validacao usa a varredura estrita abaixo.
#>

# Copia profunda trocando double/single nao finitos por $null.
function ConvertTo-FiniteValue($v) {
  if ($null -eq $v) { return $null }
  if ($v -is [double] -or $v -is [single]) { if ([double]::IsNaN($v) -or [double]::IsInfinity($v)) { return $null } else { return $v } }
  if ($v -is [string] -or $v -is [bool] -or $v.GetType().IsPrimitive -or $v -is [decimal]) { return $v }
  if ($v -is [System.Collections.IDictionary]) {
    $o = [ordered]@{}; foreach ($k in $v.Keys) { $o[[string]$k] = ConvertTo-FiniteValue $v[$k] }; return $o
  }
  if ($v -is [System.Collections.IEnumerable]) { $l = New-Object System.Collections.ArrayList; foreach ($e in $v) { [void]$l.Add((ConvertTo-FiniteValue $e)) }; return , $l.ToArray() }
  if ($v -is [pscustomobject]) { $o = [ordered]@{}; foreach ($p in $v.PSObject.Properties) { $o[$p.Name] = ConvertTo-FiniteValue $p.Value }; return $o }
  $v
}
# Varredura ESTRITA: fora de strings, NaN, Infinity e -Infinity sao invalidos. Lanca erro.
function Test-StrictJsonText([string]$Text, [string]$What = 'JSON') {
  $noStr = [regex]::Replace($Text, '"(?:[^"\\]|\\.)*"', '""')
  $m = [regex]::Match($noStr, '(?<![A-Za-z0-9_])-?(Infinity|NaN)(?![A-Za-z0-9_])')
  if ($m.Success) { throw ("JSON invalido em {0}: constante nao finita '{1}' (JSON nao tem Infinity/NaN)" -f $What, $m.Value) }
}
function ConvertTo-ResultJson($Obj) {
  $finite = ConvertTo-FiniteValue $Obj
  $text = $finite | ConvertTo-Json -Depth 8
  Test-StrictJsonText $text 'result.json gerado'
  $text
}
# Campos do desfoque: $Onset = segundos ate o desfoque que se mantem, ou $null se nunca se manteve.
function New-BlurOnsetFields($Onset) {
  $reached = ($null -ne $Onset) -and ($Onset -is [double]) -and (-not [double]::IsNaN($Onset)) -and (-not [double]::IsInfinity($Onset))
  [ordered]@{
    visibleToBlurSec = $(if ($reached) { $Onset } else { $null })
    blurReached = [bool]$reached
    blurNotReachedReason = $(if ($reached) { $null } else { 'o desfoque nunca se manteve ate o fim da captura (ou nao houve quadro visivel); null, nunca Infinity' })
  }
}
