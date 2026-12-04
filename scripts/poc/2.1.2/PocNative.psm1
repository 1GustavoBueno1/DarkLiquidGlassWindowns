<#
.SYNOPSIS
  PoC 2.1.2 — identidade segura de processos e janelas para os scripts de benchmark.

.DESCRIPTION
  Regras (fail-safe):

  - Processos: só operamos sobre processos iniciados por este código, via
    Start-OwnedProcess. O objeto Process mantém aberto o handle devolvido por
    CreateProcess; enquanto um handle estiver aberto, o Windows não reutiliza o
    PID. A identidade registrada é PID + horário de criação + caminho da imagem.

  - Janelas: o título é apenas critério auxiliar. Uma janela só é aceita quando
    pertence (GetWindowThreadProcessId) ao processo registrado, é de nível
    superior, visível e possui exatamente o título esperado (comparação ordinal,
    sensível a maiúsculas). Mais de uma candidata = ambiguidade = falha.

  - Antes de WM_CLOSE, SetWindowPos ou encerramento, a identidade é revalidada:
    HWND existente, mesmo PID, processo ainda em execução, mesmo horário de
    criação, mesmo título e mesma classe registrados na descoberta.

  - Qualquer falha de identidade lança PocIdentityException. Quem chama deve
    interromper o benchmark, não tentar outra vez.

  Risco residual: entre a revalidação e o PostMessage existe um intervalo de
  microssegundos (TOCTOU) que não pode ser eliminado por outro processo. O
  handle aberto impede a reutilização do PID; o HWND carrega um contador de
  unicidade, o que torna improvável sua reutilização nesse intervalo.
#>

Set-StrictMode -Version 3.0

if (-not ('PocNative' -as [type])) {
  Add-Type -TypeDefinition @'
using System;
using System.Collections.Generic;
using System.ComponentModel;
using System.Runtime.InteropServices;
using System.Text;
using Microsoft.Win32.SafeHandles;

// Identidade não confirmada: o benchmark deve ser interrompido.
public class PocIdentityException : Exception {
  public PocIdentityException(string message) : base(message) { }
}

// A ordem Z planejada não pôde ser confirmada: o cenário deve ser cancelado.
public class PocZOrderException : Exception {
  public PocZOrderException(string message) : base(message) { }
}

public sealed class PocWindowInfo {
  public long Hwnd; public int Pid; public string Title; public string ClassName;
  public bool Visible; public bool Cloaked; public bool Minimized; public bool TopMost;
  public int ExStyle; public int Left; public int Top; public int Right; public int Bottom;
}

public sealed class PocProcessEntry {
  public int Pid; public int ParentPid; public string ExeName;
}

public static class PocNative {
  [StructLayout(LayoutKind.Sequential)] struct RECT { public int L, T, R, B; }

  [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
  struct PROCESSENTRY32W {
    public uint dwSize; public uint cntUsage; public uint th32ProcessID; public IntPtr th32DefaultHeapID;
    public uint th32ModuleID; public uint cntThreads; public uint th32ParentProcessID; public int pcPriClassBase;
    public uint dwFlags; [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 260)] public string szExeFile;
  }

  delegate bool EnumProc(IntPtr h, IntPtr l);
  [DllImport("user32.dll", SetLastError = true)] static extern bool EnumWindows(EnumProc p, IntPtr l);
  [DllImport("user32.dll", CharSet = CharSet.Unicode, SetLastError = true)] static extern int GetWindowTextW(IntPtr h, StringBuilder s, int n);
  [DllImport("user32.dll", SetLastError = true)] static extern int GetWindowTextLengthW(IntPtr h);
  [DllImport("user32.dll", CharSet = CharSet.Unicode, SetLastError = true)] static extern int GetClassNameW(IntPtr h, StringBuilder s, int n);
  [DllImport("user32.dll")] static extern bool IsWindow(IntPtr h);
  [DllImport("user32.dll")] static extern bool IsWindowVisible(IntPtr h);
  [DllImport("user32.dll")] static extern bool IsIconic(IntPtr h);
  [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr h, out uint pid);
  [DllImport("user32.dll")] static extern IntPtr GetAncestor(IntPtr h, uint flags);
  [DllImport("user32.dll")] static extern IntPtr GetWindow(IntPtr h, uint cmd);
  [DllImport("user32.dll", EntryPoint = "GetWindowLongW")] static extern int GetWindowLong(IntPtr h, int idx);
  [DllImport("user32.dll", SetLastError = true)] static extern bool GetWindowRect(IntPtr h, out RECT r);
  [DllImport("user32.dll", SetLastError = true)] static extern bool PostMessageW(IntPtr h, uint m, IntPtr w, IntPtr l);
  [DllImport("user32.dll")] static extern bool SetForegroundWindow(IntPtr h);
  [DllImport("user32.dll")] static extern IntPtr GetForegroundWindow();
  [DllImport("user32.dll", SetLastError = true)] static extern bool SetWindowPos(IntPtr h, IntPtr after, int x, int y, int cx, int cy, uint flags);
  [DllImport("dwmapi.dll")] static extern int DwmGetWindowAttribute(IntPtr h, int attr, out int value, int size);

  [DllImport("kernel32.dll", SetLastError = true)] static extern SafeProcessHandle OpenProcess(uint access, bool inherit, int pid);
  [DllImport("kernel32.dll", SetLastError = true)] static extern bool GetProcessTimes(SafeHandle h, out long creation, out long exit, out long kernel, out long user);
  [DllImport("kernel32.dll", SetLastError = true)] static extern uint WaitForSingleObject(SafeHandle h, uint ms);
  [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)] static extern bool QueryFullProcessImageNameW(SafeHandle h, int flags, StringBuilder s, ref int size);
  [DllImport("kernel32.dll", SetLastError = true)] static extern SafeFileHandle CreateToolhelp32Snapshot(uint flags, uint pid);
  [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)] static extern bool Process32FirstW(SafeFileHandle h, ref PROCESSENTRY32W e);
  [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)] static extern bool Process32NextW(SafeFileHandle h, ref PROCESSENTRY32W e);

  const uint PROCESS_QUERY_LIMITED_INFORMATION = 0x1000, SYNCHRONIZE = 0x00100000;
  const uint WAIT_TIMEOUT = 0x102, GA_ROOT = 2, GW_HWNDPREV = 3;
  const int GWL_EXSTYLE = -20, WS_EX_TOPMOST = 0x8, DWMWA_CLOAKED = 14;
  public const uint WM_CLOSE = 0x10;
  const uint SWP_NOSIZE = 0x1, SWP_NOMOVE = 0x2, SWP_NOACTIVATE = 0x10, SWP_NOOWNERZORDER = 0x200;

  // ---------------------------------------------------------------- processos

  // Abre um handle próprio (consulta + espera). Quem chama deve fazer Dispose.
  // Enquanto o handle estiver aberto, o PID não é reutilizado pelo Windows.
  public static SafeProcessHandle OpenForQuery(int pid) {
    if (pid <= 0) throw new ArgumentException("PID inválido: " + pid);
    SafeProcessHandle h = OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION | SYNCHRONIZE, false, pid);
    if (h.IsInvalid) {
      int err = Marshal.GetLastWin32Error();
      h.Dispose();
      throw new Win32Exception(err, "OpenProcess(" + pid + ") falhou: " + new Win32Exception(err).Message);
    }
    return h;
  }

  // Horário de criação (FILETIME UTC) lido do próprio handle.
  public static long GetCreationTime(SafeHandle h) {
    long c, e, k, u;
    if (!GetProcessTimes(h, out c, out e, out k, out u)) throw new Win32Exception(Marshal.GetLastWin32Error(), "GetProcessTimes falhou");
    return c;
  }

  // Verdadeiro enquanto o processo do handle não tiver terminado.
  public static bool IsRunning(SafeHandle h) { return WaitForSingleObject(h, 0) == WAIT_TIMEOUT; }

  public static string GetImagePath(SafeHandle h) {
    var sb = new StringBuilder(1024); int size = sb.Capacity;
    if (!QueryFullProcessImageNameW(h, 0, sb, ref size)) throw new Win32Exception(Marshal.GetLastWin32Error(), "QueryFullProcessImageName falhou");
    return sb.ToString(0, size);
  }

  // Horário de criação por PID, ou -1 quando o processo não pode ser aberto.
  public static long TryGetCreationTimeByPid(int pid) {
    if (pid <= 0) return -1;
    SafeProcessHandle h = OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, false, pid);
    using (h) {
      if (h.IsInvalid) return -1;
      long c, e, k, u;
      return GetProcessTimes(h, out c, out e, out k, out u) ? c : -1;
    }
  }

  public static PocProcessEntry[] SnapshotProcesses() {
    var list = new List<PocProcessEntry>();
    using (SafeFileHandle snap = CreateToolhelp32Snapshot(0x2 /* TH32CS_SNAPPROCESS */, 0)) {
      if (snap.IsInvalid) throw new Win32Exception(Marshal.GetLastWin32Error(), "CreateToolhelp32Snapshot falhou");
      var e = new PROCESSENTRY32W(); e.dwSize = (uint)Marshal.SizeOf(typeof(PROCESSENTRY32W));
      if (!Process32FirstW(snap, ref e)) throw new Win32Exception(Marshal.GetLastWin32Error(), "Process32First falhou");
      do {
        list.Add(new PocProcessEntry { Pid = (int)e.th32ProcessID, ParentPid = (int)e.th32ParentProcessID, ExeName = e.szExeFile });
      } while (Process32NextW(snap, ref e));
    }
    return list.ToArray();
  }

  // Árvore de processos (raiz + descendentes) a partir de um snapshot.
  // Um filho só é aceito se foi criado depois do pai: isso descarta processos
  // cujo "PID do pai" aponta para um PID reutilizado. Se o horário de criação de
  // um candidato não puder ser lido, ele entra na árvore e "uncertain" recebe o PID.
  public static int[] ProcessTree(int rootPid, long rootCreation, PocProcessEntry[] snapshot, out string uncertain) {
    uncertain = null;
    var created = new Dictionary<int, long>(); created[rootPid] = rootCreation;
    bool added;
    do {
      added = false;
      foreach (var p in snapshot) {
        if (p.Pid <= 0 || created.ContainsKey(p.Pid) || !created.ContainsKey(p.ParentPid)) continue;
        long c = TryGetCreationTimeByPid(p.Pid);
        if (c < 0) { uncertain = (uncertain == null ? "" : uncertain + ",") + p.Pid; created[p.Pid] = long.MaxValue; added = true; continue; }
        if (c >= created[p.ParentPid]) { created[p.Pid] = c; added = true; }
      }
    } while (added);
    var pids = new List<int>(created.Keys); pids.Sort();
    return pids.ToArray();
  }

  // ---------------------------------------------------------------- janelas

  public static PocWindowInfo Describe(long hwnd) {
    IntPtr h = new IntPtr(hwnd);
    if (hwnd == 0 || !IsWindow(h)) return null;
    uint pid; GetWindowThreadProcessId(h, out pid);
    // Para janelas de outro processo, GetWindowText lê o título guardado pelo
    // sistema sem enviar WM_GETTEXT: não bloqueia se a janela estiver travada.
    int len = GetWindowTextLengthW(h);
    var title = new StringBuilder(Math.Max(len, 0) + 2); GetWindowTextW(h, title, title.Capacity);
    var cls = new StringBuilder(257); GetClassNameW(h, cls, cls.Capacity);
    RECT r; GetWindowRect(h, out r);
    int cloaked = 0; DwmGetWindowAttribute(h, DWMWA_CLOAKED, out cloaked, 4);
    int ex = GetWindowLong(h, GWL_EXSTYLE);
    return new PocWindowInfo {
      Hwnd = hwnd, Pid = (int)pid, Title = title.ToString(), ClassName = cls.ToString(),
      Visible = IsWindowVisible(h), Cloaked = cloaked != 0, Minimized = IsIconic(h),
      TopMost = (ex & WS_EX_TOPMOST) != 0, ExStyle = ex, Left = r.L, Top = r.T, Right = r.R, Bottom = r.B
    };
  }

  // Janelas de nível superior visíveis do PID com título exatamente igual.
  public static long[] FindTopLevel(int pid, string exactTitle) {
    var found = new List<long>();
    EnumWindows((h, l) => {
      uint owner; GetWindowThreadProcessId(h, out owner);
      if ((int)owner != pid || !IsWindowVisible(h)) return true;
      var info = Describe(h.ToInt64());
      if (info != null && string.Equals(info.Title, exactTitle, StringComparison.Ordinal)) found.Add(h.ToInt64());
      return true;
    }, IntPtr.Zero);
    return found.ToArray();
  }

  public static bool IsTopLevel(long hwnd) {
    IntPtr h = new IntPtr(hwnd);
    return hwnd != 0 && IsWindow(h) && GetAncestor(h, GA_ROOT) == h;
  }

  public static bool WindowExists(long hwnd) { return hwnd != 0 && IsWindow(new IntPtr(hwnd)); }

  // Janelas de nível superior acima de hwnd, da mais próxima para a do topo.
  // GW_HWNDPREV percorre a ordem Z; o limite evita laço infinito caso a lista
  // mude durante a varredura.
  public static long[] WindowsAbove(long hwnd, int max) {
    var list = new List<long>();
    IntPtr h = new IntPtr(hwnd);
    for (int i = 0; i < max; i++) {
      h = GetWindow(h, GW_HWNDPREV);
      if (h == IntPtr.Zero) return list.ToArray();
      list.Add(h.ToInt64());
    }
    throw new InvalidOperationException("Varredura da ordem Z excedeu " + max + " janelas");
  }

  // Retorna 0 em sucesso, ou o código de erro do Windows.
  public static int PostClose(long hwnd) {
    return PostMessageW(new IntPtr(hwnd), WM_CLOSE, IntPtr.Zero, IntPtr.Zero) ? 0 : Math.Max(1, Marshal.GetLastWin32Error());
  }

  // Coloca a janela no topo da ordem Z (entre as não "topmost") sem ativá-la e
  // sem simular teclado. O Windows não a coloca acima da janela em primeiro
  // plano de outro processo. Retorna 0 em sucesso, ou o código de erro.
  public static int RaiseNoActivate(long hwnd) {
    bool ok = SetWindowPos(new IntPtr(hwnd), IntPtr.Zero, 0, 0, 0, 0, SWP_NOSIZE | SWP_NOMOVE | SWP_NOACTIVATE | SWP_NOOWNERZORDER);
    return ok ? 0 : Math.Max(1, Marshal.GetLastWin32Error());
  }

  // Coloca hwnd imediatamente abaixo de above, sem ativar.
  public static int PlaceBelow(long hwnd, long above) {
    bool ok = SetWindowPos(new IntPtr(hwnd), new IntPtr(above), 0, 0, 0, 0, SWP_NOSIZE | SWP_NOMOVE | SWP_NOACTIVATE | SWP_NOOWNERZORDER);
    return ok ? 0 : Math.Max(1, Marshal.GetLastWin32Error());
  }

  // Solicita a ativação. O Windows pode recusar (regras de primeiro plano: o
  // processo chamador precisa, por exemplo, ter sido iniciado pelo processo em
  // primeiro plano). Nenhuma entrada de teclado é simulada.
  public static bool Activate(long hwnd) { return SetForegroundWindow(new IntPtr(hwnd)); }

  public static long Foreground() { return GetForegroundWindow().ToInt64(); }
}
'@
}

$script:LogPath = $null

function Set-PocLog([string]$Path) { $script:LogPath = $Path }

function Write-PocLog {
  param([ValidateSet('INFO', 'AVISO', 'ERRO')] [string]$Level, [string]$Message)
  $line = '[{0}] {1} {2}' -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss.fff'), $Level, $Message
  Write-Host $line
  if ($script:LogPath) { [IO.File]::AppendAllText($script:LogPath, $line + [Environment]::NewLine, [Text.UTF8Encoding]::new($false)) }
}

# Remove caracteres de controle e limita o tamanho: títulos de janelas de outros
# processos são entradas não confiáveis.
function ConvertTo-SafeText([string]$Text, [int]$Max = 80) {
  if ($null -eq $Text) { return '' }
  $clean = -join ($Text.ToCharArray() | ForEach-Object { if ([char]::IsControl($_)) { '?' } else { $_ } })
  if ($clean.Length -gt $Max) { $clean.Substring(0, $Max) + '…' } else { $clean }
}

function Get-NormalizedPath([string]$Path) { [IO.Path]::GetFullPath($Path).TrimEnd('\') }

# Aspas para CreateProcess (regras do CommandLineToArgvW).
function ConvertTo-CommandLineArg([string]$Arg) {
  if ($Arg -ne '' -and $Arg -notmatch '[\s"]') { return $Arg }
  '"' + ($Arg -replace '(\\*)"', '$1$1\"' -replace '(\\+)$', '$1$1') + '"'
}

<#
  Inicia um processo e registra sua identidade. O Process devolvido por
  Process.Start (UseShellExecute = false) guarda o handle do CreateProcess,
  então não existe intervalo em que o PID possa ser reutilizado.
#>
function Start-OwnedProcess {
  param(
    [Parameter(Mandatory)] [string]$FilePath,
    [string[]]$ArgumentList = @(),
    [Parameter(Mandatory)] [string]$Label,
    [switch]$NoWindow
  )
  $path = Get-NormalizedPath $FilePath
  if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { throw "Executável não encontrado: $path" }
  $psi = [Diagnostics.ProcessStartInfo]::new($path)
  $psi.UseShellExecute = $false
  $psi.CreateNoWindow = [bool]$NoWindow
  $psi.WorkingDirectory = Split-Path $path
  $psi.Arguments = ($ArgumentList | ForEach-Object { ConvertTo-CommandLineArg $_ }) -join ' '
  $p = [Diagnostics.Process]::Start($psi)
  $handle = $p.SafeHandle
  $rec = [pscustomobject]@{
    Label = $Label; Process = $p; Pid = $p.Id
    CreationTime = [PocNative]::GetCreationTime($handle)
    ImagePath = Get-NormalizedPath ([PocNative]::GetImagePath($handle))
    ExpectedPath = $path
  }
  if ($rec.ImagePath -ne $path) {
    # Não deveria acontecer: é o processo que acabamos de criar.
    throw [PocIdentityException]::new("[$Label] imagem inesperada: '$($rec.ImagePath)' (esperado '$path')")
  }
  Write-PocLog INFO "[$Label] iniciado: PID $($rec.Pid), criação $([DateTime]::FromFileTimeUtc($rec.CreationTime).ToString('o'))"
  $rec
}

# $null quando o processo registrado ainda é o mesmo e está em execução;
# caso contrário, o motivo.
function Test-OwnedProcess($Owner) {
  if ($null -eq $Owner -or $null -eq $Owner.Process) { return 'registro de processo ausente' }
  try {
    $h = $Owner.Process.SafeHandle
    if ($h.IsInvalid -or $h.IsClosed) { return 'handle do processo inválido' }
    if (-not [PocNative]::IsRunning($h)) { return "processo $($Owner.Pid) encerrado (código $($Owner.Process.ExitCode))" }
    if ([PocNative]::GetCreationTime($h) -ne $Owner.CreationTime) { return "horário de criação do PID $($Owner.Pid) diferente do registrado" }
    if ((Get-NormalizedPath ([PocNative]::GetImagePath($h))) -ne $Owner.ImagePath) { return "imagem do PID $($Owner.Pid) diferente da registrada" }
  } catch {
    return "não foi possível consultar o processo $($Owner.Pid): $($_.Exception.Message)"
  }
  $null
}

<#
  Procura a janela de nível superior, visível, do processo registrado com o
  título exato. Aguarda até TimeoutSec (a janela pode ainda não existir).
  Ambiguidade ou processo inválido lançam PocIdentityException imediatamente.
#>
function Find-OwnedWindow {
  param([Parameter(Mandatory)] $Owner, [Parameter(Mandatory)] [string]$Title, [double]$TimeoutSec = 20)
  $deadline = [DateTime]::UtcNow.AddSeconds($TimeoutSec)
  while ($true) {
    $reason = Test-OwnedProcess $Owner
    if ($reason) { throw [PocIdentityException]::new("[$($Owner.Label)] janela '$Title': $reason") }
    $found = @([PocNative]::FindTopLevel($Owner.Pid, $Title))
    if ($found.Count -gt 1) {
      throw [PocIdentityException]::new("[$($Owner.Label)] $($found.Count) janelas com o título '$Title' no PID $($Owner.Pid): identidade ambígua")
    }
    if ($found.Count -eq 1) {
      $info = [PocNative]::Describe($found[0])
      if ($null -ne $info -and [PocNative]::IsTopLevel($info.Hwnd)) {
        $win = [pscustomobject]@{
          Label = "$($Owner.Label)/$Title"; Owner = $Owner; Hwnd = $info.Hwnd
          Title = $info.Title; ClassName = $info.ClassName
        }
        Write-PocLog INFO ("[{0}] janela confirmada: HWND 0x{1:X}, PID {2}, classe '{3}'" -f $Owner.Label, $win.Hwnd, $Owner.Pid, (ConvertTo-SafeText $win.ClassName))
        return $win
      }
    }
    if ([DateTime]::UtcNow -ge $deadline) {
      throw [PocIdentityException]::new("[$($Owner.Label)] janela '$Title' do PID $($Owner.Pid) não encontrada em ${TimeoutSec}s")
    }
    Start-Sleep -Milliseconds 250
  }
}

# Verdadeiro se o processo registrado não possui janela visível com o título.
function Test-NoOwnedWindow($Owner, [string]$Title) { @([PocNative]::FindTopLevel($Owner.Pid, $Title)).Count -eq 0 }

# $null quando a janela registrada continua sendo a mesma; caso contrário, o motivo.
function Test-WindowIdentity($Window) {
  if ($null -eq $Window) { return 'registro de janela ausente' }
  $reason = Test-OwnedProcess $Window.Owner
  if ($reason) { return $reason }
  if (-not [PocNative]::IsTopLevel($Window.Hwnd)) { return ('HWND 0x{0:X} não existe mais ou não é de nível superior' -f $Window.Hwnd) }
  $info = [PocNative]::Describe($Window.Hwnd)
  if ($null -eq $info) { return ('HWND 0x{0:X} destruído' -f $Window.Hwnd) }
  if ($info.Pid -ne $Window.Owner.Pid) { return ('HWND 0x{0:X} pertence ao PID {1}, esperado {2}' -f $Window.Hwnd, $info.Pid, $Window.Owner.Pid) }
  if (-not [string]::Equals($info.Title, $Window.Title, [StringComparison]::Ordinal)) { return ('título do HWND 0x{0:X} mudou' -f $Window.Hwnd) }
  if (-not [string]::Equals($info.ClassName, $Window.ClassName, [StringComparison]::Ordinal)) { return ('classe do HWND 0x{0:X} mudou' -f $Window.Hwnd) }
  $null
}

function Assert-WindowIdentity($Window) {
  $reason = Test-WindowIdentity $Window
  if ($reason) { throw [PocIdentityException]::new("[$($Window.Label)] identidade não confirmada: $reason") }
}

<#
  Envia WM_CLOSE somente depois de revalidar a identidade, e confirma que a
  janela foi destruída. Retorna $true quando a janela fechou no prazo.
#>
function Close-OwnedWindow {
  param([Parameter(Mandatory)] $Window, [double]$TimeoutSec = 10)
  Assert-WindowIdentity $Window
  $err = [PocNative]::PostClose($Window.Hwnd)
  if ($err -ne 0) { throw "[$($Window.Label)] PostMessage(WM_CLOSE) falhou: erro $err" }
  Write-PocLog INFO ('[{0}] WM_CLOSE enviado ao HWND 0x{1:X}' -f $Window.Label, $Window.Hwnd)
  $deadline = [DateTime]::UtcNow.AddSeconds($TimeoutSec)
  while ([DateTime]::UtcNow -lt $deadline) {
    if (-not [PocNative]::WindowExists($Window.Hwnd)) { return $true }
    Start-Sleep -Milliseconds 100
  }
  Write-PocLog AVISO "[$($Window.Label)] janela não fechou em ${TimeoutSec}s"
  $false
}

<#
  Encerra um processo iniciado por Start-OwnedProcess:
    1. Até 3 tentativas de WM_CLOSE na janela principal (procurada e validada a
       cada tentativa), aguardando até 5 s cada.
    2. Se continuar em execução, revalida a identidade e chama Kill() no handle
       mantido desde a criação (TerminateProcess no mesmo processo; não há
       busca por nome nem por PID).
  Nunca encerra descendentes: apenas registra os que continuarem ativos.
#>
function Stop-OwnedProcess {
  param($Owner, [string]$MainTitle = '')
  if ($null -eq $Owner) { return }
  $p = $Owner.Process
  $result = [ordered]@{ label = $Owner.Label; pid = $Owner.Pid; method = 'já encerrado'; exitCode = $null; leftover = @() }
  $tree = @()
  if ([PocNative]::IsRunning($p.SafeHandle)) {
    $tree = @(Get-ProcessTreePids $Owner)
    if ($MainTitle) {
      for ($i = 1; $i -le 3 -and [PocNative]::IsRunning($p.SafeHandle); $i++) {
        $found = @([PocNative]::FindTopLevel($Owner.Pid, $MainTitle))
        if ($found.Count -ne 1) {
          Write-PocLog AVISO "[$($Owner.Label)] tentativa ${i}: $($found.Count) janelas '$MainTitle'; WM_CLOSE não enviado"
          break
        }
        try {
          $win = Find-OwnedWindow -Owner $Owner -Title $MainTitle -TimeoutSec 0
          if (Close-OwnedWindow -Window $win -TimeoutSec 5) { $result.method = 'WM_CLOSE' }
        } catch [PocIdentityException] {
          # O processo pode ter terminado entre a busca e a validação: não é erro.
          if ([PocNative]::IsRunning($p.SafeHandle)) { throw }
        }
        [void]$p.WaitForExit(5000)
      }
    }
    if ([PocNative]::IsRunning($p.SafeHandle)) {
      $reason = Test-OwnedProcess $Owner
      if ($reason) { throw [PocIdentityException]::new("[$($Owner.Label)] encerramento forçado cancelado: $reason") }
      Write-PocLog AVISO "[$($Owner.Label)] não encerrou com WM_CLOSE; Kill() no handle do PID $($Owner.Pid)"
      $p.Kill()
      $result.method = 'Kill (handle próprio)'
    }
  }
  if (-not $p.WaitForExit(10000)) { throw "[$($Owner.Label)] processo $($Owner.Pid) não terminou após o encerramento" }
  $result.exitCode = $p.ExitCode
  # Descendentes ainda vivos (ex.: WebView2). Aguarda até 10 s antes de registrar.
  $deadline = [DateTime]::UtcNow.AddSeconds(10)
  do {
    $alive = @($tree | Where-Object { $_ -ne $Owner.Pid -and [PocNative]::TryGetCreationTimeByPid($_) -ge $Owner.CreationTime })
    if (-not $alive.Count) { break }
    Start-Sleep -Milliseconds 500
  } while ([DateTime]::UtcNow -lt $deadline)
  $result.leftover = $alive
  if ($alive.Count) { Write-PocLog AVISO "[$($Owner.Label)] descendentes ainda ativos (não encerrados): $($alive -join ', ')" }
  Write-PocLog INFO "[$($Owner.Label)] encerrado ($($result.method)), código $($result.exitCode)"
  # O objeto Process não é descartado aqui: o registro continua utilizável (e o
  # handle continua impedindo a reutilização do PID) até o fim do script.
  [pscustomobject]$result
}

# PID do dwm.exe da sessão atual. Process.SessionId vem da lista de processos do
# sistema e não exige abrir o dwm.exe (OpenProcess é negado sem administrador).
function Get-DwmPid {
  $session = [Diagnostics.Process]::GetCurrentProcess().SessionId
  $found = @([Diagnostics.Process]::GetProcessesByName('dwm') | Where-Object { $_.SessionId -eq $session })
  if ($found.Count -ne 1) { throw "esperado 1 dwm.exe na sessão $session, encontrados $($found.Count)" }
  $found[0].Id
}

# PIDs da árvore do processo registrado (raiz + descendentes).
function Get-ProcessTreePids($Owner) {
  $uncertain = $null
  [PocNative]::ProcessTree($Owner.Pid, $Owner.CreationTime, [PocNative]::SnapshotProcesses(), [ref]$uncertain)
}

function Test-RectOverlap($a, $b) {
  $a.Left -lt $b.Right -and $b.Left -lt $a.Right -and $a.Top -lt $b.Bottom -and $b.Top -lt $a.Bottom
}

<#
  Verifica a disposição planejada. $Stack lista as janelas de baixo para cima;
  cada uma deve estar acima da anterior. A área da janela de topo da pilha
  ($Stack[-1]) deve se sobrepor às demais janelas da pilha que não sejam a base,
  e nenhuma janela estranha visível pode cobrir a área da segunda janela
  (o fundo) por cima.
  Retorna @{ Ok; Reasons } sem alterar nada.
#>
function Test-ZOrder([object[]]$Stack) {
  $reasons = New-Object System.Collections.Generic.List[string]
  foreach ($w in $Stack) {
    $r = Test-WindowIdentity $w
    if ($r) { throw [PocIdentityException]::new("[$($w.Label)] identidade não confirmada na verificação da ordem Z: $r") }
  }
  for ($i = 1; $i -lt $Stack.Count; $i++) {
    $above = @([PocNative]::WindowsAbove($Stack[$i - 1].Hwnd, 10000))
    if ($above -notcontains $Stack[$i].Hwnd) { $reasons.Add("'$($Stack[$i].Label)' não está acima de '$($Stack[$i - 1].Label)'") }
  }
  # A segunda janela da pilha é o fundo de referência (ex.: fundo animado).
  $ref = if ($Stack.Count -ge 2) { $Stack[1] } else { $Stack[0] }
  $refInfo = [PocNative]::Describe($ref.Hwnd)
  if ($refInfo.Minimized -or -not $refInfo.Visible) { $reasons.Add("'$($ref.Label)' não está visível") }
  $mine = @($Stack | ForEach-Object { $_.Hwnd })
  foreach ($h in [PocNative]::WindowsAbove($ref.Hwnd, 10000)) {
    if ($mine -contains $h) { continue }
    $o = [PocNative]::Describe($h)
    if ($null -eq $o -or -not $o.Visible -or $o.Cloaked -or $o.Minimized) { continue }
    if (($o.ExStyle -band 0x20) -ne 0) { continue }   # WS_EX_TRANSPARENT: não recebe entrada nem cobre o conteúdo
    if ($o.Right -le $o.Left -or $o.Bottom -le $o.Top) { continue }
    if (Test-RectOverlap $o $refInfo) {
      $reasons.Add(('janela de outro processo cobre o fundo: PID {0}, classe ''{1}'', retângulo ({2},{3})-({4},{5})' -f $o.Pid, (ConvertTo-SafeText $o.ClassName), $o.Left, $o.Top, $o.Right, $o.Bottom))
    }
  }
  if ($Stack.Count -ge 3) {
    $top = [PocNative]::Describe($Stack[-1].Hwnd)
    if (-not (Test-RectOverlap $top $refInfo)) { $reasons.Add("'$($Stack[-1].Label)' não se sobrepõe a '$($ref.Label)'") }
  }
  [pscustomobject]@{ Ok = ($reasons.Count -eq 0); Reasons = $reasons.ToArray() }
}

<#
  Solicita a ordem Z planejada e verifica o resultado. A janela de topo da
  pilha é ativada (SetForegroundWindow, sem simular teclado) e trazida ao topo;
  as demais, inclusive a base, são encaixadas logo abaixo da seguinte.
  Até MaxAttempts tentativas totais com DelayMs entre elas. Falha de identidade
  não é repetida: a exceção é propagada imediatamente.
  Retorna a lista de tentativas; lança PocZOrderException se não confirmar.
#>
function Set-VerifiedZOrder {
  param([Parameter(Mandatory)] [object[]]$Stack, [ValidateRange(1, 3)] [int]$MaxAttempts = 3, [ValidateRange(0, 5000)] [int]$DelayMs = 500)
  $attempts = New-Object System.Collections.Generic.List[object]
  $top = $Stack[-1]
  for ($n = 1; $n -le $MaxAttempts; $n++) {
    $errors = @()
    foreach ($w in $Stack) { Assert-WindowIdentity $w }
    # 1. Ativa a janela de topo (pode ser recusado pelo Windows; não é erro fatal).
    $activated = [PocNative]::Activate($top.Hwnd)
    # 2. Traz a de topo para cima e encaixa as demais (inclusive a base) logo
    #    abaixo da seguinte. O posicionamento relativo não depende de a janela
    #    de topo ter vencido a janela em primeiro plano.
    $e = [PocNative]::RaiseNoActivate($top.Hwnd)
    if ($e -ne 0) { $errors += "SetWindowPos('$($top.Label)') erro $e" }
    for ($i = $Stack.Count - 2; $i -ge 0; $i--) {
      $e = [PocNative]::PlaceBelow($Stack[$i].Hwnd, $Stack[$i + 1].Hwnd)
      if ($e -ne 0) { $errors += "SetWindowPos('$($Stack[$i].Label)') erro $e" }
    }
    Start-Sleep -Milliseconds 300
    $check = Test-ZOrder $Stack
    $reasons = @($errors) + @($check.Reasons)
    if (-not $check.Ok -and -not $activated) { $reasons += "ativação de '$($top.Label)' recusada pelo Windows (regras de primeiro plano)" }
    $attempts.Add([pscustomobject]@{ attempt = $n; ok = $check.Ok -and -not $errors; activated = $activated; reasons = $reasons })
    if ($check.Ok -and -not $errors) {
      Write-PocLog INFO "ordem Z confirmada na tentativa $n de $MaxAttempts"
      return $attempts.ToArray()
    }
    Write-PocLog AVISO ("ordem Z não confirmada (tentativa {0} de {1}): {2}" -f $n, $MaxAttempts, ($reasons -join ' | '))
    if ($n -lt $MaxAttempts) { Start-Sleep -Milliseconds $DelayMs }
  }
  Write-PocLog ERRO 'ordem Z não confirmada; causa exata não determinada pelo Windows (SetWindowPos não informa por que a ordem foi alterada depois)'
  $ex = [PocZOrderException]::new("ordem Z planejada não confirmada após $MaxAttempts tentativas")
  $ex.Data['attempts'] = $attempts.ToArray()
  throw $ex
}

Export-ModuleMember -Function Set-PocLog, Write-PocLog, ConvertTo-SafeText, Start-OwnedProcess, Test-OwnedProcess,
  Find-OwnedWindow, Test-NoOwnedWindow, Test-WindowIdentity, Assert-WindowIdentity, Close-OwnedWindow,
  Stop-OwnedProcess, Get-ProcessTreePids, Get-DwmPid, Test-ZOrder, Set-VerifiedZOrder, ConvertTo-CommandLineArg
