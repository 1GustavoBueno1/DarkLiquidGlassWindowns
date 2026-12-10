<#
.SYNOPSIS
  PoC 2.1.2 — classificação das amostras do PDH, estatísticas e critérios de
  validade da coleta. Funções puras (sem acesso ao sistema), testáveis com
  conjuntos de dados conhecidos.

.DESCRIPTION
  Regras de validade (definidas antes da execução):

  - Um contador do PDH só é válido com Status 0 (PDH_CSTATUS_VALID_DATA) ou
    1 (PDH_CSTATUS_NEW_DATA). Qualquer outro status torna a métrica da amostra
    indisponível ($null / célula vazia no CSV). Nunca é convertido em zero.
  - Zero válido: o contador foi lido com status válido e vale 0. Para a GPU,
    um grupo sem instância de motor só vale 0 quando a lista ATUAL de motores
    (obtida logo após a amostra) comprova que o grupo não possui motor fora da
    consulta. Sem essa lista, a métrica de GPU é indisponível.
  - Cobertura dos motores de GPU, a cada amostra: o Get-Counter fixa as
    instâncias no início. Um motor do grupo presente na lista atual e ausente
    da consulta (criado depois do início, inclusive se existir só durante parte
    da coleta) torna a métrica do grupo indisponível naquela amostra. Um motor
    da consulta com status inválido (ex.: removido) também, inclusive quando
    pertence a um processo que estava no grupo na amostra anterior (saiu da
    árvore durante o intervalo). Leitura VÁLIDA desse processo é contabilizada
    somente com identidade comprovada (mesmo processo, sem reutilização de PID,
    existente durante o intervalo); sem comprovação, a GPU do grupo fica
    indisponível naquela amostra (nunca descartada). Um motor fora da consulta visto na leitura
    anterior invalida também a amostra seguinte (existiu durante parte do
    intervalo, mesmo que já tenha sido removido). Motores criados e removidos
    entre duas leituras da lista não são detectáveis por este método.
  - Métricas do app exigem que a árvore de processos vista pelo PDH (pelos
    contadores "ID Process"/"Creating Process ID") seja idêntica à árvore vista
    pelo sistema (Toolhelp) naquela amostra, e que cada PID tenha exatamente uma
    instância no PDH. Caso contrário, todas as métricas do app da amostra são
    inválidas.
  - Cobertura = amostras válidas / amostras esperadas.
  - Critério para testes de regressão: toda métrica obrigatória com cobertura
    de 100% (todas as amostras previstas coletadas e válidas). Qualquer
    tolerância diferente exige justificativa e aprovação prévias.
  - gpu3d_system é informativa (nunca obrigatória): o conjunto de instâncias do
    contador GPU Engine é fixado no início da coleta, então motores criados
    depois por outros processos não entram na soma.

  Estatísticas: mediana convencional (média dos dois centrais quando n é par);
  p95 pelo método nearest-rank (menor valor x tal que pelo menos 95% das
  amostras são <= x; sem interpolação).
#>

Set-StrictMode -Version 3.0

$script:Inv = [Globalization.CultureInfo]::InvariantCulture
$script:StatusValid = [uint32]0
$script:StatusNewData = [uint32]1
# Instância que deixou de existir (processo encerrado). Na soma do sistema, a
# instância é ignorada; para processos monitorados, invalida a métrica.
$script:StatusNoInstance = [Convert]::ToUInt32('800007D1', 16)

$script:Metrics = @(
  [pscustomobject]@{ name = 'cpu_app';          unit = '% de 1 núcleo lógico'; group = 'app' }
  [pscustomobject]@{ name = 'cpu_webview';      unit = '% de 1 núcleo lógico'; group = 'app' }
  [pscustomobject]@{ name = 'priv_app_mib';     unit = 'MiB';                  group = 'app' }
  [pscustomobject]@{ name = 'priv_webview_mib'; unit = 'MiB';                  group = 'app' }
  [pscustomobject]@{ name = 'priv_total_mib';   unit = 'MiB';                  group = 'app' }
  [pscustomobject]@{ name = 'procs';            unit = 'processos';            group = 'app' }
  [pscustomobject]@{ name = 'handles';          unit = 'handles';              group = 'app' }
  [pscustomobject]@{ name = 'gpu3d_app';        unit = '% do motor 3D';        group = 'app' }
  [pscustomobject]@{ name = 'gpu3d_webview';    unit = '% do motor 3D';        group = 'app' }
  [pscustomobject]@{ name = 'gpuany_webview';   unit = '% (maior motor)';      group = 'app' }
  [pscustomobject]@{ name = 'cpu_dwm';          unit = '% de 1 núcleo lógico'; group = 'dwm' }
  [pscustomobject]@{ name = 'gpu3d_dwm';        unit = '% do motor 3D';        group = 'dwm' }
  [pscustomobject]@{ name = 'gpuany_dwm';       unit = '% (maior motor)';      group = 'dwm' }
  [pscustomobject]@{ name = 'gpu3d_system';     unit = '% do motor 3D';        group = 'system' }
)

function Get-MetricDefinitions { $script:Metrics }

function Test-MetricRequired([string]$Group, [int]$AppPid) {
  switch ($Group) { 'app' { $AppPid -gt 0 } 'dwm' { $true } default { $false } }
}

function Test-PdhStatusValid($Status) { $s = [uint32]$Status; $s -eq $script:StatusValid -or $s -eq $script:StatusNewData }

function Format-Status($Status) { '0x{0:X8}' -f [uint32]$Status }

# ------------------------------------------------------------------ estatística

function Get-Median([double[]]$Values) {
  if ($null -eq $Values -or $Values.Count -eq 0) { return $null }
  $a = [double[]]$Values.Clone(); [Array]::Sort($a)
  $n = $a.Count
  if ($n % 2 -eq 1) { $a[($n - 1) / 2] } else { ($a[$n / 2 - 1] + $a[$n / 2]) / 2 }
}

# Nearest-rank: posição ceil(p/100 * n), contando a partir de 1.
function Get-PercentileNearestRank([double[]]$Values, [double]$P) {
  if ($null -eq $Values -or $Values.Count -eq 0) { return $null }
  if ($P -le 0 -or $P -gt 100) { throw "percentil fora do intervalo (0, 100]: $P" }
  $a = [double[]]$Values.Clone(); [Array]::Sort($a)
  $rank = [math]::Ceiling($P / 100 * $a.Count)
  $a[[int]$rank - 1]
}

# Estatísticas de uma série; valores $null (indisponíveis) são excluídos, nunca zerados.
function Get-SeriesStats([object[]]$Values) {
  $v = [double[]]@($Values | Where-Object { $null -ne $_ })
  if ($v.Count -eq 0) { return [pscustomobject]@{ n = 0; median = $null; p95 = $null; min = $null; max = $null } }
  [pscustomobject]@{
    n = $v.Count; median = Get-Median $v; p95 = Get-PercentileNearestRank $v 95
    min = ($v | Measure-Object -Minimum).Minimum; max = ($v | Measure-Object -Maximum).Maximum
  }
}

# ------------------------------------------------------------------ amostras

<#
  Converte um conjunto de amostras do PDH (um instante) em uma linha de métricas.

  $Samples: objetos com Path, InstanceName, CookedValue e Status (como os
            PerformanceCounterSample do Get-Counter).
  $Names:   nomes (localizados) dos contadores: id, parent, cpu, priv, handles, gpu.
  $Tree:    PIDs da árvore do app segundo o sistema (Toolhelp), ou $null.
  $GpuInstances: lista ATUAL das instâncias de "GPU Engine", lida logo após a
            amostra ($null = indisponível: métricas de GPU dos grupos ficam
            indisponíveis).
  $PreviousTree: árvore da amostra anterior ($null na primeira).
  $PreviousGpuInstances: lista de motores lida na amostra anterior. Omitida na
            primeira amostra; informada como $null quando aquela leitura falhou
            (cobertura do intervalo não comprovada). Um motor fora da consulta
            visto na amostra anterior existiu durante parte deste intervalo,
            mesmo que já tenha desaparecido.
  $DepartedIdentity: PID -> $true | motivo, para os processos da árvore anterior
            que não estão na atual (Get-DepartedIdentity, PocNative.psm1). $true =
            mesmo processo validado na árvore e existente durante o intervalo
            (identidade comprovada por handle mantido desde a entrada na árvore).

  Processo que saiu da árvore no intervalo (estava em $PreviousTree): a leitura
  do motor cobre o intervalo em que ele ainda pertencia à árvore. Leitura válida
  com identidade comprovada é contabilizada no grupo webview; sem comprovação
  (PID possivelmente reutilizado, evidência indisponível) ou com status
  inválido, a GPU do grupo fica indisponível naquela amostra. Nunca é
  descartada em silêncio.
#>
function ConvertTo-MetricRow {
  param(
    [Parameter(Mandatory)] [object[]]$Samples,
    [Parameter(Mandatory)] [hashtable]$Names,
    [int]$AppPid = 0,
    [int[]]$Tree = $null,
    [string]$TreeUncertain = $null,
    [int]$DwmPid = -1,
    [string]$Timestamp = '',
    [string]$Scenario = '',
    [AllowNull()] [AllowEmptyCollection()] [string[]]$GpuInstances = $null,
    [int[]]$PreviousTree = $null,
    [AllowNull()] [AllowEmptyCollection()] [string[]]$PreviousGpuInstances = $null,
    [hashtable]$DepartedIdentity = @{}
  )
  $hasPreviousGpu = $PSBoundParameters.ContainsKey('PreviousGpuInstances')
  $notes = New-Object System.Collections.Generic.List[string]

  # Amostras de processo indexadas por contador e instância.
  $proc = @{}; foreach ($k in 'id', 'parent', 'cpu', 'priv', 'handles') { $proc[$k] = @{} }
  $gpu = New-Object System.Collections.Generic.List[object]
  foreach ($s in $Samples) {
    $cut = $s.Path.LastIndexOf('\')
    $counter = $s.Path.Substring($cut + 1); $inst = $s.Path.Substring(0, $cut)
    if ($counter -eq $Names.gpu) { $gpu.Add($s); continue }
    foreach ($k in 'id', 'parent', 'cpu', 'priv', 'handles') {
      if ($counter -eq $Names[$k]) { $proc[$k][$inst] = $s; break }
    }
  }

  # PID -> instâncias com "ID Process" válido.
  $instOf = @{}
  foreach ($inst in $proc.id.Keys) {
    $s = $proc.id[$inst]
    if (-not (Test-PdhStatusValid $s.Status)) { continue }
    $procId = [int]$s.CookedValue
    if ($procId -le 0) { continue }   # Idle e _Total
    if (-not $instOf.ContainsKey($procId)) { $instOf[$procId] = New-Object System.Collections.Generic.List[string] }
    $instOf[$procId].Add($inst)
  }

  $r = [ordered]@{ t = $Timestamp; scenario = $Scenario }
  foreach ($m in $script:Metrics) { $r[$m.name] = $null }

  # Lê um contador de processo de um PID; $null e uma nota quando indisponível.
  $read = {
    param([int]$procId, [string]$key)
    $list = $instOf[$procId]
    if ($null -eq $list -or $list.Count -ne 1) { return $null }
    $s = $proc[$key][$list[0]]
    if ($null -eq $s) { $notes.Add("PID ${procId}: contador '$key' ausente"); return $null }
    if (-not (Test-PdhStatusValid $s.Status)) { $notes.Add("PID ${procId}: '$key' status $(Format-Status $s.Status)"); return $null }
    [double]$s.CookedValue
  }

  # ---- app (árvore)
  $treeOk = $false
  $treeSet = @{}
  if ($AppPid -gt 0) {
    $treeOk = $true
    if ($null -eq $Tree -or $Tree.Count -eq 0) { $treeOk = $false; $notes.Add('árvore do sistema indisponível') }
    elseif ($Tree -notcontains $AppPid) { $treeOk = $false; $notes.Add("árvore do sistema sem o PID $AppPid") }
    if ($TreeUncertain) { $treeOk = $false; $notes.Add("horário de criação não verificado: $TreeUncertain") }
    if ($treeOk) {
      foreach ($p in $Tree) { $treeSet[$p] = $true }
      # Árvore segundo o PDH ("Creating Process ID").
      $pdhTree = @{ $AppPid = $true }
      if (-not $instOf.ContainsKey($AppPid)) { $pdhTree = @{} }
      do {
        $added = $false
        foreach ($procId in $instOf.Keys) {
          if ($pdhTree.ContainsKey($procId) -or $instOf[$procId].Count -ne 1) { continue }
          $ps = $proc.parent[$instOf[$procId][0]]
          if ($null -ne $ps -and (Test-PdhStatusValid $ps.Status) -and $pdhTree.ContainsKey([int]$ps.CookedValue)) { $pdhTree[$procId] = $true; $added = $true }
        }
      } while ($added)
      $onlyPdh = @($pdhTree.Keys | Where-Object { -not $treeSet.ContainsKey($_) } | Sort-Object)
      $onlySys = @($Tree | Where-Object { -not $pdhTree.ContainsKey($_) } | Sort-Object)
      if ($onlyPdh.Count -or $onlySys.Count) {
        $treeOk = $false
        $notes.Add("árvore PDH difere da árvore do sistema (só PDH: $($onlyPdh -join ' '); só sistema: $($onlySys -join ' '))")
      }
      foreach ($p in $Tree) {
        $n = if ($instOf.ContainsKey($p)) { $instOf[$p].Count } else { 0 }
        if ($n -ne 1) { $treeOk = $false; $notes.Add("PID ${p}: $n instâncias no PDH") }
      }
    }
    if ($treeOk) {
      $sum = @{ cpu_app = 0.0; cpu_webview = 0.0; priv_app = 0.0; priv_webview = 0.0; handles = 0.0 }
      $ok = @{ cpu = $true; priv = $true; handles = $true }
      foreach ($p in $Tree) {
        $suffix = if ($p -eq $AppPid) { 'app' } else { 'webview' }
        $c = & $read $p 'cpu';     if ($null -eq $c) { $ok.cpu = $false }     else { $sum["cpu_$suffix"] += $c }
        $m = & $read $p 'priv';    if ($null -eq $m) { $ok.priv = $false }    else { $sum["priv_$suffix"] += $m / 1MB }
        $h = & $read $p 'handles'; if ($null -eq $h) { $ok.handles = $false } else { $sum.handles += $h }
      }
      if ($ok.cpu) { $r.cpu_app = $sum.cpu_app; $r.cpu_webview = $sum.cpu_webview }
      if ($ok.priv) {
        $r.priv_app_mib = $sum.priv_app; $r.priv_webview_mib = $sum.priv_webview
        # Total por amostra: estatísticas do total são calculadas sobre esta série.
        $r.priv_total_mib = $sum.priv_app + $sum.priv_webview
      }
      if ($ok.handles) { $r.handles = $sum.handles }
      $r.procs = $Tree.Count
    }
  }

  # ---- dwm
  if ($DwmPid -gt 0) {
    if (-not $instOf.ContainsKey($DwmPid) -or $instOf[$DwmPid].Count -ne 1) { $notes.Add("dwm (PID $DwmPid) sem instância única no PDH") }
    else { $r.cpu_dwm = & $read $DwmPid 'cpu' }
  } else { $notes.Add('PID do dwm desconhecido') }

  # ---- GPU: instâncias "pid_<PID>_luid_..._engtype_<TIPO>"
  $byType = @{ app = @{}; webview = @{}; dwm = @{} }
  $groupBad = @{ app = $false; webview = $false; dwm = $false }
  $groupOf = {
    param([int]$procId)
    if ($AppPid -gt 0 -and $procId -eq $AppPid) { 'app' }
    elseif ($treeSet.ContainsKey($procId)) { 'webview' }
    elseif ($procId -eq $DwmPid) { 'dwm' }
    else { $null }
  }
  $prevSet = @{}; if ($null -ne $PreviousTree) { foreach ($p in $PreviousTree) { if ($p -ne $AppPid) { $prevSet[$p] = $true } } }
  $queried = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
  $sys3d = 0.0; $sysBad = $false
  foreach ($g in $gpu) {
    if ($g.InstanceName -notmatch '^pid_(\d+)_.*engtype_(.+)$') { continue }
    $procId = [int]$Matches[1]; $type = $Matches[2]
    [void]$queried.Add($g.InstanceName)
    $valid = Test-PdhStatusValid $g.Status
    $group = & $groupOf $procId
    if ($type -eq '3d') {
      if ($valid) { $sys3d += [double]$g.CookedValue }
      elseif ([uint32]$g.Status -ne $script:StatusNoInstance -or $group) { $sysBad = $true }
    }
    if (-not $group) {
      if (-not $prevSet.ContainsKey($procId)) { continue }   # fora dos grupos nos dois instantes
      # Processo que estava no grupo na amostra anterior e saiu da árvore neste
      # intervalo: a leitura refere-se ao intervalo em que ainda pertencia a ela.
      if (-not $valid) {
        # Motor deixou de ser lido; o uso até o término é desconhecido.
        $groupBad.webview = $true; $notes.Add("GPU $($g.InstanceName) (processo que saiu da árvore): status $(Format-Status $g.Status)")
        continue
      }
      $evidence = $DepartedIdentity[$procId]
      if ($evidence -is [bool] -and $evidence) {
        $group = 'webview'
        $notes.Add("GPU $($g.InstanceName) (processo que saiu da árvore, identidade confirmada): leitura contabilizada")
      } else {
        $why = if ($evidence) { [string]$evidence } else { 'evidência de identidade indisponível' }
        $groupBad.webview = $true; $notes.Add("GPU $($g.InstanceName) (processo que saiu da árvore): leitura válida, associação não comprovada ($why)")
        continue
      }
    }
    if (-not $valid) { $groupBad[$group] = $true; $notes.Add("GPU $($g.InstanceName): status $(Format-Status $g.Status)"); continue }
    if (-not $byType[$group].ContainsKey($type)) { $byType[$group][$type] = 0.0 }
    $byType[$group][$type] += [double]$g.CookedValue
  }
  # Cobertura: todo motor dos grupos, na leitura atual e na anterior, precisa
  # estar na consulta.
  $listBad = $null
  if ($null -eq $GpuInstances) { $listBad = 'lista atual de motores de GPU indisponível: cobertura não comprovada' }
  elseif ($GpuInstances.Count -eq 0) { $listBad = 'lista atual de motores de GPU vazia: cobertura não comprovada' }
  elseif ($hasPreviousGpu -and ($null -eq $PreviousGpuInstances -or $PreviousGpuInstances.Count -eq 0)) {
    $listBad = 'lista de motores de GPU da amostra anterior indisponível: cobertura do intervalo não comprovada'
  }
  if ($listBad) {
    foreach ($k in @($groupBad.Keys)) { $groupBad[$k] = $true }
    $notes.Add($listBad)
  } else {
    $outside = @{ app = @(); webview = @(); dwm = @() }
    $outsidePrev = @{ app = @(); webview = @(); dwm = @() }
    foreach ($name in $GpuInstances) {
      if ($name -notmatch '^pid_(\d+)_') { continue }
      $procId = [int]$Matches[1]
      $group = & $groupOf $procId
      if (-not $group -and $prevSet.ContainsKey($procId)) { $group = 'webview' }   # saiu da árvore no intervalo
      if ($group -and -not $queried.Contains($name)) { $outside[$group] += $name }
    }
    foreach ($name in @($PreviousGpuInstances)) {
      if ($null -eq $name -or $name -notmatch '^pid_(\d+)_') { continue }
      $procId = [int]$Matches[1]
      $group = & $groupOf $procId
      if (-not $group -and $prevSet.ContainsKey($procId)) { $group = 'webview' }   # saiu da árvore no intervalo
      if ($group -and -not $queried.Contains($name)) { $outsidePrev[$group] += $name }
    }
    foreach ($k in 'app', 'webview', 'dwm') {
      if ($outside[$k].Count) {
        $groupBad[$k] = $true
        $notes.Add("GPU ${k}: $($outside[$k].Count) motor(es) fora da consulta (ex.: $($outside[$k][0]))")
      } elseif ($outsidePrev[$k].Count) {
        $groupBad[$k] = $true
        $notes.Add("GPU ${k}: $($outsidePrev[$k].Count) motor(es) fora da consulta na amostra anterior (ex.: $($outsidePrev[$k][0]))")
      }
    }
  }
  # Grupo sem instâncias de motor, com a lista atual verificada = zero válido.
  $gpuOf = {
    param([string]$group)
    $t = $byType[$group]
    [pscustomobject]@{
      d3 = if ($t.ContainsKey('3d')) { $t['3d'] } else { 0.0 }
      any = if ($t.Count) { ($t.Values | Measure-Object -Maximum).Maximum } else { 0.0 }
    }
  }
  if ($treeOk -and -not $groupBad.app) { $r.gpu3d_app = (& $gpuOf 'app').d3 }
  if ($treeOk -and -not $groupBad.webview) { $w = & $gpuOf 'webview'; $r.gpu3d_webview = $w.d3; $r.gpuany_webview = $w.any }
  if ($DwmPid -gt 0 -and -not $groupBad.dwm) { $d = & $gpuOf 'dwm'; $r.gpu3d_dwm = $d.d3; $r.gpuany_dwm = $d.any }
  if (-not $sysBad) { $r.gpu3d_system = $sys3d } else { $notes.Add('gpu3d_system: instância com status inválido') }

  $r.tree_pids = if ($treeOk) { ($Tree | Sort-Object) -join ' ' } else { '' }
  $r.notes = ($notes | Select-Object -Unique) -join '; '
  [pscustomobject]$r
}

# ------------------------------------------------------------------ resumo

<#
  Resumo por métrica. $Invalidated: métrica -> motivo, para métricas invalidadas
  depois da coleta (ex.: instâncias de GPU criadas durante a coleta).
#>
function Get-MetricSummary {
  param([object[]]$Rows = @(), [Parameter(Mandatory)] [int]$Expected, [int]$AppPid = 0, [hashtable]$Invalidated = @{})
  $collected = @($Rows).Count
  foreach ($m in $script:Metrics) {
    $required = Test-MetricRequired $m.group $AppPid
    $applicable = $m.group -ne 'app' -or $AppPid -gt 0
    $values = @($Rows | ForEach-Object { $_.($m.name) })
    $stats = if ($Invalidated.ContainsKey($m.name)) { Get-SeriesStats @() } else { Get-SeriesStats $values }
    [pscustomobject]@{
      metric = $m.name; unit = $m.unit; applicable = $applicable; required = $required
      expected = $Expected; collected = $collected; valid = $stats.n; invalid = $collected - $stats.n
      missing = [math]::Max(0, $Expected - $collected)
      coverage = if ($Expected -gt 0) { $stats.n / $Expected } else { 0 }
      median = $stats.median; p95 = $stats.p95; min = $stats.min; max = $stats.max
      note = if ($Invalidated.ContainsKey($m.name)) { $Invalidated[$m.name] } elseif (-not $applicable) { 'não aplicável' } else { '' }
    }
  }
}

<#
  Sucesso: nenhuma falha e todas as métricas obrigatórias com 100% de cobertura.
  Incompleto: sem falha, mas faltam amostras previstas ou há amostras inválidas
              em métrica obrigatória.
  Falha: condição fatal (identidade, processo encerrado, erro de execução).
#>
function Get-CollectionStatus {
  param([object[]]$Summary, [string[]]$Fatal = @())
  $reasons = New-Object System.Collections.Generic.List[string]
  foreach ($f in $Fatal) { if ($f) { $reasons.Add($f) } }
  if ($reasons.Count) { return [pscustomobject]@{ status = 'Falha'; reasons = $reasons.ToArray() } }
  foreach ($s in $Summary | Where-Object { $_.required }) {
    if ($s.valid -lt $s.expected) {
      $reasons.Add(('{0}: {1} de {2} amostras válidas ({3:P1}; {4} inválidas, {5} não coletadas)' -f $s.metric, $s.valid, $s.expected, $s.coverage, $s.invalid, $s.missing))
    }
  }
  if ($reasons.Count) { return [pscustomobject]@{ status = 'Incompleto'; reasons = $reasons.ToArray() } }
  [pscustomobject]@{ status = 'Sucesso'; reasons = @() }
}

# ------------------------------------------------------------------ dados brutos

# Format-Invariant usa o formato 'R', que garante ao menos 15 algarismos
# significativos; no .NET Framework 64 bits ele pode não reproduzir o double
# exato (limitação documentada pela Microsoft). Erro relativo de uma
# serialização com 15 algarismos: <= 0,5e-14 = 5e-15. Uma estatística
# recalculada a partir de valores serializados (mediana = média de dois valores
# não negativos; p95/mín./máx. = um valor) e o valor serializado do resumo
# diferem, portanto, em no máximo 2 x 5e-15 = 1e-14 do valor verdadeiro, mais
# os arredondamentos binários da soma/divisão (< 1e-15). Todas as métricas são
# não negativas. Diferenças maiores são divergências reais.
$script:SerializationRelTol = 1.1e-14

function Test-SameSerialized([double]$A, [double]$B) {
  $A -eq $B -or [math]::Abs($A - $B) -le $script:SerializationRelTol * [math]::Max([math]::Abs($A), [math]::Abs($B))
}

# Número de um campo CSV (cultura invariante). Vazio -> $null (indisponível).
# Inválido -> exceção: nunca vira zero.
function ConvertFrom-CsvNumber([string]$Text, [string]$What) {
  if ($Text -eq '') { return $null }
  $v = 0.0
  if (-not [double]::TryParse($Text, [Globalization.NumberStyles]::Float, $script:Inv, [ref]$v) -or [double]::IsNaN($v) -or [double]::IsInfinity($v)) {
    throw "${What}: valor numérico inválido '$Text'"
  }
  if ($v -lt 0) { throw "${What}: valor negativo '$Text'" }
  $v
}

# Lê um CSV gerado por ConvertTo-CsvLine: cabeçalho exatamente igual ao
# esperado e o mesmo número de campos em todos os registros. Retorna os
# registros (string[]) sem o cabeçalho; lança exceção com o motivo.
function Read-StrictCsv([string]$Path, [string[]]$Header) {
  Add-Type -AssemblyName Microsoft.VisualBasic
  $parser = [Microsoft.VisualBasic.FileIO.TextFieldParser]::new($Path, [Text.UTF8Encoding]::new($false, $true))
  try {
    $parser.TextFieldType = [Microsoft.VisualBasic.FileIO.FieldType]::Delimited
    $parser.SetDelimiters(','); $parser.HasFieldsEnclosedInQuotes = $true; $parser.TrimWhiteSpace = $false
    if ($parser.EndOfData) { throw "$([IO.Path]::GetFileName($Path)): arquivo vazio (sem cabeçalho)" }
    $first = $parser.ReadFields()
    $same = $first.Count -eq $Header.Count
    for ($i = 0; $same -and $i -lt $Header.Count; $i++) { $same = [string]::Equals($first[$i], $Header[$i], [StringComparison]::Ordinal) }
    if (-not $same) {
      throw "$([IO.Path]::GetFileName($Path)): cabeçalho inesperado ($($first.Count) colunas: $(@($first)[0..([math]::Min(3, $first.Count - 1))] -join ', ')...)"
    }
    $rows = New-Object System.Collections.Generic.List[object]
    while (-not $parser.EndOfData) {
      $line = $parser.LineNumber
      $f = $parser.ReadFields()
      if ($f.Count -ne $Header.Count) { throw "$([IO.Path]::GetFileName($Path)): registro na linha $line com $($f.Count) campos, esperados $($Header.Count)" }
      $rows.Add($f)
    }
    , $rows.ToArray()
  } catch [Microsoft.VisualBasic.FileIO.MalformedLineException] {
    throw "$([IO.Path]::GetFileName($Path)): registro malformado na linha $($parser.ErrorLineNumber)"
  } finally { $parser.Dispose() }
}

<#
  Confere os arquivos de uma coleta contra o relatório, usando os registros
  brutos (<cenário>.csv) como fonte. Verifica: cabeçalhos; número efetivo de
  registros; cenário e horário (crescente) de cada registro; valores numéricos
  (cultura invariante, finitos, não negativos; vazio = indisponível);
  coerência interna de cada registro (total de memória = app + webview na
  mesma amostra; PIDs da árvore distintos, incluindo o PID do app; procs =
  número desses PIDs; métricas do app vazias sem app); e o resumo <cenário>.summary.csv, recalculado integralmente a partir
  dos registros com as MESMAS funções do coletor (Get-MetricSummary:
  contagens, cobertura, mediana convencional, p95 nearest-rank, mín., máx.,
  obrigatoriedade e nota), comparando os números com a tolerância de
  serialização documentada acima. $Invalidated: métricas invalidadas depois da
  coleta, conforme o relatório.
  Retorna @{ problems; rows (número de registros); summary (recalculado) }.
#>
function Test-MeasurementData {
  param(
    [Parameter(Mandatory)] [string]$CsvPath, [Parameter(Mandatory)] [string]$SummaryPath,
    [Parameter(Mandatory)] [string]$Scenario, [Parameter(Mandatory)] [int]$ExpectedSamples,
    [Parameter(Mandatory)] [int]$AppPid, [hashtable]$Invalidated = @{}
  )
  $problems = New-Object System.Collections.Generic.List[string]
  $out = { [pscustomobject]@{ problems = $problems.ToArray(); rows = $nRows; summary = $recalc } }
  $nRows = $null; $recalc = $null
  foreach ($p in $CsvPath, $SummaryPath) {
    if (-not (Test-Path -LiteralPath $p -PathType Leaf)) { $problems.Add("arquivo de dados ausente: $([IO.Path]::GetFileName($p))") }
  }
  if ($problems.Count) { return & $out }

  $names = @($script:Metrics | ForEach-Object { $_.name })
  $header = @('t', 'scenario') + $names + @('tree_pids', 'notes')
  try { $raw = Read-StrictCsv $CsvPath $header } catch { $problems.Add([string]$_.Exception.Message); return & $out }
  $nRows = $raw.Count

  # Registros -> valores (double ou $null), com validação de cada campo.
  $rows = New-Object System.Collections.Generic.List[object]
  $lastT = $null
  for ($i = 0; $i -lt $raw.Count; $i++) {
    $f = $raw[$i]; $where = "registro $($i + 1)"
    try {
      if (-not [string]::Equals($f[1], $Scenario, [StringComparison]::Ordinal)) { throw "${where}: cenário '$($f[1])' em vez de '$Scenario'" }
      $t = [DateTimeOffset]::MinValue
      if (-not [DateTimeOffset]::TryParse($f[0], $script:Inv, [Globalization.DateTimeStyles]::RoundtripKind, [ref]$t)) { throw "${where}: horário inválido '$($f[0])'" }
      if ($null -ne $lastT -and $t -le $lastT) { throw "${where}: horário não é posterior ao do registro anterior" }
      $lastT = $t
      $r = [ordered]@{}
      for ($k = 0; $k -lt $names.Count; $k++) { $r[$names[$k]] = ConvertFrom-CsvNumber $f[$k + 2] "${where}, $($names[$k])" }
      $pids = @(); $tp = $f[$names.Count + 2]
      if ($tp -ne '') {
        foreach ($s in $tp -split ' ') { $n = 0; if (-not [int]::TryParse($s, [Globalization.NumberStyles]::None, $script:Inv, [ref]$n) -or $n -le 0) { throw "${where}: tree_pids inválido '$tp'" }; $pids += $n }
        # Cada PID aparece uma única vez na árvore: uma repetição é recusada (nunca
        # removida), para que procs seja comparado ao número de processos distintos.
        $dup = @($pids | Group-Object | Where-Object { $_.Count -gt 1 } | ForEach-Object { [int]$_.Name } | Sort-Object)
        if ($dup.Count) { throw "${where}: tree_pids com PID duplicado: $($dup -join ', ') ('$tp')" }
      }
      # Coerência interna do registro (mesma amostra).
      if ($AppPid -le 0) {
        $appValues = @($script:Metrics | Where-Object { $_.group -eq 'app' -and $null -ne $r[$_.name] })
        if ($appValues.Count -or $pids.Count) { throw "${where}: métricas do app preenchidas em coleta sem app" }
      }
      $mem = @($r.priv_app_mib, $r.priv_webview_mib, $r.priv_total_mib | Where-Object { $null -ne $_ }).Count
      if ($mem -ne 0 -and $mem -ne 3) { throw "${where}: memória do app parcialmente preenchida (priv_app_mib, priv_webview_mib, priv_total_mib)" }
      if ($mem -eq 3 -and -not (Test-SameSerialized $r.priv_total_mib ($r.priv_app_mib + $r.priv_webview_mib))) {
        throw "${where}: priv_total_mib ($($f[$names.IndexOf('priv_total_mib') + 2])) diferente de priv_app_mib + priv_webview_mib da mesma amostra"
      }
      if (($null -ne $r.procs) -ne ($pids.Count -gt 0)) { throw "${where}: procs e tree_pids incoerentes" }
      if ($null -ne $r.procs -and ($r.procs -ne $pids.Count -or $pids -notcontains $AppPid)) { throw "${where}: procs ($($r.procs)) não corresponde à árvore registrada ($tp)" }
      $rows.Add([pscustomobject]$r)
    } catch { $problems.Add([string]$_.Exception.Message) }
  }
  if ($problems.Count) { return & $out }

  # Resumo recalculado a partir dos registros, com as funções do coletor.
  $recalc = @(Get-MetricSummary -Rows $rows.ToArray() -Expected $ExpectedSamples -AppPid $AppPid -Invalidated $Invalidated)
  $sumHeader = 'scenario', 'metric', 'unit', 'applicable', 'required', 'expected', 'collected', 'valid', 'invalid', 'missing', 'coverage', 'median', 'p95', 'min', 'max', 'note'
  try { $sum = Read-StrictCsv $SummaryPath $sumHeader } catch { $problems.Add([string]$_.Exception.Message); return & $out }
  if ($sum.Count -ne $recalc.Count) { $problems.Add("resumo com $($sum.Count) métricas, esperadas $($recalc.Count)"); return & $out }
  for ($i = 0; $i -lt $recalc.Count; $i++) {
    $e = $recalc[$i]; $s = $sum[$i]; $m = $e.metric
    if (-not [string]::Equals($s[1], $m, [StringComparison]::Ordinal)) { $problems.Add("resumo, linha $($i + 2): métrica '$($s[1])' em vez de '$m'"); continue }
    $diff = New-Object System.Collections.Generic.List[string]
    if (-not [string]::Equals($s[0], $Scenario, [StringComparison]::Ordinal)) { $diff.Add("cenário '$($s[0])'") }
    foreach ($k in 2..4) {
      $want = Format-Invariant $e.($sumHeader[$k])
      if (-not [string]::Equals($s[$k], $want, [StringComparison]::Ordinal)) { $diff.Add("$($sumHeader[$k]) '$($s[$k])' (dados brutos: '$want')") }
    }
    foreach ($k in 5..9) {
      if ($s[$k] -cne [string]$e.($sumHeader[$k])) { $diff.Add("$($sumHeader[$k]) $($s[$k]) (dados brutos: $($e.($sumHeader[$k])))") }
    }
    foreach ($k in 10..14) {
      $want = $e.($sumHeader[$k]); $col = $sumHeader[$k]
      try { $got = ConvertFrom-CsvNumber $s[$k] $col } catch { $diff.Add([string]$_.Exception.Message); continue }
      if ($null -eq $want -or $null -eq $got) {
        if (($null -eq $want) -ne ($null -eq $got)) { $diff.Add("$col '$($s[$k])' (dados brutos: '$(Format-Invariant $want)')") }
      } elseif (-not (Test-SameSerialized $want $got)) { $diff.Add("$col $($s[$k]) (dados brutos: $(Format-Invariant ([double]$want)))") }
    }
    if (-not [string]::Equals($s[15], [string]$e.note, [StringComparison]::Ordinal)) { $diff.Add("nota '$($s[15])' (esperada '$($e.note)')") }
    if ($diff.Count) { $problems.Add("resumo de ${m} incompatível com os dados brutos: $($diff -join '; ')") }
  }
  & $out
}

<#
  Decide o resultado de uma coleta a partir do código de saída do coletor e do
  relatório <cenário>.status.json, aceitando o relatório somente se ele
  pertencer à coleta atual e for coerente com o código de saída:
    - código fora de 0..3, relatório ausente ou JSON inválido -> Falha;
    - cenário, token da execução (RunToken), código, status, identityFailure e
      amostras previstas precisam coincidir -> senão Falha;
    - Sucesso só é aceito se os dados brutos o comprovarem (Test-MeasurementData):
      arquivos e cabeçalhos corretos, número efetivo de registros igual a
      collectedSamples e a ExpectedSamples, valores válidos, resumo idêntico ao
      recalculado, todas as métricas obrigatórias com 100% das amostras
      previstas válidas (Get-CollectionStatus sobre o resumo recalculado) e app
      do relatório igual a $AppPid -> senão Falha. Os arquivos não são
      alterados (dados parciais preservados para investigação);
    - código 3 sempre resulta em identityFailure (interrompe o benchmark),
      mesmo que o relatório esteja ausente ou incoerente.
  Nunca converte uma falha em sucesso. Retorna @{ status; identityFailure; reasons }.
#>
function Resolve-MeasurementReport {
  param(
    [Parameter(Mandatory)] [string]$StatusPath, [Parameter(Mandatory)] [string]$Scenario,
    [Parameter(Mandatory)] [string]$RunToken, [Parameter(Mandatory)] [int]$ExitCode,
    [Parameter(Mandatory)] [int]$ExpectedSamples, [Parameter(Mandatory)] [int]$AppPid,
    [Parameter(Mandatory)] [string]$CsvPath, [Parameter(Mandatory)] [string]$SummaryPath
  )
  $identity = $ExitCode -eq 3
  $fail = { param([string]$why) [pscustomobject]@{ status = 'Falha'; identityFailure = $identity; reasons = @($why) } }
  if ($ExitCode -notin 0, 1, 2, 3) { return & $fail "código de saída inesperado do coletor: $ExitCode" }
  if (-not (Test-Path -LiteralPath $StatusPath -PathType Leaf)) { return & $fail "relatório da coleta ausente (coletor: código $ExitCode)" }
  try { $st = Get-Content -LiteralPath $StatusPath -Raw -Encoding UTF8 | ConvertFrom-Json }
  catch { return & $fail "relatório da coleta inválido (coletor: código $ExitCode): $($_.Exception.Message)" }
  if ($null -eq $st -or $st -isnot [Management.Automation.PSCustomObject]) { return & $fail "relatório da coleta inválido (coletor: código $ExitCode)" }
  # [pscustomobject] equivale a [psobject] em -is e aceitaria qualquer valor encapsulado (ex.: ["x"]).
  $get = { param([string]$n) $p = $st.PSObject.Properties[$n]; if ($p) { $p.Value } else { $null } }
  $problems = New-Object System.Collections.Generic.List[string]
  if (-not [string]::Equals([string](& $get 'scenario'), $Scenario, [StringComparison]::Ordinal)) { $problems.Add("cenário '$(& $get 'scenario')' em vez de '$Scenario'") }
  if (-not [string]::Equals([string](& $get 'runToken'), $RunToken, [StringComparison]::Ordinal)) { $problems.Add('o relatório não pertence a esta coleta (token diferente ou ausente)') }
  if ("$(& $get 'exitCode')" -ne "$ExitCode") { $problems.Add("código registrado $(& $get 'exitCode') diferente do código de saída $ExitCode") }
  $status = & $get 'status'
  $codeOf = @{ Sucesso = 0; Incompleto = 2; Falha = 1 }
  $reportedIdentity = (& $get 'identityFailure') -eq $true
  if ($status -isnot [string] -or -not $codeOf.ContainsKey($status)) { $problems.Add("status desconhecido: '$status'") }
  else {
    $expectedCode = if ($status -eq 'Falha' -and $reportedIdentity) { 3 } else { $codeOf[$status] }
    if ($expectedCode -ne $ExitCode) { $problems.Add("status '$status' incompatível com o código de saída $ExitCode") }
  }
  if ($reportedIdentity -ne $identity) { $problems.Add("identityFailure=$reportedIdentity incompatível com o código de saída $ExitCode") }
  if ("$(& $get 'expectedSamples')" -ne "$ExpectedSamples") { $problems.Add("amostras previstas $(& $get 'expectedSamples'), esperado $ExpectedSamples") }
  if ($status -eq 'Sucesso' -and -not $problems.Count) {
    $collected = & $get 'collectedSamples'
    if ("$collected" -ne "$ExpectedSamples") { $problems.Add("Sucesso com $collected de $ExpectedSamples amostras coletadas") }
    $app = & $get 'app'
    $reportedPid = if ($null -ne $app -and $app -is [Management.Automation.PSCustomObject] -and $app.PSObject.Properties['pid']) { "$($app.pid)" } else { '' }
    if ($AppPid -gt 0 -and $reportedPid -ne "$AppPid") { $problems.Add("app do relatório (PID '$reportedPid') diferente do monitorado ($AppPid)") }
    if ($AppPid -le 0 -and $null -ne $app) { $problems.Add('relatório com app em coleta sem app') }
    $inv = @{}
    $invObj = & $get 'invalidatedAfterCollection'
    if ($invObj -is [Management.Automation.PSCustomObject]) { foreach ($p in $invObj.PSObject.Properties) { $inv[$p.Name] = [string]$p.Value } }
    elseif ($null -ne $invObj) { $problems.Add('invalidatedAfterCollection em formato inesperado') }
    $data = Test-MeasurementData -CsvPath $CsvPath -SummaryPath $SummaryPath -Scenario $Scenario -ExpectedSamples $ExpectedSamples -AppPid $AppPid -Invalidated $inv
    foreach ($p in $data.problems) { $problems.Add($p) }
    if ($null -ne $data.rows -and "$($data.rows)" -ne "$collected") { $problems.Add("CSV com $($data.rows) registro(s), relatório declara $collected amostras coletadas") }
    if ($null -ne $data.summary -and -not $data.problems.Count) {
      $recheck = Get-CollectionStatus -Summary $data.summary
      if ($recheck.status -ne 'Sucesso') { $problems.Add("dados brutos não sustentam Sucesso: $($recheck.reasons -join '; ')") }
    }
  }
  if ($problems.Count) { return & $fail ("relatório incompatível com a coleta atual (coletor: código $ExitCode): " + ($problems -join '; ')) }
  [pscustomobject]@{ status = $status; identityFailure = $identity; reasons = @(& $get 'reasons' | Where-Object { $_ }) }
}

function Format-Invariant($Value) {
  if ($null -eq $Value) { return '' }
  if ($Value -is [double] -or $Value -is [single] -or $Value -is [decimal]) { return ([double]$Value).ToString('R', $script:Inv) }
  [string]$Value
}

# Linha CSV (separador vírgula, ponto decimal, campos entre aspas).
function ConvertTo-CsvLine([object[]]$Fields) {
  ($Fields | ForEach-Object { '"' + ((Format-Invariant $_) -replace '"', '""') + '"' }) -join ','
}

Export-ModuleMember -Function Get-MetricDefinitions, Test-MetricRequired, Test-PdhStatusValid, Get-Median,
  Get-PercentileNearestRank, Get-SeriesStats, ConvertTo-MetricRow, Get-MetricSummary, Get-CollectionStatus,
  Test-MeasurementData, Resolve-MeasurementReport, Format-Invariant, ConvertTo-CsvLine
