# Asserções mínimas para os testes da PoC 2.1.2 (sem dependências externas).
Set-StrictMode -Version 3.0

$script:Results = New-Object System.Collections.Generic.List[object]

function Invoke-TestCase([string]$Name, [scriptblock]$Body) {
  $sw = [Diagnostics.Stopwatch]::StartNew()
  try {
    & $Body
    $script:Results.Add([pscustomobject]@{ result = 'OK'; test = $Name; ms = $sw.ElapsedMilliseconds; detail = '' })
    Write-Host "  OK    $Name" -ForegroundColor Green
  } catch {
    # "INCONCLUSIVO:" = o ambiente impediu a verificação (não é aprovação nem falha do código).
    $msg = $_.Exception.Message
    $kind = if ($msg -like 'INCONCLUSIVO:*') { 'INCONCLUSIVO' } else { 'FALHOU' }
    $script:Results.Add([pscustomobject]@{ result = $kind; test = $Name; ms = $sw.ElapsedMilliseconds; detail = $msg })
    Write-Host "  $kind $Name -> $msg" -ForegroundColor $(if ($kind -eq 'FALHOU') { 'Red' } else { 'Yellow' })
  }
}

function Assert-True($Condition, [string]$Message) { if (-not $Condition) { throw "esperado verdadeiro: $Message" } }

function Assert-Equal($Expected, $Actual, [string]$Message) {
  $same = if ($null -eq $Expected) { $null -eq $Actual }
          elseif ($Expected -is [double] -or $Actual -is [double]) { $null -ne $Actual -and [math]::Abs([double]$Expected - [double]$Actual) -lt 1e-9 }
          else { $Expected -eq $Actual }
  if (-not $same) { throw "${Message}: esperado <$Expected>, obtido <$Actual>" }
}

# Executa o bloco e exige uma exceção do tipo informado (e, opcionalmente, com o texto).
function Assert-Throws([scriptblock]$Block, [type]$Type = [Exception], [string]$Like = '', [string]$Message = '') {
  try { & $Block } catch {
    $ex = $_.Exception
    if (-not ($ex -is $Type)) { throw "${Message}: exceção $($ex.GetType().Name) em vez de $($Type.Name): $($ex.Message)" }
    if ($Like -and $ex.Message -notlike "*$Like*") { throw "${Message}: mensagem inesperada: $($ex.Message)" }
    return $ex
  }
  throw "${Message}: nenhuma exceção lançada"
}

# Código de saída: 0 = todos OK; 1 = alguma falha; 2 = sem falhas, mas com inconclusivos.
function Complete-Tests([string]$Suite) {
  $fail = @($script:Results | Where-Object { $_.result -eq 'FALHOU' })
  $inc = @($script:Results | Where-Object { $_.result -eq 'INCONCLUSIVO' })
  Write-Host ''
  Write-Host ("{0}: {1} testes, {2} OK, {3} falhas, {4} inconclusivos" -f $Suite, $script:Results.Count, ($script:Results.Count - $fail.Count - $inc.Count), $fail.Count, $inc.Count)
  if ($fail.Count) { exit 1 } elseif ($inc.Count) { exit 2 } else { exit 0 }
}

Export-ModuleMember -Function Invoke-TestCase, Assert-True, Assert-Equal, Assert-Throws, Complete-Tests
