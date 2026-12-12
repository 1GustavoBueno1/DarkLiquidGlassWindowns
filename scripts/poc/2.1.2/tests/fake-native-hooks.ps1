<#
  Ganchos de TESTE para run-baseline.ps1 (PoC 2.1.2). Não são usados no
  benchmark: test-runner.ps1 insere este texto numa CÓPIA de PocNative.psm1
  (antes de Export-ModuleMember), depois de renomear as funções originais para
  Start-OwnedProcessOriginal e Stop-OwnedProcessOriginal. Sem as variáveis de
  ambiente abaixo, as funções originais são chamadas sem alteração.

  POC212_FAKE_STOP_MODE (registros '*-app'; com POC212_FAKE_STOP_TARGET=measure,
  registros 'measure-*', isto é, o coletor): o 1º encerramento de cada
  processo (limpeza do cenário ou do acompanhamento da coleta) é simulado:
  devolve um resultado, mas o processo continua em execução (falha não
  detectada). No 2º (limpeza final):
    final-ok        encerramento real (Stop-OwnedProcessOriginal)
    final-identity  lança PocIdentityException (processo continua em execução)
    final-fail      lança uma falha de encerramento (processo continua em execução)
    final-noop      devolve um resultado sem encerrar (processo remanescente)

  POC212_FAKE_NATIVE_MODE=limited-handle (somente registros '*-app'): o
  registro passa a usar um handle de consulta SEM SYNCHRONIZE
  (WaitForSingleObject -> WAIT_FAILED), como na reprodução do Codex.

  POC212_FAKE_WATCH_MODE=timeout: Watch-OwnedCollection (original) é chamado
  com prazo de 0 s: o tempo limite é atingido na primeira verificação e o
  caminho de exceção original tenta encerrar o coletor antes de propagar.
#>
Add-Type -Namespace PocTestHooks -Name Limited -UsingNamespace Microsoft.Win32.SafeHandles -MemberDefinition @'
[DllImport("kernel32.dll", SetLastError = true)] static extern SafeProcessHandle OpenProcess(uint access, bool inherit, int pid);
public static SafeProcessHandle OpenQueryOnly(int pid) {
  SafeProcessHandle h = OpenProcess(0x1000, false, pid);   // PROCESS_QUERY_LIMITED_INFORMATION, sem SYNCHRONIZE
  if (h.IsInvalid) throw new System.ComponentModel.Win32Exception(Marshal.GetLastWin32Error());
  return h;
}
'@
$script:FakeStopCalls = @{}

function Start-OwnedProcess {
  param(
    [Parameter(Mandatory)] [string]$FilePath, [string[]]$ArgumentList = @(),
    [Parameter(Mandatory)] [string]$Label, [switch]$NoWindow, [string]$OutputPath, [scriptblock]$TestHook
  )
  $rec = Start-OwnedProcessOriginal @PSBoundParameters
  if ($env:POC212_FAKE_NATIVE_MODE -eq 'limited-handle' -and $Label -like '*-app') {
    $rec.Process = [pscustomobject]@{ SafeHandle = [PocTestHooks.Limited]::OpenQueryOnly($rec.Pid) }
    Write-PocLog AVISO "[teste] ${Label}: registro com handle sem SYNCHRONIZE"
  }
  $rec
}

function Stop-OwnedProcess {
  param($Owner, [string]$MainTitle = '')
  $mode = [string]$env:POC212_FAKE_STOP_MODE
  $target = if ($env:POC212_FAKE_STOP_TARGET -eq 'measure') { 'measure-*' } else { '*-app' }
  if (-not $mode -or $null -eq $Owner -or [string]$Owner.Label -notlike $target) { return Stop-OwnedProcessOriginal -Owner $Owner -MainTitle $MainTitle }
  $key = [string]$Owner.Pid
  $n = 1 + [int]$script:FakeStopCalls[$key]; $script:FakeStopCalls[$key] = $n
  $kept = { param($m) Write-PocLog AVISO "[teste] $($Owner.Label): $m"; [pscustomobject]@{ label = $Owner.Label; pid = $Owner.Pid; method = "simulado: $m"; exitCode = $null; leftover = @() } }
  if ($n -eq 1) { return & $kept 'encerramento do cenário não executado (falha não detectada)' }
  switch ($mode) {
    'final-identity' { throw [PocIdentityException]::new("[$($Owner.Label)] falha de identidade injetada na limpeza final") }
    'final-fail'     { throw "[$($Owner.Label)] falha de encerramento injetada na limpeza final" }
    'final-noop'     { return & $kept 'encerramento final não executado' }
    default          { return Stop-OwnedProcessOriginal -Owner $Owner -MainTitle $MainTitle }
  }
}

function Watch-OwnedCollection {
  param(
    [Parameter(Mandatory)] $Collector, $App, [object[]]$Stack,
    [Parameter(Mandatory)] [double]$TimeoutSec, [ValidateRange(200, 60000)] [int]$CheckIntervalMs = 5000,
    [scriptblock]$TestHook
  )
  if ($env:POC212_FAKE_WATCH_MODE -eq 'timeout') {
    Write-PocLog AVISO "[teste] $($Collector.Label): prazo do acompanhamento reduzido a 0 s"
    $PSBoundParameters['TimeoutSec'] = 0
  }
  Watch-OwnedCollectionOriginal @PSBoundParameters
}
