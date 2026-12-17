<#
  PoC 2.1.3, fase 3 — instrumento EXPERIMENTAL (unsafe/chamadas nativas permitidos
  só aqui; nada disto entra no produto). Cria uma janela PRÓPRIA do experimento
  (estilo barra: sem moldura, WS_EX_NOACTIVATE opcional), aplica
  SetWindowCompositionAttribute nela ou numa janela do app iniciado pelo teste e
  instala um gancho de foco (SetWinEventHook) para o experimento de reaplicação.
  Nunca toca na barra de tarefas do Windows nem em janelas de terceiros.
#>
Add-Type -TypeDefinition @'
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Runtime.InteropServices;
using System.Threading;

public static class Fx3 {
  [StructLayout(LayoutKind.Sequential)] public struct ACCENT { public int State; public int Flags; public uint Color; public int Anim; }
  [StructLayout(LayoutKind.Sequential)] public struct WCAD { public int Attr; public IntPtr Data; public IntPtr Size; }
  [DllImport("user32.dll", SetLastError = true)] static extern int SetWindowCompositionAttribute(IntPtr h, ref WCAD d);
  [DllImport("user32.dll", SetLastError = true)] static extern int GetWindowCompositionAttribute(IntPtr h, ref WCAD d);

  // Aplica o accent (mesma estrutura que o window-vibrancy 0.8.1 usa). Devolve o retorno da API.
  public static int Swca(IntPtr h, int state, int flags, uint color) {
    ACCENT a = new ACCENT(); a.State = state; a.Flags = flags; a.Color = color; a.Anim = 0;
    IntPtr p = Marshal.AllocHGlobal(Marshal.SizeOf(typeof(ACCENT)));
    try {
      Marshal.StructureToPtr(a, p, false);
      WCAD d = new WCAD(); d.Attr = 0x13; d.Data = p; d.Size = (IntPtr)Marshal.SizeOf(typeof(ACCENT));
      return SetWindowCompositionAttribute(h, ref d);
    } finally { Marshal.FreeHGlobal(p); }
  }
  // Leitura do accent registrado (API não documentada; -2 se indisponível, -1 se falhar).
  public static int ReadState(IntPtr h) {
    IntPtr p = Marshal.AllocHGlobal(Marshal.SizeOf(typeof(ACCENT)));
    try {
      Marshal.StructureToPtr(new ACCENT(), p, false);
      WCAD d = new WCAD(); d.Attr = 0x13; d.Data = p; d.Size = (IntPtr)Marshal.SizeOf(typeof(ACCENT));
      int r = GetWindowCompositionAttribute(h, ref d);
      if (r == 0) return -1;
      return ((ACCENT)Marshal.PtrToStructure(p, typeof(ACCENT))).State;
    } catch (EntryPointNotFoundException) { return -2; }
    finally { Marshal.FreeHGlobal(p); }
  }
  [StructLayout(LayoutKind.Sequential)] struct BLURBEHIND { public uint Flags; public int Enable; public IntPtr Rgn; public int Transition; }
  [DllImport("dwmapi.dll")] static extern int DwmEnableBlurBehindWindow(IntPtr h, ref BLURBEHIND bb);
  [DllImport("gdi32.dll")] static extern IntPtr CreateRectRgn(int a, int b, int c, int d);
  [DllImport("gdi32.dll")] static extern bool DeleteObject(IntPtr o);
  // O que o tao faz em toda janela transparente (window.rs, on_create): DwmEnableBlurBehindWindow
  // com DWM_BB_ENABLE | DWM_BB_BLURREGION e uma região vazia. Devolve o HRESULT.
  public static int DwmTransparent(IntPtr h) {
    IntPtr rgn = CreateRectRgn(0, 0, -1, -1);
    BLURBEHIND bb = new BLURBEHIND(); bb.Flags = 0x1 | 0x2; bb.Enable = 1; bb.Rgn = rgn; bb.Transition = 0;
    int r = DwmEnableBlurBehindWindow(h, ref bb);
    DeleteObject(rgn);
    return r;
  }
  [StructLayout(LayoutKind.Sequential)] public struct PTL { public int x, y; }
  [DllImport("user32.dll")] static extern IntPtr WindowFromPoint(PTL p);
  [DllImport("user32.dll")] static extern IntPtr GetAncestor(IntPtr h, uint f);
  [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern int GetWindowText(IntPtr h, System.Text.StringBuilder s, int n);
  // Somente leitura: título e HWND da janela de topo visível no ponto (x, y) da tela.
  public static string TopAt(int x, int y) {
    PTL p = new PTL(); p.x = x; p.y = y;
    IntPtr w = WindowFromPoint(p); if (w == IntPtr.Zero) return "(nenhuma)";
    IntPtr r = GetAncestor(w, 2);
    System.Text.StringBuilder sb = new System.Text.StringBuilder(128); GetWindowText(r, sb, 128);
    return sb.ToString() + " [0x" + r.ToInt64().ToString("X") + "]";
  }
  [DllImport("user32.dll", EntryPoint = "GetWindowLongPtrW")] static extern IntPtr GetWLP(IntPtr h, int i);
  [DllImport("user32.dll", EntryPoint = "SetWindowLongPtrW")] static extern IntPtr SetWLP(IntPtr h, int i, IntPtr v);
  // Só no experimento, só em janela do app iniciado pelo teste: liga WS_EX_NOACTIVATE (o que
  // focusable(false) do Tauri/tao faz na criação). Devolve o estilo estendido resultante.
  public static long AddNoActivate(IntPtr h) {
    long ex = GetWLP(h, -20).ToInt64() | 0x08000000L;
    SetWLP(h, -20, (IntPtr)ex);
    return GetWLP(h, -20).ToInt64();
  }
  [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr h, int cmd);
  [DllImport("user32.dll")] public static extern bool SetWindowPos(IntPtr h, IntPtr after, int x, int y, int cx, int cy, uint f);
  [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr h);
  [DllImport("user32.dll")] static extern IntPtr GetForegroundWindow();
  [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr h, out uint p);
  [DllImport("user32.dll")] static extern bool AttachThreadInput(uint a, uint b, bool f);
  [DllImport("user32.dll")] static extern bool SetForegroundWindow(IntPtr h);
  [DllImport("user32.dll")] static extern IntPtr SetActiveWindow(IntPtr h);
  [DllImport("user32.dll")] static extern bool BringWindowToTop(IntPtr h);
  [DllImport("kernel32.dll")] static extern uint GetCurrentThreadId();
  // Ativação (premissa dos testes): anexa a entrada à thread do primeiro plano atual e
  // chama BringWindowToTop + SetActiveWindow + SetForegroundWindow. Diferente de
  // Px213.Activate, funciona também quando o primeiro plano é a barra de tarefas
  // (verificado na fase 3). Não simula teclas nem cliques.
  public static bool Activate(IntPtr h) {
    uint p; uint ft = GetWindowThreadProcessId(GetForegroundWindow(), out p);
    uint me = GetCurrentThreadId();
    bool a = ft != 0 && ft != me && AttachThreadInput(me, ft, true);
    try { BringWindowToTop(h); SetActiveWindow(h); SetForegroundWindow(h); }
    finally { if (a) AttachThreadInput(me, ft, false); }
    return GetForegroundWindow() == h;
  }
}

// Janela do experimento: classe de sistema "Static" com SS_BLACKRECT (preta, pintada
// pelo sistema), em thread própria com laço de mensagens.
public class BarWin {
  [StructLayout(LayoutKind.Sequential)] struct PT { public int x, y; }
  [StructLayout(LayoutKind.Sequential)] struct MSG { public IntPtr hwnd; public uint message; public IntPtr wParam, lParam; public uint time; public PT pt; }
  [DllImport("user32.dll", CharSet = CharSet.Unicode, SetLastError = true)] static extern IntPtr CreateWindowExW(uint ex, string cls, string name, uint style, int x, int y, int w, int h, IntPtr parent, IntPtr menu, IntPtr inst, IntPtr prm);
  [DllImport("user32.dll")] static extern bool DestroyWindow(IntPtr h);
  [DllImport("user32.dll")] static extern bool PeekMessage(out MSG m, IntPtr h, uint a, uint b, uint remove);
  [DllImport("user32.dll")] static extern bool TranslateMessage(ref MSG m);
  [DllImport("user32.dll")] static extern IntPtr DispatchMessage(ref MSG m);
  delegate void WinEventProc(IntPtr hook, uint ev, IntPtr hwnd, int idObj, int idChild, uint thr, uint time);
  [DllImport("user32.dll")] static extern IntPtr SetWinEventHook(uint min, uint max, IntPtr mod, WinEventProc p, uint pid, uint thr, uint flags);
  [DllImport("user32.dll")] static extern bool UnhookWinEvent(IntPtr h);

  public IntPtr Hwnd;
  readonly string title; readonly int x, y, w, h; readonly bool noActivate;
  readonly uint customStyle = 0, customEx = 0; readonly bool custom = false;
  Thread th; readonly ManualResetEvent ready = new ManualResetEvent(false); volatile bool stop;
  WinEventProc proc; IntPtr hook = IntPtr.Zero;
  // Reaplicação em eventos de foco (experimento do item 6): State < 0 = desligada.
  public int ReState = -1, ReFlags = 0; public uint ReColor = 0;
  public int ReCount = 0; public double ReMaxMs = 0, ReSumMs = 0;
  public readonly List<double> ReTimes = new List<double>();

  public BarWin(string title, int x, int y, int w, int h, bool noActivate) {
    this.title = title; this.x = x; this.y = y; this.w = w; this.h = h; this.noActivate = noActivate;
  }
  // Estilos explícitos (para reproduzir os da janela do Tauri): style já inclui SS_BLACKRECT se desejado.
  public BarWin(string title, int x, int y, int w, int h, uint style, uint ex, bool noActivate) {
    this.title = title; this.x = x; this.y = y; this.w = w; this.h = h; this.noActivate = noActivate;
    this.customStyle = style; this.customEx = ex; this.custom = true;
  }
  public void Start() {
    th = new Thread(delegate () {
      uint ex = custom ? customEx : (0x80 | 0x8);   // TOOLWINDOW | TOPMOST
      if (noActivate) ex |= 0x08000000;             // NOACTIVATE
      uint st = custom ? customStyle : (0x80000000u | 0x4u);   // POPUP | SS_BLACKRECT
      Hwnd = CreateWindowExW(ex, "Static", title, st, x, y, w, h, IntPtr.Zero, IntPtr.Zero, IntPtr.Zero, IntPtr.Zero); // POPUP | SS_BLACKRECT
      proc = new WinEventProc(OnEvent);
      hook = SetWinEventHook(0x3, 0x3, IntPtr.Zero, proc, 0, 0, 0);   // EVENT_SYSTEM_FOREGROUND, fora de contexto
      ready.Set();
      MSG m;
      while (!stop) {
        while (PeekMessage(out m, IntPtr.Zero, 0, 0, 1)) { TranslateMessage(ref m); DispatchMessage(ref m); }
        Thread.Sleep(1);
      }
      if (hook != IntPtr.Zero) UnhookWinEvent(hook);
      if (Hwnd != IntPtr.Zero) DestroyWindow(Hwnd);
    });
    th.IsBackground = true; th.Start(); ready.WaitOne(5000);
  }
  void OnEvent(IntPtr hk, uint ev, IntPtr hwnd, int idObj, int idChild, uint thr, uint time) {
    if (ReState < 0 || Hwnd == IntPtr.Zero) return;
    Stopwatch sw = Stopwatch.StartNew();
    Fx3.Swca(Hwnd, ReState, ReFlags, ReColor);
    sw.Stop();
    double ms = sw.Elapsed.TotalMilliseconds;
    ReCount++; ReSumMs += ms; if (ms > ReMaxMs) ReMaxMs = ms; ReTimes.Add(ms);
  }
  public void Stop() { stop = true; if (th != null) th.Join(3000); }
}
'@
