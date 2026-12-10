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

Write-Host 'GPU: descendente que saiu da árvore no intervalo (2.1.2 final, Correção 02)'
# Amostra em que o processo 102 já não está na árvore (nem no PDH), mas o motor
# dele, presente na consulta desde o início, ainda tem leitura do intervalo.
function Departed([double]$value, [hashtable]$identity, [uint32]$status = 0, [switch]$No101Engine, [string[]]$extraGpu = @(), [string[]]$prevGpu) {
  $s = @(Base | Where-Object { $_.InstanceName -ne 'msedgewebview2#1' -and -not ($No101Engine -and $_.InstanceName -like 'pid_101_*') }) + @(G 102 '3D' $value $status)
  $p = @{}; if ($PSBoundParameters.ContainsKey('prevGpu')) { $p.PreviousGpuInstances = $prevGpu }
  ConvertTo-MetricRow -Samples $s -Names $N -AppPid 100 -Tree @(100, 101) -DwmPid 50 -GpuInstances (@(GpuNames $s) + $extraGpu) `
    -PreviousTree @(100, 101, 102) -DepartedIdentity $identity @p
}
Invoke-TestCase 'descendente ativo com leitura válida -> somada ao grupo' {
  $r = Row (@(Base) + @(G 102 '3D' 0.5))
  Assert-Equal 2.0 $r.gpu3d_webview 'gpu3d_webview (101: 1,5 + 102: 0,5)'
}
Invoke-TestCase 'reprodução: leitura de 1,5% de descendente encerrado não vira 0% com cobertura integral' {
  # Antes da correção: gpu3d_webview = 0, sem nota, cobertura 100%, Sucesso.
  $unproven = Departed 1.5 @{} -No101Engine
  Assert-Equal $null $unproven.gpu3d_webview 'sem comprovação: indisponível (não zero)'
  Assert-True ($unproven.notes -like '*saiu da árvore*associação não comprovada*') "nota: $($unproven.notes)"
  $proven = Departed 1.5 @{ 102 = $true } -No101Engine
  Assert-Equal 1.5 $proven.gpu3d_webview 'com comprovação: leitura contabilizada'
  Assert-Equal 1.5 $proven.gpuany_webview 'gpuany_webview'
}
Invoke-TestCase 'descendente encerrado com leitura válida e associação confirmada -> contabilizada, nota registrada' {
  $r = Departed 1.5 @{ 102 = $true }
  Assert-Equal 3.0 $r.gpu3d_webview 'gpu3d_webview (101: 1,5 + 102: 1,5)'
  Assert-True ($r.notes -like '*pid_102_*identidade confirmada*contabilizada*') "nota: $($r.notes)"
  Assert-Equal 104.0 $r.priv_total_mib 'demais métricas do app válidas'
  Assert-Equal 0.7 $r.gpu3d_dwm 'dwm não afetado'
}
Invoke-TestCase 'descendente encerrado sem associação comprovada -> indisponível, motivo registrado' {
  foreach ($case in @(@{ id = @{}; why = '*evidência de identidade indisponível*' },
                      @{ id = @{ 102 = 'handle do PID 102 indisponível: acesso negado' }; why = '*acesso negado*' },
                      @{ id = @{ 102 = 'True' }; why = '*True*' })) {   # texto não é comprovação
    $r = Departed 1.5 $case.id
    Assert-Equal $null $r.gpu3d_webview "gpu3d_webview ($($case.why))"; Assert-Equal $null $r.gpuany_webview 'gpuany_webview'
    Assert-True ($r.notes -like "*associação não comprovada$($case.why)") "nota: $($r.notes)"
  }
}
Invoke-TestCase 'PID reutilizado (evidência do handle) -> indisponível' {
  $r = Departed 1.5 @{ 102 = 'horário de criação do PID 102 diferente do registrado ao entrar na árvore' }
  Assert-Equal $null $r.gpu3d_webview 'gpu3d_webview'
  Assert-True ($r.notes -like '*horário de criação do PID 102*') "nota: $($r.notes)"
}
Invoke-TestCase 'leitura efetivamente igual a zero de descendente encerrado (comprovado) -> zero válido' {
  $r = Departed 0 @{ 102 = $true } -No101Engine
  Assert-True ($null -ne $r.gpu3d_webview) 'não nulo'; Assert-Equal 0.0 $r.gpu3d_webview 'zero lido'
}
Invoke-TestCase 'leitura ausente do descendente encerrado (motor fora da consulta, na lista anterior ou atual) -> indisponível' {
  $engine = GName 102 'VideoDecode' 5
  $prev = [string[]](@(GpuNames (Base)) + @($engine))
  Assert-Equal $null (Departed 1.5 @{ 102 = $true } -prevGpu $prev).gpu3d_webview 'motor na lista anterior, sem leitura'
  # Antes da correção, um motor do processo que saiu, presente na lista ATUAL e fora da consulta, era ignorado.
  $r = Departed 1.5 @{ 102 = $true } -extraGpu @($engine)
  Assert-Equal $null $r.gpu3d_webview 'motor na lista atual, sem leitura'
  Assert-True ($r.notes -like '*GPU webview*fora da consulta*') "nota: $($r.notes)"
}
Invoke-TestCase 'motor do descendente removido durante a coleta (status NO_INSTANCE) -> indisponível mesmo com identidade comprovada' {
  $r = Departed 0 @{ 102 = $true } $NOINST
  Assert-Equal $null $r.gpu3d_webview 'gpu3d_webview'
  Assert-True ($r.notes -like '*0x800007D1*') "nota: $($r.notes)"
}
Invoke-TestCase 'cobertura resultante: saída comprovada mantém 100% e o valor entra nas estatísticas' {
  # Depois da saída: árvore e PDH sem o processo 102.
  $after = @(Base | Where-Object { $_.InstanceName -ne 'msedgewebview2#1' })
  $later = ConvertTo-MetricRow -Samples $after -Names $N -AppPid 100 -Tree @(100, 101) -DwmPid 50 -GpuInstances (GpuNames $after) -PreviousTree @(100, 101)
  $rows = @((Row (Base)), (Row (Base)), (Departed 1.5 @{ 102 = $true }), $later, $later)
  $s =@(Get-MetricSummary -Rows $rows -Expected 5 -AppPid 100) | Where-Object metric -eq 'gpu3d_webview'
  Assert-Equal 5 $s.valid 'válidas'; Assert-Equal 1.0 $s.coverage 'cobertura'; Assert-Equal 3.0 $s.max 'máximo inclui a leitura do descendente'
  Assert-Equal 'Sucesso' (Get-CollectionStatus -Summary @(Get-MetricSummary -Rows $rows -Expected 5 -AppPid 100)).status 'status'
}
Invoke-TestCase 'associação não comprovada em métrica obrigatória -> Incompleto propagado' {
  $rows = @((Row (Base)), (Row (Base)), (Departed 1.5 @{}), (Row (Base)), (Row (Base)))
  $s = @(Get-MetricSummary -Rows $rows -Expected 5 -AppPid 100)
  Assert-Equal 0.8 ($s | Where-Object metric -eq 'gpu3d_webview').coverage 'cobertura'
  $st = Get-CollectionStatus -Summary $s
  Assert-Equal 'Incompleto' $st.status 'status'; Assert-True (($st.reasons -join ' ') -like '*gpu3d_webview: 4 de 5*') "motivo: $($st.reasons -join ' | ')"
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

Write-Host 'Relatório do coletor (Correção 02 da v3; dados brutos: 2.1.2 final, Correção 01)'
$rdir = Join-Path ([IO.Path]::GetTempPath()) ('poc212-report-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
New-Item -ItemType Directory $rdir | Out-Null
$tok = 'a' * 32
$utf8 = [Text.UTF8Encoding]::new($false)
$CSV_HEADER = @('t', 'scenario') + @((Get-MetricDefinitions).name) + @('tree_pids', 'notes')
$SUM_HEADER = 'scenario', 'metric', 'unit', 'applicable', 'required', 'expected', 'collected', 'valid', 'invalid', 'missing', 'coverage', 'median', 'p95', 'min', 'max', 'note'
# Registros de referência: 5 amostras do app 100, com cpu_dwm e handles variando entre amostras.
function New-Rows([int]$Count = 5) {
  @(0..($Count - 1) | ForEach-Object {
    $r = Row (Base)
    $r.t = [DateTime]::new(2026, 12, 8, 12, 0, 2 * $_, [DateTimeKind]::Utc).ToString('o'); $r.scenario = 'B'
    $r.cpu_dwm = 1.0 + $_; $r.handles = 1800.0 + 10 * $_
    $r
  })
}
$quote = { param([string[]]$f) ($f | ForEach-Object { '"' + ($_ -replace '"', '""') + '"' }) -join ',' }
<#
  Grava uma coleta no formato do coletor (B.csv, B.summary.csv, B.status.json)
  em um diretório novo. Ganchos para adulteração:
    -RowEdit     recebe a lista de registros (string[] por campo) do CSV;
    -HeaderEdit  recebe o cabeçalho do CSV (string[]) e devolve o novo;
    -SummaryEdit recebe os objetos do resumo (Get-MetricSummary) antes da gravação;
    -SumText     recebe as linhas de campos do resumo (string[]) antes da gravação.
#>
function New-Run {
  param([object[]]$Rows = (New-Rows), [int]$Expected = 5, [int]$AppPid = 100, [hashtable]$Json = @{},
    [scriptblock]$RowEdit, [scriptblock]$HeaderEdit, [scriptblock]$SummaryEdit, [scriptblock]$SumText)
  $d = Join-Path $rdir ([guid]::NewGuid().ToString('N').Substring(0, 8)); New-Item -ItemType Directory $d | Out-Null
  $fields = New-Object System.Collections.Generic.List[object]
  foreach ($row in $Rows) { $fields.Add([string[]]@($CSV_HEADER | ForEach-Object { Format-Invariant $row.$_ })) }
  if ($RowEdit) { & $RowEdit $fields }
  $h = $CSV_HEADER; if ($HeaderEdit) { $h = & $HeaderEdit $CSV_HEADER }
  [IO.File]::WriteAllLines((Join-Path $d 'B.csv'), [string[]](@(& $quote $h) + @($fields | ForEach-Object { & $quote $_ })), $utf8)
  $sum = @(Get-MetricSummary -Rows $Rows -Expected $Expected -AppPid $AppPid)
  if ($SummaryEdit) { & $SummaryEdit $sum }
  $sl = New-Object System.Collections.Generic.List[object]
  foreach ($s in $sum) { $sl.Add([string[]](@('B') + @($SUM_HEADER[1..15] | ForEach-Object { Format-Invariant $s.$_ }))) }
  if ($SumText) { & $SumText $sl }
  [IO.File]::WriteAllLines((Join-Path $d 'B.summary.csv'), [string[]](@(& $quote $SUM_HEADER) + @($sl | ForEach-Object { & $quote $_ })), $utf8)
  $base = [ordered]@{ scenario = 'B'; runToken = $tok; status = 'Sucesso'; exitCode = 0; identityFailure = $false; reasons = @()
    expectedSamples = $Expected; collectedSamples = @($Rows).Count
    app = $(if ($AppPid -gt 0) { [ordered]@{ pid = $AppPid; creationTime = 1 } } else { $null }); invalidatedAfterCollection = @{} }
  foreach ($k in $Json.Keys) { $base[$k] = $Json[$k] }
  $base | ConvertTo-Json -Depth 4 | Set-Content -LiteralPath (Join-Path $d 'B.status.json') -Encoding UTF8
  [pscustomobject]@{ dir = $d; csv = (Join-Path $d 'B.csv'); summary = (Join-Path $d 'B.summary.csv'); status = (Join-Path $d 'B.status.json') }
}
function Resolve($Run, [int]$Code, [int]$Expected = 5, [int]$AppPid = 100) {
  Resolve-MeasurementReport -StatusPath $Run.status -Scenario 'B' -RunToken $tok -ExitCode $Code -ExpectedSamples $Expected -AppPid $AppPid -CsvPath $Run.csv -SummaryPath $Run.summary
}
# Falha com o motivo esperado (evita aprovação pelo motivo errado).
function Assert-Rejected($Result, [string]$Like, [string]$Message) {
  Assert-Equal 'Falha' $Result.status "$Message (status)"
  Assert-True ((@($Result.reasons) -join ' ') -like "*$Like*") "${Message}: motivo esperado '*$Like*', obtido: $(@($Result.reasons) -join ' | ')"
}
$col = @{}; for ($i = 0; $i -lt $CSV_HEADER.Count; $i++) { $col[$CSV_HEADER[$i]] = $i }
$sumRow = @{}; $i = 0; foreach ($m in (Get-MetricDefinitions).name) { $sumRow[$m] = $i++ }
$sumCol = @{}; for ($i = 0; $i -lt $SUM_HEADER.Count; $i++) { $sumCol[$SUM_HEADER[$i]] = $i }

Invoke-TestCase 'relatório válido da coleta atual -> status do relatório' {
  Assert-Equal 'Sucesso' (Resolve (New-Run) 0).status 'Sucesso/0'
  $inc = Resolve (New-Run -Json @{ status = 'Incompleto'; exitCode = 2; reasons = @('x') }) 2
  Assert-Equal 'Incompleto' $inc.status 'Incompleto/2'; Assert-Equal 'x' (@($inc.reasons) -join '') 'motivos preservados'
  Assert-Equal 'Sucesso' (Resolve (New-Run -AppPid 0 -Rows @(New-Rows | ForEach-Object { $r = $_; foreach ($m in Get-MetricDefinitions | Where-Object group -eq 'app') { $r.($m.name) = $null }; $r.tree_pids = ''; $r })) 0 -AppPid 0).status 'Sucesso sem app (cenário A)'
}
Invoke-TestCase 'falha do coletor com relatório antigo indicando Sucesso -> Falha' {
  Assert-Rejected (Resolve (New-Run -Json @{ runToken = '' }) 1) 'não pertence a esta coleta' 'token ausente'
  Assert-Rejected (Resolve (New-Run -Json @{ runToken = 'b' * 32 }) 0) 'não pertence a esta coleta' 'token de outra coleta, mesmo com código 0'
}
Invoke-TestCase 'relatório ausente ou JSON inválido -> Falha' {
  $run = New-Run
  Remove-Item -LiteralPath $run.status
  Assert-Rejected (Resolve $run 0) 'relatório da coleta ausente' 'ausente com código 0'
  Set-Content -LiteralPath $run.status -Value '{ "status": "Sucesso", ' -Encoding UTF8
  Assert-Rejected (Resolve $run 0) 'relatório da coleta inválido' 'JSON inválido'
  Set-Content -LiteralPath $run.status -Value '["Sucesso"]' -Encoding UTF8
  Assert-Rejected (Resolve $run 0) 'relatório da coleta inválido' 'JSON de outro formato'
}
Invoke-TestCase 'relatório incompatível com o código de saída ou com a coleta -> Falha' {
  Assert-Rejected (Resolve (New-Run) 2) "status 'Sucesso' incompatível" 'Sucesso no JSON, código 2'
  Assert-Rejected (Resolve (New-Run -Json @{ status = 'Incompleto'; exitCode = 2 }) 0) 'incompatível com o código de saída 0' 'Incompleto no JSON, código 0'
  Assert-Rejected (Resolve (New-Run -Json @{ scenario = 'C' }) 0) "cenário 'C'" 'outro cenário'
  Assert-Rejected (Resolve (New-Run -Json @{ expectedSamples = 4 }) 0) 'amostras previstas 4' 'amostras previstas diferentes'
  Assert-Rejected (Resolve (New-Run -Json @{ collectedSamples = 4 }) 0) 'Sucesso com 4 de 5' 'Sucesso com amostras faltando'
  Assert-Rejected (Resolve (New-Run -Json @{ status = 'Aprovado' }) 0) 'status desconhecido' 'status desconhecido'
  $run = New-Run; Remove-Item -LiteralPath $run.summary
  Assert-Rejected (Resolve $run 0) 'arquivo de dados ausente: B.summary.csv' 'Sucesso sem arquivo de dados'
  Assert-Rejected (Resolve (New-Run) 7) 'código de saída inesperado' 'código fora de 0..3'
  Assert-Rejected (Resolve (New-Run -Json @{ app = @{ pid = 999 } }) 0) 'app do relatório' 'app de outro processo'
}
Invoke-TestCase 'código 3 -> falha de identidade, com ou sem relatório coerente' {
  $ok = Resolve (New-Run -Json @{ status = 'Falha'; exitCode = 3; identityFailure = $true }) 3
  Assert-Equal 'Falha' $ok.status 'status'; Assert-True $ok.identityFailure 'identidade (coerente)'
  $gone = New-Run; Remove-Item -LiteralPath $gone.status
  Assert-True (Resolve $gone 3).identityFailure 'identidade (sem relatório)'
  Assert-True (Resolve (New-Run) 3).identityFailure 'identidade (relatório incoerente)'
  Assert-True (-not (Resolve (New-Run -Json @{ status = 'Falha'; exitCode = 1; identityFailure = $true }) 1).identityFailure) 'código 1 nunca vira identidade'
}

Write-Host 'Integridade dos dados brutos (2.1.2 final, Correção 01)'
Invoke-TestCase 'reprodução 1: relatório declara 2 amostras, CSV com 1 registro -> Falha (antes: Sucesso)' {
  $run = New-Run -Rows @(New-Rows 2) -Expected 2 -RowEdit { param($f) $f.RemoveAt(1) }
  Assert-Rejected (Resolve $run 0 -Expected 2) 'CSV com 1 registro(s), relatório declara 2' 'CSV com menos registros'
  Assert-True (Test-Path -LiteralPath $run.csv) 'dados parciais preservados'
}
Invoke-TestCase 'reprodução 2: CSV contendo apenas o cabeçalho -> Falha (antes: Sucesso)' {
  $run = New-Run -Rows @(New-Rows 2) -Expected 2 -RowEdit { param($f) $f.Clear() }
  Assert-Rejected (Resolve $run 0 -Expected 2) 'CSV com 0 registro(s)' 'só cabeçalho'
  $empty = New-Run; [IO.File]::WriteAllText($empty.csv, '', $utf8)
  Assert-Rejected (Resolve $empty 0) 'arquivo vazio' 'CSV vazio (sem cabeçalho)'
}
Invoke-TestCase 'CSV com menos registros que o declarado (5 previstos, 4 no CSV) -> Falha' {
  Assert-Rejected (Resolve (New-Run -RowEdit { param($f) $f.RemoveAt(4) }) 0) 'CSV com 4 registro(s), relatório declara 5' 'menos registros'
}
Invoke-TestCase 'CSV com registros adicionais -> Falha' {
  Assert-Rejected (Resolve (New-Run -RowEdit { param($f) $x = [string[]]$f[4].Clone(); $x[0] = '2026-12-08T12:00:10.0000000Z'; $f.Add($x) }) 0) 'CSV com 6 registro(s), relatório declara 5' 'registro adicional'
}
Invoke-TestCase 'CSV com cabeçalho inválido (coluna renomeada, ausente, fora de ordem, extra) -> Falha' {
  Assert-Rejected (Resolve (New-Run -HeaderEdit { param($h) $x = [string[]]$h.Clone(); $x[2] = 'cpu_App'; $x }) 0) 'cabeçalho inesperado' 'renomeada'
  Assert-Rejected (Resolve (New-Run -HeaderEdit { param($h) [string[]]@($h | Where-Object { $_ -ne 'handles' }) } -RowEdit { param($f) for ($i = 0; $i -lt $f.Count; $i++) { $f[$i] = [string[]]@($f[$i] | Select-Object -Index (@(0..($f[$i].Count - 1)) | Where-Object { $_ -ne $col.handles })) } }) 0) 'cabeçalho inesperado' 'métrica obrigatória ausente do CSV'
  Assert-Rejected (Resolve (New-Run -HeaderEdit { param($h) $x = [string[]]$h.Clone(); $x[2], $x[3] = $x[3], $x[2]; $x }) 0) 'cabeçalho inesperado' 'fora de ordem'
  Assert-Rejected (Resolve (New-Run -HeaderEdit { param($h) [string[]]($h + 'extra') }) 0) 'cabeçalho inesperado' 'coluna extra'
  Assert-Rejected (Resolve (New-Run -RowEdit { param($f) $f[2] = [string[]]$f[2][0..($f[2].Count - 2)] }) 0) 'com 17 campos' 'registro com campos a menos'
}
Invoke-TestCase 'valores numéricos inválidos -> Falha (nunca convertidos em zero)' {
  foreach ($bad in 'abc', '1,5', 'NaN', 'Infinity', '-1', '0x10') {
    $run = New-Run -RowEdit ([scriptblock]::Create("param(`$f) `$f[1][$($col.cpu_dwm)] = '$bad'"))
    Assert-Rejected (Resolve $run 0) "cpu_dwm: valor" "cpu_dwm = '$bad'"
  }
  Assert-Rejected (Resolve (New-Run -RowEdit { param($f) $f[0][0] = 'ontem' }) 0) 'horário inválido' 'horário inválido'
  Assert-Rejected (Resolve (New-Run -RowEdit { param($f) $f[3][0] = $f[1][0] }) 0) 'horário não é posterior' 'horário fora de ordem'
  Assert-Rejected (Resolve (New-Run -RowEdit { param($f) $f[0][1] = 'C' }) 0) "cenário 'C'" 'registro de outro cenário'
  Assert-Rejected (Resolve (New-Run -RowEdit { param($f) $f[0][$col.tree_pids] = '100 x 102' }) 0) 'tree_pids inválido' 'árvore inválida'
}
Invoke-TestCase 'métrica obrigatória ausente em uma amostra -> Falha (resumo divergente ou cobertura insuficiente)' {
  # Célula vazia no CSV, resumo ainda declarando 5 válidas.
  Assert-Rejected (Resolve (New-Run -RowEdit { param($f) $f[2][$col.cpu_dwm] = '' }) 0) 'resumo de cpu_dwm incompatível' 'resumo divergente'
  # Resumo coerente com os dados (4 de 5), mas o relatório declara Sucesso.
  $rows = New-Rows; $rows[2].cpu_dwm = $null
  Assert-Rejected (Resolve (New-Run -Rows $rows) 0) 'não sustentam Sucesso: cpu_dwm: 4 de 5' 'cobertura insuficiente'
}
Invoke-TestCase 'cobertura declarada incompatível com os dados brutos -> Falha' {
  Assert-Rejected (Resolve (New-Run -SummaryEdit { param($s) ($s | Where-Object metric -eq 'cpu_dwm').coverage = 0.8 }) 0) 'coverage 0.8' 'cobertura alterada'
  Assert-Rejected (Resolve (New-Run -SummaryEdit { param($s) $m = $s | Where-Object metric -eq 'gpu3d_webview'; $m.valid = 4; $m.invalid = 1 }) 0) 'valid 4' 'válidas alteradas'
  # Dados com 4 de 5 válidas e resumo declarando 100%.
  $rows = New-Rows; $rows[0].gpu3d_dwm = $null
  Assert-Rejected (Resolve (New-Run -Rows $rows -SummaryEdit { param($s) $m = $s | Where-Object metric -eq 'gpu3d_dwm'; $m.valid = 5; $m.invalid = 0; $m.coverage = 1 }) 0) 'resumo de gpu3d_dwm incompatível' '100% declarado com 4 de 5'
}
Invoke-TestCase 'mediana adulterada -> Falha' {
  Assert-Rejected (Resolve (New-Run -SummaryEdit { param($s) ($s | Where-Object metric -eq 'cpu_dwm').median = 3.5 }) 0) 'median 3.5 (dados brutos: 3)' 'mediana'
  Assert-Rejected (Resolve (New-Run -SummaryEdit { param($s) ($s | Where-Object metric -eq 'priv_total_mib').median = 134.000001 }) 0) 'resumo de priv_total_mib' 'mediana com diferença pequena (7e-9 relativa)'
}
Invoke-TestCase 'percentil 95 adulterado -> Falha' {
  # 5 amostras: nearest-rank = posição ceil(4,75) = 5 -> 5; interpolação daria 4,8.
  Assert-Rejected (Resolve (New-Run -SummaryEdit { param($s) ($s | Where-Object metric -eq 'cpu_dwm').p95 = 4.8 }) 0) 'p95 4.8 (dados brutos: 5)' 'p95 interpolado'
  Assert-Rejected (Resolve (New-Run -SummaryEdit { param($s) ($s | Where-Object metric -eq 'handles').p95 = $null }) 0) "p95 ''" 'p95 removido'
}
Invoke-TestCase 'resumo incompatível com os dados brutos (mín., máx., contagens, metadados, linhas) -> Falha' {
  Assert-Rejected (Resolve (New-Run -SummaryEdit { param($s) ($s | Where-Object metric -eq 'handles').max = 1830 }) 0) 'max 1830 (dados brutos: 1840)' 'máximo'
  Assert-Rejected (Resolve (New-Run -SummaryEdit { param($s) ($s | Where-Object metric -eq 'cpu_dwm').min = 0 }) 0) 'min 0 (dados brutos: 1)' 'mínimo'
  Assert-Rejected (Resolve (New-Run -SummaryEdit { param($s) ($s | Where-Object metric -eq 'cpu_app').collected = 6 }) 0) 'collected 6' 'coletadas'
  Assert-Rejected (Resolve (New-Run -SummaryEdit { param($s) ($s | Where-Object metric -eq 'cpu_app').required = $false }) 0) "required 'False'" 'obrigatoriedade'
  Assert-Rejected (Resolve (New-Run -SummaryEdit { param($s) ($s | Where-Object metric -eq 'cpu_app').note = 'ok' }) 0) "nota 'ok'" 'nota'
  Assert-Rejected (Resolve (New-Run -SumText { param($l) $l.RemoveAt(3) }) 0) 'resumo com 13 métricas' 'linha removida'
  Assert-Rejected (Resolve (New-Run -SumText { param($l) $l[0][0] = 'C' }) 0) "cenário 'C'" 'cenário do resumo'
  Assert-Rejected (Resolve (New-Run -SumText { param($l) $l[0], $l[1] = $l[1], $l[0] }) 0) "métrica 'cpu_webview' em vez de 'cpu_app'" 'ordem das métricas'
  # Métrica invalidada depois da coleta no relatório, mas não no resumo.
  Assert-Rejected (Resolve (New-Run -Json @{ invalidatedAfterCollection = @{ gpu3d_dwm = 'motores novos' } }) 0) 'resumo de gpu3d_dwm' 'invalidação omitida no resumo'
}
Invoke-TestCase 'coerência interna dos registros (total por amostra e árvore) -> Falha quando violada' {
  Assert-Rejected (Resolve (New-Run -RowEdit { param($f) $f[1][$col.priv_total_mib] = '135' }) 0) 'priv_total_mib (135) diferente' 'total de memória alterado'
  Assert-Rejected (Resolve (New-Run -RowEdit { param($f) $f[1][$col.priv_total_mib] = '' }) 0) 'memória do app parcialmente preenchida' 'total removido'
  Assert-Rejected (Resolve (New-Run -RowEdit { param($f) $f[1][$col.procs] = '4' }) 0) 'procs (4) não corresponde' 'procs incoerente'
}

Write-Host 'PIDs da árvore (2.1.2, quarta rodada, Correção 01)'
# Coleta com a mesma árvore (tree_pids, procs) em todos os registros; o resumo
# é calculado a partir desses registros (coerente), para que a recusa venha da árvore.
function TreeRun([string]$Tree, [double]$Procs, [int]$AppPid = 100) {
  $rows = New-Rows; foreach ($r in $rows) { $r.tree_pids = $Tree; $r.procs = $Procs }
  New-Run -Rows $rows -AppPid $AppPid
}
Invoke-TestCase 'reprodução do Codex: AppPid 1000, tree_pids 1000 2000 2000, procs 3 -> Falha (antes: Sucesso)' {
  $run = TreeRun '1000 2000 2000' 3 -AppPid 1000
  $before = @(Get-ChildItem -LiteralPath (Split-Path $run.csv) -File | ForEach-Object { "$($_.Name)=$((Get-FileHash -LiteralPath $_.FullName).Hash)" })
  Assert-Rejected (Resolve $run 0 -AppPid 1000) 'tree_pids com PID duplicado: 2000' 'descendente duplicado'
  Assert-True (Test-Path -LiteralPath $run.csv) 'dados originais preservados'
  $after = @(Get-ChildItem -LiteralPath (Split-Path $run.csv) -File | ForEach-Object { "$($_.Name)=$((Get-FileHash -LiteralPath $_.FullName).Hash)" })
  Assert-Equal ($before -join '|') ($after -join '|') 'arquivos da coleta inalterados (nenhum PID removido ou reescrito)'
  Assert-True ((Get-Content -LiteralPath $run.csv -Raw -Encoding UTF8) -like '*"1000 2000 2000"*') 'tree_pids original mantido no CSV'
}
Invoke-TestCase 'árvore válida com PIDs distintos -> Sucesso' {
  Assert-Equal 'Sucesso' (Resolve (TreeRun '100 101 102' 3) 0).status 'três PIDs distintos'
  Assert-Equal 'Sucesso' (Resolve (TreeRun '100' 1) 0).status 'somente o PID principal'
}
Invoke-TestCase 'PID principal duplicado -> Falha' {
  Assert-Rejected (Resolve (TreeRun '100 100 101' 3) 0) 'tree_pids com PID duplicado: 100' 'principal duplicado'
  Assert-Rejected (Resolve (TreeRun '100 100' 2) 0) 'tree_pids com PID duplicado: 100' 'somente o principal, duas vezes'
}
Invoke-TestCase 'PID descendente duplicado -> Falha (inclusive fora de ordem e em um único registro)' {
  Assert-Rejected (Resolve (TreeRun '100 101 102 101' 4) 0) 'tree_pids com PID duplicado: 101' 'descendente duplicado, fora de ordem'
  Assert-Rejected (Resolve (New-Run -RowEdit { param($f) $f[3][$col.tree_pids] = '100 102 102' }) 0) 'registro 4: tree_pids com PID duplicado: 102' 'só no 4º registro'
}
Invoke-TestCase 'vários PIDs duplicados -> Falha, todos relatados' {
  Assert-Rejected (Resolve (TreeRun '100 101 100 101 102 102' 6) 0) 'tree_pids com PID duplicado: 100, 101, 102' 'três duplicados'
}
Invoke-TestCase 'quantidade de processos incompatível com os PIDs distintos -> Falha' {
  Assert-Rejected (Resolve (TreeRun '100 101 102' 2) 0) 'procs (2) não corresponde' 'procs menor'
  Assert-Rejected (Resolve (TreeRun '100 101 102' 4) 0) 'procs (4) não corresponde' 'procs maior'
  # procs = número de entradas (3), mas apenas 2 PIDs distintos: rejeitado pela duplicidade.
  Assert-Rejected (Resolve (TreeRun '100 101 101' 3) 0) 'PID duplicado: 101' 'procs igual às entradas, não aos distintos'
  Assert-Rejected (Resolve (TreeRun '100 101 101' 2) 0) 'PID duplicado: 101' 'procs igual aos distintos, com duplicidade'
}
Invoke-TestCase 'ausência do PID principal -> Falha' {
  Assert-Rejected (Resolve (TreeRun '101 102 103' 3) 0) 'não corresponde à árvore registrada (101 102 103)' 'principal ausente'
  Assert-Rejected (Resolve (TreeRun '101 101 102' 3) 0) 'PID duplicado: 101' 'principal ausente e duplicidade'
}
Invoke-TestCase 'diferenças legítimas da precisão de serialização documentada -> aceitas; maiores -> Falha' {
  # 0,1 + 0,2 = 0.30000000000000004 nos registros; resumo com 15 algarismos significativos ('0.3').
  $rows = New-Rows; foreach ($r in $rows) { $r.cpu_dwm = 0.1 + 0.2 }
  $g15 = { param($l) foreach ($k in 'median', 'p95', 'min', 'max') { $l[$sumRow.cpu_dwm][$sumCol[$k]] = '0.3' } }
  Assert-Equal 'Sucesso' (Resolve (New-Run -Rows $rows -SumText $g15) 0).status 'resumo com 15 algarismos'
  # Registros com 15 algarismos e resumo com 17: também aceito.
  $rows2 = New-Rows; foreach ($r in $rows2) { $r.priv_app_mib = 4.000000000000001; $r.priv_total_mib = $r.priv_app_mib + $r.priv_webview_mib }
  $txt = { param($f) foreach ($x in $f) { $x[$col.priv_app_mib] = (4.000000000000001).ToString('G15', [Globalization.CultureInfo]::InvariantCulture) } }
  Assert-Equal 'Sucesso' (Resolve (New-Run -Rows $rows2 -RowEdit $txt) 0).status 'registros com 15 algarismos'
  # Diferença relativa de 1e-12 (100 vezes o limite documentado): recusada.
  $far = { param($l) $l[$sumRow.cpu_dwm][$sumCol.median] = (3 * (1 + 1e-12)).ToString('R', [Globalization.CultureInfo]::InvariantCulture) }
  Assert-Rejected (Resolve (New-Run -SumText $far) 0) 'resumo de cpu_dwm' 'diferença acima da precisão documentada'
}

Invoke-TestCase 'CSV em cultura invariante (pt-BR não altera o separador decimal)' {
  $old = [Threading.Thread]::CurrentThread.CurrentCulture
  try {
    [Threading.Thread]::CurrentThread.CurrentCulture = 'pt-BR'
    Assert-Equal '"1.5","","x"' (ConvertTo-CsvLine @(1.5, $null, 'x')) 'linha'
  } finally { [Threading.Thread]::CurrentThread.CurrentCulture = $old }
}

Complete-Tests 'test-metrics'
