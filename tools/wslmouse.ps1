# Mouse capture for DOSBox in a WSLg window, started by run-abyss.bat.
#
# WSLg can't lock the mouse (https://github.com/microsoft/wslg/issues/376):
# DOSBox believes that it did, but the Windows pointer simply leaves the window.
# This script does it on the Windows side. After a click into the window the
# pointer is hidden and held in place, and the movements and buttons of the mouse
# itself are sent to wslmouse.py, which passes them on to DOSBox.
#
# Ctrl+F10 (also DOSBox's own key for it) or switching to another window
# releases the mouse. The script ends when the window is closed.
#
# usage: wslmouse.ps1 distro

param([string] $Distro)

Add-Type -ReferencedAssemblies System.Windows.Forms, System.Drawing -TypeDefinition @'
using System;
using System.Diagnostics;
using System.IO;
using System.Runtime.InteropServices;
using System.Text;
using System.Windows.Forms;

// Lies on top of the few pixels where the pointer is held: the pointer can only
// be hidden above one's own windows. It is practically invisible
class Cover : Form {
  [DllImport("user32.dll")] static extern IntPtr SetCursor(IntPtr cursor);

  public Cover() {
    FormBorderStyle = FormBorderStyle.None;
    StartPosition = FormStartPosition.Manual;
    ShowInTaskbar = false;
    Opacity = 0.01;
  }
  protected override bool ShowWithoutActivation { get { return true; } }
  protected override CreateParams CreateParams {
    get {
      var p = base.CreateParams;
      p.ExStyle |= 0x08000088;    // No activation, tool window, always on top
      return p;
    }
  }
  protected override void WndProc(ref Message m) {
    if (m.Msg == 0x20) {          // WM_SETCURSOR
      SetCursor(IntPtr.Zero);
      m.Result = (IntPtr) 1;
    } else if (m.Msg == 0x21) {   // WM_MOUSEACTIVATE
      m.Result = (IntPtr) 3;      // DOSBox keeps the keyboard
    } else {
      base.WndProc(ref m);
    }
  }
}

public class WslMouse : NativeWindow {
  [StructLayout(LayoutKind.Sequential)] struct POINT { public int x, y; }
  [StructLayout(LayoutKind.Sequential)] struct RECT { public int left, top, right, bottom; }
  [StructLayout(LayoutKind.Sequential)] struct DEVICE {
    public ushort page, usage; public uint flags; public IntPtr target;
  }
  delegate bool EnumProc(IntPtr hwnd, IntPtr param);
  [DllImport("user32.dll")] static extern bool RegisterRawInputDevices(DEVICE[] d, uint count, uint size);
  [DllImport("user32.dll")] static extern uint GetRawInputData(IntPtr h, uint cmd, byte[] data, ref uint size, uint header);
  [DllImport("user32.dll")] static extern bool ClipCursor(ref RECT r);
  [DllImport("user32.dll")] static extern bool ClipCursor(IntPtr none);
  [DllImport("user32.dll")] static extern bool GetCursorPos(out POINT p);
  [DllImport("user32.dll")] static extern bool GetWindowRect(IntPtr hwnd, out RECT r);
  [DllImport("user32.dll")] static extern IntPtr GetForegroundWindow();
  [DllImport("user32.dll")] static extern bool EnumWindows(EnumProc f, IntPtr param);
  [DllImport("user32.dll")] static extern bool IsWindowVisible(IntPtr hwnd);
  [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern int GetWindowText(IntPtr hwnd, StringBuilder s, int max);
  [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr hwnd, out uint pid);
  [DllImport("user32.dll")] static extern short GetAsyncKeyState(int key);
  [DllImport("user32.dll")] static extern bool SetProcessDPIAware();
  [DllImport("user32.dll")] static extern uint GetDpiForSystem();

  const int WM_INPUT = 0xff, VK_CONTROL = 0x11, VK_F10 = 0x79;

  StreamWriter output;
  Cover cover = new Cover();
  IntPtr window;            // DOSBox's window, zero if there is none
  bool captured;
  POINT hold;               // Where the pointer is held
  int clicked;              // Timer ticks until a click is looked at
  int dx, dy, lastX, lastY;
  int pressed;              // Bit mask of the buttons DOSBox knows to be pressed
  bool hasLast;
  Stopwatch sinceSent = Stopwatch.StartNew();

  static bool IsDosBox(IntPtr hwnd) {
    var s = new StringBuilder(256);
    if (!IsWindowVisible(hwnd) || GetWindowText(hwnd, s, 256) == 0) return false;
    if (!s.ToString().StartsWith("DOSBox")) return false;
    // Not a DOSBox running on Windows, which doesn't need this
    uint pid;
    GetWindowThreadProcessId(hwnd, out pid);
    try { return Process.GetProcessById((int) pid).ProcessName == "msrdc"; }
    catch (ArgumentException) { return false; }
  }

  static IntPtr FindDosBox() {
    IntPtr res = IntPtr.Zero;
    EnumWindows((h, p) => { if (!IsDosBox(h)) return true; res = h; return false; }, IntPtr.Zero);
    return res;
  }

  void Release() {
    if (!captured) return;
    captured = false;
    dx = dy = 0;
    ClipCursor(IntPtr.Zero);
    cover.Hide();
    for (int i = 0; i < 3; i++) SendButton(i, false);
  }

  void Capture() {
    // Only clicks on the picture, not on the title bar and the borders
    RECT r;
    if (GetForegroundWindow() != window || !GetWindowRect(window, out r)) return;
    GetCursorPos(out hold);
    int border = (int) (GetDpiForSystem() / 8), title = border * 4;
    if (hold.x < r.left + border || hold.x >= r.right - border ||
        hold.y < r.top + title || hold.y >= r.bottom - border) return;
    captured = true;
    cover.SetBounds(hold.x - 2, hold.y - 2, 5, 5);
    cover.Show();
  }

  void Send() {
    if (dx == 0 && dy == 0) return;
    output.Write("m " + dx + " " + dy + "\n");
    output.Flush();
    dx = dy = 0;
    sinceSent.Restart();
  }

  void SendButton(int i, bool press) {
    if (((pressed >> i) & 1) == (press ? 1 : 0)) return;
    pressed ^= 1 << i;
    Send();
    // Left, right and middle in Windows' order
    output.Write("b " + new[] { 1, 3, 2 }[i] + (press ? " 1" : " 0") + "\n");
    output.Flush();
  }

  void Tick() {
    if (clicked > 0 && --clicked == 0 && !captured) Capture();
    if (!captured) return;
    if (GetForegroundWindow() != window ||
        (GetAsyncKeyState(VK_F10) < 0 && GetAsyncKeyState(VK_CONTROL) < 0)) {
      Release();
      return;
    }
    // Windows forgets this now and then, eg. when another window opens
    var r = new RECT { left = hold.x, top = hold.y, right = hold.x + 1, bottom = hold.y + 1 };
    ClipCursor(ref r);
    Send();
  }

  protected override void WndProc(ref Message m) {
    if (m.Msg == WM_INPUT) {
      // RAWINPUTHEADER (its size depends on the pointers) followed by RAWMOUSE
      int header = 8 + 2 * IntPtr.Size;
      var data = new byte[128];
      uint size = 128;
      uint n = GetRawInputData(m.LParam, 0x10000003, data, ref size, (uint) header);
      if (n != uint.MaxValue && BitConverter.ToInt32(data, 0) == 0) {
        int flags = BitConverter.ToUInt16(data, header);
        int buttons = BitConverter.ToUInt16(data, header + 4);
        int x = BitConverter.ToInt32(data, header + 12);
        int y = BitConverter.ToInt32(data, header + 16);
        if ((flags & 1) != 0) {
          // Some devices (eg. of virtual machines) report positions: 0 to 65535
          int px = (int) (x * (long) SystemInformation.VirtualScreen.Width / 65536);
          int py = (int) (y * (long) SystemInformation.VirtualScreen.Height / 65536);
          x = hasLast ? px - lastX : 0;
          y = hasLast ? py - lastY : 0;
          lastX = px; lastY = py; hasLast = true;
        }
        if (captured) {
          dx += x; dy += y;
          if (sinceSent.ElapsedMilliseconds >= 8) Send();
          for (int i = 0; i < 3; i++) {
            if ((buttons & (1 << (i * 2))) != 0) SendButton(i, true);
            if ((buttons & (2 << (i * 2))) != 0) SendButton(i, false);
          }
        } else if ((buttons & 2) != 0) {
          // The left button was released, so DOSBox got the entire click. The
          // window needs a moment to get active
          clicked = 5;
        }
      }
    }
    base.WndProc(ref m);
  }

  public static void Run(Stream stream, Func<bool> isAlive) {
    SetProcessDPIAware();
    var self = new WslMouse();
    self.output = new StreamWriter(stream, new ASCIIEncoding());
    self.CreateHandle(new CreateParams());
    // Mouse movements, also while another program's window is active
    RegisterRawInputDevices(new[] { new DEVICE { page = 1, usage = 2, flags = 0x100,
      target = self.Handle } }, 1, (uint) Marshal.SizeOf(typeof(DEVICE)));

    var tick = new Timer { Interval = 10 };
    tick.Tick += (s, e) => self.Tick();
    tick.Start();
    // Waits up to two minutes for the window and ends once it is closed
    int missing = -240;
    var search = new Timer { Interval = 500 };
    search.Tick += (s, e) => {
      self.window = FindDosBox();
      if (self.window != IntPtr.Zero) missing = 0;
      else if (missing < 0 ? ++missing == 0 : ++missing > 4) Application.Exit();
      if (!isAlive()) Application.Exit();
    };
    search.Start();
    try { Application.Run(); }
    catch (IOException) { }   // WSL was shut down
    finally {
      try { self.Release(); }
      catch (IOException) { }
    }
  }
}
'@

$info = New-Object System.Diagnostics.ProcessStartInfo 'wsl.exe'
$info.Arguments = "-d $Distro --cd `"$PSScriptRoot`" --exec python3 wslmouse.py"
$info.UseShellExecute = $false
$info.CreateNoWindow = $true
$info.RedirectStandardInput = $true
$process = [System.Diagnostics.Process]::Start($info)
try {
  [WslMouse]::Run($process.StandardInput.BaseStream, [Func[bool]] { -not $process.HasExited })
} finally {
  $process.StandardInput.Close()    # Ends wslmouse.py
}
