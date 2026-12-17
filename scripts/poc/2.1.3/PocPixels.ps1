<#
  PoC 2.1.3 — código C# compartilhado (leitura de pixels, captura de quadros,
  ativação de janela). Incluído por dot-sourcing em test-acrylic-pixels.ps1 e
  foreground-probe.ps1. Somente leitura de tela, mais SetWindowPos/SetForegroundWindow
  sobre janelas de processos iniciados pelos próprios testes.
#>
Add-Type -ReferencedAssemblies System.Drawing -TypeDefinition @'
using System;
using System.Collections.Generic;
using System.Drawing;
using System.Drawing.Imaging;
using System.Runtime.InteropServices;
using System.Threading;
using System.Diagnostics;

public static class Px213 {
  public static readonly Stopwatch Clock = Stopwatch.StartNew();
  [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern IntPtr FindWindow(string cls, string title);
  [DllImport("user32.dll")] static extern bool IsWindowVisible(IntPtr h);
  [DllImport("user32.dll")] public static extern bool SetWindowPos(IntPtr h, IntPtr after, int x, int y, int cx, int cy, uint flags);
  [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr h, out RECT r);
  [StructLayout(LayoutKind.Sequential)] public struct RECT { public int L, T, R, B; }
  public delegate bool EnumProc(IntPtr h, IntPtr l);
  [DllImport("user32.dll")] public static extern bool EnumWindows(EnumProc p, IntPtr l);
  [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr h, out uint pid);
  [DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern int GetWindowText(IntPtr h, System.Text.StringBuilder s, int n);
  public static bool IsVisible(IntPtr h) { return IsWindowVisible(h); }
  [DllImport("user32.dll")] static extern IntPtr GetForegroundWindow();
  [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern int GetClassName(IntPtr h, System.Text.StringBuilder s, int n);
  [DllImport("user32.dll")] static extern bool AttachThreadInput(uint a, uint b, bool attach);
  [DllImport("user32.dll")] static extern bool SetForegroundWindow(IntPtr h);
  [DllImport("kernel32.dll")] static extern uint GetCurrentThreadId();
  [DllImport("user32.dll")] static extern bool BringWindowToTop(IntPtr h);
  [DllImport("user32.dll")] static extern IntPtr SetActiveWindow(IntPtr h);
  // Premissa do teste: o usuario abre o app e a janela recem-aberta recebe o foco.
  // Um processo iniciado por automacao nao tem direito de primeiro plano; esta
  // chamada (AttachThreadInput na thread do primeiro plano, sem simular teclas)
  // so e feita sobre a janela do processo proprio iniciado pelo teste.
  public static bool Activate(IntPtr h) {
    uint fgPid; uint fgThread = GetWindowThreadProcessId(GetForegroundWindow(), out fgPid);
    uint me = GetCurrentThreadId();
    bool attached = fgThread != 0 && fgThread != me && AttachThreadInput(me, fgThread, true);
    // Receita validada na fase 3: sem BringWindowToTop/SetActiveWindow a ativacao nao tira o
    // primeiro plano da barra de tarefas. O resultado so vale se for CONFIRMADO por quem chama.
    try { BringWindowToTop(h); SetActiveWindow(h); SetForegroundWindow(h); } finally { if (attached) AttachThreadInput(me, fgThread, false); }
    return GetForegroundWindow() == h;
  }
  public static uint ForegroundPid() { uint p = 0; GetWindowThreadProcessId(GetForegroundWindow(), out p); return p; }
  // Descricao do primeiro plano atual: classe + PID (so para diagnostico).
  public static string Foreground() {
    IntPtr h = GetForegroundWindow(); uint p = 0; GetWindowThreadProcessId(h, out p);
    System.Text.StringBuilder c = new System.Text.StringBuilder(128); GetClassName(h, c, 128);
    return "hwnd=" + h.ToInt64() + " classe=" + c + " pid=" + p;
  }

  [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern IntPtr FindWindowW(string cls, string title);
  public static IntPtr FindTop(string cls) { return FindWindowW(cls, null); }

  public static IntPtr FindTitle(string title) { return FindWindow(null, title); }
  public static IntPtr ForegroundHwnd() { return GetForegroundWindow(); }

  public static bool TitleVisible(string title) {
    IntPtr h = FindWindow(null, title);
    return h != IntPtr.Zero && IsWindowVisible(h);
  }

  [StructLayout(LayoutKind.Sequential)] public struct PTX { public int x, y; }
  [DllImport("user32.dll")] static extern IntPtr WindowFromPoint(PTX p);
  [DllImport("user32.dll")] static extern IntPtr GetAncestor(IntPtr h, uint f);
  // Somente leitura: titulo da janela de topo visivel no ponto (x, y). Serve para detectar que a
  // regiao medida esta COBERTA por outra janela (fase 3: o fundo de teste cobria a lab).
  public static string TopTitleAt(int x, int y) {
    PTX p = new PTX(); p.x = x; p.y = y;
    IntPtr w = WindowFromPoint(p); if (w == IntPtr.Zero) return "";
    System.Text.StringBuilder sb = new System.Text.StringBuilder(256); GetWindowText(GetAncestor(w, 2), sb, 256);
    return sb.ToString();
  }

  // Janela de topo (GA_ROOT) visivel no ponto (x, y): HWND e PID. Identidade por HWND, nao por titulo.
  public static IntPtr RootHwndAt(int x, int y) {
    PTX p = new PTX(); p.x = x; p.y = y;
    IntPtr w = WindowFromPoint(p); if (w == IntPtr.Zero) return IntPtr.Zero;
    return GetAncestor(w, 2);
  }
  // ---- Ordem Z (revisao de encerramento): janelas visiveis ACIMA da lab que cruzam a regiao, inclusive as
  // WS_EX_TRANSPARENT (click-through), que o WindowFromPoint ignora. So leitura; nao altera nada.
  [DllImport("user32.dll")] static extern IntPtr GetTopWindow(IntPtr h);
  // Espera a proxima composicao do DWM: o quadro capturado depois reflete a ordem Z ja lida (reduz a defasagem user32 x quadro composto).
  [DllImport("dwmapi.dll")] public static extern int DwmFlush();
  [DllImport("user32.dll")] static extern IntPtr GetWindow(IntPtr h, uint cmd);
  [DllImport("user32.dll")] static extern bool IsWindow(IntPtr h);
  [DllImport("user32.dll", EntryPoint = "GetWindowLongPtrW")] static extern IntPtr GetWLPz(IntPtr h, int i);
  [DllImport("dwmapi.dll")] static extern int DwmGetWindowAttribute(IntPtr h, int attr, out int v, int size);
  [DllImport("dwmapi.dll", EntryPoint = "DwmGetWindowAttribute")] static extern int DwmGetWindowAttributeRect(IntPtr h, int attr, out RECT v, int size);
  // Conta como cobertura: visivel, nao cloaked (DWMWA_CLOAKED = 0), com tamanho (largura e altura > 0) e retangulo que CRUZA a
  // regiao (area comum > 0; encostar na borda nao conta). Janela em camada com alfa 0 conta (conservador).
  public static bool CountsAsCover(bool visible, int cloaked, int l, int t, int r, int b, int rl, int rt, int rr, int rb) {
    return visible && cloaked == 0 && r > l && b > t && l < rr && r > rl && t < rb && b > rt;
  }
  // Janelas de topo que contam como cobertura, do TOPO para o fundo (inclui a lab e as abaixo dela; quem decide e o chamador, por HWND).
  // Pre-filtro barato (GetWindowRect, superconjunto); depois cloaked e DWMWA_EXTENDED_FRAME_BOUNDS (o retangulo real, sem sombra).
  // Se uma janela some no meio da caminhada (GetWindow devolve 0 e o HWND nao existe mais), recomeca (ate 3 vezes).
  // Somente para teste (test-zorder.ps1): diferente de 0 = a leitura de DWMWA_CLOAKED "devolve" este HRESULT e o valor InjectCloakValue.
  public static int InjectCloakHr = 0; public static int InjectCloakValue = 1;
  public static ZEntry213[] SampleZ(int rl, int rt, int rr, int rb) {
    List<ZEntry213> list = new List<ZEntry213>();
    for (int attempt = 0; attempt < 3; attempt++) {
      list.Clear(); bool broken = false; int guard = 0;
      IntPtr h = GetTopWindow(IntPtr.Zero);
      while (h != IntPtr.Zero && guard++ < 10000) {
        if (IsWindowVisible(h)) {
          RECT wr;
          if (GetWindowRect(h, out wr) && CountsAsCover(true, 0, wr.L, wr.T, wr.R, wr.B, rl, rt, rr, rb)) {
            int cl = 0; int hrc = DwmGetWindowAttribute(h, 14, out cl, 4);
            if (InjectCloakHr != 0) { hrc = InjectCloakHr; cl = InjectCloakValue; }   // GANCHO DE TESTE (test-zorder.ps1): simula a leitura falhando
            // HRESULT verificado: se a leitura FALHOU, o valor de saida nao vale nada; a janela e tratada como NAO cloaked, isto e,
            // potencialmente cobrindo (conservador: pode dar Inconclusivo, nunca esconder uma cobertura).
            bool cloakUnknown = hrc != 0;
            if (cloakUnknown) cl = 0;
            RECT fr; if (DwmGetWindowAttributeRect(h, 9, out fr, Marshal.SizeOf(typeof(RECT))) != 0) fr = wr;
            if (CountsAsCover(true, cl, fr.L, fr.T, fr.R, fr.B, rl, rt, rr, rb)) {
              ZEntry213 e = new ZEntry213(); e.Hwnd = h.ToInt64(); e.Pid = PidOf(h);
              System.Text.StringBuilder c = new System.Text.StringBuilder(128); GetClassName(h, c, 128); e.Cls = c.ToString();
              e.Ex = (uint)GetWLPz(h, -20).ToInt64(); e.L = fr.L; e.T = fr.T; e.R = fr.R; e.B = fr.B; e.CloakUnknown = cloakUnknown;
              list.Add(e);
            }
          }
        }
        IntPtr n = GetWindow(h, 2);   // GW_HWNDNEXT
        if (n == IntPtr.Zero && !IsWindow(h)) { broken = true; break; }
        h = n;
      }
      if (!broken) break;
    }
    return list.ToArray();
  }
  public static string TitleOf(IntPtr h) {
    if (h == IntPtr.Zero) return "";
    System.Text.StringBuilder sb = new System.Text.StringBuilder(256); GetWindowText(h, sb, 256); return sb.ToString();
  }
  public static uint PidOf(IntPtr h) { uint p = 0; if (h != IntPtr.Zero) GetWindowThreadProcessId(h, out p); return p; }

  // Media do canal R de cada coluna da regiao (perfil horizontal, para medir a largura das bordas).
  public static double[] ColumnProfile(int x, int y, int w, int h) {
    using (Bitmap bmp = new Bitmap(w, h, PixelFormat.Format32bppArgb))
    using (Graphics g = Graphics.FromImage(bmp)) {
      g.CopyFromScreen(x, y, 0, 0, bmp.Size);
      BitmapData d = bmp.LockBits(new Rectangle(0, 0, w, h), ImageLockMode.ReadOnly, PixelFormat.Format32bppArgb);
      try {
        byte[] buf = new byte[Math.Abs(d.Stride) * h]; Marshal.Copy(d.Scan0, buf, 0, buf.Length);
        double[] col = new double[w];
        for (int yy = 0; yy < h; yy++) for (int xx = 0; xx < w; xx++) col[xx] += buf[yy * d.Stride + xx * 4 + 2];
        for (int xx = 0; xx < w; xx++) col[xx] /= h;
        return col;
      } finally { bmp.UnlockBits(d); }
    }
  }

  // Contraste = media de |R(x) - R(x+1)| (0..255) em todas as linhas da regiao;
  // tambem devolve media de R, G, B, luminancia, G maximo e B minimo.
  public static double[] Analyze(Bitmap bmp) {
    int w = bmp.Width, h = bmp.Height;
    BitmapData d = bmp.LockBits(new Rectangle(0, 0, w, h), ImageLockMode.ReadOnly, PixelFormat.Format32bppArgb);
    try {
      byte[] buf = new byte[Math.Abs(d.Stride) * h];
      Marshal.Copy(d.Scan0, buf, 0, buf.Length);
      double sum = 0, sr = 0, sg = 0, sb = 0; long pairs = 0, n = 0; int maxG = 0, minB = 255;
      for (int y = 0; y < h; y++) {
        int row = y * d.Stride;
        for (int x = 0; x < w; x++) {
          int i = row + x * 4; int b = buf[i], g = buf[i + 1], r = buf[i + 2];
          sr += r; sg += g; sb += b; n++;
          if (g > maxG) maxG = g; if (b < minB) minB = b;
          if (x < w - 1) { sum += Math.Abs(r - buf[i + 6]); pairs++; }
        }
      }
      double mr = sr / n, mg = sg / n, mb = sb / n;
      return new double[] { sum / pairs, mr, mg, mb, 0.2126 * mr + 0.7152 * mg + 0.0722 * mb, maxG, minB };
    } finally { bmp.UnlockBits(d); }
  }

  // Contraste (media de |R(x) - R(x+1)|) so das linhas [y0, y0 + h) do bitmap: uma faixa do padrao.
  public static double BandContrast(Bitmap bmp, int y0, int h) {
    int w = bmp.Width;
    BitmapData d = bmp.LockBits(new Rectangle(0, 0, w, bmp.Height), ImageLockMode.ReadOnly, PixelFormat.Format32bppArgb);
    try {
      byte[] buf = new byte[Math.Abs(d.Stride) * bmp.Height];
      Marshal.Copy(d.Scan0, buf, 0, buf.Length);
      double sum = 0; long pairs = 0;
      for (int y = y0; y < y0 + h; y++) {
        int row = y * d.Stride;
        for (int x = 0; x < w - 1; x++) { int i = row + x * 4; sum += Math.Abs(buf[i + 2] - buf[i + 6]); pairs++; }
      }
      return pairs > 0 ? sum / pairs : 0;
    } finally { bmp.UnlockBits(d); }
  }

  public static void SaveShot(int x, int y, int w, int h, string path) {
    using (Bitmap bmp = new Bitmap(w, h, PixelFormat.Format32bppArgb))
    using (Graphics g = Graphics.FromImage(bmp)) {
      g.CopyFromScreen(x, y, 0, 0, bmp.Size);
      bmp.Save(path, ImageFormat.Png);
    }
  }

  public static double[] Capture(int x, int y, int w, int h) {
    using (Bitmap bmp = new Bitmap(w, h, PixelFormat.Format32bppArgb))
    using (Graphics g = Graphics.FromImage(bmp)) {
      g.CopyFromScreen(x, y, 0, 0, bmp.Size);
      return Analyze(bmp);
    }
  }
}

// Manda para o fundo da ordem Z (HWND_BOTTOM, sem ativar) a janela PRINCIPAL do
// processo de teste (PID do processo iniciado pelo teste + titulo exato). Sem isso
// a janela principal, aberta na posicao padrao, cobre a regiao da lab.
public class MainPusher213 {
  readonly uint pid; readonly string title; Thread th; volatile bool stop;
  public double FirstPushT = -1;
  public MainPusher213(uint pid, string title) { this.pid = pid; this.title = title; }
  public void Start() {
    th = new Thread(delegate () {
      while (!stop) {
        Px213.EnumWindows(delegate (IntPtr h, IntPtr l) {
          uint p; Px213.GetWindowThreadProcessId(h, out p);
          if (p == pid && Px213.IsVisible(h)) {
            System.Text.StringBuilder sb = new System.Text.StringBuilder(256);
            Px213.GetWindowText(h, sb, 256);
            if (string.Equals(sb.ToString(), title, StringComparison.Ordinal)) {
              Px213.SetWindowPos(h, (IntPtr)1, 0, 0, 0, 0, 0x13);
              if (FirstPushT < 0) FirstPushT = Px213.Clock.Elapsed.TotalSeconds;
            }
          }
          return true;
        }, IntPtr.Zero);
        Thread.Sleep(2);
      }
    });
    th.IsBackground = true; th.Start();
  }
  public void Stop() { stop = true; if (th != null) th.Join(3000); }
}

public class ZEntry213 { public long Hwnd; public uint Pid; public string Cls; public uint Ex; public int L, T, R, B; public bool CloakUnknown; }

public class Frame213 {
  public uint FgPid; public long FgHwnd; public double T; public bool Visible; public double Contrast, MeanR, MeanG, MeanB, Lum, MaxG, MinB;
  public double Band0, Band1, Band2;   // contraste de cada faixa (4, 12 e 32 px) neste quadro
  // Identidade da janela de topo (GA_ROOT de WindowFromPoint) em cada ponto de cobertura, lida ANTES e DEPOIS
  // da captura do quadro (2 x N entradas; 0 = nenhuma janela). RootPids e paralelo a Roots. Null = sem pontos.
  public long[] Roots; public uint[] RootPids;
  // Ordem Z (topo -> fundo) das janelas que cruzam a regiao, lida ANTES e DEPOIS da captura; ZMs = custo das duas leituras.
  public ZEntry213[] ZBefore, ZAfter; public double ZMs;
}

public class Recorder213 {
  readonly int x, y, w, h; readonly string title; Thread th; volatile bool stop;
  readonly int o0, o1, o2, bh;   // deslocamento vertical (dentro da regiao) das 3 faixas e a altura de cada uma
  public readonly List<Frame213> Frames = new List<Frame213>();
  public bool ZOrder = true;     // amostra tambem a ordem Z (so quando ha pontos de cobertura)
  readonly int[] px, py;         // pontos de cobertura (coordenadas de tela); vazio = nao amostra HWND
  public Recorder213(int x, int y, int w, int h, string title) : this(x, y, w, h, title, 0, 0, 0, 0, null, null) { }
  public Recorder213(int x, int y, int w, int h, string title, int o0, int o1, int o2, int bh) : this(x, y, w, h, title, o0, o1, o2, bh, null, null) { }
  public Recorder213(int x, int y, int w, int h, string title, int o0, int o1, int o2, int bh, int[] px, int[] py) {
    this.x = x; this.y = y; this.w = w; this.h = h; this.title = title; this.o0 = o0; this.o1 = o1; this.o2 = o2; this.bh = bh;
    this.px = px ?? new int[0]; this.py = py ?? new int[0];
    if (this.px.Length != this.py.Length) throw new ArgumentException("px e py devem ter o mesmo tamanho");
  }
  // Le a janela de topo em cada ponto (so leitura; WindowFromPoint nao bloqueia nem altera nada).
  void SampleRoots(long[] roots, uint[] pids, int off) {
    IntPtr prev = IntPtr.Zero; uint prevPid = 0;
    for (int i = 0; i < px.Length; i++) {
      IntPtr h = Px213.RootHwndAt(px[i], py[i]);
      if (h != prev) { prevPid = Px213.PidOf(h); prev = h; }
      roots[off + i] = h.ToInt64(); pids[off + i] = prevPid;
    }
  }
  public void Start() {
    th = new Thread(delegate () {
      using (Bitmap bmp = new Bitmap(w, h, PixelFormat.Format32bppArgb))
      using (Graphics g = Graphics.FromImage(bmp)) {
        while (!stop) {
          bool vis = Px213.TitleVisible(title);
          long[] roots = null; uint[] rpids = null;
          if (px.Length > 0) { roots = new long[2 * px.Length]; rpids = new uint[2 * px.Length]; SampleRoots(roots, rpids, 0); }
          bool zon = ZOrder && px.Length > 0; ZEntry213[] zb = null, za = null; long zt = 0;
          if (zon) { long a0 = Stopwatch.GetTimestamp(); zb = Px213.SampleZ(x, y, x + w, y + h); zt += Stopwatch.GetTimestamp() - a0; }
          g.CopyFromScreen(x, y, 0, 0, bmp.Size);
          if (roots != null) SampleRoots(roots, rpids, px.Length);
          if (zon) { long a1 = Stopwatch.GetTimestamp(); za = Px213.SampleZ(x, y, x + w, y + h); zt += Stopwatch.GetTimestamp() - a1; }
          double[] a = Px213.Analyze(bmp);
          Frame213 f = new Frame213(); f.Roots = roots; f.RootPids = rpids; f.ZBefore = zb; f.ZAfter = za; f.ZMs = zt * 1000.0 / Stopwatch.Frequency;
          f.FgHwnd = Px213.ForegroundHwnd().ToInt64(); f.FgPid = Px213.ForegroundPid();
          f.T = Px213.Clock.Elapsed.TotalSeconds; f.Visible = vis; f.Contrast = a[0]; f.MeanR = a[1]; f.MeanG = a[2];
          f.MeanB = a[3]; f.Lum = a[4]; f.MaxG = a[5]; f.MinB = a[6];
          f.Band0 = Px213.BandContrast(bmp, o0, bh); f.Band1 = Px213.BandContrast(bmp, o1, bh); f.Band2 = Px213.BandContrast(bmp, o2, bh);
          Frames.Add(f);
        }
      }
    });
    th.IsBackground = true; th.Start();
  }
  public void Stop() { stop = true; if (th != null) th.Join(5000); }
}
'@
