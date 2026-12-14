<#
  Ganchos de TESTE para run-baseline.ps1 (PoC 2.1.2). Não são usados no
  benchmark: test-runner.ps1 insere este texto numa CÓPIA de PocNative.psm1
  (antes de Export-ModuleMember), depois de renomear as funções originais para
  Start-OwnedProcessOriginal, Stop-OwnedProcessOriginal,
  Watch-OwnedCollectionOriginal e Write-PocLogOriginal. Sem as variáveis de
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

  POC212_FAKE_CREATE_MODE (somente registros '*-app'; 2.1.2, rodada final):
  Start-OwnedProcessOriginal recebe um -TestHook que, depois de retomar o
  processo, grava "PID criação modo" em <execução>\hook-evidence.txt e:
    refuse               troca o handle de CreateProcess por um handle sem
                         PROCESS_TERMINATE (OpenForQuery) e lança uma falha:
                         o Windows recusa TerminateProcess (ERROR_ACCESS_DENIED);
    refuse-identity      igual a refuse; depois da falha, adultera o horário de
                         criação do registro pendente (identidade não
                         confirmável na limpeza final);
    locked-log           bloqueia run.log para escrita (o log inicial falha);
    identity-locked-log  bloqueia run.log e lança PocIdentityException.
  O bloqueio é liberado quando Start-OwnedProcessOriginal termina; em seguida
  é registrado no run.log se o objeto Process foi descartado.

  POC212_FAKE_LOG_MODE (2.1.2, bloqueante da revisão do relatório final):
  Write-PocLog chama Write-PocLogOriginal e, logo depois de gravar a PRIMEIRA
  linha "limpeza final de ..." (com um único processo próprio, a última linha
  da limpeza final), aplica uma única vez:
    lock-after-final-cleanup          bloqueia run.log para escrita até o fim
                                      do executor (todo log seguinte falha);
    block-status-after-final-cleanup  cria um DIRETÓRIO chamado run-status.json
                                      no diretório da execução: a gravação do
                                      relatório falha.
    lock-tail-after-final-cleanup     falha REAL do Windows na escrita dos
                                      últimos bytes (reprodução do Codex): para
                                      cada nome N de POC212_FAKE_LOCK_FILES
                                      (separados por vírgula), cria N e N.tmp
                                      com o texto "placeholder do teste: <nome>"
                                      e mantém, até o fim do executor, um handle
                                      que bloqueia (LockFile) a região a partir
                                      do byte POC212_FAKE_LOCK_OFFSET (padrão
                                      4096). Toda escrita que alcance essa região
                                      falha com ERROR_LOCK_VIOLATION (33). O
                                      handle compartilha leitura, escrita e
                                      exclusão; seu acesso acompanha o
                                      compartilhamento pedido por quem grava:
                                      Set-Content (run-status.json antes da
                                      correção) pede FileShare.Write (handle de
                                      escrita); File.WriteAllLines (summary.csv
                                      antes da correção) e o temporário da
                                      gravação atômica pedem FileShare.Read
                                      (handle de leitura).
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
$script:FakeCreate = @{ Mode = $null; Handle = $null; Lock = $null }
function Unlock-FakeCreateLog { if ($script:FakeCreate.Lock) { $script:FakeCreate.Lock.Dispose(); $script:FakeCreate.Lock = $null } }
# Definido no escopo do módulo: $script: é o escopo do módulo (LogPath, registros pendentes).
$script:FakeCreateHook = {
  param($stage, $proc, $created)
  if ($stage -ne 'depois-de-retomar') { return }
  $mode = $script:FakeCreate.Mode
  $evidence = Join-Path (Split-Path $script:LogPath) 'hook-evidence.txt'
  [IO.File]::AppendAllText($evidence, ('{0} {1} {2}' -f $proc.Id, [PocNative]::GetCreationTime($proc.SafeHandle), $mode) + [Environment]::NewLine)
  $script:FakeCreate.Handle = $proc.SafeHandle
  if ($mode -like 'refuse*') {
    $orig = $created.Process; $created.Process = [PocNative]::OpenForQuery($proc.Id); $orig.Dispose()
    throw "[teste] falha injetada depois de retomar ($mode)"
  }
  $script:FakeCreate.Lock = [IO.FileStream]::new($script:LogPath, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::Read)
  if ($mode -eq 'identity-locked-log') { throw [PocIdentityException]::new('[teste] falha de identidade injetada com run.log bloqueado') }
}

function Start-OwnedProcess {
  param(
    [Parameter(Mandatory)] [string]$FilePath, [string[]]$ArgumentList = @(),
    [Parameter(Mandatory)] [string]$Label, [switch]$NoWindow, [string]$OutputPath, [scriptblock]$TestHook
  )
  $createMode = [string]$env:POC212_FAKE_CREATE_MODE
  if ($createMode -and $Label -like '*-app') {
    $script:FakeCreate.Mode = $createMode; $script:FakeCreate.Handle = $null
    $PSBoundParameters['TestHook'] = $script:FakeCreateHook
    try { $rec = Start-OwnedProcessOriginal @PSBoundParameters }
    catch {
      $failure = $_
      Unlock-FakeCreateLog
      if ($createMode -eq 'refuse-identity') {
        $pending = Get-Variable -Scope Script -Name UnconfirmedTermination -ValueOnly -ErrorAction SilentlyContinue
        # Sem @(): no PowerShell 5.1, @() aplicado diretamente a uma List[object]
        # lança ArgumentException ("Os tipos de argumento não correspondem").
        foreach ($u in $pending) {
          if ($null -ne $u -and $u.Label -eq $Label -and $null -ne $u.CreationTime) {
            $u.CreationTime = [long]$u.CreationTime + 1
            Write-PocLog AVISO "[teste] ${Label}: horário de criação do registro pendente adulterado"
          }
        }
      }
      if ($script:FakeCreate.Handle) { Write-PocLog AVISO "[teste] ${Label}: objeto Process descartado depois da falha: $($script:FakeCreate.Handle.IsClosed)" }
      throw $failure
    } finally { Unlock-FakeCreateLog }
  } else { $rec = Start-OwnedProcessOriginal @PSBoundParameters }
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

$script:FakeLog = @{ Applied = $false; Lock = $null }
function Write-PocLog {
  param([ValidateSet('INFO', 'AVISO', 'ERRO')] [string]$Level, [string]$Message)
  Write-PocLogOriginal $Level $Message
  $mode = [string]$env:POC212_FAKE_LOG_MODE
  if (-not $mode -or $script:FakeLog.Applied -or $Message -notlike 'limpeza final de *') { return }
  $script:FakeLog.Applied = $true
  switch ($mode) {
    # Mantido aberto (referenciado em $script:FakeLog) até o fim do processo do executor.
    'lock-after-final-cleanup' { $script:FakeLog.Lock = [IO.FileStream]::new($script:LogPath, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::Read) }
    'block-status-after-final-cleanup' { [void](New-Item -ItemType Directory (Join-Path (Split-Path $script:LogPath) 'run-status.json')) }
    'lock-tail-after-final-cleanup' {
      $offset = if ($env:POC212_FAKE_LOCK_OFFSET) { [long]$env:POC212_FAKE_LOCK_OFFSET } else { 4096 }
      # Handles mantidos abertos (referenciados em $script:FakeLog) até o fim do processo do executor.
      $script:FakeLog.Lock = New-Object System.Collections.Generic.List[object]
      $locked = @()
      foreach ($name in @(([string]$env:POC212_FAKE_LOCK_FILES -split ',') | Where-Object { $_ })) {
        foreach ($target in $name, "$name.tmp") {
          $p = Join-Path (Split-Path $script:LogPath) $target
          [IO.File]::WriteAllText($p, "placeholder do teste: $target", [Text.UTF8Encoding]::new($false))
          $access = if ($target -eq 'run-status.json') { [IO.FileAccess]::Write } else { [IO.FileAccess]::Read }
          $h = [IO.FileStream]::new($p, [IO.FileMode]::Open, $access, [IO.FileShare]'ReadWrite, Delete')
          $script:FakeLog.Lock.Add($h)
          $h.Lock($offset, 1GB)
          $locked += $target
        }
      }
      Write-PocLogOriginal AVISO "[teste] região a partir do byte $offset bloqueada: $($locked -join ', ')"
    }
    default { throw "[teste] POC212_FAKE_LOG_MODE desconhecido: $mode" }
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
