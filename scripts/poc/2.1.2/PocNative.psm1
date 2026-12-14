<#
.SYNOPSIS
  PoC 2.1.2 — identidade segura de processos e janelas para os scripts de benchmark.

.DESCRIPTION
  Regras (fail-safe):

  - Processos: só operamos sobre processos iniciados por este código, via
    Start-OwnedProcess. O objeto Process mantém aberto um handle do processo,
    conferido na criação contra o handle devolvido por CreateProcess; enquanto
    um handle estiver aberto, o Windows não reutiliza o PID. Processos próprios
    não recebem nenhum handle do chamador: só stdin/stdout/stderr explícitos
    (NUL ou um arquivo novo; ver CreateSuspendedNoInherit). A identidade registrada é PID + horário de criação + caminho da imagem,
    e o PID registrado precisa ser o PID do próprio handle (GetProcessId). A
    imagem lida do handle na criação é guardada fora do registro (o registro é
    adulterável) e confere a identidade também depois do término do processo.

  - Janelas: o título é apenas critério auxiliar. Uma janela só é aceita quando
    pertence (GetWindowThreadProcessId) ao processo registrado, é de nível
    superior, visível e possui exatamente o título esperado (comparação ordinal,
    sensível a maiúsculas). Mais de uma candidata = ambiguidade = falha. Os
    dados da candidata são lidos duas vezes e precisam coincidir; o processo é
    revalidado depois da leitura.

  - Antes de WM_CLOSE, SetWindowPos, SetForegroundWindow ou encerramento, a
    identidade dos operandos é revalidada imediatamente antes da chamada:
    HWND existente, mesmo PID, processo ainda em execução, mesmo horário de
    criação, mesmo título e mesma classe registrados na descoberta.

  - Identidade não confirmada lança PocIdentityException: quem chama deve
    interromper o benchmark, não tentar outra vez. Processo registrado (com
    identidade confirmada pelo handle) que simplesmente terminou lança
    PocProcessExitedException: é uma falha do cenário, não de identidade.

  Risco residual (TOCTOU): entre a revalidação e a chamada nativa existe um
  intervalo cuja duração NÃO é garantida (a thread pode ser preemptada, o
  sistema pode estar sob carga). O handle aberto impede a reutilização do PID,
  mas nada impede que, nesse intervalo, a janela seja destruída e o mesmo valor
  de HWND passe a identificar outra janela. A mitigação reduz a janela de
  oportunidade; não a elimina.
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

// O processo registrado (identidade confirmada pelo handle) terminou: falha do
// cenário, não de identidade.
public class PocProcessExitedException : Exception {
  public PocProcessExitedException(string message) : base(message) { }
}

// A ordem Z planejada não pôde ser confirmada: o cenário deve ser cancelado.
public class PocZOrderException : Exception {
  public PocZOrderException(string message) : base(message) { }
}

// CloakKnown/RectKnown = falso quando a consulta correspondente falhou: o
// estado é desconhecido e não deve ser tratado como "não oculta"/"vazia".
public sealed class PocWindowInfo {
  public long Hwnd; public int Pid; public string Title; public string ClassName;
  public bool Visible; public bool Cloaked; public bool CloakKnown; public bool Minimized; public bool TopMost;
  public int ExStyle; public bool RectKnown; public int Left; public int Top; public int Right; public int Bottom;
}

public sealed class PocProcessEntry {
  public int Pid; public int ParentPid; public string ExeName;
}

// Processo recém-criado por CreateSuspendedNoInherit: handles devolvidos por
// CreateProcess (processo e thread principal, ainda suspensa). Dispose fecha os dois.
public sealed class PocCreatedProcess : IDisposable {
  public int Pid; public SafeProcessHandle Process; public SafeWaitHandle Thread;
  public void Dispose() { if (Thread != null) Thread.Dispose(); if (Process != null) Process.Dispose(); }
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
  [DllImport("kernel32.dll", SetLastError = true)] static extern int GetProcessId(SafeHandle h);
  [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)] static extern bool QueryFullProcessImageNameW(SafeHandle h, int flags, StringBuilder s, ref int size);
  [DllImport("kernel32.dll", SetLastError = true)] static extern SafeFileHandle CreateToolhelp32Snapshot(uint flags, uint pid);
  [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)] static extern bool Process32FirstW(SafeFileHandle h, ref PROCESSENTRY32W e);
  [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)] static extern bool Process32NextW(SafeFileHandle h, ref PROCESSENTRY32W e);

  [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
  struct STARTUPINFOW {
    public int cb; public string lpReserved, lpDesktop, lpTitle;
    public int dwX, dwY, dwXSize, dwYSize, dwXCountChars, dwYCountChars, dwFillAttribute, dwFlags;
    public short wShowWindow, cbReserved2; public IntPtr lpReserved2, hStdInput, hStdOutput, hStdError;
  }
  [StructLayout(LayoutKind.Sequential)] struct STARTUPINFOEXW { public STARTUPINFOW StartupInfo; public IntPtr lpAttributeList; }
  [StructLayout(LayoutKind.Sequential)] struct PROCESS_INFORMATION { public IntPtr hProcess, hThread; public int dwProcessId, dwThreadId; }
  [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
  static extern bool CreateProcessW(string app, StringBuilder cmd, IntPtr pa, IntPtr ta, bool inheritHandles, uint flags, IntPtr env, string dir, ref STARTUPINFOEXW si, out PROCESS_INFORMATION pi);
  [DllImport("kernel32.dll", SetLastError = true)] static extern bool InitializeProcThreadAttributeList(IntPtr list, int count, int flags, ref IntPtr size);
  [DllImport("kernel32.dll", SetLastError = true)] static extern bool UpdateProcThreadAttribute(IntPtr list, uint flags, IntPtr attribute, IntPtr value, IntPtr size, IntPtr previous, IntPtr returnSize);
  [DllImport("kernel32.dll")] static extern void DeleteProcThreadAttributeList(IntPtr list);
  [DllImport("kernel32.dll", SetLastError = true)] static extern bool DuplicateHandle(IntPtr sourceProcess, SafeHandle source, IntPtr targetProcess, out IntPtr target, uint access, bool inherit, uint options);
  [DllImport("kernel32.dll")] static extern IntPtr GetCurrentProcess();
  [DllImport("kernel32.dll", SetLastError = true)] static extern bool CloseHandle(IntPtr h);
  [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)] static extern SafeFileHandle CreateFileW(string name, uint access, uint share, IntPtr security, uint disposition, uint flags, IntPtr template);
  [DllImport("kernel32.dll", SetLastError = true)] static extern uint ResumeThread(SafeHandle h);
  [DllImport("kernel32.dll", SetLastError = true)] static extern bool TerminateProcess(SafeHandle h, uint code);
  const uint CREATE_SUSPENDED = 0x4, CREATE_NO_WINDOW = 0x08000000, EXTENDED_STARTUPINFO_PRESENT = 0x80000;
  const int STARTF_USESTDHANDLES = 0x100;
  const uint DUPLICATE_SAME_ACCESS = 0x2, GENERIC_READ = 0x80000000, GENERIC_WRITE = 0x40000000, FILE_SHARE_READ = 0x1, FILE_SHARE_WRITE = 0x2, OPEN_EXISTING = 3;
  static readonly IntPtr PROC_THREAD_ATTRIBUTE_HANDLE_LIST = new IntPtr(0x20002);

  const uint PROCESS_QUERY_LIMITED_INFORMATION = 0x1000, SYNCHRONIZE = 0x00100000;
  const uint WAIT_OBJECT_0 = 0, WAIT_TIMEOUT = 0x102, WAIT_FAILED = 0xFFFFFFFF, GA_ROOT = 2, GW_HWNDPREV = 3;
  const int GWL_EXSTYLE = -20, WS_EX_TOPMOST = 0x8, DWMWA_CLOAKED = 14;
  public const uint WM_CLOSE = 0x10;
  const uint SWP_NOSIZE = 0x1, SWP_NOMOVE = 0x2, SWP_NOACTIVATE = 0x10, SWP_NOOWNERZORDER = 0x200;

  // ---------------------------------------------------------------- processos

  // Cria um processo SUSPENSO que não recebe nenhum handle do chamador, exceto
  // stdin/stdout/stderr explícitos:
  //   stdin  = NUL;
  //   stdout = stderr = "output" (arquivo aberto por quem chama), ou NUL se nulo.
  //
  // Por que não basta bInheritHandles = FALSE (versão anterior): sem
  // STARTF_USESTDHANDLES, o CreateProcess DUPLICA os handles padrão do chamador
  // no filho de console (subsistema CUI) mesmo com bInheritHandles = FALSE
  // (verificado no Windows 10 19045: um powershell.exe filho, sem
  // CREATE_NO_WINDOW, manteve aberto o pipe de stdout do chamador depois que o
  // chamador terminou; com CREATE_NO_WINDOW, não). Process.Start do .NET
  // Framework, por sua vez, sempre passa TRUE e o filho herdaria todo handle
  // herdável do chamador.
  //
  // Mecanismo (documentado, Windows Vista ou superior): STARTF_USESTDHANDLES
  // exige handles herdáveis e bInheritHandles = TRUE; para que SÓ esses handles
  // sejam herdados, a lista PROC_THREAD_ATTRIBUTE_HANDLE_LIST
  // (EXTENDED_STARTUPINFO_PRESENT) restringe a herança a eles. Os handles da
  // lista são DUPLICATAS herdáveis criadas aqui e fechadas logo depois do
  // CreateProcess: os handles de quem chama continuam não herdáveis. Risco
  // residual: outra thread deste processo que chame CreateProcess com
  // bInheritHandles = TRUE e SEM lista, entre a duplicação e o fechamento,
  // herdaria também essas duplicatas (NUL ou o arquivo de saída, nunca os pipes
  // do chamador). Os scripts da PoC não criam processos em paralelo.
  //
  // Ambiente e console são os do chamador (env = NULL; sem CREATE_NEW_CONSOLE).
  // O processo fica suspenso para que quem chama associe a ele um objeto Process
  // e confira a identidade antes de Resume. Em falha, nenhum processo é criado e
  // todos os recursos nativos alocados aqui são liberados (finally).
  public static PocCreatedProcess CreateSuspendedNoInherit(string path, string commandLine, string workDir, bool noWindow, SafeFileHandle output) {
    SafeFileHandle nulIn = null, nulOut = null;
    IntPtr dupIn = IntPtr.Zero, dupOut = IntPtr.Zero, list = IntPtr.Zero, handles = IntPtr.Zero;
    bool listInitialized = false;
    try {
      nulIn = OpenNul(GENERIC_READ);
      if (output == null) nulOut = OpenNul(GENERIC_WRITE);
      else if (output.IsInvalid || output.IsClosed) throw new ArgumentException("handle de saída inválido ou fechado");
      dupIn = DuplicateInheritable(nulIn);
      dupOut = DuplicateInheritable(output ?? nulOut);

      // Lista de atributos: 1ª chamada só informa o tamanho (falha esperada com
      // ERROR_INSUFFICIENT_BUFFER); a memória é liberada no finally.
      IntPtr size = IntPtr.Zero;
      InitializeProcThreadAttributeList(IntPtr.Zero, 1, 0, ref size);
      if (size == IntPtr.Zero) throw LastError("InitializeProcThreadAttributeList (tamanho)");
      list = Marshal.AllocHGlobal(size);
      if (!InitializeProcThreadAttributeList(list, 1, 0, ref size)) throw LastError("InitializeProcThreadAttributeList");
      listInitialized = true;
      // O vetor de handles precisa continuar válido até o CreateProcess (liberado no finally).
      handles = Marshal.AllocHGlobal(2 * IntPtr.Size);
      Marshal.WriteIntPtr(handles, 0, dupIn);
      Marshal.WriteIntPtr(handles, IntPtr.Size, dupOut);
      if (!UpdateProcThreadAttribute(list, 0, PROC_THREAD_ATTRIBUTE_HANDLE_LIST, handles, new IntPtr(2 * IntPtr.Size), IntPtr.Zero, IntPtr.Zero))
        throw LastError("UpdateProcThreadAttribute(PROC_THREAD_ATTRIBUTE_HANDLE_LIST)");

      var si = new STARTUPINFOEXW();
      si.StartupInfo.cb = Marshal.SizeOf(typeof(STARTUPINFOEXW));
      si.StartupInfo.dwFlags = STARTF_USESTDHANDLES;
      si.StartupInfo.hStdInput = dupIn; si.StartupInfo.hStdOutput = dupOut; si.StartupInfo.hStdError = dupOut;
      si.lpAttributeList = list;
      PROCESS_INFORMATION pi;
      uint flags = CREATE_SUSPENDED | EXTENDED_STARTUPINFO_PRESENT | (noWindow ? CREATE_NO_WINDOW : 0);
      // bInheritHandles = TRUE é exigido por STARTF_USESTDHANDLES; a lista acima
      // limita a herança às duas duplicatas.
      if (!CreateProcessW(path, new StringBuilder(commandLine), IntPtr.Zero, IntPtr.Zero, true, flags, IntPtr.Zero, workDir, ref si, out pi)) {
        int err = Marshal.GetLastWin32Error();
        throw new Win32Exception(err, "CreateProcess falhou para '" + path + "' (erro " + err + "): " + new Win32Exception(err).Message);
      }
      return new PocCreatedProcess { Pid = pi.dwProcessId, Process = new SafeProcessHandle(pi.hProcess, true), Thread = new SafeWaitHandle(pi.hThread, true) };
    } finally {
      if (listInitialized) DeleteProcThreadAttributeList(list);
      if (list != IntPtr.Zero) Marshal.FreeHGlobal(list);
      if (handles != IntPtr.Zero) Marshal.FreeHGlobal(handles);
      if (dupIn != IntPtr.Zero) CloseHandle(dupIn);
      if (dupOut != IntPtr.Zero) CloseHandle(dupOut);
      if (nulIn != null) nulIn.Dispose();
      if (nulOut != null) nulOut.Dispose();
    }
  }

  static Win32Exception LastError(string what) {
    int err = Marshal.GetLastWin32Error();
    return new Win32Exception(err, what + " falhou (erro " + err + "): " + new Win32Exception(err).Message);
  }

  static SafeFileHandle OpenNul(uint access) {
    SafeFileHandle h = CreateFileW("NUL", access, FILE_SHARE_READ | FILE_SHARE_WRITE, IntPtr.Zero, OPEN_EXISTING, 0, IntPtr.Zero);
    if (h.IsInvalid) { Win32Exception e = LastError("CreateFile(NUL)"); h.Dispose(); throw e; }
    return h;
  }

  // Duplicata HERDÁVEL de h, no próprio processo; quem chama fecha (CloseHandle).
  static IntPtr DuplicateInheritable(SafeHandle h) {
    IntPtr self = GetCurrentProcess(), dup;
    if (!DuplicateHandle(self, h, self, out dup, 0, true, DUPLICATE_SAME_ACCESS)) throw LastError("DuplicateHandle");
    return dup;
  }

  public static void Resume(PocCreatedProcess p) {
    if (ResumeThread(p.Thread) == 0xFFFFFFFF) {
      int err = Marshal.GetLastWin32Error();
      throw new Win32Exception(err, "ResumeThread falhou para o PID " + p.Pid + " (erro " + err + ")");
    }
  }

  // Encerra um processo criado por CreateSuspendedNoInherit que não pôde ser
  // associado (ainda suspenso: nunca executou). Usa o handle de CreateProcess,
  // cuja identidade é certa. Devolve 0 ou o código de erro do Windows.
  public static int TerminateCreated(PocCreatedProcess p) {
    return TerminateProcess(p.Process, 1) ? 0 : Math.Max(1, Marshal.GetLastWin32Error());
  }

  // Aguarda o término do processo do handle de CreateProcess por até ms
  // milissegundos (TerminateProcess é assíncrono). Verdadeiro = terminou;
  // falso = prazo esgotado. WAIT_FAILED lança exceção (nunca vira término).
  public static bool WaitCreatedExit(PocCreatedProcess p, uint ms) {
    uint r = WaitForSingleObject(p.Process, ms);
    int err = r == WAIT_FAILED ? Marshal.GetLastWin32Error() : 0;   // lido imediatamente
    return !InterpretWait(r, err);
  }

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

  // Horário de término (FILETIME UTC) lido do próprio handle. Só tem significado
  // depois que o processo terminou (IsRunning = falso); quem chama verifica antes.
  public static long GetExitTime(SafeHandle h) {
    long c, e, k, u;
    if (!GetProcessTimes(h, out c, out e, out k, out u)) throw new Win32Exception(Marshal.GetLastWin32Error(), "GetProcessTimes falhou");
    return e;
  }

  // Verdadeiro enquanto o processo do handle não tiver terminado; falso quando
  // terminou. Uma consulta que falha NUNCA é tratada como término: lança exceção
  // (ex.: handle sem SYNCHRONIZE, handle inválido). Handle fechado: o próprio
  // marshalling do SafeHandle lança ObjectDisposedException.
  public static bool IsRunning(SafeHandle h) {
    uint r = WaitForSingleObject(h, 0);
    int err = r == WAIT_FAILED ? Marshal.GetLastWin32Error() : 0;   // lido imediatamente
    return InterpretWait(r, err);
  }

  // Interpretação do resultado de WaitForSingleObject(processo, 0). Pública para
  // os testes simularem resultados que um handle de processo real não produz.
  public static bool InterpretWait(uint result, int lastError) {
    if (result == WAIT_TIMEOUT) return true;      // objeto não sinalizado: em execução
    if (result == WAIT_OBJECT_0) return false;    // sinalizado: o processo terminou
    if (result == WAIT_FAILED)
      throw new Win32Exception(lastError, "WaitForSingleObject falhou (WAIT_FAILED, erro " + lastError + "): " + new Win32Exception(lastError).Message);
    throw new InvalidOperationException(string.Format("WaitForSingleObject devolveu um resultado inesperado: 0x{0:X}", result));
  }

  // PID do processo representado pelo handle (vale também depois do término,
  // enquanto o handle estiver aberto). 0 = consulta falhou.
  public static int GetPid(SafeHandle h) { return GetProcessId(h); }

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
    var pids = new List<int>(ProcessTreeTimes(rootPid, rootCreation, snapshot, out uncertain).Keys); pids.Sort();
    return pids.ToArray();
  }

  // Mesma árvore, com o horário de criação lido para cada PID (long.MaxValue =
  // não lido, PID também listado em "uncertain"). Permite vincular depois um
  // handle ao MESMO processo que a árvore validou.
  public static Dictionary<int, long> ProcessTreeTimes(int rootPid, long rootCreation, PocProcessEntry[] snapshot, out string uncertain) {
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
    return created;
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
    RECT r; bool rectOk = GetWindowRect(h, out r);
    int cloaked = 0; bool cloakOk = DwmGetWindowAttribute(h, DWMWA_CLOAKED, out cloaked, 4) == 0;   // S_OK
    int ex = GetWindowLong(h, GWL_EXSTYLE);
    return new PocWindowInfo {
      Hwnd = hwnd, Pid = (int)pid, Title = title.ToString(), ClassName = cls.ToString(),
      Visible = IsWindowVisible(h), Cloaked = cloakOk && cloaked != 0, CloakKnown = cloakOk, Minimized = IsIconic(h),
      TopMost = (ex & WS_EX_TOPMOST) != 0, ExStyle = ex, RectKnown = rectOk, Left = r.L, Top = r.T, Right = r.R, Bottom = r.B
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

# Imagem de cada processo iniciado por Start-OwnedProcess, lida na criação do
# handle do Process (conferido contra o handle devolvido por CreateProcess). A chave vem do próprio
# handle (PID + horário de criação, que identificam um processo de forma única),
# nunca dos campos do registro, que são adulteráveis. Necessária porque, depois
# do término, QueryFullProcessImageName falha no handle (ERROR_GEN_FAILURE, 31;
# verificado no Windows 10 19045), enquanto GetProcessId e GetProcessTimes
# continuam respondendo.
$script:OwnedImage = @{}

# Processos próprios cujo término NÃO foi confirmado quando Start-OwnedProcess
# falhou antes de devolver o registro (ver Stop-CreatedProcess). Cada item
# mantém aberto o handle de CreateProcess (o PID não pode ser reutilizado) e é
# entregue à limpeza final (Get-UnconfirmedTermination,
# Resolve-UnconfirmedTermination).
$script:UnconfirmedTermination = New-Object System.Collections.Generic.List[object]

# Prazo para confirmar o término depois de TerminateProcess (assíncrono).
$script:CreatedExitTimeoutMs = 5000

function Set-PocLog([string]$Path) { $script:LogPath = $Path }

function Write-PocLog {
  param([ValidateSet('INFO', 'AVISO', 'ERRO')] [string]$Level, [string]$Message)
  $line = '[{0}] {1} {2}' -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss.fff'), $Level, $Message
  Write-Host $line
  if ($script:LogPath) { [IO.File]::AppendAllText($script:LogPath, $line + [Environment]::NewLine, [Text.UTF8Encoding]::new($false)) }
}

# Escreve diretamente no stderr do processo. Nunca lança (o próprio stderr pode
# estar fechado).
function Write-PocStderr([string]$Message) {
  try { [Console]::Error.WriteLine($Message) } catch { }
}

# Log usado DENTRO do tratamento de erros: uma falha ao gravar o log (ex.:
# run.log bloqueado) não pode interromper o descarte de recursos nem substituir
# a exceção original. A mensagem e a falha secundária vão para o stderr e a
# falha secundária é suprimida.
function Write-PocLogSafe([string]$Level, [string]$Message) {
  try { Write-PocLog $Level $Message }
  catch {
    $e = $_.Exception; if ($e.InnerException) { $e = $e.InnerException }
    Write-PocStderr ('[{0}] {1} {2} (falha ao gravar o log: {3})' -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss.fff'), $Level, $Message, $e.Message)
  }
}

# Remove caracteres de controle e limita o tamanho: títulos de janelas de outros
# processos são entradas não confiáveis.
function ConvertTo-SafeText([string]$Text, [int]$Max = 80) {
  if ($null -eq $Text) { return '' }
  $clean = -join ($Text.ToCharArray() | ForEach-Object { if ([char]::IsControl($_)) { '?' } else { $_ } })
  if ($clean.Length -gt $Max) { $clean.Substring(0, $Max) + '…' } else { $clean }
}

function Get-NormalizedPath([string]$Path) { [IO.Path]::GetFullPath($Path).TrimEnd('\') }

# TerminateProcess pelo handle de CreateProcess. Devolve 0 (aceito) ou o código
# de erro do Windows. Função separada para que os testes possam simular, no
# escopo do módulo, um TerminateProcess aceito sem efeito (timeout).
function Invoke-CreatedTermination([PocCreatedProcess]$Created) { [PocNative]::TerminateCreated($Created) }

function Get-NativeMessage($ErrorRecord) {
  $e = $ErrorRecord.Exception; if ($e.InnerException) { $e = $e.InnerException }
  $e.Message
}

<#
  Registra um processo próprio cujo término não foi confirmado (D1). Os dados
  de identidade são lidos do handle de CreateProcess, que fica ABERTO no
  registro (impede a reutilização do PID). A imagem também é guardada fora do
  registro ($script:OwnedImage, chave obtida do handle), como em
  Start-OwnedProcess: o registro é adulterável. Uma leitura que falha deixa o
  campo nulo; a limpeza final então não confirma a identidade (nunca o
  contrário). Não lança.
#>
function Register-UnconfirmedTermination([PocCreatedProcess]$Created, [string]$Label, [string]$Stage, [string]$Reason) {
  $creation = $null; $image = $null; $notes = @()
  try { $creation = [PocNative]::GetCreationTime($Created.Process) } catch { $notes += "horário de criação ilegível: $(Get-NativeMessage $_)" }
  try { $image = Get-NormalizedPath ([PocNative]::GetImagePath($Created.Process)) } catch { $notes += "imagem ilegível: $(Get-NativeMessage $_)" }
  if ($null -ne $creation -and $null -ne $image) { $script:OwnedImage["$($Created.Pid)/$creation"] = $image }
  $rec = [pscustomobject]@{
    Label = $Label; Pid = $Created.Pid; CreationTime = $creation; ImagePath = $image
    Reason = (@($Reason) + $notes) -join '; '; Stage = $Stage; RecordedAt = [DateTime]::UtcNow.ToString('o')
    TerminationUnconfirmed = $true
    # Mesma forma de um registro de Start-OwnedProcess para Get-OwnedProcessState;
    # o handle é o de CreateProcess (identidade certa).
    Process = [pscustomobject]@{ SafeHandle = $Created.Process }
    Created = $Created
  }
  $script:UnconfirmedTermination.Add($rec)
}

<#
  Encerra, pelo handle de CreateProcess, um processo próprio cujo registro não
  chegou a ser devolvido, e aguarda o término (até CreatedExitTimeoutMs).
  TerminateProcess falha (ERROR_ACCESS_DENIED) se o processo já terminou
  sozinho: quem decide é a espera. Devolve $true SOMENTE quando o término foi
  confirmado. Caso contrário (TerminateProcess recusado, prazo esgotado ou
  falha da espera), o processo é registrado (Register-UnconfirmedTermination)
  e entregue à limpeza final; quem chama NÃO pode fechar o handle de
  CreateProcess. Nunca lança: falhas de log vão para o stderr (Write-PocLogSafe).
#>
function Stop-CreatedProcess([PocCreatedProcess]$Created, [string]$Label, [bool]$Resumed) {
  $state = if ($Resumed) { 'retomado' } else { 'suspenso' }
  $err = $null; $reason = $null
  try {
    $err = Invoke-CreatedTermination $Created
    if ([PocNative]::WaitCreatedExit($Created, [uint32]$script:CreatedExitTimeoutMs)) {
      $how = if ($err) { "já havia terminado (TerminateProcess: erro $err); término confirmado" } else { 'encerrado' }
      Write-PocLogSafe AVISO "[$Label] processo $state PID $($Created.Pid) $how pelo handle de CreateProcess (falha antes de devolver o registro)"
      return $true
    }
    $tp = if ($err) { "TerminateProcess recusado (erro $err)" } else { 'TerminateProcess aceito' }
    $reason = "$tp; término não confirmado em $($script:CreatedExitTimeoutMs) ms"
  } catch {
    $tp = if ($null -eq $err) { 'TerminateProcess não concluído' } elseif ($err) { "TerminateProcess recusado (erro $err)" } else { 'TerminateProcess aceito' }
    $reason = "$tp; término não confirmado: falha na espera: $(Get-NativeMessage $_)"
  }
  Register-UnconfirmedTermination $Created $Label $state $reason
  Write-PocLogSafe ERRO "[$Label] processo $state PID $($Created.Pid): $reason; registrado para a limpeza final (handle de CreateProcess mantido aberto)"
  $false
}

# Registros de processos sem término confirmado (cópia da lista).
function Get-UnconfirmedTermination { $script:UnconfirmedTermination.ToArray() }

<#
  Limpeza final de um registro de Get-UnconfirmedTermination. A identidade é
  verificada antes de qualquer ação (Get-OwnedProcessState: PID, horário de
  criação e imagem conferidos contra o handle de CreateProcess mantido no
  registro), e o handle que será usado precisa ser o mesmo que foi verificado.
  Resultados (mesmos de run-baseline.ps1):
    'falha de identidade'        identidade não confirmada: nenhuma ação;
    'já encerrado'               identidade confirmada, processo encerrado;
    'encerrado na limpeza final' TerminateProcess agora e Exited CONFIRMADO depois;
    'falha'                      processo continua em execução.
  Nunca declara encerrado sem confirmação. Devolve @{ result; reason }.
#>
function Resolve-UnconfirmedTermination($Record) {
  $done = { param($result, $reason) [pscustomobject]@{ result = $result; reason = $reason } }
  $registered = try { "registrado: $($Record.Reason)" } catch { 'registro sem motivo' }
  $state = try { Get-OwnedProcessState $Record } catch { New-IdentityState Unconfirmed "estado não pôde ser verificado: $(Get-NativeMessage $_)" }
  if ($state.State -eq 'Running') {
    $same = try { [object]::ReferenceEquals($Record.Created.Process, $Record.Process.SafeHandle) } catch { $false }
    if (-not $same) { $state = New-IdentityState Unconfirmed 'o handle de CreateProcess do registro não é o handle verificado' }
  }
  if ($state.State -eq 'Unconfirmed') { return & $done 'falha de identidade' "nenhuma ação executada: $($state.Reason) ($registered)" }
  if ($state.State -eq 'Exited') { $Record.Created.Dispose(); return & $done 'já encerrado' "$($state.Reason) ($registered)" }
  # Running, com identidade confirmada imediatamente antes.
  $err = $null; $why = $null
  try {
    $err = Invoke-CreatedTermination $Record.Created
    [void][PocNative]::WaitCreatedExit($Record.Created, [uint32]$script:CreatedExitTimeoutMs)
  } catch { $why = "falha na espera: $(Get-NativeMessage $_)" }
  $tp = if ($null -eq $err) { 'TerminateProcess não concluído' } elseif ($err) { "TerminateProcess recusado (erro $err)" } else { 'TerminateProcess aceito' }
  $after = try { Get-OwnedProcessState $Record } catch { New-IdentityState Unconfirmed "estado não pôde ser verificado: $(Get-NativeMessage $_)" }
  if ($after.State -eq 'Unconfirmed') { return & $done 'falha de identidade' "$($after.Reason) depois do encerramento ($tp) ($registered)" }
  if ($after.State -eq 'Exited') { $Record.Created.Dispose(); return & $done 'encerrado na limpeza final' "método: $tp pelo handle de CreateProcess; término confirmado ($registered)" }
  & $done 'falha' ("processo $($Record.Pid) continua em execução após a limpeza final ($tp; $($script:CreatedExitTimeoutMs) ms$(if ($why) { "; $why" })) ($registered)")
}

# Aspas para CreateProcess (regras do CommandLineToArgvW).
function ConvertTo-CommandLineArg([string]$Arg) {
  if ($Arg -ne '' -and $Arg -notmatch '[\s"]') { return $Arg }
  '"' + ($Arg -replace '(\\*)"', '$1$1\"' -replace '(\\+)$', '$1$1') + '"'
}

<#
  Inicia um processo e registra sua identidade.
  Handles: o processo não recebe nenhum handle do chamador (ver
  CreateSuspendedNoInherit). stdin é NUL; stdout e stderr vão para -OutputPath
  (arquivo novo, criado aqui; nunca sobrescrito) ou, sem ele, para NUL. Assim
  nenhum processo próprio, nem mesmo um filho de console que compartilha o
  console do chamador, mantém abertos os pipes de stdout/stderr do chamador; um
  processo remanescente não impede quem lê a saída deste script de receber o
  fim dos fluxos. -OutputPath preserva tudo o que o filho escreve no console
  (inclusive erros anteriores a qualquer log próprio dele).
  O processo é criado suspenso; o objeto Process é associado ao PID enquanto o
  handle de CreateProcess está aberto (o PID não pode ser reutilizado) e o
  handle do Process é conferido contra o de CreateProcess (PID e horário de
  criação) antes de retomar a execução. Daí em diante, a identidade é a mesma
  de antes: o handle mantido pelo Process.
  Falha antes de devolver o registro (antes ou depois de retomar, inclusive no
  log inicial "iniciado"): o processo é encerrado pelo handle de
  CreateProcess, o término é aguardado (até 5 s), o objeto Process e os
  handles de CreateProcess são liberados e a exceção original é propagada com
  o seu tipo. Sem término confirmado, o handle de processo de CreateProcess
  fica aberto num registro entregue à limpeza final
  (Get-UnconfirmedTermination). Falhas de log ou de limpeza nesse tratamento
  vão para o stderr e são suprimidas. -TestHook (somente testes) é chamado com
  ('antes-de-retomar' | 'depois-de-retomar', Process, PocCreatedProcess) para
  simular falhas.
#>
function Start-OwnedProcess {
  param(
    [Parameter(Mandatory)] [string]$FilePath,
    [string[]]$ArgumentList = @(),
    [Parameter(Mandatory)] [string]$Label,
    [switch]$NoWindow,
    [string]$OutputPath,
    [scriptblock]$TestHook
  )
  $path = Get-NormalizedPath $FilePath
  if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { throw "Executável não encontrado: $path" }
  $cmdLine = (@($path) + @($ArgumentList) | ForEach-Object { ConvertTo-CommandLineArg $_ }) -join ' '
  $out = $null
  if ($OutputPath) {
    $outPath = [IO.Path]::GetFullPath($OutputPath)
    # FileShare.ReadWrite: quem chama pode ler o arquivo enquanto o filho escreve.
    try { $out = [IO.File]::Open($outPath, [IO.FileMode]::CreateNew, [IO.FileAccess]::Write, [IO.FileShare]::ReadWrite) }
    catch { $e = $_.Exception; if ($e.InnerException) { $e = $e.InnerException }; throw "[$Label] arquivo de saída não pôde ser criado (nunca é sobrescrito): ${outPath}: $($e.Message)" }
  }
  # O filho recebe uma duplicata do handle do arquivo; a cópia deste processo é fechada em seguida.
  try { $created = [PocNative]::CreateSuspendedNoInherit($path, $cmdLine, (Split-Path $path), [bool]$NoWindow, $(if ($out) { $out.SafeFileHandle } else { $null })) }
  finally { if ($out) { $out.Dispose() } }
  $p = $null; $resumed = $false; $keepCreated = $false
  try {
    $p = [Diagnostics.Process]::GetProcessById($created.Pid)
    $handle = $p.SafeHandle   # aberto agora, com o processo suspenso; o Process o mantém
    if ([PocNative]::GetPid($handle) -ne $created.Pid -or [PocNative]::GetCreationTime($handle) -ne [PocNative]::GetCreationTime($created.Process)) {
      throw [PocIdentityException]::new("[$Label] o handle do Process não corresponde ao processo criado (PID $($created.Pid))")
    }
    if ($TestHook) { & $TestHook 'antes-de-retomar' $p $created }
    [PocNative]::Resume($created); $resumed = $true
    if ($TestHook) { & $TestHook 'depois-de-retomar' $p $created }
    if ([PocNative]::GetPid($handle) -ne $p.Id) {
      # Não deveria acontecer: Process.Id e o handle vêm do mesmo CreateProcess.
      throw [PocIdentityException]::new("[$Label] PID $($p.Id) não corresponde ao handle devolvido por CreateProcess")
    }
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
    # O log inicial faz parte da criação (D2): se falhar, o registro não é
    # devolvido e o processo é encerrado como em qualquer outra falha.
    Write-PocLog INFO "[$Label] iniciado: PID $($rec.Pid), criação $([DateTime]::FromFileTimeUtc($rec.CreationTime).ToString('o'))"
  } catch {
    # Nenhum registro foi devolvido: ninguém mais pode encerrar este processo nem
    # descartar este Process. Suspenso ou já retomado, o processo é encerrado
    # pelo handle de CreateProcess (identidade certa) e o término é aguardado;
    # os handles são liberados agora, não quando o coletor de lixo finalizar os
    # objetos. Sem término confirmado (D1), o processo fica registrado para a
    # limpeza final, com o handle de CreateProcess aberto.
    # D3: nenhuma falha secundária (log, encerramento, Dispose) interrompe estes
    # passos ou substitui a exceção original: vão para o stderr e são suprimidas.
    $failure = $_
    Write-PocLogSafe AVISO "[$Label] falha antes de devolver o registro (processo $(if ($resumed) { 'retomado' } else { 'suspenso' })): $(Get-NativeMessage $failure)"
    try { $keepCreated = -not (Stop-CreatedProcess -Created $created -Label $Label -Resumed $resumed) }
    catch {
      # Não deveria acontecer (Stop-CreatedProcess não lança). Conservador: o
      # término não foi confirmado; o processo é registrado se ainda não estiver.
      $why = "encerramento falhou de forma inesperada: $(Get-NativeMessage $_)"
      Write-PocStderr "[$Label] PID $($created.Pid): $why"
      $keepCreated = $true
      try {
        if (-not @($script:UnconfirmedTermination | Where-Object { [object]::ReferenceEquals($_.Created, $created) }).Count) {
          Register-UnconfirmedTermination $created $Label $(if ($resumed) { 'retomado' } else { 'suspenso' }) $why
        }
      } catch { Write-PocStderr "[$Label] registro do PID $($created.Pid) para a limpeza final falhou: $(Get-NativeMessage $_)" }
    }
    if ($null -ne $p) {
      try { $p.Dispose() } catch { Write-PocStderr "[$Label] Dispose do Process falhou: $(Get-NativeMessage $_)" }
    }
    throw $failure
  } finally {
    # Com término não confirmado, o handle de processo pertence ao registro pendente.
    if ($keepCreated) { $created.Thread.Dispose() } else { $created.Dispose() }
  }
  $script:OwnedImage["$($rec.Pid)/$($rec.CreationTime)"] = $rec.ImagePath
  $rec
}

function New-IdentityState([string]$State, [string]$Reason) { [pscustomobject]@{ State = $State; Reason = $Reason } }

<#
  Estado do processo registrado:
    Running     identidade confirmada e processo em execução;
    Exited      identidade confirmada pelo handle, mas o processo terminou;
    Unconfirmed identidade não confirmada (registro ausente/adulterado, PID do
                registro diferente do PID do handle, horário de criação ou
                imagem diferentes, evidência indisponível, consulta impossível).
  Prioridade: TODA a identidade é verificada antes do estado de execução, para
  que uma falha de identidade nunca seja relatada como encerramento:
    1. PID do registro = PID do handle (GetProcessId);
    2. horário de criação do registro = do handle (GetProcessTimes);
    3. imagem do registro = imagem lida do mesmo handle na criação
       ($script:OwnedImage, chave obtida do handle); sem essa evidência, a
       identidade não é confirmada;
    4. só então: processo encerrado -> Exited; em execução, a imagem atual lida
       do handle também precisa coincidir -> Running.
  Depois do término, a imagem não pode ser relida (QueryFullProcessImageName
  falha); a confirmação usa a imagem registrada na criação, vinculada ao mesmo
  handle, que impede a reutilização do PID enquanto estiver aberto.
  O estado de execução vem de WaitForSingleObject (IsRunning): WAIT_OBJECT_0 =
  encerrado, WAIT_TIMEOUT = em execução; WAIT_FAILED ou resultado inesperado
  lançam exceção e resultam em Unconfirmed (nunca em Exited).
#>
function Get-OwnedProcessState($Owner) {
  if ($null -eq $Owner -or $null -eq $Owner.Process) { return New-IdentityState Unconfirmed 'registro de processo ausente' }
  $recordedPid = 0
  try { $recordedPid = [int]$Owner.Pid } catch { return New-IdentityState Unconfirmed "PID registrado inválido: '$($Owner.Pid)'" }
  if ($recordedPid -le 0) { return New-IdentityState Unconfirmed "PID registrado inválido: $recordedPid" }
  try {
    $h = $Owner.Process.SafeHandle
    if ($h.IsInvalid -or $h.IsClosed) { return New-IdentityState Unconfirmed 'handle do processo inválido' }
    $handlePid = [PocNative]::GetPid($h)
    if ($handlePid -le 0) { return New-IdentityState Unconfirmed "GetProcessId falhou para o handle do PID $recordedPid" }
    if ($handlePid -ne $recordedPid) { return New-IdentityState Unconfirmed "PID registrado $recordedPid não corresponde ao PID $handlePid do handle" }
    $creation = [PocNative]::GetCreationTime($h)
    if ($creation -ne $Owner.CreationTime) { return New-IdentityState Unconfirmed "horário de criação do PID $recordedPid diferente do registrado" }
    $trustedImage = $script:OwnedImage["$handlePid/$creation"]
    if ($null -eq $trustedImage) { return New-IdentityState Unconfirmed "evidência de identidade indisponível: o PID $recordedPid não foi iniciado por Start-OwnedProcess nesta sessão" }
    if (-not [string]::Equals([string]$Owner.ImagePath, $trustedImage, [StringComparison]::Ordinal)) { return New-IdentityState Unconfirmed "imagem do PID $recordedPid diferente da registrada" }
    if (-not [PocNative]::IsRunning($h)) {
      $code = try { $Owner.Process.ExitCode } catch { '?' }
      return New-IdentityState Exited "processo $recordedPid encerrado (código $code)"
    }
    if (-not [string]::Equals((Get-NormalizedPath ([PocNative]::GetImagePath($h))), $trustedImage, [StringComparison]::Ordinal)) { return New-IdentityState Unconfirmed "imagem atual do PID $recordedPid diferente da registrada na criação" }
  } catch {
    $e = $_.Exception; if ($e.InnerException) { $e = $e.InnerException }   # exceção do método nativo, sem o invólucro do PowerShell
    return New-IdentityState Unconfirmed "não foi possível consultar o processo ${recordedPid}: $($e.Message)"
  }
  New-IdentityState Running $null
}

# $null quando o processo registrado ainda é o mesmo e está em execução;
# caso contrário, o motivo.
function Test-OwnedProcess($Owner) {
  $s = Get-OwnedProcessState $Owner
  if ($s.State -eq 'Running') { $null } else { $s.Reason }
}

function Get-RecordLabel($Record) { if ($null -ne $Record -and $Record.PSObject.Properties['Label']) { $Record.Label } else { '?' } }

# Lança PocProcessExitedException (processo terminou) ou PocIdentityException
# (identidade não confirmada) conforme o estado.
function Assert-IdentityState($State, [string]$Label, [string]$Context) {
  if ($State.State -eq 'Running') { return }
  $msg = "[$Label] ${Context}: $($State.Reason)"
  if ($State.State -eq 'Exited') { throw [PocProcessExitedException]::new($msg) }
  throw [PocIdentityException]::new($msg)
}

function Assert-OwnedProcess($Owner, [string]$Context = 'processo') {
  Assert-IdentityState (Get-OwnedProcessState $Owner) (Get-RecordLabel $Owner) $Context
}

<#
  Confirma uma candidata encontrada pela enumeração. Entre a enumeração e esta
  leitura a janela pode ter mudado: todos os critérios são verificados de novo
  (proprietário, título exato, visibilidade, nível superior), o processo é
  revalidado DEPOIS da leitura (vincula o PID lido ao handle) e uma segunda
  leitura precisa coincidir com a primeira. Retorna @{ Window; State; Reason }:
  State = Running (confirmada), Rejected (candidata descartada; o processo
  continua válido) ou o estado do processo (Exited/Unconfirmed).
#>
function Confirm-WindowCandidate($Owner, [string]$Title, [long]$Hwnd) {
  $reject = { param($r) [pscustomobject]@{ Window = $null; State = 'Rejected'; Reason = ('HWND 0x{0:X}: {1}' -f $Hwnd, $r) } }
  $info = [PocNative]::Describe($Hwnd)
  if ($null -eq $info) { return & $reject 'destruída durante a descoberta' }
  if ($info.Pid -ne $Owner.Pid) { return & $reject "pertence ao PID $($info.Pid), esperado $($Owner.Pid)" }
  if (-not [string]::Equals($info.Title, $Title, [StringComparison]::Ordinal)) { return & $reject 'título diferente do solicitado' }
  if (-not $info.Visible) { return & $reject 'não está visível' }
  if (-not [PocNative]::IsTopLevel($Hwnd)) { return & $reject 'não é de nível superior' }
  $p = Get-OwnedProcessState $Owner
  if ($p.State -ne 'Running') { return [pscustomobject]@{ Window = $null; State = $p.State; Reason = $p.Reason } }
  $again = [PocNative]::Describe($Hwnd)
  if ($null -eq $again -or $again.Pid -ne $info.Pid -or -not $again.Visible -or
      -not [string]::Equals($again.Title, $info.Title, [StringComparison]::Ordinal) -or
      -not [string]::Equals($again.ClassName, $info.ClassName, [StringComparison]::Ordinal) -or
      -not [PocNative]::IsTopLevel($Hwnd)) {
    return & $reject 'mudou durante a descoberta (leituras divergentes)'
  }
  $win = [pscustomobject]@{ Label = "$($Owner.Label)/$Title"; Owner = $Owner; Hwnd = $Hwnd; Title = $info.Title; ClassName = $info.ClassName }
  [pscustomobject]@{ Window = $win; State = 'Running'; Reason = $null }
}

<#
  Procura a janela de nível superior, visível, do processo registrado com o
  título exato. Aguarda até TimeoutSec (a janela pode ainda não existir).
  Ambiguidade ou identidade não confirmada lançam PocIdentityException;
  término do processo lança PocProcessExitedException. Uma candidata que muda
  durante a descoberta é descartada (nunca registrada); a busca continua até o
  prazo. -TestHookBeforeConfirm (somente testes) é chamado com o HWND entre a
  enumeração e a confirmação, para simular mudanças nesse intervalo.
#>
function Find-OwnedWindow {
  param([Parameter(Mandatory)] $Owner, [Parameter(Mandatory)] [string]$Title, [double]$TimeoutSec = 20, [scriptblock]$TestHookBeforeConfirm)
  $deadline = [DateTime]::UtcNow.AddSeconds($TimeoutSec)
  $label = Get-RecordLabel $Owner
  $lastReason = $null
  while ($true) {
    Assert-OwnedProcess $Owner "janela '$Title'"
    $found = @([PocNative]::FindTopLevel($Owner.Pid, $Title))
    if ($found.Count -gt 1) {
      throw [PocIdentityException]::new("[$label] $($found.Count) janelas com o título '$Title' no PID $($Owner.Pid): identidade ambígua")
    }
    if ($found.Count -eq 1) {
      if ($TestHookBeforeConfirm) { & $TestHookBeforeConfirm $found[0] }
      $c = Confirm-WindowCandidate $Owner $Title $found[0]
      if ($c.Window) {
        Write-PocLog INFO ("[{0}] janela confirmada: HWND 0x{1:X}, PID {2}, classe '{3}'" -f $label, $c.Window.Hwnd, $Owner.Pid, (ConvertTo-SafeText $c.Window.ClassName))
        return $c.Window
      }
      if ($c.State -ne 'Rejected') { Assert-IdentityState $c $label "janela '$Title'" }   # processo encerrado/não confirmado
      $lastReason = $c.Reason
      Write-PocLog AVISO "[$label] candidata descartada: $($c.Reason)"
    }
    if ([DateTime]::UtcNow -ge $deadline) {
      $why = if ($lastReason) { " (última candidata descartada: $lastReason)" } else { '' }
      throw [PocIdentityException]::new("[$label] janela '$Title' do PID $($Owner.Pid) não encontrada/confirmada em ${TimeoutSec}s$why")
    }
    Start-Sleep -Milliseconds 250
  }
}

# Verdadeiro se o processo registrado (identidade confirmada) não possui janela
# visível com o título.
function Test-NoOwnedWindow($Owner, [string]$Title) {
  Assert-OwnedProcess $Owner "verificação de ausência da janela '$Title'"
  @([PocNative]::FindTopLevel($Owner.Pid, $Title)).Count -eq 0
}

# Estado da janela registrada (mesmos valores de Get-OwnedProcessState).
function Get-WindowIdentityState($Window) {
  if ($null -eq $Window) { return New-IdentityState Unconfirmed 'registro de janela ausente' }
  $p = Get-OwnedProcessState $Window.Owner
  if ($p.State -ne 'Running') { return $p }
  if (-not [PocNative]::IsTopLevel($Window.Hwnd)) { return New-IdentityState Unconfirmed ('HWND 0x{0:X} não existe mais ou não é de nível superior' -f $Window.Hwnd) }
  $info = [PocNative]::Describe($Window.Hwnd)
  if ($null -eq $info) { return New-IdentityState Unconfirmed ('HWND 0x{0:X} destruído' -f $Window.Hwnd) }
  if ($info.Pid -ne $Window.Owner.Pid) { return New-IdentityState Unconfirmed ('HWND 0x{0:X} pertence ao PID {1}, esperado {2}' -f $Window.Hwnd, $info.Pid, $Window.Owner.Pid) }
  if (-not [string]::Equals($info.Title, $Window.Title, [StringComparison]::Ordinal)) { return New-IdentityState Unconfirmed ('título do HWND 0x{0:X} mudou' -f $Window.Hwnd) }
  if (-not [string]::Equals($info.ClassName, $Window.ClassName, [StringComparison]::Ordinal)) { return New-IdentityState Unconfirmed ('classe do HWND 0x{0:X} mudou' -f $Window.Hwnd) }
  New-IdentityState Running $null
}

# $null quando a janela registrada continua sendo a mesma; caso contrário, o motivo.
function Test-WindowIdentity($Window) {
  $s = Get-WindowIdentityState $Window
  if ($s.State -eq 'Running') { $null } else { $s.Reason }
}

function Assert-WindowIdentity($Window) {
  Assert-IdentityState (Get-WindowIdentityState $Window) (Get-RecordLabel $Window) 'revalidação da janela'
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
# Estado de execução pelo handle do registro (IsRunning). Uma consulta que falha
# vira PocIdentityException: o estado não pode ser confirmado e nenhuma ação
# destrutiva é feita sobre o processo.
function Test-HandleRunning($Owner) {
  try { [PocNative]::IsRunning($Owner.Process.SafeHandle) }
  catch {
    $e = $_.Exception; if ($e.InnerException) { $e = $e.InnerException }
    throw [PocIdentityException]::new("[$(Get-RecordLabel $Owner)] estado do processo $($Owner.Pid) não pôde ser consultado: $($e.Message)")
  }
}

function Stop-OwnedProcess {
  param($Owner, [string]$MainTitle = '')
  if ($null -eq $Owner) { return }
  # Nada é feito sobre um registro cuja identidade não pode ser confirmada.
  $state = Get-OwnedProcessState $Owner
  if ($state.State -eq 'Unconfirmed') { throw [PocIdentityException]::new("[$(Get-RecordLabel $Owner)] encerramento cancelado: $($state.Reason)") }
  $p = $Owner.Process
  $result = [ordered]@{ label = $Owner.Label; pid = $Owner.Pid; method = 'já encerrado'; exitCode = $null; leftover = @() }
  $tree = @()
  if (Test-HandleRunning $Owner) {
    $tree = @(Get-ProcessTreePids $Owner)
    if ($MainTitle) {
      for ($i = 1; $i -le 3 -and (Test-HandleRunning $Owner); $i++) {
        $found = @([PocNative]::FindTopLevel($Owner.Pid, $MainTitle))
        if ($found.Count -ne 1) {
          Write-PocLog AVISO "[$($Owner.Label)] tentativa ${i}: $($found.Count) janelas '$MainTitle'; WM_CLOSE não enviado"
          break
        }
        try {
          $win = Find-OwnedWindow -Owner $Owner -Title $MainTitle -TimeoutSec 0
          if (Close-OwnedWindow -Window $win -TimeoutSec 5) { $result.method = 'WM_CLOSE' }
        } catch [PocProcessExitedException] {
          # O processo terminou entre a busca e a validação: não é erro.
        } catch [PocIdentityException] {
          # A janela pode ter sido destruída porque o processo está terminando.
          if (Test-HandleRunning $Owner) { throw }
        }
        [void]$p.WaitForExit(5000)
      }
    }
    if (Test-HandleRunning $Owner) {
      # Revalidação imediatamente antes do Kill (no handle próprio).
      $state = Get-OwnedProcessState $Owner
      if ($state.State -eq 'Unconfirmed') { throw [PocIdentityException]::new("[$($Owner.Label)] encerramento forçado cancelado: $($state.Reason)") }
      if ($state.State -eq 'Running') {
        Write-PocLog AVISO "[$($Owner.Label)] não encerrou com WM_CLOSE; Kill() no handle do PID $($Owner.Pid)"
        $p.Kill()
        $result.method = 'Kill (handle próprio)'
      }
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

<#
  Identidade dos descendentes do app durante a coleta (measure.ps1).

  Update-TreeHandle: para cada PID da árvore ainda sem registro, abre um handle
  próprio e confere que o horário de criação lido do handle é o mesmo que a
  árvore validou ($Times, de ProcessTreeTimes). Enquanto o handle estiver
  aberto, o Windows não reutiliza o PID; depois do término, o handle ainda
  informa PID, criação e término. Falhas viram um motivo (texto) no registro:
  a identidade daquele PID não poderá ser confirmada depois.

  Get-DepartedIdentity: para cada PID que estava na árvore da amostra anterior e
  não está na atual, devolve $true quando o handle comprova que é o mesmo
  processo validado na árvore e que ele existiu durante o intervalo medido (em
  execução, ou encerrado depois do início do intervalo); caso contrário, o
  motivo. Nada aqui é monitoramento contínuo: os handles são abertos e
  consultados apenas nos instantes de amostragem.
#>
function Update-TreeHandle([hashtable]$Registry, [Collections.IDictionary]$Times, [int]$AppPid) {
  foreach ($procId in @($Times.Keys)) {
    if ($procId -eq $AppPid -or $Registry.ContainsKey($procId)) { continue }
    $expected = [long]$Times[$procId]
    if ($expected -eq [long]::MaxValue) { $Registry[$procId] = "horário de criação do PID $procId não lido ao entrar na árvore"; continue }
    $h = $null
    try {
      $h = [PocNative]::OpenForQuery($procId)
      $actual = [PocNative]::GetCreationTime($h)
      if ($actual -ne $expected) {
        $Registry[$procId] = "PID $procId reutilizado antes da abertura do handle (criação $actual, árvore $expected)"
        $h.Dispose()
      } else {
        $Registry[$procId] = [pscustomobject]@{ Handle = $h; CreationTime = $actual }
      }
    } catch {
      if ($null -ne $h) { $h.Dispose() }
      $Registry[$procId] = "handle do PID $procId indisponível: $($_.Exception.Message)"
    }
  }
}

function Get-DepartedIdentity {
  param(
    [Parameter(Mandatory)] [hashtable]$Registry, [int[]]$PreviousTree = @(), [int[]]$Tree = @(),
    [Parameter(Mandatory)] [int]$AppPid, [Parameter(Mandatory)] [long]$IntervalStartFileTime
  )
  $now = @{}; foreach ($p in @($Tree)) { $now[$p] = $true }
  $result = @{}
  foreach ($procId in @($PreviousTree)) {
    if ($procId -eq $AppPid -or $now.ContainsKey($procId)) { continue }
    $e = $Registry[$procId]
    if ($null -eq $e) { $result[$procId] = "evidência de identidade indisponível para o PID $procId"; continue }
    if ($e -is [string]) { $result[$procId] = $e; continue }
    try {
      $h = $e.Handle
      if ($h.IsInvalid -or $h.IsClosed) { $result[$procId] = "handle do PID $procId inválido"; continue }
      if ([PocNative]::GetPid($h) -ne $procId) { $result[$procId] = "handle não corresponde ao PID $procId"; continue }
      if ([PocNative]::GetCreationTime($h) -ne $e.CreationTime) { $result[$procId] = "horário de criação do PID $procId diferente do registrado ao entrar na árvore"; continue }
      if ([PocNative]::IsRunning($h)) { $result[$procId] = $true; continue }
      $exit = [PocNative]::GetExitTime($h)
      if ($exit -le $IntervalStartFileTime) { $result[$procId] = "PID $procId encerrado antes do início do intervalo medido"; continue }
      $result[$procId] = $true
    } catch {
      $result[$procId] = "identidade do PID $procId não verificada: $($_.Exception.Message)"
    }
  }
  $result
}

function Close-TreeHandle([hashtable]$Registry) {
  foreach ($e in @($Registry.Values)) { if ($e -isnot [string] -and $null -ne $e) { $e.Handle.Dispose() } }
  $Registry.Clear()
}

function Test-RectOverlap($a, $b) {
  $a.Left -lt $b.Right -and $b.Left -lt $a.Right -and $a.Top -lt $b.Bottom -and $b.Top -lt $a.Bottom
}

# Verdadeiro se o retângulo $inner está inteiramente dentro de $outer.
function Test-RectContains($outer, $inner) {
  $inner.Left -ge $outer.Left -and $inner.Top -ge $outer.Top -and $inner.Right -le $outer.Right -and $inner.Bottom -le $outer.Bottom
}

function Format-Rect($r) { '({0},{1})-({2},{3})' -f $r.Left, $r.Top, $r.Right, $r.Bottom }

<#
  Verifica a disposição planejada, sem alterar nada. $Stack lista as janelas
  de baixo para cima; a segunda é o fundo de referência (ex.: fundo animado).

    1. Identidade de todas as janelas da pilha (falha = exceção, sem repetição).
    2. Cada janela da pilha: visível, não minimizada, não oculta pelo DWM
       (cloaking com estado conhecido) e com retângulo conhecido e não vazio.
    3. Ordem Z observada: cada janela acima da anterior (GW_HWNDPREV).
    4. Geometria necessária: com 3 ou mais janelas, a de topo precisa estar
       inteiramente contida no fundo (tudo o que fica atrás dela é o fundo).
    5. Obstruções: qualquer janela fora da pilha, acima do fundo, que possa
       cobri-lo. WS_EX_TRANSPARENT NÃO é tratado como transparência visual (só
       altera o hit-testing e a ordem de pintura); estilos em camadas também
       não. São ignoradas apenas janelas comprovadamente fora da tela:
       destruídas, invisíveis, minimizadas, ocultas pelo DWM (estado conhecido)
       ou com retângulo vazio. Estado de cloaking ou retângulo desconhecidos
       contam como obstrução (conservador).

  Retorna @{ Ok; Reasons; Obstructions }. Obstructions identifica cada janela
  (HWND, PID, classe, estilo estendido, retângulo, incerta).
#>
function Test-ZOrder([object[]]$Stack) {
  $reasons = New-Object System.Collections.Generic.List[string]
  $obstructions = New-Object System.Collections.Generic.List[object]
  foreach ($w in $Stack) { Assert-WindowIdentity $w }
  $info = @{}
  foreach ($w in $Stack) {
    $i = [PocNative]::Describe($w.Hwnd)
    if ($null -eq $i) { throw [PocIdentityException]::new("[$($w.Label)] janela destruída durante a verificação da ordem Z") }
    $info[$w.Hwnd] = $i
    if (-not $i.Visible) { $reasons.Add("'$($w.Label)' não está visível") }
    if ($i.Minimized) { $reasons.Add("'$($w.Label)' está minimizada") }
    if (-not $i.CloakKnown) { $reasons.Add("estado de ocultação pelo DWM (cloaking) de '$($w.Label)' desconhecido") }
    elseif ($i.Cloaked) { $reasons.Add("'$($w.Label)' está oculta pelo DWM (cloaked)") }
    if (-not $i.RectKnown -or $i.Right -le $i.Left -or $i.Bottom -le $i.Top) { $reasons.Add("retângulo de '$($w.Label)' indisponível ou vazio") }
  }
  for ($k = 1; $k -lt $Stack.Count; $k++) {
    $above = @([PocNative]::WindowsAbove($Stack[$k - 1].Hwnd, 10000))
    if ($above -notcontains $Stack[$k].Hwnd) { $reasons.Add("'$($Stack[$k].Label)' não está acima de '$($Stack[$k - 1].Label)'") }
  }
  $ref = if ($Stack.Count -ge 2) { $Stack[1] } else { $Stack[0] }
  $refInfo = $info[$ref.Hwnd]
  if ($Stack.Count -ge 3) {
    $topInfo = $info[$Stack[-1].Hwnd]
    if (-not (Test-RectContains $refInfo $topInfo)) {
      $reasons.Add("'$($Stack[-1].Label)' $(Format-Rect $topInfo) não está inteiramente sobre '$($ref.Label)' $(Format-Rect $refInfo)")
    }
  }
  $mine = @($Stack | ForEach-Object { $_.Hwnd })
  foreach ($h in [PocNative]::WindowsAbove($ref.Hwnd, 10000)) {
    if ($mine -contains $h) { continue }
    $o = [PocNative]::Describe($h)
    if ($null -eq $o -or -not $o.Visible -or $o.Minimized) { continue }
    if ($o.CloakKnown -and $o.Cloaked) { continue }
    if ($o.RectKnown -and ($o.Right -le $o.Left -or $o.Bottom -le $o.Top)) { continue }
    $uncertain = -not $o.CloakKnown -or -not $o.RectKnown
    if (-not $uncertain -and -not (Test-RectOverlap $o $refInfo)) { continue }
    $obstructions.Add([pscustomobject]@{
      Hwnd = $o.Hwnd; Pid = $o.Pid; ClassName = (ConvertTo-SafeText $o.ClassName); ExStyle = $o.ExStyle
      Rect = (Format-Rect $o); Uncertain = $uncertain
    })
    $kind = if ($uncertain) { 'pode cobrir (estado desconhecido)' } else { 'cobre' }
    $reasons.Add(('janela fora da pilha {0} o fundo: HWND 0x{1:X}, PID {2}, classe ''{3}'', estilo estendido 0x{4:X8}, retângulo {5}' -f $kind, $o.Hwnd, $o.Pid, (ConvertTo-SafeText $o.ClassName), $o.ExStyle, (Format-Rect $o)))
  }
  [pscustomobject]@{ Ok = ($reasons.Count -eq 0); Reasons = $reasons.ToArray(); Obstructions = $obstructions.ToArray() }
}

# Revalida os operandos imediatamente antes de uma operação nativa e a executa.
# -TestHook (somente testes) é chamado antes da revalidação com (operação, tentativa).
function Invoke-ValidatedOperation([string]$Operation, [int]$Attempt, [object[]]$Operands, [scriptblock]$TestHook, [scriptblock]$Call) {
  if ($TestHook) { & $TestHook $Operation $Attempt }
  foreach ($w in $Operands) { Assert-WindowIdentity $w }
  & $Call
}

<#
  Solicita a ordem Z planejada e verifica o resultado. A janela de topo da
  pilha é ativada (SetForegroundWindow, sem simular teclado) e trazida ao topo;
  as demais, inclusive a base, são encaixadas logo abaixo da seguinte.
  Os operandos de cada chamada (Activate, RaiseNoActivate, PlaceBelow) são
  revalidados imediatamente antes dela. Até MaxAttempts tentativas TOTAIS
  (máximo 3) com DelayMs entre elas. Falha de identidade ou término de
  processo não são repetidos: a exceção é propagada imediatamente.
  Retorna a lista de tentativas; lança PocZOrderException se não confirmar.
#>
function Set-VerifiedZOrder {
  param([Parameter(Mandatory)] [object[]]$Stack, [ValidateRange(1, 3)] [int]$MaxAttempts = 3, [ValidateRange(0, 5000)] [int]$DelayMs = 500, [scriptblock]$TestHook)
  $attempts = New-Object System.Collections.Generic.List[object]
  $top = $Stack[-1]
  for ($n = 1; $n -le $MaxAttempts; $n++) {
    $errors = @()
    foreach ($w in $Stack) { Assert-WindowIdentity $w }
    # 1. Ativa a janela de topo (pode ser recusado pelo Windows; não é erro fatal).
    $activated = Invoke-ValidatedOperation 'Activate' $n @($top) $TestHook { [PocNative]::Activate($top.Hwnd) }
    # 2. Traz a de topo para cima e encaixa as demais (inclusive a base) logo
    #    abaixo da seguinte. O posicionamento relativo não depende de a janela
    #    de topo ter vencido a janela em primeiro plano.
    $e = Invoke-ValidatedOperation 'RaiseNoActivate' $n @($top) $TestHook { [PocNative]::RaiseNoActivate($top.Hwnd) }
    if ($e -ne 0) { $errors += "SetWindowPos('$($top.Label)') erro $e" }
    for ($i = $Stack.Count - 2; $i -ge 0; $i--) {
      $e = Invoke-ValidatedOperation "PlaceBelow:$($Stack[$i].Label)" $n @($Stack[$i], $Stack[$i + 1]) $TestHook { [PocNative]::PlaceBelow($Stack[$i].Hwnd, $Stack[$i + 1].Hwnd) }
      if ($e -ne 0) { $errors += "SetWindowPos('$($Stack[$i].Label)') erro $e" }
    }
    Start-Sleep -Milliseconds 300
    $check = Test-ZOrder $Stack
    $reasons = @($errors) + @($check.Reasons)
    if (-not $check.Ok -and -not $activated) { $reasons += "ativação de '$($top.Label)' recusada pelo Windows (regras de primeiro plano)" }
    $attempts.Add([pscustomobject]@{ attempt = $n; ok = $check.Ok -and -not $errors; activated = $activated; reasons = $reasons; obstructions = $check.Obstructions })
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

<#
  Acompanha um coletor (processo próprio) até ele terminar:
    - App: término = registrado (o coletor detecta e grava Falha); identidade
      não confirmada = PocIdentityException.
    - Stack: ordem Z verificada a cada CheckIntervalMs (Test-ZOrder; falha de
      identidade ou término de processo da pilha = exceção).
  Em qualquer exceção (inclusive tempo limite), o coletor é encerrado pelo
  handle próprio antes de propagar.
  Retorna exitCode, zChecks, zViolations, firstViolation, maxCheckGapMs (maior
  intervalo sem verificação: início->1ª, entre verificações e última->fim) e
  zChecksSufficient (com Stack: ao menos uma verificação e nenhum intervalo
  maior que 2 x CheckIntervalMs). -TestHook (somente testes) é chamado antes de
  cada verificação com o número de verificações já feitas.
#>
function Watch-OwnedCollection {
  param(
    [Parameter(Mandatory)] $Collector, $App, [object[]]$Stack,
    [Parameter(Mandatory)] [double]$TimeoutSec, [ValidateRange(200, 60000)] [int]$CheckIntervalMs = 5000,
    [scriptblock]$TestHook
  )
  $r = [ordered]@{ exitCode = $null; zChecks = 0; zViolations = 0; firstViolation = $null; maxCheckGapMs = $null; zChecksSufficient = $null; appExited = $false }
  $sw = [Diagnostics.Stopwatch]::StartNew()
  $lastCheckMs = 0.0; $maxGap = 0.0
  try {
    while (-not $Collector.Process.WaitForExit($CheckIntervalMs)) {
      if ($sw.Elapsed.TotalSeconds -gt $TimeoutSec) { throw "tempo limite da coleta excedido (${TimeoutSec}s)" }
      if ($App) {
        $s = Get-OwnedProcessState $App
        if ($s.State -eq 'Exited') { $r.appExited = $true; continue }   # o coletor detecta e registra o encerramento
        Assert-IdentityState $s (Get-RecordLabel $App) 'acompanhamento da coleta'
      }
      if ($Stack) {
        if ($TestHook) { & $TestHook $r.zChecks }
        $z = Test-ZOrder $Stack
        $now = $sw.Elapsed.TotalMilliseconds
        $maxGap = [math]::Max($maxGap, $now - $lastCheckMs); $lastCheckMs = $now
        $r.zChecks++
        if (-not $z.Ok) {
          $r.zViolations++
          if ($null -eq $r.firstViolation) { $r.firstViolation = $z.Reasons -join ' | '; Write-PocLog AVISO "ordem Z alterada durante a coleta: $($r.firstViolation)" }
        }
      }
    }
  } catch {
    if (-not $Collector.Process.HasExited) {
      Write-PocLog ERRO "acompanhamento interrompido ($($_.Exception.Message)); encerrando o coletor $($Collector.Label)"
      try { [void](Stop-OwnedProcess -Owner $Collector) } catch { Write-PocLog ERRO "encerramento do coletor: $($_.Exception.Message)" }
    }
    throw
  }
  $r.exitCode = $Collector.Process.ExitCode
  if ($Stack) {
    $maxGap = [math]::Max($maxGap, $sw.Elapsed.TotalMilliseconds - $lastCheckMs)
    $r.maxCheckGapMs = [math]::Round($maxGap)
    $r.zChecksSufficient = $r.zChecks -ge 1 -and $maxGap -le 2 * $CheckIntervalMs
  }
  [pscustomobject]$r
}

Export-ModuleMember -Function Set-PocLog, Write-PocLog, Write-PocStderr, ConvertTo-SafeText, Start-OwnedProcess, Get-OwnedProcessState, Test-OwnedProcess,
  Assert-OwnedProcess, Find-OwnedWindow, Test-NoOwnedWindow, Get-WindowIdentityState, Test-WindowIdentity, Assert-WindowIdentity,
  Close-OwnedWindow, Stop-OwnedProcess, Get-ProcessTreePids, Get-DwmPid, Test-ZOrder, Set-VerifiedZOrder, Watch-OwnedCollection,
  ConvertTo-CommandLineArg, Update-TreeHandle, Get-DepartedIdentity, Close-TreeHandle,
  Get-UnconfirmedTermination, Resolve-UnconfirmedTermination
