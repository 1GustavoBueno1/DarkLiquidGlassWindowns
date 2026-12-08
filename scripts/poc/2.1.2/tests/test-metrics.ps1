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
# Lista atual de motores coerente com a consulta (todas as instâncias de GPU das amostras).
function GpuNames($samples) { [string[]]@($samples | Where-Object { $_.Path -like "*\$($N.gpu)" } | ForEach-Object { $_.InstanceName }) }
function Row($samples, [int[]]$tree = @(100, 101, 102), [int]$app = 100, [string[]]$extraGpu = @(), [int[]]$prevTree = $null) {
  ConvertTo-MetricRow -Samples $samples -Names $N -AppPid $app -Tree $tree -DwmPid 50 -GpuInstances (@(GpuNames $samples) + $extraGpu) -PreviousTree $prevTree
}
function GName([int]$procId, [string]$type, [int]$eng = 0) { "pid_${procId}_luid_0x0_0x1_phys_0_eng_${eng}_engtype_$type" }
$GPU_METRICS = 'gpu3d_app', 'gpu3d_webview', 'gpuany_webview', 'gpu3d_dwm', 'gpuany_dwm'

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
  $r = ConvertTo-MetricRow -Samples (Base) -Names $N -AppPid 100 -Tree @(100, 101, 102) -TreeUncertain '102' -DwmPid 50 -GpuInstances (GpuNames (Base))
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

Write-Host 'GPU: cobertura dos motores a cada amostra (Correção 03)'
Invoke-TestCase 'GPU: leituras integralmente presentes (lista atual = consulta) -> válidas' {
  $r = Row (Base)
  foreach ($m in $GPU_METRICS) { Assert-True ($null -ne $r.$m) "$m disponível" }
  Assert-True ($r.notes -notlike '*GPU*') "sem notas de GPU: $($r.notes)"
}
Invoke-TestCase 'GPU: zero válido (contador lido = 0; grupo sem motor com lista verificada)' {
  $s = @(Base | Where-Object { $_.InstanceName -notlike 'pid_101_*' }) + @(G 101 '3D' 0)
  $r = Row $s
  Assert-True ($null -ne $r.gpu3d_webview) 'gpu3d_webview não nulo'; Assert-Equal 0.0 $r.gpu3d_webview 'gpu3d_webview = 0 lido'
  Assert-True ($null -ne $r.gpu3d_app) 'gpu3d_app não nulo'; Assert-Equal 0.0 $r.gpu3d_app 'app sem motor (lista confirma) = 0'
}
Invoke-TestCase 'GPU: leitura ausente entre duas leituras válidas -> indisponível só nessa amostra' {
  $full = Base
  # O motor do WebView2 existe (lista atual), mas a leitura não veio na amostra.
  $gap = @($full | Where-Object { $_.InstanceName -notlike 'pid_101_*' })
  $rows = @((Row $full), (Row $gap @(100, 101, 102) 100 @(GName 101 '3D')), (Row $full))
  Assert-Equal 1.5 $rows[0].gpu3d_webview 'antes'; Assert-Equal $null $rows[1].gpu3d_webview 'ausente (não zero)'
  Assert-Equal $null $rows[1].gpuany_webview 'gpuany ausente'; Assert-Equal 1.5 $rows[2].gpu3d_webview 'depois'
  Assert-Equal 0.7 $rows[1].gpu3d_dwm 'dwm continua válido'
  Assert-True ($rows[1].notes -like '*fora da consulta*') "nota: $($rows[1].notes)"
}
Invoke-TestCase 'GPU: motor criado durante a coleta (fora da consulta) -> indisponível' {
  $r = Row (Base) @(100, 101, 102) 100 @((GName 102 '3D'), (GName 100 'Copy' 3))
  Assert-Equal $null $r.gpu3d_webview 'gpu3d_webview'; Assert-Equal $null $r.gpuany_webview 'gpuany_webview'
  Assert-Equal $null $r.gpu3d_app 'gpu3d_app (motor novo do app)'
  Assert-Equal 0.7 $r.gpu3d_dwm 'dwm sem motor novo continua válido'
  # dwm reiniciado/novo motor do dwm fora da consulta também invalida o grupo dwm.
  Assert-Equal $null (Row (Base) @(100, 101, 102) 100 @(GName 50 'VideoDecode' 7)).gpu3d_dwm 'gpu3d_dwm com motor novo'
}
Invoke-TestCase 'GPU: motor removido durante a coleta -> indisponível; depois, zero comprovado' {
  # Motor da consulta removido (status NO_INSTANCE) de um processo que continua no grupo.
  $s = @(Base | Where-Object { $_.InstanceName -notlike 'pid_101_*' }) + @(G 101 '3D' 0 $NOINST)
  Assert-Equal $null (Row $s @(100, 101, 102) 100 @() @(100, 101, 102)).gpu3d_webview 'motor removido do processo 101'
  # Processo 102 saiu da árvore no intervalo: o motor dele (na consulta) deixou de ser lido.
  $gone = @(Base | Where-Object { $_.InstanceName -ne 'msedgewebview2#1' }) + @(G 102 '3D' 0 $NOINST)
  $t1 = ConvertTo-MetricRow -Samples $gone -Names $N -AppPid 100 -Tree @(100, 101) -DwmPid 50 -GpuInstances (@(GpuNames $gone) | Where-Object { $_ -notlike 'pid_102_*' }) -PreviousTree @(100, 101, 102)
  Assert-Equal $null $t1.gpu3d_webview 'amostra em que o processo saiu da árvore'
  Assert-Equal 104.0 $t1.priv_total_mib 'memória continua válida (árvore coerente: app 4 + WebView2 100)'
  $t2 = ConvertTo-MetricRow -Samples $gone -Names $N -AppPid 100 -Tree @(100, 101) -DwmPid 50 -GpuInstances (@(GpuNames $gone) | Where-Object { $_ -notlike 'pid_102_*' }) -PreviousTree @(100, 101)
  Assert-Equal 1.5 $t2.gpu3d_webview 'amostra seguinte: motor removido antes do intervalo'
}
# Sequência como no coletor: cada amostra recebe a lista da anterior (exceto a primeira).
function RowSeq([object[]]$Extras) {
  $prev = $null; $i = 0
  foreach ($e in $Extras) {
    $now = [string[]](@(GpuNames (Base)) + @($e))
    $p = @{}; if ($i -gt 0) { $p.PreviousGpuInstances = $prev }
    ConvertTo-MetricRow -Samples (Base) -Names $N -AppPid 100 -Tree @(100, 101, 102) -DwmPid 50 -GpuInstances $now @p
    $prev = $now; $i++
  }
}
Invoke-TestCase 'GPU: motor presente apenas durante parte da coleta -> amostras afetadas (e a seguinte) indisponíveis, Incompleto' {
  $extra = @(GName 101 'VideoEncode' 9)
  $rows = @(RowSeq @(@(), $extra, $extra, @(), @()))
  # 4ª amostra: o motor já não existe, mas existiu durante parte do intervalo.
  Assert-Equal 'valid,null,null,null,valid' (($rows | ForEach-Object { if ($null -eq $_.gpuany_webview) { 'null' } else { 'valid' } }) -join ',') 'sequência'
  Assert-True ($rows[3].notes -like '*na amostra anterior*') "nota da 4ª amostra: $($rows[3].notes)"
  $s = @(Get-MetricSummary -Rows $rows -Expected 5 -AppPid 100)
  Assert-Equal 2 ($s | Where-Object metric -eq 'gpuany_webview').valid 'válidas'
  Assert-Equal 0.4 ($s | Where-Object metric -eq 'gpuany_webview').coverage 'cobertura'
  Assert-Equal 'Incompleto' (Get-CollectionStatus -Summary $s).status 'status'
}
Invoke-TestCase 'GPU: cobertura impossível de comprovar (lista atual indisponível ou vazia) -> indisponível' {
  foreach ($case in @(@{ name = 'nula'; list = $null }, @{ name = 'vazia'; list = [string[]]@() })) {
    $r = ConvertTo-MetricRow -Samples (Base) -Names $N -AppPid 100 -Tree @(100, 101, 102) -DwmPid 50 -GpuInstances $case.list
    foreach ($m in $GPU_METRICS) { Assert-Equal $null $r.$m "$m com lista $($case.name)" }
    Assert-Equal 134.0 $r.priv_total_mib "memória não afetada (lista $($case.name))"
    Assert-True ($r.notes -like '*cobertura não comprovada*') "nota: $($r.notes)"
  }
  # Sem o parâmetro (chamador antigo): também indisponível, nunca zero.
  Assert-Equal $null (ConvertTo-MetricRow -Samples (Base) -Names $N -AppPid 100 -Tree @(100, 101, 102) -DwmPid 50).gpu3d_app 'sem lista'
  # Leitura da amostra anterior falhou: a cobertura do intervalo não é comprovada.
  $r = ConvertTo-MetricRow -Samples (Base) -Names $N -AppPid 100 -Tree @(100, 101, 102) -DwmPid 50 -GpuInstances (GpuNames (Base)) -PreviousGpuInstances $null
  foreach ($m in $GPU_METRICS) { Assert-Equal $null $r.$m "$m com a lista anterior indisponível" }
}
Invoke-TestCase 'GPU: status Incompleto propagado ao resumo e ao status da coleta' {
  $rows = @(1..4 | ForEach-Object { Row (Base) }) + @(Row (Base) -extraGpu @(GName 50 '3D' 4))
  $s = @(Get-MetricSummary -Rows $rows -Expected 5 -AppPid 100)
  $st = Get-CollectionStatus -Summary $s
  Assert-Equal 'Incompleto' $st.status 'status'
  Assert-True (($st.reasons -join ' ') -like '*gpu3d_dwm: 4 de 5*') "motivo: $($st.reasons -join ' | ')"
  Assert-Equal 5 ($s | Where-Object metric -eq 'cpu_dwm').valid 'demais métricas preservadas'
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

Write-Host 'Relatório do coletor (Correção 02)'
$rdir = Join-Path ([IO.Path]::GetTempPath()) ('poc212-report-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
New-Item -ItemType Directory $rdir | Out-Null
$tok = 'a' * 32
function Report([hashtable]$Fields, [string]$Name = 'B') {
  $base = [ordered]@{ scenario = 'B'; runToken = $tok; status = 'Sucesso'; exitCode = 0; identityFailure = $false; reasons = @(); expectedSamples = 5; collectedSamples = 5 }
  foreach ($k in $Fields.Keys) { $base[$k] = $Fields[$k] }
  $p = Join-Path $rdir "$Name.status.json"; $base | ConvertTo-Json | Set-Content -LiteralPath $p -Encoding UTF8; $p
}
$dataFiles = @('B.csv', 'B.summary.csv' | ForEach-Object { $f = Join-Path $rdir $_; Set-Content -LiteralPath $f -Value 'x'; $f })
function Resolve([string]$Path, [int]$Code, [string[]]$Data = $dataFiles) {
  Resolve-MeasurementReport -StatusPath $Path -Scenario 'B' -RunToken $tok -ExitCode $Code -ExpectedSamples 5 -DataPaths $Data
}
Invoke-TestCase 'relatório válido da coleta atual -> status do relatório' {
  Assert-Equal 'Sucesso' (Resolve (Report @{}) 0).status 'Sucesso/0'
  $inc = Resolve (Report @{ status = 'Incompleto'; exitCode = 2; reasons = @('x') }) 2
  Assert-Equal 'Incompleto' $inc.status 'Incompleto/2'; Assert-Equal 'x' (@($inc.reasons) -join '') 'motivos preservados'
}
Invoke-TestCase 'falha do coletor com relatório antigo indicando Sucesso -> Falha' {
  $r = Resolve (Report @{ runToken = '' }) 1
  Assert-Equal 'Falha' $r.status 'status'; Assert-True ((@($r.reasons) -join ' ') -like '*não pertence a esta coleta*') "motivo: $($r.reasons)"
  Assert-Equal 'Falha' (Resolve (Report @{ runToken = 'b' * 32 }) 0).status 'token de outra coleta, mesmo com código 0'
}
Invoke-TestCase 'relatório ausente ou JSON inválido -> Falha' {
  Assert-Equal 'Falha' (Resolve (Join-Path $rdir 'inexistente.json') 0).status 'ausente com código 0'
  $bad = Join-Path $rdir 'corrompido.json'; Set-Content -LiteralPath $bad -Value '{ "status": "Sucesso", ' -Encoding UTF8
  Assert-Equal 'Falha' (Resolve $bad 0).status 'JSON inválido'
  $arr = Join-Path $rdir 'lista.json'; Set-Content -LiteralPath $arr -Value '["Sucesso"]' -Encoding UTF8
  Assert-Equal 'Falha' (Resolve $arr 0).status 'JSON de outro formato'
}
Invoke-TestCase 'relatório incompatível com o código de saída ou com a coleta -> Falha' {
  Assert-Equal 'Falha' (Resolve (Report @{}) 2).status 'Sucesso no JSON, código 2'
  Assert-Equal 'Falha' (Resolve (Report @{ status = 'Incompleto'; exitCode = 2 }) 0).status 'Incompleto no JSON, código 0'
  Assert-Equal 'Falha' (Resolve (Report @{ scenario = 'C' }) 0).status 'outro cenário'
  Assert-Equal 'Falha' (Resolve (Report @{ expectedSamples = 4 }) 0).status 'amostras previstas diferentes'
  Assert-Equal 'Falha' (Resolve (Report @{ collectedSamples = 4 }) 0).status 'Sucesso com amostras faltando'
  Assert-Equal 'Falha' (Resolve (Report @{ status = 'Aprovado' }) 0).status 'status desconhecido'
  Assert-Equal 'Falha' (Resolve (Report @{}) 0 @($dataFiles[0], (Join-Path $rdir 'sem-resumo.csv'))).status 'Sucesso sem arquivo de dados'
  Assert-Equal 'Falha' (Resolve (Report @{}) 7).status 'código fora de 0..3'
}
Invoke-TestCase 'código 3 -> falha de identidade, com ou sem relatório coerente' {
  $ok = Resolve (Report @{ status = 'Falha'; exitCode = 3; identityFailure = $true }) 3
  Assert-Equal 'Falha' $ok.status 'status'; Assert-True $ok.identityFailure 'identidade (coerente)'
  Assert-True (Resolve (Join-Path $rdir 'inexistente.json') 3).identityFailure 'identidade (sem relatório)'
  Assert-True (Resolve (Report @{}) 3).identityFailure 'identidade (relatório incoerente)'
  Assert-True (-not (Resolve (Report @{ status = 'Falha'; exitCode = 1; identityFailure = $true }) 1).identityFailure) 'código 1 nunca vira identidade'
}

Invoke-TestCase 'CSV em cultura invariante (pt-BR não altera o separador decimal)' {
  $old = [Threading.Thread]::CurrentThread.CurrentCulture
  try {
    [Threading.Thread]::CurrentThread.CurrentCulture = 'pt-BR'
    Assert-Equal '"1.5","","x"' (ConvertTo-CsvLine @(1.5, $null, 'x')) 'linha'
  } finally { [Threading.Thread]::CurrentThread.CurrentCulture = $old }
}

Complete-Tests 'test-metrics'
