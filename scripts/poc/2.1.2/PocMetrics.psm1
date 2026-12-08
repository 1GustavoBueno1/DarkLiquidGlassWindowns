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
    árvore durante o intervalo). Um motor fora da consulta visto na leitura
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
    [AllowNull()] [AllowEmptyCollection()] [string[]]$PreviousGpuInstances = $null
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
      # Processo que estava no grupo na amostra anterior e saiu da árvore neste
      # intervalo: seu motor deixou de ser lido; o uso até o término é desconhecido.
      if (-not $valid -and $prevSet.ContainsKey($procId) -and -not $groupBad.webview) {
        $groupBad.webview = $true; $notes.Add("GPU $($g.InstanceName) (processo que saiu da árvore): status $(Format-Status $g.Status)")
      }
      continue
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
      $group = & $groupOf ([int]$Matches[1])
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

<#
  Decide o resultado de uma coleta a partir do código de saída do coletor e do
  relatório <cenário>.status.json, aceitando o relatório somente se ele
  pertencer à coleta atual e for coerente com o código de saída:
    - código fora de 0..3, relatório ausente ou JSON inválido -> Falha;
    - cenário, token da execução (RunToken), código, status, identityFailure e
      amostras previstas precisam coincidir; Sucesso exige os arquivos de dados
      e todas as amostras previstas coletadas -> senão Falha;
    - código 3 sempre resulta em identityFailure (interrompe o benchmark),
      mesmo que o relatório esteja ausente ou incoerente.
  Nunca converte uma falha em sucesso. Retorna @{ status; identityFailure; reasons }.
#>
function Resolve-MeasurementReport {
  param(
    [Parameter(Mandatory)] [string]$StatusPath, [Parameter(Mandatory)] [string]$Scenario,
    [Parameter(Mandatory)] [string]$RunToken, [Parameter(Mandatory)] [int]$ExitCode,
    [Parameter(Mandatory)] [int]$ExpectedSamples, [string[]]$DataPaths = @()
  )
  $identity = $ExitCode -eq 3
  $fail = { param([string]$why) [pscustomobject]@{ status = 'Falha'; identityFailure = $identity; reasons = @($why) } }
  if ($ExitCode -notin 0, 1, 2, 3) { return & $fail "código de saída inesperado do coletor: $ExitCode" }
  if (-not (Test-Path -LiteralPath $StatusPath -PathType Leaf)) { return & $fail "relatório da coleta ausente (coletor: código $ExitCode)" }
  try { $st = Get-Content -LiteralPath $StatusPath -Raw -Encoding UTF8 | ConvertFrom-Json }
  catch { return & $fail "relatório da coleta inválido (coletor: código $ExitCode): $($_.Exception.Message)" }
  if ($null -eq $st -or $st -isnot [pscustomobject]) { return & $fail "relatório da coleta inválido (coletor: código $ExitCode)" }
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
  if ($status -eq 'Sucesso') {
    if ("$(& $get 'collectedSamples')" -ne "$ExpectedSamples") { $problems.Add("Sucesso com $(& $get 'collectedSamples') de $ExpectedSamples amostras coletadas") }
    foreach ($p in $DataPaths) { if (-not (Test-Path -LiteralPath $p -PathType Leaf)) { $problems.Add("Sucesso sem o arquivo de dados $([IO.Path]::GetFileName($p))") } }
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
  Resolve-MeasurementReport, Format-Invariant, ConvertTo-CsvLine
