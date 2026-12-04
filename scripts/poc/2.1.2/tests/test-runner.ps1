<#
.SYNOPSIS
  PoC 2.1.2 — testes do executor run-baseline.ps1 que não dependem de uma
  coleta longa: validação de parâmetros, recusa quando o app já está aberto
  (sem encerrá-lo) e um diretório novo por execução.
  Requer o executável de produção (target\release) e nenhuma instância aberta.
#>
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 3.0
Import-Module (Join-Path $PSScriptRoot 'TestHelpers.psm1') -Force
Import-Module (Join-Path $PSScriptRoot '..\PocNative.psm1') -Force

$work = Join-Path ([IO.Path]::GetTempPath()) ("poc212-runner-" + [guid]::NewGuid().ToString('N').Substring(0, 8))
New-Item -ItemType Directory $work | Out-Null
Set-PocLog (Join-Path $work 'test.log')
$runner = Join-Path $PSScriptRoot '..\run-baseline.ps1'
$exe = (Resolve-Path (Join-Path $PSScriptRoot '..\..\..\..\src-tauri\target\release\liquid-glass-windows.exe')).Path
$ps = Join-Path $PSHOME 'powershell.exe'

function Invoke-Runner([string]$Out, [string[]]$Extra) {
  $ErrorActionPreference = 'Continue'
  & $ps -NoProfile -ExecutionPolicy Bypass -File $runner -OutDir $Out @Extra *>&1 | Out-File -Append (Join-Path $work 'runner-output.txt')
  $LASTEXITCODE
}

if (Get-Process -Name 'liquid-glass-windows' -ErrorAction SilentlyContinue) { throw 'Encerre a aplicação antes de executar este teste.' }

Invoke-TestCase 'cenário desconhecido -> 1, nenhuma execução' {
  $out = Join-Path $work 'desconhecido'
  Assert-Equal 1 (Invoke-Runner $out @('-Scenarios', 'B,X')) 'código'
  Assert-True ((Get-Content (Join-Path $work 'runner-output.txt') -Raw) -like '*desconhecidos: X*') 'motivo registrado'
  Assert-True (-not (Test-Path $out) -or -not @(Get-ChildItem $out).Count) 'nenhum diretório de execução'
}

Invoke-TestCase 'app já aberto (não iniciado pelo executor) -> 1 e o app NÃO é encerrado' {
  $app = Start-OwnedProcess -FilePath $exe -Label 'pre-existente'
  try {
    [void](Find-OwnedWindow -Owner $app -Title 'Dark Liquid Glass Windows' -TimeoutSec 30)
    Assert-Equal 1 (Invoke-Runner (Join-Path $work 'preexistente') @('-Scenarios', 'B', '-DurationSec', '4', '-WarmupSec', '0')) 'código'
    Assert-Equal $null (Test-OwnedProcess $app) 'app pré-existente continua em execução'
    $log = @(Get-ChildItem (Join-Path $work 'preexistente') -Recurse -Filter run.log)[0].FullName
    Assert-True ((Get-Content $log -Raw -Encoding UTF8) -like '*já está em execução*') 'motivo registrado'
    Assert-Equal 1 @(Get-ChildItem (Join-Path $work 'preexistente') -Recurse -Filter run-plan.json).Count 'só o plano foi gravado'
    Assert-Equal 0 @(Get-ChildItem (Join-Path $work 'preexistente') -Recurse -Filter *.csv).Count 'nenhuma coleta'
  } finally {
    $r = Stop-OwnedProcess -Owner $app -MainTitle 'Dark Liquid Glass Windows'
    Write-Host "  (limpeza do app de teste: $($r.method), descendentes restantes: $(@($r.leftover).Count))"
  }
}

Invoke-TestCase 'duas execuções -> dois diretórios independentes, nada sobrescrito' {
  $out = Join-Path $work 'repetido'
  Assert-Equal 0 (Invoke-Runner $out @('-Scenarios', 'A', '-DurationSec', '4', '-WarmupSec', '0')) 'primeira execução'
  $first = @(Get-ChildItem $out -Directory)
  $hash = (Get-FileHash (Join-Path $first[0].FullName 'A.csv')).Hash
  Assert-Equal 0 (Invoke-Runner $out @('-Scenarios', 'A', '-DurationSec', '4', '-WarmupSec', '0')) 'segunda execução'
  $dirs = @(Get-ChildItem $out -Directory)
  Assert-Equal 2 $dirs.Count 'diretórios'
  Assert-Equal $hash (Get-FileHash (Join-Path $first[0].FullName 'A.csv')).Hash 'primeiro resultado preservado'
  $st = Get-Content (Join-Path $dirs[1].FullName 'run-status.json') -Raw -Encoding UTF8 | ConvertFrom-Json
  Assert-Equal 'Sucesso' $st.scenarios[0].status 'status'
}

Write-Host "Registros em $work"
Complete-Tests 'test-runner'
