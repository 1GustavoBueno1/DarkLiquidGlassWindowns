<#
.SYNOPSIS
  PoC 2.1.2 — testes das funções puras de PocMetrics.psm1 (estatística,
  classificação de amostras do PDH, cobertura e status). Sem acesso ao sistema.
#>
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 3.0
Import-Module (Join-Path $PSScriptRoot 'TestHelpers.psm1') -Force
Import-Module (Join-Path $PSScriptRoot '..\PocMetrics.psm1') -Force

$N = @{ id = 'ID Process'; parent = 'Creating Process ID'; cpu = '% Processor Time'; priv = 'Private Bytes'; handles = 'Handle Count'; gpu = 'Utilization Percentage' }
$BAD = [Convert]::ToUInt32('C0000BBA', 16)       # PDH_CSTATUS_INVALID_DATA
$NOINST = [Convert]::ToUInt32('800007D1', 16)    # PDH_CSTATUS_NO_INSTANCE

function S([string]$inst, [string]$counter, [double]$v, [uint32]$status = 0) {
  [pscustomobject]@{ Path = "\\pc\process($inst)\$counter"; InstanceName = $inst; CookedValue = $v; Status = $status }
}
function G([int]$procId, [string]$type, [double]$v, [uint32]$status = 0) {
  $inst = "pid_${procId}_luid_0x0_0x1_phys_0_eng_0_engtype_$type"
  [pscustomobject]@{ Path = "\\pc\gpu engine($inst)\$($N.gpu)"; InstanceName = $inst; CookedValue = $v; Status = $status }
}
# Processo completo: id, pai, cpu, privada (bytes), handles.
function P([string]$inst, [int]$procId, [int]$parent, [double]$cpu, [double]$privBytes, [double]$handles, [hashtable]$status = @{}) {
  S $inst $N.id $procId ([uint32]$status['id'])
  S $inst $N.parent $parent ([uint32]$status['parent'])
  S $inst $N.cpu $cpu ([uint32]$status['cpu'])
  S $inst $N.priv $privBytes ([uint32]$status['priv'])
  S $inst $N.handles $handles ([uint32]$status['handles'])
}
function Base([hashtable]$wvStatus = @{}) {
  @(
    P 'app' 100 1 1.5 (4MB) 300
    P 'msedgewebview2' 101 100 0 (100MB) 1000 $wvStatus
    P 'msedgewebview2#1' 102 101 0.78 (30MB) 500
    P 'dwm' 50 1 1.52 (60MB) 900
    P 'msedgewebview2#2' 200 1 9 (999MB) 99    # WebView2 de outro aplicativo
    G 101 '3D' 1.5; G 50 '3D' 0.7; G 50 'Copy' 2.0; G 200 '3D' 3.0
  )
}
function Row($samples, [int[]]$tree = @(100, 101, 102), [int]$app = 100) {
  ConvertTo-MetricRow -Samples $samples -Names $N -AppPid $app -Tree $tree -DwmPid 50
}

Write-Host 'Estatística'
Invoke-TestCase 'mediana com n ímpar' { Assert-Equal 3.0 (Get-Median @(5, 1, 3)) 'mediana' }
Invoke-TestCase 'mediana com n par = média dos centrais' { Assert-Equal 2.5 (Get-Median @(4, 1, 3, 2)) 'mediana' }
Invoke-TestCase 'mediana de série vazia é nula' { Assert-Equal $null (Get-Median @()) 'mediana' }
Invoke-TestCase 'p95 nearest-rank (1..20 -> 19; 1..100 -> 95; n=1)' {
  Assert-Equal 19.0 (Get-PercentileNearestRank (1..20) 95) 'p95 de 1..20'
  Assert-Equal 95.0 (Get-PercentileNearestRank (1..100) 95) 'p95 de 1..100'
  Assert-Equal 7.0 (Get-PercentileNearestRank @(7) 95) 'p95 de um valor'
  Assert-Equal 10.0 (Get-PercentileNearestRank (1..10) 95) 'p95 de 1..10 (posição ceil(9,5)=10)'
}
Invoke-TestCase 'mediana do total por amostra difere da soma das medianas' {
  $app = @(1, 1, 10); $wv = @(10, 1, 1)
  $totals = 0..2 | ForEach-Object { $app[$_] + $wv[$_] }        # 11, 2, 11
  Assert-Equal 11.0 (Get-Median $totals) 'mediana dos totais'
  Assert-Equal 2.0 ((Get-Median $app) + (Get-Median $wv)) 'soma das medianas (método incorreto)'
}
Invoke-TestCase 'valores indisponíveis são excluídos, não zerados' {
  $s = Get-SeriesStats @(1, $null, 3)
  Assert-Equal 2 $s.n 'n'; Assert-Equal 2.0 $s.median 'mediana'; Assert-Equal 1.0 $s.min 'mínimo'
}
Invoke-TestCase 'dados históricos: mediana convencional de série par' {
  # Série par com centrais distintos: o método antigo (ceil) devolvia o menor.
  Assert-Equal 150.5 (Get-Median @(150, 152, 151, 149)) 'mediana'
}

Write-Host 'Classificação das amostras'
Invoke-TestCase 'amostra válida: somas, MiB e total por amostra' {
  $r = Row (Base)
  Assert-Equal 1.5 $r.cpu_app 'cpu_app'; Assert-Equal 0.78 $r.cpu_webview 'cpu_webview'
  Assert-Equal 4.0 $r.priv_app_mib 'priv_app_mib'; Assert-Equal 130.0 $r.priv_webview_mib 'priv_webview_mib'
  Assert-Equal 134.0 $r.priv_total_mib 'priv_total_mib'; Assert-Equal 3 $r.procs 'procs'; Assert-Equal 1800.0 $r.handles 'handles'
  Assert-Equal 1.52 $r.cpu_dwm 'cpu_dwm'; Assert-Equal '' $r.notes 'notas'
}
Invoke-TestCase 'zero válido continua zero (contador lido = 0; app sem motor de GPU = 0)' {
  $samples = @(Base | Where-Object { -not ($_.InstanceName -eq 'app' -and $_.Path -like "*\$($N.cpu)") }) + @(S 'app' $N.cpu 0)
  $r = Row $samples
  Assert-True ($null -ne $r.cpu_app) 'cpu_app não nulo'; Assert-Equal 0.0 $r.cpu_app 'cpu_app'
  Assert-True ($null -ne $r.gpu3d_app) 'gpu3d_app não nulo'; Assert-Equal 0.0 $r.gpu3d_app 'gpu3d_app'
}
Invoke-TestCase 'status inválido torna a métrica indisponível (não zero)' {
  $r = Row (Base @{ priv = $BAD })
  Assert-Equal $null $r.priv_webview_mib 'priv_webview_mib'; Assert-Equal $null $r.priv_total_mib 'priv_total_mib'
  Assert-Equal $null $r.priv_app_mib 'priv_app_mib (mesma soma de grupo)'
  Assert-Equal 1.5 $r.cpu_app 'cpu_app continua válida'
  Assert-True ($r.notes -like '*0xC0000BBA*') "nota com o status: $($r.notes)"
}
Invoke-TestCase 'status NEW_DATA (1) é válido' { Assert-Equal 0.78 (Row (Base @{ cpu = 1 })).cpu_webview 'cpu_webview' }
Invoke-TestCase 'ID Process inválido: PID sem instância -> métricas do app indisponíveis' {
  $r = Row (Base @{ id = $BAD })
  Assert-Equal $null $r.priv_total_mib 'priv_total_mib'; Assert-Equal $null $r.procs 'procs'; Assert-Equal $null $r.gpu3d_webview 'gpu3d_webview'
}
Invoke-TestCase 'processo no sistema ausente no PDH -> amostra do app inválida' {
  $r = Row (Base) @(100, 101, 102, 103)
  Assert-Equal $null $r.cpu_app 'cpu_app'; Assert-True ($r.notes -like '*só sistema: 103*') $r.notes
}
Invoke-TestCase 'processo no PDH ausente no sistema -> amostra do app inválida' {
  $r = Row (Base) @(100, 101)
  Assert-Equal $null $r.handles 'handles'; Assert-True ($r.notes -like '*só PDH: 102*') $r.notes
}
Invoke-TestCase 'PID com duas instâncias no PDH -> amostra do app inválida' {
  $r = Row (@(Base) + @(P 'msedgewebview2#9' 102 101 0 (1MB) 1))
  Assert-Equal $null $r.priv_total_mib 'priv_total_mib'
}
Invoke-TestCase 'horário de criação não verificado -> amostra do app inválida' {
  $r = ConvertTo-MetricRow -Samples (Base) -Names $N -AppPid 100 -Tree @(100, 101, 102) -TreeUncertain '102' -DwmPid 50
  Assert-Equal $null $r.priv_total_mib 'priv_total_mib'
}
Invoke-TestCase 'GPU: grupos, outros apps e soma do sistema' {
  $r = Row (Base)
  Assert-Equal 1.5 $r.gpu3d_webview 'gpu3d_webview'; Assert-Equal 1.5 $r.gpuany_webview 'gpuany_webview'
  Assert-Equal 0.7 $r.gpu3d_dwm 'gpu3d_dwm'; Assert-Equal 2.0 $r.gpuany_dwm 'gpuany_dwm (motor Copy)'
  Assert-Equal 5.2 $r.gpu3d_system 'gpu3d_system'
}
Invoke-TestCase 'GPU: status inválido no dwm -> gpu do dwm indisponível' {
  $r = Row (@(Base | Where-Object { $_.InstanceName -notlike 'pid_50_*engtype_3D' }) + @(G 50 '3D' 0 $BAD))
  Assert-Equal $null $r.gpu3d_dwm 'gpu3d_dwm'; Assert-Equal $null $r.gpuany_dwm 'gpuany_dwm'; Assert-Equal 1.52 $r.cpu_dwm 'cpu_dwm'
}
Invoke-TestCase 'GPU: instância encerrada de outro app não invalida o sistema; outro status invalida' {
  $ok = Row (@(Base) + @(G 300 '3D' 0 $NOINST))
  Assert-Equal 5.2 $ok.gpu3d_system 'sistema com NO_INSTANCE de terceiro'
  $bad = Row (@(Base) + @(G 300 '3D' 0 $BAD))
  Assert-Equal $null $bad.gpu3d_system 'sistema com status inválido'
}
Invoke-TestCase 'cenário sem app: métricas do app nulas, dwm válido' {
  $r = Row (Base) $null 0
  Assert-Equal $null $r.cpu_app 'cpu_app'; Assert-Equal 1.52 $r.cpu_dwm 'cpu_dwm'; Assert-Equal 0.7 $r.gpu3d_dwm 'gpu3d_dwm'
}
Invoke-TestCase 'dwm ausente -> cpu_dwm indisponível' {
  $r = Row @(Base | Where-Object { $_.InstanceName -ne 'dwm' })
  Assert-Equal $null $r.cpu_dwm 'cpu_dwm'
}

Write-Host 'Cobertura e status'
$rowsOk = @(1..5 | ForEach-Object { Row (Base) })
Invoke-TestCase 'todas as amostras válidas -> Sucesso' {
  $s = @(Get-MetricSummary -Rows $rowsOk -Expected 5 -AppPid 100)
  $tot = $s | Where-Object metric -eq 'priv_total_mib'
  Assert-Equal 5 $tot.valid 'válidas'; Assert-Equal 1.0 $tot.coverage 'cobertura'; Assert-Equal 134.0 $tot.median 'mediana'
  Assert-Equal 'Sucesso' (Get-CollectionStatus -Summary $s).status 'status'
}
Invoke-TestCase 'uma amostra inválida -> Incompleto, 80% de cobertura' {
  $rows = @($rowsOk[0..3]) + @(Row (Base @{ priv = $BAD }))
  $s = @(Get-MetricSummary -Rows $rows -Expected 5 -AppPid 100)
  $tot = $s | Where-Object metric -eq 'priv_total_mib'
  Assert-Equal 4 $tot.valid 'válidas'; Assert-Equal 1 $tot.invalid 'inválidas'; Assert-Equal 0.8 $tot.coverage 'cobertura'
  $st = Get-CollectionStatus -Summary $s
  Assert-Equal 'Incompleto' $st.status 'status'; Assert-True ($st.reasons -join ' ' -like '*priv_total_mib*') 'motivo'
}
Invoke-TestCase 'amostra prevista não coletada -> Incompleto' {
  $s = @(Get-MetricSummary -Rows $rowsOk[0..3] -Expected 5 -AppPid 100)
  Assert-Equal 1 ($s | Where-Object metric -eq 'cpu_dwm').missing 'ausentes'
  Assert-Equal 'Incompleto' (Get-CollectionStatus -Summary $s).status 'status'
}
Invoke-TestCase 'condição fatal -> Falha (dados parciais preservados no resumo)' {
  $s = @(Get-MetricSummary -Rows $rowsOk[0..1] -Expected 5 -AppPid 100)
  $st = Get-CollectionStatus -Summary $s -Fatal @('processo encerrou')
  Assert-Equal 'Falha' $st.status 'status'; Assert-Equal 2 ($s | Where-Object metric -eq 'cpu_app').valid 'parciais'
}
Invoke-TestCase 'métrica invalidada após a coleta -> Incompleto' {
  $s = @(Get-MetricSummary -Rows $rowsOk -Expected 5 -AppPid 100 -Invalidated @{ gpu3d_dwm = 'motores novos' })
  Assert-Equal 0 ($s | Where-Object metric -eq 'gpu3d_dwm').valid 'válidas'
  Assert-Equal 'Incompleto' (Get-CollectionStatus -Summary $s).status 'status'
}
Invoke-TestCase 'cenário A: métricas do app não aplicáveis; gpu3d_system informativa' {
  $rows = @(1..3 | ForEach-Object { $r = Row (Base) $null 0; $r.gpu3d_system = $null; $r })
  $s = @(Get-MetricSummary -Rows $rows -Expected 3 -AppPid 0)
  Assert-True (-not ($s | Where-Object metric -eq 'cpu_app').required) 'cpu_app não obrigatória'
  Assert-Equal 'Sucesso' (Get-CollectionStatus -Summary $s).status 'status'
}
Invoke-TestCase 'CSV em cultura invariante (pt-BR não altera o separador decimal)' {
  $old = [Threading.Thread]::CurrentThread.CurrentCulture
  try {
    [Threading.Thread]::CurrentThread.CurrentCulture = 'pt-BR'
    Assert-Equal '"1.5","","x"' (ConvertTo-CsvLine @(1.5, $null, 'x')) 'linha'
  } finally { [Threading.Thread]::CurrentThread.CurrentCulture = $old }
}

Complete-Tests 'test-metrics'
