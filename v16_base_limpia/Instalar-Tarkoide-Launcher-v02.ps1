# TARKOIDE Launcher v02 | Instalador local para Windows PowerShell 5.1.
# Compila un EXE de ventana con el compilador incluido en .NET Framework.
# No modifica Agent2, Core, ciclos, respaldos ni configuracion de Tarkov.
[CmdletBinding()]
param(
    [string]$Raiz = 'D:\TARKOIDE',
    [Parameter(Mandatory=$true)][string]$CarpetaSync
)
$ErrorActionPreference = 'Stop'
$root = (Get-Item -LiteralPath $Raiz -ErrorAction Stop).FullName
$agent = Join-Path $root 'Aplicacion\Tarkoide-Agent2-Preview-v16.ps1'
$exe = Join-Path $root 'Tarkoide-Launcher-v02.exe'
if (!(Test-Path -LiteralPath $agent -PathType Leaf)) { throw "No se encuentra Agent2 v16: $agent" }
# Destination explicitly chosen by the user; do not guess a Drive account.
$syncItem = Get-Item -LiteralPath $CarpetaSync -ErrorAction Stop
if (!$syncItem.PSIsContainer -or $syncItem.PSProvider.Name -ne 'FileSystem' -or $syncItem.Name -ine 'TarkoideSync') { throw 'Seleccionar la carpeta local TarkoideSync de la cuenta autorizada.' }
$syncPath = $syncItem.FullName.TrimEnd('\')
if ($syncPath -match '["\r\n]' -or $syncPath -notmatch '^[A-Za-z]:\\') { throw 'Se requiere una ruta absoluta local de Windows.' }
$configDir = Join-Path $env:LOCALAPPDATA 'TarkoideLauncher'
$config = Join-Path $configDir 'sync-v02.txt'
if (Test-Path -LiteralPath $config) {
    if ([IO.File]::ReadAllText($config) -ine $syncPath) { throw 'Ya existe una configuracion Sync distinta; no se cambio automaticamente.' }
}
$link = Join-Path $root 'TARKOIDE v16 Sync.lnk'
$compiler = Join-Path ([Runtime.InteropServices.RuntimeEnvironment]::GetRuntimeDirectory()) 'csc.exe'
if (!(Test-Path -LiteralPath $compiler -PathType Leaf)) { throw 'No se encontro el compilador de .NET Framework. Ejecutar con Windows PowerShell 5.1.' }
$wsh = New-Object -ComObject WScript.Shell
if (Test-Path -LiteralPath $link) {
    $old = $wsh.CreateShortcut($link)
    if ($old.TargetPath -ine $exe) { throw "Ya existe otro acceso directo llamado TARKOIDE v16 Sync. No se reemplazo: $link" }
}
if (Test-Path -LiteralPath $exe) { throw "El lanzador v02 ya existe: $exe. No se sobrescribio. Si falta el acceso directo, crealo apuntando a ese EXE." }
$hashBefore = (Get-FileHash -LiteralPath $agent -Algorithm SHA256).Hash
$code = @'
using System;
using System.Diagnostics;
using System.IO;
using System.Runtime.InteropServices;
using System.Text;
using System.Threading;
using System.Windows.Forms;

internal static class TarkoideLauncher {
    private const string AgentMutex = @"Local\TarkoideAgent2Preview02";
    private const string LauncherMutex = @"Local\TarkoideLauncherV01"; // shared with v01
    private const string TitlePrefix = "Tarkoide | Agent 2.0 Preview ";
    private static readonly object LogLock = new object();
    private static string logPath;
    private static int logLines;
    private delegate bool EnumProc(IntPtr hwnd, IntPtr param);
    [DllImport("user32.dll")] private static extern bool EnumWindows(EnumProc callback, IntPtr param);
    [DllImport("user32.dll", CharSet=CharSet.Unicode)] private static extern int GetWindowText(IntPtr hwnd, StringBuilder text, int count);
    [DllImport("user32.dll")] private static extern uint GetWindowThreadProcessId(IntPtr hwnd, out uint pid);
    [DllImport("user32.dll")] private static extern bool IsWindowVisible(IntPtr hwnd);
    [DllImport("user32.dll")] private static extern bool IsIconic(IntPtr hwnd);
    [DllImport("user32.dll")] private static extern bool ShowWindowAsync(IntPtr hwnd, int cmd);
    [DllImport("user32.dll")] private static extern bool SetForegroundWindow(IntPtr hwnd);
    [DllImport("user32.dll")] private static extern bool FlashWindow(IntPtr hwnd, bool invert);

    private static bool RestoreExisting() {
        IntPtr found = IntPtr.Zero;
        EnumWindows(delegate(IntPtr h, IntPtr unused) {
            StringBuilder title = new StringBuilder(512);
            GetWindowText(h, title, title.Capacity);
            if (!title.ToString().StartsWith(TitlePrefix, StringComparison.OrdinalIgnoreCase)) return true;
            uint pid;
            GetWindowThreadProcessId(h, out pid);
            try {
                using (Process p = Process.GetProcessById((int)pid)) {
                    if (!p.ProcessName.Equals("powershell", StringComparison.OrdinalIgnoreCase)) return true;
                }
            } catch { return true; }
            found = h;
            return false;
        }, IntPtr.Zero);
        if (found == IntPtr.Zero) return false;
        if (!IsWindowVisible(found) || IsIconic(found)) ShowWindowAsync(found, 9); // SW_RESTORE
        if (!SetForegroundWindow(found)) FlashWindow(found, true);
        return true;
    }

    private static bool BusyAgent() {
        Mutex m;
        if (!Mutex.TryOpenExisting(AgentMutex, out m)) return false;
        using (m) {
            bool owned = false;
            try {
                try { owned = m.WaitOne(0); } catch (AbandonedMutexException) { owned = true; }
                return !owned;
            } finally { if (owned) m.ReleaseMutex(); }
        }
    }

    private static void Notice(string message, MessageBoxIcon icon) {
        MessageBox.Show(message, "TARKOIDE Launcher", MessageBoxButtons.OK, icon);
    }

    private static void Log(string text) {
        lock (LogLock) {
            if (logPath == null || logLines > 5000) return;
            if (logLines == 5000) text = "[Limite del registro alcanzado]";
            logLines++;
            try { File.AppendAllText(logPath, DateTime.Now.ToString("yyyy-MM-dd HH:mm:ss") + " " + text + Environment.NewLine, Encoding.UTF8); }
            catch { /* A logging failure must not terminate Agent2. */ }
        }
    }

    [STAThread]
    private static void Main() {
        using (Mutex gate = new Mutex(false, LauncherMutex)) {
            bool owned = false;
            try {
                if (RestoreExisting()) return;
                try { owned = gate.WaitOne(0); } catch (AbandonedMutexException) { owned = true; }
                if (!owned || BusyAgent()) {
                    if (!RestoreExisting()) Notice("TARKOIDE ya esta abierto, iniciandose o realizando una operacion. No se abrio otra instancia.", MessageBoxIcon.Information);
                    return;
                }
                // Check again after acquiring the launcher lock.
                if (RestoreExisting()) return;
                string root = AppDomain.CurrentDomain.BaseDirectory;
                string app = Path.Combine(root, "Aplicacion");
                string agent = Path.Combine(app, "Tarkoide-Agent2-Preview-v16.ps1");
                if (!File.Exists(agent)) throw new FileNotFoundException("No se encontro Agent2 v16.", agent);
                string ps = Path.Combine(Environment.SystemDirectory, @"WindowsPowerShell\v1.0\powershell.exe");
                if (!File.Exists(ps)) throw new FileNotFoundException("No se encontro Windows PowerShell.", ps);
                string logs = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), @"TarkoideLauncher\Registros");
                Directory.CreateDirectory(logs);
                logPath = Path.Combine(logs, "arranque-" + DateTime.Now.ToString("yyyyMMdd-HHmmss") + "-" + Guid.NewGuid().ToString("N").Substring(0,8) + ".log");
                File.WriteAllText(logPath, "TARKOIDE Launcher v02" + Environment.NewLine, Encoding.UTF8);
                string cfg = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), @"TarkoideLauncher\sync-v02.txt");
                if (!File.Exists(cfg)) throw new FileNotFoundException("Falta la configuracion Sync del usuario. Ejecutar el instalador v02.", cfg);
                string sync = File.ReadAllText(cfg, Encoding.UTF8);
                if (sync.Length < 4 || !Char.IsLetter(sync[0]) || sync[1] != ':' || sync[2] != '\\' || sync.IndexOfAny(new char[] { '"', '\r', '\n', '\0' }) >= 0 || !Path.GetFileName(sync).Equals("TarkoideSync", StringComparison.OrdinalIgnoreCase))
                    throw new InvalidDataException("Ruta Sync invalida. Revisar configuracion.");
                // Keep the chosen path even when Drive is offline; Agent2 retries on subsequent reads.
                Log("Inicio de Agent2 v16 en modo autonomo con Sync configurado.");
                ProcessStartInfo info = new ProcessStartInfo();
                info.FileName = ps;
                info.Arguments = "-NoProfile -STA -ExecutionPolicy RemoteSigned -File \"" + agent + "\" -Autonomo -CarpetaSync \"" + sync + "\"";
                info.WorkingDirectory = app;
                info.UseShellExecute = false;
                // CREATE_NO_WINDOW: no console is allocated. Do not use WindowStyle.Hidden.
                info.CreateNoWindow = true;
                info.RedirectStandardOutput = true;
                info.RedirectStandardError = true;
                using (Process child = new Process()) {
                    child.StartInfo = info;
                    child.OutputDataReceived += delegate(object sender, DataReceivedEventArgs e) { if (e.Data != null) Log("OUT | " + e.Data); };
                    child.ErrorDataReceived += delegate(object sender, DataReceivedEventArgs e) { if (e.Data != null) Log("ERR | " + e.Data); };
                    if (!child.Start()) throw new InvalidOperationException("No se pudo iniciar PowerShell.");
                    Log("Proceso iniciado: " + child.Id);
                    child.BeginOutputReadLine();
                    child.BeginErrorReadLine();
                    child.WaitForExit(); // Keeps the launcher lock; no forced termination of Agent2.
                    Log("Salida del proceso: " + child.ExitCode);
                    if (child.ExitCode != 0) Notice("TARKOIDE finalizo con un error (codigo " + child.ExitCode + ").\nRegistro:\n" + logPath, MessageBoxIcon.Error);
                }
            } catch (Exception e) {
                Log("ERROR | " + e.ToString());
                Notice("No se pudo completar el inicio de TARKOIDE.\n" + e.Message + (logPath == null ? "" : "\nRegistro:\n" + logPath), MessageBoxIcon.Error);
            } finally { if (owned) gate.ReleaseMutex(); }
        }
    }
}
'@
$stage = Join-Path $root ('.launcher-build-' + [guid]::NewGuid().ToString('N'))
$null = New-Item -ItemType Directory -Path $stage
try {
    $source = Join-Path $stage 'Launcher.cs'
    $tempExe = Join-Path $stage 'Tarkoide-Launcher-v02.exe'
    [IO.File]::WriteAllText($source, $code, (New-Object Text.UTF8Encoding($true)))
    & $compiler '/nologo' '/target:winexe' '/optimize+' '/reference:System.Windows.Forms.dll' "/out:$tempExe" $source
    if ($LASTEXITCODE -ne 0 -or !(Test-Path -LiteralPath $tempExe -PathType Leaf)) { throw 'No se pudo compilar el lanzador.' }
    # Configure only the current Windows user, without replacing a different destination.
    [void][IO.Directory]::CreateDirectory($configDir)
    if (!(Test-Path -LiteralPath $config)) {
        $cfgTmp = Join-Path $configDir ('sync-v02-' + [guid]::NewGuid().ToString('N') + '.tmp')
        try {
            [IO.File]::WriteAllText($cfgTmp, $syncPath, (New-Object Text.UTF8Encoding($false)))
            [IO.File]::Move($cfgTmp, $config)
        } finally { if (Test-Path -LiteralPath $cfgTmp) { Remove-Item -LiteralPath $cfgTmp -ErrorAction SilentlyContinue } }
    }
    if ([IO.File]::ReadAllText($config) -ine $syncPath) { throw 'Configuracion Sync no verificable.' }
    # Move without replacing any pre-existing launcher.
    [IO.File]::Move($tempExe, $exe)
    $shortcut = $wsh.CreateShortcut($link)
    $shortcut.TargetPath = $exe
    $shortcut.WorkingDirectory = $root
    $shortcut.Description = 'TARKOIDE Agent2 v16 - autonomia y Sync'
    $shortcut.Save()
    $saved = $wsh.CreateShortcut($link)
    if ($saved.TargetPath -ine $exe) { throw 'No se pudo verificar el destino del acceso directo.' }
    if ((Get-FileHash -LiteralPath $agent -Algorithm SHA256).Hash -cne $hashBefore) { throw 'Agent2 cambio durante la instalacion. Revisar antes de continuar.' }
    Write-Host 'TARKOIDE | Lanzador v02 instalado.' -ForegroundColor Green
    Write-Host "EXE: $exe"
    Write-Host "Acceso directo: $link"
    Write-Host "Sync autorizado: $syncPath"
    Write-Host "Configuracion local: $config"
    Write-Host 'SHA-256 de Agent2 v16: sin cambios.' -ForegroundColor Green
    Write-Host 'No se inicio TARKOIDE ni se enviaron datos. Core y ciclos no modificados.' -ForegroundColor Cyan
} finally {
    # Only delete the unique staging directory created above.
    if (Test-Path -LiteralPath $stage -PathType Container) { Remove-Item -LiteralPath $stage -Recurse -Force -ErrorAction SilentlyContinue }
}
