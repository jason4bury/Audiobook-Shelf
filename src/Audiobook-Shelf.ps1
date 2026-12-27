<#
.SYNOPSIS
    Audiobook Shelf - a player for audiobooks and audio dramas that remembers where you stopped.

.DESCRIPTION
    Shows the audiobooks and audio dramas in your library folders as a shelf of covers and plays them,
    remembering where you stopped in every book. Chapters, speed, a sleep timer, a Continue listening
    list and a Finished list.

    Project layout (house style):
        <project>\Source\               the git repo (this script is in Source\src\)
        <project>\Source\assets\        icon (.ico) and logo (.png)
        <project>\Builds\               "Audiobook Shelf v<version>\" release folders, their zips and
                                        "Audiobook Shelf.lnk", made by Build.cmd (no exe)
    Settings and where you stopped: %APPDATA%\Audiobook Shelf
    Library cache, covers and play links: %LOCALAPPDATA%\Audiobook Shelf

.NOTES
    Author:    Jason Rhodes
    Copyright: (c) 2026 Jason Rhodes - MIT licence (see LICENSE)
    Version:   see $script:AppVersion below and CHANGELOG.md
    Runs in Windows PowerShell 5.1 on an STA thread (WPF needs it).
#>

#Requires -Version 5.1

$ErrorActionPreference = 'Stop'

# The version lives here and in CHANGELOG.md; Build.cmd stops if they disagree.
# Two-digit minor: 1.00, 1.01 ... 1.10. The release folder is "Audiobook Shelf v<version>".
$script:AppName     = 'Audiobook Shelf'
$script:AppVersion  = '1.04'
$script:Description = 'PowerShell/WPF tool for playing audiobooks and audio dramas and remembering where you stopped in each one'
$script:Copyright   = 'Copyright (c) 2026 Jason Rhodes'
$script:RepoUrl     = 'https://github.com/jason4bury/Audiobook-Shelf'
$script:IsPrivate   = $false   # private tools keep their data in <project>\Data, inside the vault
$script:AppId       = 'jason4bury.Audiobook-Shelf'   # taskbar ID; the shortcut made by New-AudiobookShelfShortcut.ps1 uses the same one

# The app's one colour, fixed at build time (no colour setting in the app). Change it here only;
# the light and dark shades are worked out from it. tools\Make-Icon.ps1 -Colour draws the icon to match.
$script:AccentColour = '#5F8A68'   # Sage (chosen at build time; no colour setting in the app)
$script:FillColour   = '#4A6E52'   # a darker sage behind white text, so it stays easy to read (5.8:1)
if ($env:ABS_PREVIEW_ACCENT -match '^#[0-9A-Fa-f]{6}$') { $script:AccentColour = $env:ABS_PREVIEW_ACCENT }   # only for making colour previews

# ---------------------------------------------------------------------------
#  Where is everything? No exe: this script runs from Source\src\ (while
#  developing) or from a release folder, Builds\Audiobook Shelf v<version>\ (or
#  wherever the release zip was unpacked), with assets\ beside it.
# ---------------------------------------------------------------------------
# WPF needs an STA thread. Started any other way, restart in Windows PowerShell with -STA.
if ([Threading.Thread]::CurrentThread.GetApartmentState() -ne 'STA') {
    $ps = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
    Start-Process -FilePath $ps -ArgumentList @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-STA', '-WindowStyle', 'Hidden', '-File', "`"$PSCommandPath`"")
    return
}

# One taskbar button with the tool's own icon (not PowerShell's), and pinning it pins the tool.
try {
    Add-Type -Namespace 'HomeTool' -Name 'Shell' -MemberDefinition '[DllImport("shell32.dll", CharSet = CharSet.Unicode)] public static extern int SetCurrentProcessExplicitAppUserModelID(string appId);'
    [void][HomeTool.Shell]::SetCurrentProcessExplicitAppUserModelID($script:AppId)
} catch { Write-Verbose "No taskbar ID: $($_.Exception.Message)" }

$script:ProgramDir = Split-Path -Parent $PSCommandPath
function Find-Beside([string]$Name) {
    <# A folder beside the script (release folder) or one up from it (Source\src while developing). #>
    $hit = @((Join-Path $script:ProgramDir $Name), (Join-Path (Split-Path -Parent $script:ProgramDir) $Name)) |
        Where-Object { Test-Path -LiteralPath $_ } | Select-Object -First 1
    if ($hit) { return $hit }
    return (Join-Path $script:ProgramDir $Name)
}
$script:AssetsDir = Find-Beside 'assets'

function Get-DataDir {
    <# Public tools: %APPDATA%\<App Name>. Never inside Source\ (keeps personal data out of git) or a
       release folder (each version has its own). ABS_DATA_DIR overrides it (for tests). #>
    if ($env:ABS_DATA_DIR) { return $env:ABS_DATA_DIR }
    if (-not $script:IsPrivate) { return (Join-Path $env:APPDATA $script:AppName) }
    $up = Split-Path -Parent $script:ProgramDir
    if (@('Source', 'Builds') -contains (Split-Path -Leaf $up)) { return (Join-Path (Split-Path -Parent $up) 'Data') }
    return (Join-Path $script:ProgramDir 'Data')
}
$script:DataDir      = Get-DataDir
$script:LocalDir     = if ($env:ABS_DATA_DIR) { Join-Path $env:ABS_DATA_DIR 'Local' } else { Join-Path $env:LOCALAPPDATA $script:AppName }
$script:SettingsPath = Join-Path $script:DataDir 'settings.json'
$script:ProgressPath = Join-Path $script:DataDir 'progress.json'
$script:EditsPath = Join-Path $script:DataDir 'book-details.json'
$script:LogPath      = Join-Path $script:DataDir "$($script:AppName).log"
$script:CachePath    = Join-Path $script:LocalDir 'library-cache.json'
$script:CoversDir    = Join-Path $script:LocalDir 'Covers'
$script:PlayDir      = Join-Path $script:LocalDir 'Play'
foreach ($d in $script:DataDir, $script:LocalDir, $script:CoversDir) {
    if (-not (Test-Path -LiteralPath $d)) { New-Item -ItemType Directory -Path $d -Force | Out-Null }
}

Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase, System.Xaml, System.Windows.Forms, System.Drawing

# ---------------------------------------------------------------------------
#  Home Tools folder picker (shared helper, v1.00)
#
#  Windows' own Explorer-style "Select Folder" box (IFileOpenDialog with
#  FOS_PICKFOLDERS) in place of the old "Browse For Folder" tree.
#
#  HomeTools.FolderDialog has the same members as
#  System.Windows.Forms.FolderBrowserDialog, so a tool swaps
#      New-Object System.Windows.Forms.FolderBrowserDialog
#  for
#      New-Object HomeTools.FolderDialog
#  and keeps the rest of its code (Description, SelectedPath, ShowDialog,
#  Dispose, the "-eq 'OK'" checks).
#
#  - Description becomes the box's title; SelectedPath is where it opens
#    (or the nearest folder above it that still exists).
#  - ShowDialog() / ShowDialog($owner): $owner can be a WinForms form, a WPF
#    window, a window handle or nothing (then the active window owns it).
#  - Returns [System.Windows.Forms.DialogResult] OK / Cancel when WinForms is
#    loaded, or the text 'OK' / 'Cancel' when it isn't (compares the same).
#  - No generic collections, so it compiles in Windows PowerShell 5.1 and
#    PowerShell 7 alike.
#
#  Canonical copy: E:\Created\_shared\Folder-Picker\Folder-Picker.ps1.
#  Tools are single-file builds, so each tool carries its own copy of this block.
# ---------------------------------------------------------------------------
if (-not ('HomeTools.FolderDialog' -as [type])) {
    Add-Type -TypeDefinition @'
using System;
using System.IO;
using System.Reflection;
using System.Runtime.InteropServices;
namespace HomeTools {
    [ComImport, Guid("DC1C5A9C-E88A-4dde-A5A1-60F82A20AEF7")] internal class FileOpenDialogCom { }
    [ComImport, Guid("43826D1E-E718-42EE-BC55-A1E261C37BFE"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    internal interface IShellItem {
        void BindToHandler(IntPtr pbc, ref Guid bhid, ref Guid riid, out IntPtr ppv);
        void GetParent(out IShellItem ppsi);
        void GetDisplayName(uint sigdnName, [MarshalAs(UnmanagedType.LPWStr)] out string ppszName);
        void GetAttributes(uint sfgaoMask, out uint psfgaoAttribs);
        void Compare(IShellItem psi, uint hint, out int piOrder);
    }
    [ComImport, Guid("42f85136-db7e-439c-85f1-e4075d135fc8"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    internal interface IFileOpenDialog {
        [PreserveSig] int Show(IntPtr parent);
        void SetFileTypes(uint cFileTypes, IntPtr rgFilterSpec);
        void SetFileTypeIndex(uint iFileType);
        void GetFileTypeIndex(out uint piFileType);
        void Advise(IntPtr pfde, out uint pdwCookie);
        void Unadvise(uint dwCookie);
        void SetOptions(uint fos);
        void GetOptions(out uint pfos);
        void SetDefaultFolder(IShellItem psi);
        void SetFolder(IShellItem psi);
        void GetFolder(out IShellItem ppsi);
        void GetCurrentSelection(out IShellItem ppsi);
        void SetFileName([MarshalAs(UnmanagedType.LPWStr)] string pszName);
        void GetFileName([MarshalAs(UnmanagedType.LPWStr)] out string pszName);
        void SetTitle([MarshalAs(UnmanagedType.LPWStr)] string pszTitle);
        void SetOkButtonLabel([MarshalAs(UnmanagedType.LPWStr)] string pszText);
        void SetFileNameLabel([MarshalAs(UnmanagedType.LPWStr)] string pszLabel);
        void GetResult(out IShellItem ppsi);
    }
    public class FolderDialog : IDisposable {
        [DllImport("shell32.dll", CharSet = CharSet.Unicode, PreserveSig = false)]
        private static extern void SHCreateItemFromParsingName(string pszPath, IntPtr pbc, ref Guid riid, out IShellItem ppv);
        [DllImport("user32.dll")] private static extern IntPtr GetActiveWindow();

        public string Description = "";
        public string SelectedPath = "";
        public string InitialDirectory = "";
        public string OkButtonLabel = "";
        public bool ShowNewFolderButton = true;      // kept for FolderBrowserDialog code; the new box always has New folder
        public bool UseDescriptionForTitle = true;
        public bool AutoUpgradeEnabled = true;      // kept for FolderBrowserDialog code; always the new box
        public object RootFolder;                    // kept for FolderBrowserDialog code; not used
        public object Tag;

        public object ShowDialog() { return ShowDialog(null); }

        public object ShowDialog(object owner) {
            IFileOpenDialog dlg = (IFileOpenDialog)new FileOpenDialogCom();
            try {
                uint options;
                dlg.GetOptions(out options);
                dlg.SetOptions(options | 0x20 | 0x40 | 0x800);   // pick folders, file system only, must exist
                if (!string.IsNullOrEmpty(Description)) { dlg.SetTitle(Description.Replace("\r", " ").Replace("\n", " ")); }
                if (!string.IsNullOrEmpty(OkButtonLabel)) { dlg.SetOkButtonLabel(OkButtonLabel); }
                string start = NearestFolder(string.IsNullOrEmpty(SelectedPath) ? InitialDirectory : SelectedPath);
                if (start != null) {
                    try { Guid g = typeof(IShellItem).GUID; IShellItem item; SHCreateItemFromParsingName(start, IntPtr.Zero, ref g, out item); dlg.SetFolder(item); }
                    catch (Exception) { }
                }
                if (dlg.Show(OwnerHandle(owner)) != 0) { return Result("Cancel"); }
                IShellItem result;
                dlg.GetResult(out result);
                string path;
                result.GetDisplayName(0x80058000, out path);   // SIGDN_FILESYSPATH
                SelectedPath = path;
                return Result("OK");
            } finally { Marshal.ReleaseComObject(dlg); }
        }

        public void Reset() { Description = ""; SelectedPath = ""; InitialDirectory = ""; OkButtonLabel = ""; }
        public void Dispose() { }

        private static string NearestFolder(string path) {
            try {
                string p = string.IsNullOrEmpty(path) ? null : path.Trim().Trim('"');
                while (!string.IsNullOrEmpty(p)) {
                    if (Directory.Exists(p)) { return p; }
                    p = Path.GetDirectoryName(p);
                }
            } catch (Exception) { }
            return null;
        }

        private static IntPtr OwnerHandle(object owner) {
            try {
                if (owner is IntPtr) { return (IntPtr)owner; }
                if (owner != null) {
                    PropertyInfo h = owner.GetType().GetProperty("Handle");
                    if (h != null && h.PropertyType == typeof(IntPtr)) { return (IntPtr)h.GetValue(owner, null); }
                    Type helper = FindType("System.Windows.Interop.WindowInteropHelper");   // WPF window
                    if (helper != null) {
                        object w = Activator.CreateInstance(helper, new object[] { owner });
                        return (IntPtr)helper.GetProperty("Handle").GetValue(w, null);
                    }
                }
            } catch (Exception) { }
            return GetActiveWindow();
        }

        private static object Result(string name) {
            Type t = FindType("System.Windows.Forms.DialogResult");
            if (t != null) { return Enum.Parse(t, name); }
            return name;
        }

        private static Type FindType(string fullName) {
            foreach (Assembly a in AppDomain.CurrentDomain.GetAssemblies()) {
                Type t = a.GetType(fullName, false);
                if (t != null) { return t; }
            }
            return null;
        }
    }
}
'@
}


# Shelf tiles that tell the window when they change (so progress bars move without redrawing the
# shelf), and covers from Windows' own thumbnails (the picture inside an MP3 or M4B).
if (-not ('AudiobookShelf.Tile' -as [type])) {
    Add-Type -ReferencedAssemblies System.Drawing -TypeDefinition @'
using System;
using System.ComponentModel;
using System.Runtime.InteropServices;
namespace AudiobookShelf {
    public class Tile : INotifyPropertyChanged {
        public event PropertyChangedEventHandler PropertyChanged;
        private void Changed(string name) { PropertyChangedEventHandler h = PropertyChanged; if (h != null) h(this, new PropertyChangedEventArgs(name)); }
        public string Id { get; set; }
        public object Book { get; set; }
        public string Series { get; set; }
public string Company { get; set; }
public string SortCompany { get; set; }
        public string SortTitle { get; set; }
        public string SortAuthor { get; set; }
        public DateTime Added { get; set; }
        private string title = ""; public string Title { get { return title; } set { title = value; Changed("Title"); } }
        private string author = ""; public string Author { get { return author; } set { author = value; Changed("Author"); } }
        private string progressText = ""; public string ProgressText { get { return progressText; } set { progressText = value; Changed("ProgressText"); } }
        private double progress; public double Progress { get { return progress; } set { progress = value; Changed("Progress"); } }
        private DateTime lastPlayed; public DateTime LastPlayed { get { return lastPlayed; } set { lastPlayed = value; Changed("LastPlayed"); } }
        private object cover; public object Cover { get { return cover; } set { cover = value; Changed("Cover"); Changed("CoverVisibility"); Changed("PlaceholderVisibility"); } }
        public string CoverVisibility { get { return cover == null ? "Collapsed" : "Visible"; } }
        public string PlaceholderVisibility { get { return cover == null ? "Visible" : "Collapsed"; } }
        private bool playing; public bool Playing { get { return playing; } set { playing = value; Changed("Playing"); Changed("PlayingVisibility"); } }
        public string PlayingVisibility { get { return playing ? "Visible" : "Collapsed"; } }
    }

    public static class ShellThumb {
        [ComImport, Guid("bcc18b79-ba16-442f-80c4-8a59c30c463b"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
        private interface IShellItemImageFactory { [PreserveSig] int GetImage(SIZE size, int flags, out IntPtr phbm); }
        [StructLayout(LayoutKind.Sequential)] private struct SIZE { public int cx; public int cy; }
        [DllImport("shell32.dll", CharSet = CharSet.Unicode, PreserveSig = false)]
        private static extern void SHCreateItemFromParsingName(string path, IntPtr pbc, [MarshalAs(UnmanagedType.LPStruct)] Guid riid, [MarshalAs(UnmanagedType.Interface)] out IShellItemImageFactory ppv);
        [DllImport("gdi32.dll")] private static extern bool DeleteObject(IntPtr h);
        // Saves the file's own picture (not a generic icon) as a JPEG; false if it has none.
        public static bool Save(string file, string outPath, int size) {
            try {
                IShellItemImageFactory f;
                SHCreateItemFromParsingName(file, IntPtr.Zero, typeof(IShellItemImageFactory).GUID, out f);
                IntPtr hb;
                SIZE s; s.cx = size; s.cy = size;
                int hr = f.GetImage(s, 0x08, out hb);   // SIIGBF_THUMBNAILONLY: no icon if there's no picture
                if (hr != 0 || hb == IntPtr.Zero) return false;
                try { using (System.Drawing.Image img = System.Drawing.Image.FromHbitmap(hb)) { img.Save(outPath, System.Drawing.Imaging.ImageFormat.Jpeg); } }
                finally { DeleteObject(hb); }
                return true;
            } catch { return false; /* no picture Windows can make: no cover */ }
        }
    }
}
'@
}

# ---------------------------------------------------------------------------
#  Small helpers
# ---------------------------------------------------------------------------
$script:Inv = [Globalization.CultureInfo]::InvariantCulture

function Write-AppLog {
    param([string]$Message)
    try { Add-Content -LiteralPath $script:LogPath -Value ('{0}  {1}' -f (Get-Date).ToString('yyyy-MM-dd HH:mm:ss'), $Message) -Encoding UTF8 }
    catch { Write-Verbose "Couldn't write the log: $($_.Exception.Message)" }
}

function Get-AssetImage {
    <# A frozen image for a WPF Image or window Icon, or $null if the asset is missing. #>
    param([string]$Name)
    $path = Join-Path $script:AssetsDir $Name
    if (-not (Test-Path -LiteralPath $path)) { return $null }
    if ($Name -like '*.ico') { return [Windows.Media.Imaging.BitmapFrame]::Create((New-Object IO.MemoryStream (, [IO.File]::ReadAllBytes($path))), 'None', 'OnLoad') }   # every size of the .ico, so the taskbar and title bar get a sharp, full-size icon
    $img = New-Object Windows.Media.Imaging.BitmapImage
    $img.BeginInit()
    $img.StreamSource = New-Object IO.MemoryStream (, [IO.File]::ReadAllBytes($path))
    $img.CacheOption = 'OnLoad'
    $img.EndInit(); $img.Freeze()
    return $img
}

function Get-AppSetting {
    <# Settings from settings.json in the data folder, with the defaults for anything unset. #>
    $s = [ordered]@{
        Look        = 'System'     # Light, Dark or System (the same as Windows)
        Folders     = @()          # library folders
        FfprobePath = ''           # ffprobe.exe, for M4B chapters and tags (found by itself if empty)
        BackSeconds = 5            # how far back to go when you carry on
        Speed       = 1.0
        Volume      = 0.8
        Sort        = 'Company'    # Company, Title, Author, LastPlayed or Added
        Kind        = 'All'        # All, Audiobook or Drama (the Show box)
        SearchIn    = 'All'        # All, Title, Author, Narrator or Company
        DramaCompanies = ''        # names whose releases count as audio dramas, comma-separated
        TopFolder   = 'Author'     # the first folder under a library folder: Author, or Company (who released it)
        Tab         = ''           # the tab it was on
        Window      = ''           # where the window was last: left,top,width,height,maximised
    }
    if (Test-Path -LiteralPath $script:SettingsPath) {
        try {
            $j = Get-Content -LiteralPath $script:SettingsPath -Raw -Encoding UTF8 | ConvertFrom-Json
            foreach ($p in $j.PSObject.Properties) {
                if (-not $s.Contains($p.Name)) { continue }
                switch ($p.Name) {
                    'Folders' { $s.Folders = @(@($p.Value) | Where-Object { $_ } | ForEach-Object { [string]$_ }) }
                    { $_ -in 'Speed', 'Volume' } { try { $s[$p.Name] = [double]$p.Value } catch { Write-Verbose 'bad number' } }
                    'BackSeconds' { try { $s.BackSeconds = [int]$p.Value } catch { Write-Verbose 'bad number' } }
                    default { $s[$p.Name] = [string]$p.Value }
                }
            }
        } catch { Write-AppLog "settings.json couldn't be read: $($_.Exception.Message)" }
    }
    if ($s.Speed -lt 0.5 -or $s.Speed -gt 2.5) { $s.Speed = 1.0 }
    if ($s.Volume -lt 0 -or $s.Volume -gt 1) { $s.Volume = 0.8 }
    if ($s.Sort -notin 'Company', 'Title', 'Author', 'LastPlayed', 'Added') { $s.Sort = 'Company' }
    if ($s.TopFolder -notin 'Author', 'Company') { $s.TopFolder = 'Author' }
    if ($s.Kind -notin 'All', 'Audiobook', 'Drama') { $s.Kind = 'All' }
    if ($s.SearchIn -notin 'All', 'Title', 'Author', 'Narrator', 'Company') { $s.SearchIn = 'All' }
    return $s
}

function Save-AppSetting {
    try {
        $o = [ordered]@{}
        foreach ($k in $script:Settings.Keys) { $o[$k] = $script:Settings[$k] }
        $o.Folders = [object[]]@($script:Settings.Folders)
        ConvertTo-Json -InputObject ([pscustomobject]$o) -Depth 4 | Set-Content -LiteralPath $script:SettingsPath -Encoding UTF8
    } catch { Write-AppLog "settings.json couldn't be saved: $($_.Exception.Message)" }
}

function Format-Clock([double]$Seconds) {
    <# 1:02:03 or 2:03 #>
    if ($Seconds -lt 0 -or [double]::IsNaN($Seconds)) { $Seconds = 0 }
    $t = [TimeSpan]::FromSeconds([Math]::Floor($Seconds))
    if ($t.TotalHours -ge 1) { return ('{0}:{1:00}:{2:00}' -f [int][Math]::Floor($t.TotalHours), $t.Minutes, $t.Seconds) }
    return ('{0}:{1:00}' -f $t.Minutes, $t.Seconds)
}

function Format-Length([double]$Seconds) {
    <# 3h 24m, 45m or 30s #>
    if ($Seconds -le 0) { return '' }
    $t = [TimeSpan]::FromSeconds([Math]::Round($Seconds))
    if ($t.TotalHours -ge 1) { return ('{0}h {1}m' -f [int][Math]::Floor($t.TotalHours), $t.Minutes) }
    if ($t.TotalMinutes -ge 1) { return ('{0}m' -f [int][Math]::Floor($t.TotalMinutes)) }
    return ('{0}s' -f $t.Seconds)
}

# ---------------------------------------------------------------------------
#  Look: Light, Dark or System (follow Windows, the default), used from the next start.
#  The colour is $script:AccentColour at the top; there is no colour setting.
# ---------------------------------------------------------------------------
$script:Settings = Get-AppSetting
$script:StartLook = $script:Settings.Look
function Test-DarkLook {
    switch ($script:Settings.Look) {
        'Dark' { return $true }
        'Light' { return $false }
        default {
            try { return ([int](Get-ItemProperty 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize' -Name AppsUseLightTheme -ErrorAction Stop).AppsUseLightTheme -eq 0) }
            catch { return $false }   # no Windows look setting to read: use the light look
        }
    }
}
$script:Dark = Test-DarkLook
if ($env:ABS_LOOK -eq 'Dark') { $script:Dark = $true } elseif ($env:ABS_LOOK -eq 'Light') { $script:Dark = $false }   # only for screenshots
function Get-Mix([string]$A, [string]$B, [double]$Part) {
    <# Colour A mixed with colour B: Part 0 is all B, 1 is all A. #>
    $ca = [Windows.Media.ColorConverter]::ConvertFromString($A); $cb = [Windows.Media.ColorConverter]::ConvertFromString($B)
    $m = { param($x, $y) [byte][Math]::Round($x * $Part + $y * (1 - $Part)) }
    return '#{0:X2}{1:X2}{2:X2}' -f (& $m $ca.R $cb.R), (& $m $ca.G $cb.G), (& $m $ca.B $cb.B)
}
$tint = if ($script:Dark) {
    @{ Accent = (Get-Mix $script:AccentColour '#FFFFFF' 0.62); Select = (Get-Mix $script:AccentColour '#121418' 0.42); Hover = (Get-Mix $script:AccentColour '#121418' 0.2); Band = (Get-Mix $script:AccentColour '#121418' 0.16) }
} else {
    @{ Accent = $script:FillColour; Select = (Get-Mix $script:AccentColour '#FFFFFF' 0.2); Hover = (Get-Mix $script:AccentColour '#FFFFFF' 0.09); Band = (Get-Mix $script:AccentColour '#FFFFFF' 0.12) }
}
$script:Palette = if ($script:Dark) {
    @{ Page = '#121418'; Card = '#1A1D23'; Line = '#2C313A'; ScrollThumb = '#2C313A'; Ink = '#E6E9EF'; Soft = '#9AA2B1'; AccentInk = '#FFFFFF'
       Field = '#101216'; Good = '#6CC48A'; Warn = '#E8A93E'; Bad = '#F07178'; Shade = '#0C0E11' }
} else {
    @{ Page = '#F3F5F2'; Card = '#FFFFFF'; Line = '#D8DDD6'; ScrollThumb = '#858C85'; Ink = '#1B1F1C'; Soft = '#5A635C'; AccentInk = '#FFFFFF'
       Field = '#FFFFFF'; Good = '#2E7D4F'; Warn = '#9A5B00'; Bad = '#B3261E'; Shade = '#E4E9E2' }
}
foreach ($k in $tint.Keys) { $script:Palette[$k] = $tint[$k] }
$script:Palette['Fill'] = $script:FillColour   # buttons, ticks and the placeholder covers: white text on it stays readable in both looks
$script:BrushConv = New-Object Windows.Media.BrushConverter
function Get-Brush([string]$Key) { return $script:BrushConv.ConvertFromString($script:Palette[$Key]) }

function Set-TitleBar([Windows.Window]$Window) {
    <# A dark title bar in the dark look (Windows 10 20H1 and later; older Windows ignores it). #>
    if (-not $script:Dark) { return }
    try {
        if (-not ('AbsDwm' -as [type])) { Add-Type -Namespace '' -Name 'AbsDwm' -MemberDefinition '[DllImport("dwmapi.dll")] public static extern int DwmSetWindowAttribute(System.IntPtr h, int a, ref int v, int s);' }
        $h = (New-Object Windows.Interop.WindowInteropHelper $Window).EnsureHandle()
        $on = 1; [void][AbsDwm]::DwmSetWindowAttribute($h, 20, [ref]$on, 4)
    } catch { Write-Verbose 'no dark title bar' }
}

function Expand-Xaml([string]$Xaml) {
    <# Puts the look's colours into a window's XAML ({Page}, {Ink} ...) and the shared styles in place of STYLES. #>
    $Xaml = $Xaml.Replace('STYLES', $script:Styles)
    foreach ($k in $script:Palette.Keys) { $Xaml = $Xaml.Replace("{$k}", $script:Palette[$k]) }
    return $Xaml
}

function New-XamlWindow {
    param([Parameter(Mandatory)][string]$Xaml, [Windows.Window]$Owner)
    $w = [Windows.Markup.XamlReader]::Load((New-Object System.Xml.XmlNodeReader ([xml](Expand-Xaml $Xaml))))
    if ($Owner) { $w.Owner = $Owner; $w.Icon = $Owner.Icon }
    elseif ($script:AppIcon) { $w.Icon = $script:AppIcon }
    $w.Add_SourceInitialized({ Set-TitleBar $this })
    return $w
}
$script:AppIcon = Get-AssetImage 'Audiobook-Shelf.ico'

# Shared styles: rounded buttons (normal, accent and round), slim scroll bars (as the Home Launcher's),
# text boxes, tick boxes, round choice buttons, drop-down lists, list rows, menus, sliders and progress bars.
$script:Styles = @'
    <Style TargetType="Button">
      <Setter Property="Foreground" Value="{Ink}"/><Setter Property="Background" Value="{Card}"/><Setter Property="BorderBrush" Value="{Line}"/>
      <Setter Property="Padding" Value="14,6"/><Setter Property="Margin" Value="0,0,8,0"/><Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="Button">
        <Border x:Name="B" Background="{TemplateBinding Background}" BorderBrush="{TemplateBinding BorderBrush}" BorderThickness="1" CornerRadius="6" Padding="{TemplateBinding Padding}" RenderTransformOrigin="0.5,0.5">
          <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/></Border>
        <ControlTemplate.Triggers>
          <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="B" Property="Background" Value="{Hover}"/></Trigger>
          <Trigger Property="IsPressed" Value="True">
            <Setter TargetName="B" Property="Background" Value="{Select}"/><Setter TargetName="B" Property="BorderBrush" Value="{Accent}"/>
            <Setter TargetName="B" Property="RenderTransform"><Setter.Value><ScaleTransform ScaleX="0.96" ScaleY="0.96"/></Setter.Value></Setter>
          </Trigger>
          <Trigger Property="IsEnabled" Value="False"><Setter TargetName="B" Property="Opacity" Value="0.5"/></Trigger>
        </ControlTemplate.Triggers></ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style x:Key="Accent" TargetType="Button" BasedOn="{StaticResource {x:Type Button}}">
      <Setter Property="Background" Value="{Fill}"/><Setter Property="Foreground" Value="{AccentInk}"/><Setter Property="BorderBrush" Value="{Fill}"/><Setter Property="FontWeight" Value="SemiBold"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="Button">
        <Border x:Name="B" Background="{TemplateBinding Background}" BorderThickness="0" CornerRadius="6" Padding="{TemplateBinding Padding}" RenderTransformOrigin="0.5,0.5">
          <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/></Border>
        <ControlTemplate.Triggers>
          <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="B" Property="Opacity" Value="0.88"/></Trigger>
          <Trigger Property="IsPressed" Value="True">
            <Setter TargetName="B" Property="Opacity" Value="0.7"/>
            <Setter TargetName="B" Property="RenderTransform"><Setter.Value><ScaleTransform ScaleX="0.96" ScaleY="0.96"/></Setter.Value></Setter>
          </Trigger>
          <Trigger Property="IsEnabled" Value="False"><Setter TargetName="B" Property="Opacity" Value="0.45"/></Trigger>
        </ControlTemplate.Triggers></ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style x:Key="Small" TargetType="Button" BasedOn="{StaticResource {x:Type Button}}">
      <Setter Property="Padding" Value="9,4"/><Setter Property="Margin" Value="0,0,6,0"/><Setter Property="FontSize" Value="13"/>
    </Style>
    <Style x:Key="Round" TargetType="Button">
      <Setter Property="Foreground" Value="{Ink}"/><Setter Property="Cursor" Value="Hand"/><Setter Property="Width" Value="40"/><Setter Property="Height" Value="40"/>
      <Setter Property="FontFamily" Value="Segoe MDL2 Assets"/><Setter Property="FontSize" Value="15"/><Setter Property="Margin" Value="3,0"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="Button">
        <Border x:Name="B" Background="Transparent" CornerRadius="20" RenderTransformOrigin="0.5,0.5"><ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/></Border>
        <ControlTemplate.Triggers>
          <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="B" Property="Background" Value="{Hover}"/></Trigger>
          <Trigger Property="IsPressed" Value="True">
            <Setter TargetName="B" Property="Background" Value="{Select}"/>
            <Setter TargetName="B" Property="RenderTransform"><Setter.Value><ScaleTransform ScaleX="0.92" ScaleY="0.92"/></Setter.Value></Setter>
          </Trigger>
          <Trigger Property="IsEnabled" Value="False"><Setter TargetName="B" Property="Opacity" Value="0.4"/></Trigger>
        </ControlTemplate.Triggers></ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style x:Key="BigRound" TargetType="Button" BasedOn="{StaticResource Round}">
      <Setter Property="Width" Value="52"/><Setter Property="Height" Value="52"/><Setter Property="FontSize" Value="20"/><Setter Property="Foreground" Value="{AccentInk}"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="Button">
        <Border x:Name="B" Background="{Fill}" CornerRadius="26" RenderTransformOrigin="0.5,0.5"><ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/></Border>
        <ControlTemplate.Triggers>
          <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="B" Property="Opacity" Value="0.88"/></Trigger>
          <Trigger Property="IsPressed" Value="True">
            <Setter TargetName="B" Property="Opacity" Value="0.7"/>
            <Setter TargetName="B" Property="RenderTransform"><Setter.Value><ScaleTransform ScaleX="0.94" ScaleY="0.94"/></Setter.Value></Setter>
          </Trigger>
          <Trigger Property="IsEnabled" Value="False"><Setter TargetName="B" Property="Opacity" Value="0.4"/></Trigger>
        </ControlTemplate.Triggers></ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style x:Key="BuThumb" TargetType="Thumb">
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="Thumb">
        <Border x:Name="T" CornerRadius="4" Background="{ScrollThumb}"/>
        <ControlTemplate.Triggers>
          <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="T" Property="Background" Value="{Soft}"/></Trigger>
          <Trigger Property="IsDragging" Value="True"><Setter TargetName="T" Property="Background" Value="{Accent}"/></Trigger>
        </ControlTemplate.Triggers>
      </ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style x:Key="BuPage" TargetType="RepeatButton">
      <Setter Property="Focusable" Value="False"/><Setter Property="IsTabStop" Value="False"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="RepeatButton"><Border Background="Transparent"/></ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style TargetType="ScrollBar">
      <Setter Property="Background" Value="Transparent"/>
      <Style.Triggers>
        <Trigger Property="Orientation" Value="Vertical">
          <Setter Property="Width" Value="12"/><Setter Property="MinWidth" Value="12"/>
          <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="ScrollBar">
            <Grid Background="Transparent">
              <Track x:Name="PART_Track" IsDirectionReversed="True" Width="6" HorizontalAlignment="Center" Margin="0,3">
                <Track.DecreaseRepeatButton><RepeatButton Style="{StaticResource BuPage}" Command="ScrollBar.PageUpCommand"/></Track.DecreaseRepeatButton>
                <Track.Thumb><Thumb Style="{StaticResource BuThumb}"/></Track.Thumb>
                <Track.IncreaseRepeatButton><RepeatButton Style="{StaticResource BuPage}" Command="ScrollBar.PageDownCommand"/></Track.IncreaseRepeatButton>
              </Track>
            </Grid>
            <ControlTemplate.Triggers><Trigger Property="IsMouseOver" Value="True"><Setter TargetName="PART_Track" Property="Width" Value="9"/></Trigger></ControlTemplate.Triggers>
          </ControlTemplate></Setter.Value></Setter>
        </Trigger>
        <Trigger Property="Orientation" Value="Horizontal">
          <Setter Property="Height" Value="12"/><Setter Property="MinHeight" Value="12"/>
          <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="ScrollBar">
            <Grid Background="Transparent">
              <Track x:Name="PART_Track" Height="6" VerticalAlignment="Center" Margin="3,0">
                <Track.DecreaseRepeatButton><RepeatButton Style="{StaticResource BuPage}" Command="ScrollBar.PageLeftCommand"/></Track.DecreaseRepeatButton>
                <Track.Thumb><Thumb Style="{StaticResource BuThumb}"/></Track.Thumb>
                <Track.IncreaseRepeatButton><RepeatButton Style="{StaticResource BuPage}" Command="ScrollBar.PageRightCommand"/></Track.IncreaseRepeatButton>
              </Track>
            </Grid>
            <ControlTemplate.Triggers><Trigger Property="IsMouseOver" Value="True"><Setter TargetName="PART_Track" Property="Height" Value="9"/></Trigger></ControlTemplate.Triggers>
          </ControlTemplate></Setter.Value></Setter>
        </Trigger>
      </Style.Triggers>
    </Style>
    <Style x:Key="SlFill" TargetType="RepeatButton">
      <Setter Property="Focusable" Value="False"/><Setter Property="IsTabStop" Value="False"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="RepeatButton"><Border Height="4" CornerRadius="2" Background="{Accent}"/></ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style x:Key="SlThumb" TargetType="Thumb">
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="Thumb">
        <Ellipse x:Name="E" Width="14" Height="14" Fill="{Accent}" Stroke="{Card}" StrokeThickness="2"/>
        <ControlTemplate.Triggers>
          <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="E" Property="Width" Value="16"/><Setter TargetName="E" Property="Height" Value="16"/></Trigger>
        </ControlTemplate.Triggers>
      </ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style TargetType="Slider">
      <Setter Property="Cursor" Value="Hand"/><Setter Property="IsMoveToPointEnabled" Value="True"/><Setter Property="Focusable" Value="False"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="Slider">
        <Grid Height="20" Background="Transparent">
          <Border Height="4" CornerRadius="2" Background="{Line}" VerticalAlignment="Center"/>
          <Track x:Name="PART_Track">
            <Track.DecreaseRepeatButton><RepeatButton Style="{StaticResource SlFill}" Command="Slider.DecreaseLarge"/></Track.DecreaseRepeatButton>
            <Track.Thumb><Thumb Style="{StaticResource SlThumb}"/></Track.Thumb>
            <Track.IncreaseRepeatButton><RepeatButton Style="{StaticResource BuPage}" Command="Slider.IncreaseLarge"/></Track.IncreaseRepeatButton>
          </Track>
        </Grid>
      </ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style TargetType="ProgressBar">
      <Setter Property="Height" Value="4"/><Setter Property="Minimum" Value="0"/><Setter Property="Maximum" Value="100"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="ProgressBar">
        <Grid>
          <Border x:Name="PART_Track" CornerRadius="2" Background="{Line}"/>
          <Border x:Name="PART_Indicator" CornerRadius="2" Background="{Accent}" HorizontalAlignment="Left"/>
        </Grid>
      </ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style TargetType="TextBox">
      <Setter Property="Background" Value="{Field}"/><Setter Property="Foreground" Value="{Ink}"/><Setter Property="BorderBrush" Value="{Line}"/>
      <Setter Property="CaretBrush" Value="{Ink}"/><Setter Property="Padding" Value="8,0"/><Setter Property="VerticalContentAlignment" Value="Center"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="TextBox">
        <Border x:Name="B" Background="{TemplateBinding Background}" BorderBrush="{TemplateBinding BorderBrush}" BorderThickness="1" CornerRadius="6">
          <ScrollViewer x:Name="PART_ContentHost" Margin="{TemplateBinding Padding}" VerticalAlignment="{TemplateBinding VerticalContentAlignment}"/></Border>
        <ControlTemplate.Triggers>
          <Trigger Property="IsKeyboardFocused" Value="True"><Setter TargetName="B" Property="BorderBrush" Value="{Accent}"/></Trigger>
          <Trigger Property="IsEnabled" Value="False"><Setter TargetName="B" Property="Opacity" Value="0.5"/></Trigger>
        </ControlTemplate.Triggers></ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style x:Key="ComboToggle" TargetType="ToggleButton">
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="ToggleButton">
        <Border x:Name="B" Background="{Field}" BorderBrush="{Line}" BorderThickness="1" CornerRadius="6">
          <TextBlock Text="&#xE70D;" FontFamily="Segoe MDL2 Assets" FontSize="10" Foreground="{Soft}" HorizontalAlignment="Right" VerticalAlignment="Center" Margin="0,0,10,0"/>
        </Border>
        <ControlTemplate.Triggers>
          <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="B" Property="BorderBrush" Value="{Accent}"/></Trigger>
        </ControlTemplate.Triggers>
      </ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style TargetType="ComboBox">
      <Setter Property="Foreground" Value="{Ink}"/><Setter Property="Height" Value="32"/><Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="ComboBox">
        <Grid>
          <ToggleButton Style="{StaticResource ComboToggle}" Focusable="False" ClickMode="Press"
                        IsChecked="{Binding IsDropDownOpen, Mode=TwoWay, RelativeSource={RelativeSource TemplatedParent}}"/>
          <ContentPresenter Content="{TemplateBinding SelectionBoxItem}" Margin="10,0,28,0" VerticalAlignment="Center" IsHitTestVisible="False"/>
          <Popup IsOpen="{TemplateBinding IsDropDownOpen}" Placement="Bottom" AllowsTransparency="True" Focusable="False" PopupAnimation="Fade">
            <Border Background="{Card}" BorderBrush="{Line}" BorderThickness="1" CornerRadius="6" Padding="4" Margin="0,4,0,0"
                    MinWidth="{Binding ActualWidth, RelativeSource={RelativeSource TemplatedParent}}">
              <ScrollViewer MaxHeight="420" VerticalScrollBarVisibility="Auto"><ItemsPresenter/></ScrollViewer>
            </Border>
          </Popup>
        </Grid>
        <ControlTemplate.Triggers><Trigger Property="IsEnabled" Value="False"><Setter Property="Opacity" Value="0.5"/></Trigger></ControlTemplate.Triggers>
      </ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style TargetType="ComboBoxItem">
      <Setter Property="Foreground" Value="{Ink}"/><Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="ComboBoxItem">
        <Border x:Name="B" Background="Transparent" Padding="10,7" CornerRadius="4"><ContentPresenter/></Border>
        <ControlTemplate.Triggers>
          <Trigger Property="IsHighlighted" Value="True"><Setter TargetName="B" Property="Background" Value="{Hover}"/></Trigger>
          <Trigger Property="IsSelected" Value="True"><Setter TargetName="B" Property="Background" Value="{Select}"/></Trigger>
        </ControlTemplate.Triggers>
      </ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style TargetType="ListBoxItem">
      <Setter Property="Padding" Value="0"/><Setter Property="HorizontalContentAlignment" Value="Stretch"/><Setter Property="Foreground" Value="{Ink}"/><Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="ListBoxItem">
        <Border x:Name="B" Background="Transparent" Padding="10,6" CornerRadius="6" Margin="0,0,0,2"><ContentPresenter/></Border>
        <ControlTemplate.Triggers>
          <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="B" Property="Background" Value="{Hover}"/></Trigger>
          <Trigger Property="IsSelected" Value="True"><Setter TargetName="B" Property="Background" Value="{Select}"/></Trigger>
        </ControlTemplate.Triggers></ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style TargetType="RadioButton">
      <Setter Property="Foreground" Value="{Ink}"/><Setter Property="Margin" Value="0,8,0,0"/><Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="RadioButton">
        <StackPanel Orientation="Horizontal" Background="Transparent">
          <Border x:Name="Ring" Width="18" Height="18" CornerRadius="9" Background="{Field}" BorderBrush="{Line}" BorderThickness="1" VerticalAlignment="Center">
            <Ellipse x:Name="Dot" Width="8" Height="8" Fill="{AccentInk}" Visibility="Collapsed"/>
          </Border>
          <ContentPresenter Margin="10,0,0,0" VerticalAlignment="Center"/>
        </StackPanel>
        <ControlTemplate.Triggers>
          <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="Ring" Property="BorderBrush" Value="{Accent}"/></Trigger>
          <Trigger Property="IsChecked" Value="True">
            <Setter TargetName="Ring" Property="Background" Value="{Fill}"/><Setter TargetName="Ring" Property="BorderBrush" Value="{Fill}"/>
            <Setter TargetName="Dot" Property="Visibility" Value="Visible"/>
          </Trigger>
        </ControlTemplate.Triggers></ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style TargetType="CheckBox">
      <Setter Property="Foreground" Value="{Ink}"/><Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="CheckBox">
        <StackPanel Orientation="Horizontal" Background="Transparent">
          <Border x:Name="Box" Width="18" Height="18" CornerRadius="4" Background="{Field}" BorderBrush="{Line}" BorderThickness="1" VerticalAlignment="Center">
            <TextBlock x:Name="Tick" Text="&#xE73E;" FontFamily="Segoe MDL2 Assets" FontSize="11" Foreground="{AccentInk}" HorizontalAlignment="Center" VerticalAlignment="Center" Visibility="Collapsed"/>
          </Border>
          <ContentPresenter Margin="10,0,0,0" VerticalAlignment="Center"/>
        </StackPanel>
        <ControlTemplate.Triggers>
          <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="Box" Property="BorderBrush" Value="{Accent}"/></Trigger>
          <Trigger Property="IsChecked" Value="True">
            <Setter TargetName="Box" Property="Background" Value="{Fill}"/><Setter TargetName="Box" Property="BorderBrush" Value="{Fill}"/>
            <Setter TargetName="Tick" Property="Visibility" Value="Visible"/>
          </Trigger>
        </ControlTemplate.Triggers></ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style TargetType="ContextMenu">
      <Setter Property="Background" Value="{Card}"/><Setter Property="Foreground" Value="{Ink}"/><Setter Property="BorderBrush" Value="{Line}"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="ContextMenu">
        <Border Background="{Card}" BorderBrush="{Line}" BorderThickness="1" CornerRadius="6" Padding="4"><StackPanel IsItemsHost="True"/></Border>
      </ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style TargetType="MenuItem">
      <Setter Property="Foreground" Value="{Ink}"/><Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="MenuItem">
        <Border x:Name="Bd" Background="Transparent" CornerRadius="4" Padding="12,6"><ContentPresenter ContentSource="Header"/></Border>
        <ControlTemplate.Triggers><Trigger Property="IsHighlighted" Value="True"><Setter TargetName="Bd" Property="Background" Value="{Hover}"/></Trigger></ControlTemplate.Triggers>
      </ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style x:Key="Card" TargetType="Border">
      <Setter Property="Background" Value="{Card}"/><Setter Property="BorderBrush" Value="{Line}"/><Setter Property="BorderThickness" Value="1"/><Setter Property="CornerRadius" Value="8"/>
    </Style>
    <Style x:Key="Section" TargetType="TextBlock">
      <Setter Property="FontSize" Value="13"/><Setter Property="FontWeight" Value="SemiBold"/><Setter Property="Foreground" Value="{Accent}"/><Setter Property="Margin" Value="0,18,0,6"/>
    </Style>
    <Style TargetType="ToolTip">
      <Setter Property="Background" Value="{Card}"/><Setter Property="Foreground" Value="{Ink}"/><Setter Property="BorderBrush" Value="{Line}"/>
    </Style>
'@

#region MESSAGES
# ---------------------------------------------------------------------------
#  Messages and questions in the app's own look (not Windows' grey MessageBox)
# ---------------------------------------------------------------------------
$script:MessageXaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        SizeToContent="Height" Width="500" ResizeMode="NoResize" ShowInTaskbar="False" WindowStartupLocation="CenterOwner"
        FontFamily="Segoe UI" FontSize="14" Background="{Card}" Foreground="{Ink}">
  <Window.Resources>
STYLES
  </Window.Resources>
  <StackPanel Margin="22,18,22,16">
    <TextBlock x:Name="MsgText" TextWrapping="Wrap" LineHeight="21"/>
    <CheckBox x:Name="MsgCheck" Margin="0,16,0,0" Visibility="Collapsed"/>
    <StackPanel Orientation="Horizontal" HorizontalAlignment="Right" Margin="0,18,0,0">
      <Button x:Name="MsgYes" Style="{StaticResource Accent}" MinWidth="84" IsDefault="True"/>
      <Button x:Name="MsgNo" MinWidth="84" Margin="0" IsCancel="True"/>
    </StackPanel>
  </StackPanel>
</Window>
'@

function Show-AppMessage {
    <# A message, or a question (with -NoText: $true for the first button). #>
    param([Parameter(Mandatory)][string]$Text, [string]$Title = $script:AppName, [string]$YesText = 'OK', [string]$NoText, [string]$CheckText,
          [Windows.Window]$Owner = $script:Window)
    $w = New-XamlWindow $script:MessageXaml $Owner
    if (-not $Owner) { $w.WindowStartupLocation = 'CenterScreen' }
    $w.Title = $Title
    $w.FindName('MsgText').Text = $Text
    $yes = $w.FindName('MsgYes'); $no = $w.FindName('MsgNo')
    $yes.Content = $YesText
    if ($NoText) { $no.Content = $NoText } else { $no.Visibility = 'Collapsed'; $yes.Margin = '0'; $yes.IsCancel = $true }
    $script:MsgAnswer = $false; $script:MsgChecked = $false
    $chk = $w.FindName('MsgCheck')
    if ($CheckText) { $chk.Content = $CheckText; $chk.Visibility = 'Visible' }
    $yes.Add_Click({ $script:MsgAnswer = $true; $script:MsgChecked = [bool]$chk.IsChecked; [Windows.Window]::GetWindow($this).Close() })
    $no.Add_Click({ [Windows.Window]::GetWindow($this).Close() })
    [void]$w.ShowDialog()
    return $script:MsgAnswer
}
#endregion MESSAGES

#region ABOUT-BOX
# ---------------------------------------------------------------------------
#  About box (house style): logo, name, version, the one-line description,
#  the copyright and MIT licence, the repo link and where settings live.
# ---------------------------------------------------------------------------
$script:AboutXaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        SizeToContent="WidthAndHeight" ResizeMode="NoResize" ShowInTaskbar="False" WindowStartupLocation="CenterOwner"
        FontFamily="Segoe UI" FontSize="13" Background="{Card}" Foreground="{Ink}">
  <Window.Resources>
STYLES
  </Window.Resources>
  <StackPanel Margin="22" MaxWidth="480">
    <StackPanel Orientation="Horizontal">
      <Image x:Name="AboutLogo" Width="64" Height="64" Margin="0,0,16,0" RenderOptions.BitmapScalingMode="HighQuality"/>
      <StackPanel VerticalAlignment="Center">
        <TextBlock x:Name="AboutName" FontSize="20" FontWeight="SemiBold" TextWrapping="Wrap"/>
        <TextBlock x:Name="AboutVersion" Foreground="{Soft}"/>
      </StackPanel>
    </StackPanel>
    <TextBlock x:Name="AboutDescription" TextWrapping="Wrap" Margin="0,14,0,0"/>
    <TextBlock x:Name="AboutData" TextWrapping="Wrap" Margin="0,10,0,0" Foreground="{Soft}"/>
    <TextBlock Margin="0,10,0,0"><Hyperlink x:Name="AboutRepo" Foreground="{Accent}"><Run x:Name="AboutRepoText"/></Hyperlink></TextBlock>
    <TextBlock x:Name="AboutCopyright" Margin="0,4,0,0" Foreground="{Soft}"/>
    <Button x:Name="AboutClose" Content="Close" HorizontalAlignment="Right" MinWidth="80" Margin="0,16,0,0" IsDefault="True" IsCancel="True"/>
  </StackPanel>
</Window>
'@

function Show-About {
    param([Windows.Window]$Owner)
    $w = New-XamlWindow $script:AboutXaml $Owner
    $w.Title = "About $script:AppName"
    $w.FindName('AboutLogo').Source       = Get-AssetImage 'Audiobook-Shelf.png'
    $w.FindName('AboutName').Text         = $script:AppName
    $w.FindName('AboutVersion').Text      = "Version $script:AppVersion"
    $w.FindName('AboutDescription').Text  = "$script:Description."
    $w.FindName('AboutData').Text         = "Your settings and where you stopped in each book: $script:DataDir`nThe library list and covers it keeps to start quickly: $script:LocalDir"
    $w.FindName('AboutRepoText').Text     = $script:RepoUrl
    $w.FindName('AboutRepo').NavigateUri  = [Uri]$script:RepoUrl
    $w.FindName('AboutRepo').Add_RequestNavigate({ param($s, $e) Start-Process $e.Uri.AbsoluteUri; $e.Handled = $true })
    $w.FindName('AboutCopyright').Text    = "$script:Copyright  " + [char]0x00B7 + '  MIT licence'
    $w.FindName('AboutClose').Add_Click({ [Windows.Window]::GetWindow($this).Close() })
    [void]$w.ShowDialog()
}
#endregion ABOUT-BOX

# ---------------------------------------------------------------------------
#  Help
# ---------------------------------------------------------------------------
$script:HelpText = @'
=== Getting started
## What it does
Audiobook Shelf plays your audiobooks and audio dramas, and remembers where you stopped in every one. Your books are shown as a shelf of covers, each with a bar showing how much you've heard.
- Click a book to see its details and chapters; double-click it, or click Play, to start or carry on.
- Open folder (beside the book's details, or right-click a cover) opens the book's folder in File Explorer.
## Your library folders
- Open Settings and click Add folder to tell it where your books are. You can add as many folders as you like, on this PC or on a network drive.
- Remove folder takes one off the list (nothing is deleted).
- When there are no folders yet, the shelf shows Add a library folder, which opens Settings.
Audiobook Shelf only reads these folders: it never changes, moves or renames anything in them.

=== Your books
## How books are found
- A book is a folder of audio files (MP3, M4A, M4B, AAC, WMA, WAV or FLAC). The files play in name order, so "01", "02" ... "10" come in the right order.
- A book split into CD 1, CD 2 (or Disc 1, Disc 2) folders counts as one book.
- A single file is a book of its own when it sits straight in a library folder, or when a folder holds several M4B files.
## Author and title
The best way to keep your books is Author\Title: a folder for each author (or each range of audio dramas), and inside it a folder for each book, named with the book's title. Then the folder names give the author and title.
- A folder in between (Author\Series\Title) is the series.
- If you file books by who released them instead (Company\Title), open Settings and set "the folder inside your library folder is" to the company: then the author comes from the tags.
- A book that sits straight in a library folder takes its title from the files' album tag (or the folder's name) and its author from the album artist or artist tag.
- The narrator and the company that released it come from the tags too; Edit details changes them if the tags are wrong or missing.
## Scanning
The first look through a big library can take a minute or two; what it finds is kept, so after that it starts at once and only looks at files that are new or have changed. Scan again looks through your folders again.
## Covers
- Any picture in the book's folder (or its CD 1, CD 2 folders) is used as its cover: JPG, PNG, BMP, GIF or WebP, whatever it's called. One called cover, folder or front comes first; otherwise the biggest.
- If there isn't one, the picture inside the audio files (MP3 or M4A/M4B) is used, from the first file that has one.
- Books with no picture at all get a plain cover with their title.
Covers taken out of the files are kept in %LOCALAPPDATA%\Audiobook Shelf; nothing is ever saved in your folders.
## Audiobooks and audio dramas
Every book is an audiobook or an audio drama. A book is an audio drama when its genre tag says drama, radio play or full cast, or when it's released by (or filed under) one of the names in Settings, Audio dramas. Anything else is an audiobook. Edit details can set any book either way.

=== The shelf
## What's shown
- Continue listening shows the books you've started and not finished, the last one you played first.
- All books shows everything, and Finished shows the ones you've heard to the end.
- Show picks Everything, just Audiobooks or just Audio dramas.
- Under each cover it says New, how much you've heard (such as 45% heard) or Finished.
## Finding and sorting
- Type in the search box to find a book; the box beside it says where to look: Everything, Title, Author, Narrator or Released by (the company that released it). Clear empties the search.
- Sort sets the order: by who released it (the start setting: books are grouped under each company's name, A to Z, with Unknown company last), or by title, author, when you last played it or when it was added.
## Edit details
Edit details (beside the book's details) changes who reads it, who released it and whether it's an audiobook or an audio drama. These are kept in book-details.json; your audio files are never changed. Empty a box to go back to what the tags say.
## Removing a book
- Remove (beside the book's details), or right-click a cover and pick Remove from shelf, takes a book off the shelf and forgets where you'd got to in it. Its files stay where they are, and Scan again puts any books you've taken off the shelf back on it.
- Tick "Also move its files to the Recycle Bin" to get rid of the files too: they go to the Recycle Bin (never deleted outright), so you can still Restore them from there.
- Only the book's own folder or files are moved, never a library folder or a folder with other books in it.

=== Playing
## The player
Play starts the book you've picked, or carries on from where you stopped. The bar at the bottom has:
- Previous chapter, back 30 seconds (-30s), play/pause, forward 30 seconds (+30s) and next chapter.
- A slider: drag it (or click on it) to move within the chapter. Beside it is the time left in the chapter and in the whole book.
When you carry on, it goes back a few seconds first (5 unless you change it in Settings), so you don't miss a word.
## Chapters
Each file is a chapter. An M4B book that has its chapters inside it is shown with those chapters, as long as FFprobe is found (see More). Click a chapter in the list beside the shelf to jump to it. The chapter playing now is marked.
## Speed
Pick the speed from 0.75x to 2x. The voice keeps its normal pitch at faster and slower speeds. The speed is kept for next time.
## Sleep timer
Pick 15, 30, 45 or 60 minutes, or End of chapter. Shortly before the time is up, the sound fades out, then it pauses and remembers where you were. Pick Off to stop the timer.
## Where you stopped
- Where you are is saved every few seconds while it plays, when you pause and when you close the app.
- Mark finished and Mark not finished change a book's tick by hand; Start again puts a book back to the beginning.
## Keyboard
- Space: play or pause.
- Left and Right arrows: back or forward 30 seconds.
- Page Up and Page Down: previous or next chapter.
- F1: this Help.
- The media keys on your keyboard work while the window is in front. (Keys don't play or pause while you're typing in the search box.)

=== More
## M4B books
Windows won't play a file that ends in .m4b, although it's really the same kind of file as an .m4a. So Audiobook Shelf gives Windows a second name for the file ending in .m4a (a "hard link", which takes no extra room) in its own folder in %LOCALAPPDATA%\Audiobook Shelf\Play, and plays that.
If the book is on a different drive from that folder, or on a network drive, a copy is made there instead, which can take a moment for a big book. These are tidied away when you close the app. Your own file is never changed.
## FFprobe
FFprobe is a free program that comes with FFmpeg. Audiobook Shelf uses it, if it's on your PC, to read chapters inside M4B books and the tags and lengths of your files.
- It finds it by itself when it's on your PATH (for example installed with winget); otherwise open Settings and use Browse to point to ffprobe.exe.
- Find it (in Settings) looks for ffprobe.exe on this PC again.
- Without FFprobe, Windows' own file details are used, and each M4B book plays as one chapter.
## Settings
- Your library folders, where FFprobe is, the names whose releases are audio dramas, and how far to go back when you carry on.
- The look: Light, Dark or the same as Windows (the start setting), used from the next start.
- Settings stays open after Save; Close shuts it.
## Where your settings are kept
Your settings and where you stopped in each book are kept on this PC in %APPDATA%\Audiobook Shelf (settings.json, progress.json and book-details.json). The list of books and the covers it keeps so it starts quickly are in %LOCALAPPDATA%\Audiobook Shelf. About shows the full paths. Nothing is sent anywhere.
'@

function Show-Help {
    <# Help, one page per topic (buttons along the top). -Topic opens a page, such as More. #>
    param([string]$Topic = 'Getting started', $Owner = $script:Window)
    $x = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Width="1100" Height="880" ShowInTaskbar="False" WindowStartupLocation="CenterOwner"
        FontFamily="Segoe UI" FontSize="14.5" Background="{Card}" Foreground="{Ink}">
  <Window.Resources>
STYLES
  </Window.Resources>
  <DockPanel Margin="24,18,24,16">
    <WrapPanel x:Name="HelpTabs" DockPanel.Dock="Top" Margin="0,0,0,14"/>
    <Button x:Name="HelpClose" DockPanel.Dock="Bottom" Content="Close" HorizontalAlignment="Right" MinWidth="80" Margin="0,14,0,0" IsCancel="True" IsDefault="True"/>
    <Border BorderBrush="{Line}" BorderThickness="0,1,0,0" Padding="0,10,0,0">
      <ScrollViewer x:Name="HelpScroll" VerticalScrollBarVisibility="Auto"><StackPanel x:Name="HelpHost" Margin="0,0,14,0" MaxWidth="880" HorizontalAlignment="Left"/></ScrollViewer>
    </Border>
  </DockPanel>
</Window>
'@
    $w = New-XamlWindow $x $Owner
    $w.Title = "$script:AppName Help"
    $pages = [ordered]@{}
    $name = ''
    foreach ($line in ($script:HelpText -split "`r?`n")) {
        if ($line -match '^=== (.+)$') { $name = $Matches[1]; $pages[$name] = New-Object System.Collections.Generic.List[string]; continue }
        if ($name) { $pages[$name].Add($line) }
    }
    $state = @{ Window = $w; Pages = $pages; Host = $w.FindName('HelpHost'); Scroll = $w.FindName('HelpScroll'); Tabs = $w.FindName('HelpTabs'); Buttons = @{} }
    $state.Show = {
        param($st, [string]$Page)
        $hostPanel = $st.Host
        $hostPanel.Children.Clear()
        foreach ($k in $st.Buttons.Keys) {
            $b = $st.Buttons[$k]
            if ($k -eq $Page) { $b.Style = $st.Window.FindResource('Accent') } else { $b.ClearValue([Windows.FrameworkElement]::StyleProperty) }
        }
        $title = New-Object Windows.Controls.TextBlock
        $title.Text = $Page; $title.FontSize = 22; $title.FontWeight = 'SemiBold'; $title.Margin = '0,0,0,4'
        [void]$hostPanel.Children.Add($title)
        foreach ($line in $st.Pages[$Page]) {
            if (-not $line.Trim()) { continue }
            $tb = New-Object Windows.Controls.TextBlock
            $tb.TextWrapping = 'Wrap'; $tb.LineHeight = 22
            if ($line -match '^## (.+)$') {
                $tb.Text = $Matches[1]; $tb.FontWeight = 'SemiBold'; $tb.FontSize = 16; $tb.Foreground = Get-Brush 'Accent'; $tb.Margin = '0,16,0,6'
                [void]$hostPanel.Children.Add($tb); continue
            }
            $mark = ''
            if ($line -match '^(\d+)\. (.+)$') { $mark = "$($Matches[1])."; $line = $Matches[2] }
            elseif ($line -match '^- (.+)$') { $mark = [string][char]0x2022; $line = $Matches[1] }
            if ($mark) {
                $row = New-Object Windows.Controls.DockPanel
                $row.Margin = '6,2,0,4'
                $m = New-Object Windows.Controls.TextBlock
                $m.Text = $mark; $m.Width = 26; $m.Foreground = Get-Brush 'Accent'; $m.FontWeight = 'SemiBold'; $m.LineHeight = 22
                [Windows.Controls.DockPanel]::SetDock($m, 'Left')
                $tb.Text = $line
                [void]$row.Children.Add($m); [void]$row.Children.Add($tb)
                [void]$hostPanel.Children.Add($row); continue
            }
            $tb.Text = $line; $tb.Margin = '0,0,0,6'
            [void]$hostPanel.Children.Add($tb)
        }
        $st.Scroll.ScrollToTop()
    }
    foreach ($p in $pages.Keys) {
        $b = New-Object Windows.Controls.Button
        $b.Content = $p; $b.Margin = '0,0,8,8'; $b.MinWidth = 90; $b.Tag = @{ St = $state; Page = $p }
        $b.Add_Click({ & $this.Tag.St.Show $this.Tag.St $this.Tag.Page })
        $state.Buttons[$p] = $b
        [void]$state.Tabs.Children.Add($b)
    }
    if (-not $pages.Contains($Topic)) { $Topic = @($pages.Keys)[0] }
    & $state.Show $state $Topic
    $w.FindName('HelpClose').Add_Click({ [Windows.Window]::GetWindow($this).Close() })
    [void]$w.ShowDialog()
}

#region LIBRARY
# ---------------------------------------------------------------------------
#  The library: looking through the folders happens on a background thread
#  (this script block runs in its own runspace, so it can't use the functions
#  above). It keeps what it learns about each file in library-cache.json, so
#  the next look only reads new or changed files.
# ---------------------------------------------------------------------------
$script:ScanCode = {
    param($Roots, $CachePath, $CoversDir, $Ffprobe, $Ffmpeg, $Sync)
    $ErrorActionPreference = 'Continue'
    $audioExt = '.mp3', '.m4a', '.m4b', '.aac', '.wma', '.wav', '.flac'
    $imageExt = '.jpg', '.jpeg', '.png', '.bmp', '.gif', '.webp', '.jfif'

    function Get-NatKey([string]$Text) { return [regex]::Replace($Text.ToLowerInvariant(), '\d+', { param($m) $m.Value.PadLeft(10, '0') }) }
    function Get-Id([string]$Text) {
        $sha = [Security.Cryptography.SHA1]::Create()
        $b = $sha.ComputeHash([Text.Encoding]::UTF8.GetBytes($Text.ToLowerInvariant()))
        return (-join ($b[0..7] | ForEach-Object { $_.ToString('x2') }))
    }
    function Invoke-Tool([string]$Exe, [string]$Arguments) {
        $psi = New-Object Diagnostics.ProcessStartInfo $Exe
        $psi.Arguments = $Arguments; $psi.UseShellExecute = $false; $psi.CreateNoWindow = $true
        $psi.RedirectStandardOutput = $true; $psi.RedirectStandardError = $true
        $psi.StandardOutputEncoding = [Text.Encoding]::UTF8
        $p = [Diagnostics.Process]::Start($psi)
        $errTask = $p.StandardError.ReadToEndAsync()
        $out = $p.StandardOutput.ReadToEnd()
        if (-not $p.WaitForExit(60000)) { try { $p.Kill() } catch { Write-Verbose 'already stopped' } }
        [void]$errTask.Wait(2000)
        return $out
    }
    function Get-Tag($Tags, [string[]]$Names) {
        if (-not $Tags) { return '' }
        foreach ($n in $Names) { foreach ($pp in $Tags.PSObject.Properties) { if ($pp.Name -ieq $n -and "$($pp.Value)".Trim()) { return "$($pp.Value)".Trim() } } }
        return ''
    }
    function Read-ByProbe([string]$File) {
        $out = Invoke-Tool $Ffprobe ('-v error -print_format json -show_format -show_chapters -show_streams -i "' + $File + '"')
        $j = $out | ConvertFrom-Json
        $t = $j.format.tags
        $chapters = @(foreach ($c in @($j.chapters)) {
                if (-not $c) { continue }
                [pscustomobject]@{ T = (Get-Tag $c.tags 'title'); S = [double]::Parse([string]$c.start_time, [Globalization.CultureInfo]::InvariantCulture); E = [double]::Parse([string]$c.end_time, [Globalization.CultureInfo]::InvariantCulture) }
            })
        $dur = 0.0
        if ($j.format.duration) { $dur = [double]::Parse([string]$j.format.duration, [Globalization.CultureInfo]::InvariantCulture) }
        return [pscustomobject]@{
            Dur = $dur; Title = (Get-Tag $t 'title'); Album = (Get-Tag $t 'album'); Artist = (Get-Tag $t 'artist')
            AlbumArtist = (Get-Tag $t 'album_artist', 'album artist'); Narrator = (Get-Tag $t 'narrator', 'performer', 'narratedby')
            Composer = (Get-Tag $t 'composer'); Genre = (Get-Tag $t 'genre'); Company = (Get-Tag $t 'publisher', 'label', 'organization', 'tpub', 'company')
            Copyright = (Get-Tag $t 'copyright'); Pic = [bool](@($j.streams) | Where-Object { $_.codec_type -eq 'video' }); Chapters = $chapters
        }
    }
    $script:shell = $null; $script:shellDirs = @{}
    function Read-ByShell([IO.FileInfo]$Info) {
        if (-not $script:shell) { $script:shell = New-Object -ComObject Shell.Application }
        $dir = $Info.DirectoryName
        if (-not $script:shellDirs.ContainsKey($dir)) { $script:shellDirs[$dir] = $script:shell.Namespace($dir) }
        $item = $script:shellDirs[$dir].ParseName($Info.Name)
        $p = { param($n) try { $v = $item.ExtendedProperty($n); if ($v -is [array]) { ($v | Where-Object { $_ }) -join '; ' } elseif ($null -ne $v) { [string]$v } else { '' } } catch { '' <# that detail isn't there for this file #> } }
        $dur = 0.0
        try { $d = $item.ExtendedProperty('System.Media.Duration'); if ($d) { $dur = [double]$d / 10000000 } } catch { Write-Verbose 'no duration' }
        $r = [pscustomobject]@{
            Dur = $dur; Title = (& $p 'System.Title'); Album = (& $p 'System.Music.AlbumTitle'); Artist = (& $p 'System.Music.Artist')
            AlbumArtist = (& $p 'System.Music.AlbumArtist'); Narrator = ''; Composer = (& $p 'System.Music.Composer')
            Genre = (& $p 'System.Music.Genre'); Company = (& $p 'System.Media.Publisher'); Copyright = (& $p 'System.Copyright'); Pic = $true; Chapters = @()
        }
        return $r
    }

    # What was known last time.
    $oldFiles = @{}; $oldCovers = @{}
    if (Test-Path -LiteralPath $CachePath) {
        try {
            $j = [IO.File]::ReadAllText($CachePath) | ConvertFrom-Json
            if ($j.Files) { foreach ($pp in $j.Files.PSObject.Properties) { $oldFiles[$pp.Name] = $pp.Value } }
            if ($j.Covers) { foreach ($pp in $j.Covers.PSObject.Properties) { $oldCovers[$pp.Name] = [string]$pp.Value } }
        } catch { $Sync.Note = "The saved library list couldn't be read, so every file is being read again." }
    }

    # Every audio file in every library folder.
    $found = New-Object Collections.Generic.List[object]
    $missing = New-Object Collections.Generic.List[string]
    foreach ($root in @($Roots)) {
        if (-not $root -or -not (Test-Path -LiteralPath $root -PathType Container)) { $missing.Add([string]$root); continue }
        $rootFull = (Get-Item -LiteralPath $root).FullName
        $rootKey = $rootFull.TrimEnd('\')
        Get-ChildItem -LiteralPath $rootFull -Recurse -File -ErrorAction SilentlyContinue |
            Where-Object { $audioExt -contains $_.Extension.ToLowerInvariant() } |
            ForEach-Object { $found.Add([pscustomobject]@{ Root = $rootKey; Info = $_ }) }
    }
    $Sync.Missing = $missing.ToArray()
    $Sync.Total = $found.Count

    # Which book each file belongs to.
    $dirM4b = @{}; $dirAll = @{}
    foreach ($f in $found) {
        $d = $f.Info.DirectoryName
        $dirAll[$d] = 1 + [int]$dirAll[$d]
        if ($f.Info.Extension -ieq '.m4b') { $dirM4b[$d] = 1 + [int]$dirM4b[$d] }
    }
    $groups = [ordered]@{}
    foreach ($f in $found) {
        $dir = $f.Info.DirectoryName
        $single = ($dir.TrimEnd('\') -ieq $f.Root) -or ([int]$dirM4b[$dir] -gt 1 -and [int]$dirM4b[$dir] -eq [int]$dirAll[$dir])
        $bookDir = $dir
        if (-not $single -and (Split-Path -Leaf $dir) -match '^(cd|disc|disk)[\s._-]*\d+') {
            $parent = Split-Path -Parent $dir
            if ($parent -and $parent.TrimEnd('\').Length -gt $f.Root.Length) { $bookDir = $parent }
        }
        $key = if ($single) { $f.Info.FullName } else { $bookDir }
        if (-not $groups.Contains($key)) { $groups[$key] = [pscustomobject]@{ Key = $key; Dir = $bookDir; Root = $f.Root; Single = $single; Files = New-Object Collections.Generic.List[object] } }
        $groups[$key].Files.Add($f.Info)
    }

    # Read each file's length and tags (only new or changed ones).
    $newFiles = @{}
    $done = 0
    foreach ($g in $groups.Values) {
        foreach ($info in $g.Files) {
            $sig = '{0}|{1}' -f $info.Length, $info.LastWriteTimeUtc.Ticks
            $old = $oldFiles[$info.FullName]
            if ($old -and $old.Sig -eq $sig -and $old.PSObject.Properties['Genre']) { $newFiles[$info.FullName] = $old }
            else {
                $m = $null
                if ($Ffprobe) { try { $m = Read-ByProbe $info.FullName } catch { $m = $null <# ffprobe couldn't read it: Windows' own reader is tried next #> } }
                if (-not $m) { try { $m = Read-ByShell $info } catch { $m = $null <# unreadable: the file is listed with blank details (runs for every file, so not logged) #> } }
                if (-not $m) { $m = [pscustomobject]@{ Dur = 0.0; Title = ''; Album = ''; Artist = ''; AlbumArtist = ''; Narrator = ''; Composer = ''; Genre = ''; Company = ''; Copyright = ''; Pic = $false; Chapters = @() } }
                $m | Add-Member -NotePropertyName Sig -NotePropertyValue $sig -Force
                $newFiles[$info.FullName] = $m
            }
            $done++
            $Sync.Done = $done
        }
    }

    # Put the books together.
    $books = New-Object Collections.Generic.List[object]
    $newCovers = @{}
    foreach ($g in $groups.Values) {
        $dirLen = $g.Dir.TrimEnd('\').Length + 1
        $files = @($g.Files | Sort-Object { Get-NatKey ($_.FullName.Substring([Math]::Min($dirLen, $_.FullName.Length))) })
        $meta = @($files | ForEach-Object { $newFiles[$_.FullName] })
        $first = $meta[0]
        $id = Get-Id $g.Key

        # The folders under the library folder: Author\Title (Author\Series\Title works too).
        $relDir = if ($g.Dir.TrimEnd('\').Length -gt $g.Root.Length) { $g.Dir.Substring($g.Root.Length).Trim('\') } else { '' }
        $parts = @($relDir -split '\\' | Where-Object { $_ })
        $author = ''; $series = ''
        if ($g.Single) {
            $title = if ($first.Album -and $files[0].Extension -ieq '.m4b') { $first.Album } elseif ($first.Title) { $first.Title } elseif ($first.Album) { $first.Album } else { [IO.Path]::GetFileNameWithoutExtension($files[0].Name) }
            if ($parts.Count) { $author = $parts[0] }
            if ($parts.Count -ge 2) { $series = $parts[1..($parts.Count - 1)] -join ' / ' }
        } elseif ($parts.Count -ge 2) {
            $title = $parts[-1]; $author = $parts[0]
            if ($parts.Count -ge 3) { $series = $parts[1..($parts.Count - 2)] -join ' / ' }
        } else {
            $albums = @($meta | Where-Object { $_.Album } | Group-Object Album | Sort-Object Count -Descending)
            $title = if ($albums.Count -and $albums[0].Count * 2 -ge $meta.Count) { $albums[0].Name } else { Split-Path -Leaf $g.Dir }
        }
        $tagAuthor = if ($first.AlbumArtist) { $first.AlbumArtist } else { $first.Artist }
        $topFolder = $author
        if (-not $author) { $author = $tagAuthor }
        $narrator = $first.Narrator
        if (-not $narrator -and $files[0].Extension -ieq '.m4b' -and $first.Composer) { $narrator = $first.Composer }
        $genre = [string](@($meta | Where-Object { $_.Genre } | ForEach-Object { $_.Genre }) | Select-Object -First 1)
        $company = [string](@($meta | Where-Object { $_.Company } | ForEach-Object { $_.Company }) | Select-Object -First 1)
        if (-not $company) {
            # "(P) 2019 Some Company Ltd" or "© 2019 Some Company": keep the name.
            $cr = [string](@($meta | Where-Object { $_.Copyright } | ForEach-Object { $_.Copyright }) | Select-Object -First 1)
            $company = (($cr -replace '(?i)\bcopyright\b|\(c\)|\(p\)|[©℗]|\b(19|20)\d\d\b|all rights reserved', ' ') -replace '\s+', ' ').Trim(' ', ',', '.', '-', ';')
            $company = ($company -replace '(?i)[\s,]+(ltd|limited|inc|llc|plc)\.?$', '').Trim()
        }

        $fileList = @(for ($i = 0; $i -lt $files.Count; $i++) {
                $t = $meta[$i].Title
                if (-not $t -or ($files.Count -gt 1 -and $t -eq $title)) { $t = [IO.Path]::GetFileNameWithoutExtension($files[$i].Name) }
                [pscustomobject]@{ Path = $files[$i].FullName; Rel = $files[$i].FullName.Substring([Math]::Min($dirLen, $files[$i].FullName.Length)); Dur = [double]$meta[$i].Dur; Title = $t }
            })
        $chapters = if ($files.Count -eq 1 -and @($first.Chapters).Count -gt 1) {
            $n = 0
            @(foreach ($c in @($first.Chapters)) { $n++; [pscustomobject]@{ T = $(if ($c.T) { $c.T } else { "Chapter $n" }); F = 0; S = [double]$c.S; E = [double]$c.E } })
        } else {
            @(for ($i = 0; $i -lt $fileList.Count; $i++) { [pscustomobject]@{ T = $fileList[$i].Title; F = $i; S = 0.0; E = -1.0 } })
        }

        # The cover: a picture in the folder, else the one inside the first file.
        $cover = ''
        try {
            $pics = if ($g.Single) {
                $base = [IO.Path]::GetFileNameWithoutExtension($files[0].Name)
                @(Get-ChildItem -LiteralPath $g.Dir -File -ErrorAction SilentlyContinue | Where-Object { $imageExt -contains $_.Extension.ToLowerInvariant() -and [IO.Path]::GetFileNameWithoutExtension($_.Name) -ieq $base })
            } else {
                @(Get-ChildItem -LiteralPath $g.Dir -File -Recurse -Depth 1 -ErrorAction SilentlyContinue | Where-Object { $imageExt -contains $_.Extension.ToLowerInvariant() })
            }
            if ($pics.Count) {
                $best = @($pics | Where-Object { $_.BaseName -match '^(cover|folder|front)' }) + @($pics | Where-Object { $_.BaseName -notmatch 'back|cd\d|disc|inlay|tray' } | Sort-Object Length -Descending) + @($pics)
                $cover = $best[0].FullName
            }
        } catch { Write-Verbose 'no folder picture' }
        if (-not $cover) {
            $sig = $first.Sig
            $saved = $oldCovers[$id]
            $out = Join-Path $CoversDir "$id.jpg"
            if ($saved -and $saved.StartsWith("$sig|")) {
                $cover = $saved.Substring($sig.Length + 1)
                if ($cover -and -not (Test-Path -LiteralPath $cover)) { $cover = '' }
                $newCovers[$id] = $saved
            } else {
                # The picture inside the audio files: the first file that has one (up to 8 tried).
                $tried = 0
                for ($i = 0; $i -lt $files.Count -and -not $cover -and $tried -lt 8; $i++) {
                    if (-not $meta[$i].Pic) { continue }
                    $tried++
                    if ($Ffmpeg) {
                        try { [void](Invoke-Tool $Ffmpeg ('-v error -y -i "' + $files[$i].FullName + '" -map 0:v:0 -frames:v 1 -vf "scale=min(600\,iw):-2" "' + $out + '"')) } catch { Write-Verbose 'ffmpeg cover failed' }
                        if ((Test-Path -LiteralPath $out) -and (Get-Item -LiteralPath $out).Length -gt 0) { $cover = $out }
                    }
                    if (-not $cover -and [AudiobookShelf.ShellThumb]::Save($files[$i].FullName, $out, 512)) { $cover = $out }
                }
                $newCovers[$id] = "$sig|$cover"
            }
        }

        $added = try { if ($g.Single) { $files[0].CreationTimeUtc.Ticks } else { (Get-Item -LiteralPath $g.Dir).CreationTimeUtc.Ticks } } catch { 0 }   # no date: sorts as the oldest
        $books.Add([pscustomobject]@{
                Id = $id; Dir = $g.Dir; Single = $g.Single; Title = $title; Author = $author; Narrator = $narrator
                Series = $series; Company = $company; Genre = $genre; TagAuthor = $tagAuthor; TopFolder = $topFolder
                Cover = $cover; Added = $added; Files = $fileList; Chapters = $chapters
            })
    }

    $Sync.Books = $books.ToArray()
    try {
        $cache = [pscustomobject]@{ Saved = (Get-Date).ToString('s'); Books = $books.ToArray(); Files = [pscustomobject]$newFiles; Covers = [pscustomobject]$newCovers }
        [IO.File]::WriteAllText($CachePath, (ConvertTo-Json -InputObject $cache -Depth 6 -Compress), (New-Object Text.UTF8Encoding $false))
    } catch { $Sync.Note = "The library list couldn't be saved: $($_.Exception.Message)" }
}

function Find-Ffprobe {
    <# ffprobe.exe from Settings, else on the PATH or in the usual places; '' if not found. #>
    $set = [string]$script:Settings.FfprobePath
    if ($set -and (Test-Path -LiteralPath $set -PathType Leaf)) { return $set }
    $cmd = Get-Command ffprobe.exe -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($cmd) { return $cmd.Source }
    $ff = Get-Command ffmpeg.exe -ErrorAction SilentlyContinue | Select-Object -First 1
    $places = @()
    if ($ff) { $places += Join-Path (Split-Path -Parent $ff.Source) 'ffprobe.exe' }
    $places += (Join-Path $env:LOCALAPPDATA 'Microsoft\WinGet\Links\ffprobe.exe'), (Join-Path $env:ProgramFiles 'ffmpeg\bin\ffprobe.exe'), 'C:\ffmpeg\bin\ffprobe.exe'
    foreach ($p in $places) { if ($p -and (Test-Path -LiteralPath $p -PathType Leaf)) { return $p } }
    return ''
}

function Find-Ffmpeg {
    <# ffmpeg.exe beside ffprobe or on the PATH (for pictures inside files); '' if not found. #>
    if ($script:Ffprobe) {
        $p = Join-Path (Split-Path -Parent $script:Ffprobe) 'ffmpeg.exe'
        if (Test-Path -LiteralPath $p -PathType Leaf) { return $p }
    }
    $cmd = Get-Command ffmpeg.exe -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($cmd) { return $cmd.Source }
    return ''
}

function ConvertTo-Book($Raw) {
    <# A book from the scan or the saved list, with its offsets and length worked out. #>
    $b = [pscustomobject]@{
        Id = [string]$Raw.Id; Dir = [string]$Raw.Dir; Single = [bool]$Raw.Single; Title = [string]$Raw.Title; Author = [string]$Raw.Author; Narrator = [string]$Raw.Narrator
        Series = [string]$Raw.Series; Cover = [string]$Raw.Cover; Added = [long]$Raw.Added
        TagNarrator = [string]$Raw.Narrator; TagCompany = [string]$Raw.Company; FolderAuthor = [string]$Raw.Author; TagAuthor = [string]$Raw.TagAuthor; TopFolder = [string]$Raw.TopFolder; Company = [string]$Raw.Company; Genre = [string]$Raw.Genre; Type = 'Audiobook'
        Files = @(@($Raw.Files) | Where-Object { $_ } | ForEach-Object { [pscustomobject]@{ Path = [string]$_.Path; Rel = [string]$_.Rel; Dur = [double]$_.Dur; Title = [string]$_.Title } })
        Chapters = @(@($Raw.Chapters) | Where-Object { $_ } | ForEach-Object { [pscustomobject]@{ T = [string]$_.T; F = [int]$_.F; S = [double]$_.S; E = [double]$_.E } })
        Offsets = @(); Length = 0.0
    }
    Update-BookLength $b
    return $b
}

function Update-BookLength($Book) {
    $off = New-Object 'double[]' ($Book.Files.Count)
    $sum = 0.0
    for ($i = 0; $i -lt $Book.Files.Count; $i++) { $off[$i] = $sum; $sum += [double]$Book.Files[$i].Dur }
    $Book.Offsets = $off; $Book.Length = $sum
}

function Get-ChapterLength($Book, [int]$Index) {
    $c = $Book.Chapters[$Index]
    if ($c.E -gt $c.S) { return $c.E - $c.S }
    return [Math]::Max(0, [double]$Book.Files[$c.F].Dur - $c.S)
}

function Get-ChapterIndex($Book, [int]$File, [double]$Pos) {
    <# The chapter that file + position is in. #>
    $hit = -1
    for ($i = 0; $i -lt $Book.Chapters.Count; $i++) {
        $c = $Book.Chapters[$i]
        if ($c.F -eq $File -and $c.S -le $Pos + 0.05) { $hit = $i }
        elseif ($c.F -gt $File) { break }
    }
    if ($hit -lt 0) { for ($i = 0; $i -lt $Book.Chapters.Count; $i++) { if ($Book.Chapters[$i].F -eq $File) { return $i } } ; return 0 }
    return $hit
}

function Import-LibraryCache {
    <# The books found last time, so the shelf shows at once. #>
    if (-not (Test-Path -LiteralPath $script:CachePath)) { return @() }
    try {
        $j = [IO.File]::ReadAllText($script:CachePath) | ConvertFrom-Json
        return @(@($j.Books) | Where-Object { $_ } | ForEach-Object { ConvertTo-Book $_ })
    } catch { Write-AppLog "library-cache.json couldn't be read: $($_.Exception.Message)"; return @() }
}

function Start-LibraryScan {
    <# Looks through the library folders on a background thread; Update-ScanState picks up the result. #>
    if ($script:Scan) { return }
    $folders = @($script:Settings.Folders)
    if (-not $folders.Count) { Set-Books @(); return }
    $script:Ffprobe = Find-Ffprobe
    $script:Ffmpeg = Find-Ffmpeg
    $sync = [hashtable]::Synchronized(@{ Done = 0; Total = 0; Books = $null; Missing = @(); Note = '' })
    $rs = [runspacefactory]::CreateRunspace()
    $rs.ApartmentState = 'STA'; $rs.ThreadOptions = 'ReuseThread'
    $rs.Open()
    $ps = [powershell]::Create(); $ps.Runspace = $rs
    [void]$ps.AddScript($script:ScanCode.ToString()).AddArgument($folders).AddArgument($script:CachePath).AddArgument($script:CoversDir).AddArgument($script:Ffprobe).AddArgument($script:Ffmpeg).AddArgument($sync)
    $script:Scan = [pscustomobject]@{ PS = $ps; RS = $rs; Handle = $ps.BeginInvoke(); Sync = $sync; Started = Get-Date }
    $script:UI.BtnScan.IsEnabled = $false
    Set-Status 'Looking through your library folders...'
    Write-AppLog "Scan started: $($folders -join '; ') (ffprobe: $(if ($script:Ffprobe) { $script:Ffprobe } else { 'not found' }))"
}

function Update-ScanState {
    <# Called by the timer: shows how far the look has got, and uses the result when it's done. #>
    $s = $script:Scan
    if (-not $s) { return }
    if (-not $s.Handle.IsCompleted) {
        if ($s.Sync.Total -gt 0) { Set-Status ('Looking through your library folders... {0} of {1} files' -f $s.Sync.Done, $s.Sync.Total) }
        return
    }
    $script:Scan = $null
    $script:UI.BtnScan.IsEnabled = $true
    try { [void]$s.PS.EndInvoke($s.Handle) } catch { Write-AppLog "Scan error: $($_.Exception.Message)" }
    foreach ($e in @($s.PS.Streams.Error)) { Write-AppLog "Scan: $e" }
    $s.PS.Dispose(); $s.RS.Dispose()
    if ($null -eq $s.Sync.Books) { Set-Status "Couldn't look through your library folders. Details are in the log." 'Bad'; return }
    $books = @(@($s.Sync.Books) | ForEach-Object { ConvertTo-Book $_ })
    Set-Books $books
    $msg = '{0} {1} found ({2:0.0} s).' -f $books.Count, $(if ($books.Count -eq 1) { 'book' } else { 'books' }), ((Get-Date) - $s.Started).TotalSeconds
    $tone = 'Soft'
    if (@($s.Sync.Missing).Count) { $msg += " Can't find: $(@($s.Sync.Missing) -join ', ')."; $tone = 'Warn' }
    if ($s.Sync.Note) { $msg += " $($s.Sync.Note)"; $tone = 'Warn' }
    Set-Status $msg $tone
    Write-AppLog "Scan finished: $msg"
}
#endregion LIBRARY

#region PROGRESS
# ---------------------------------------------------------------------------
#  Where you stopped in each book: progress.json in the data folder
# ---------------------------------------------------------------------------
function Import-Progress {
    $p = @{}
    if (Test-Path -LiteralPath $script:ProgressPath) {
        try {
            $j = Get-Content -LiteralPath $script:ProgressPath -Raw -Encoding UTF8 | ConvertFrom-Json
            foreach ($pp in $j.PSObject.Properties) {
                $v = $pp.Value
                $p[$pp.Name] = [pscustomobject]@{ File = [int]$v.File; Rel = [string]$v.Rel; Pos = [double]$v.Pos; Finished = [bool]$v.Finished; Updated = [string]$v.Updated; Title = [string]$v.Title }
            }
        } catch { Write-AppLog "progress.json couldn't be read: $($_.Exception.Message)" }
    }
    return $p
}

function Save-Progress {
    try {
        $o = [ordered]@{}
        foreach ($k in ($script:Progress.Keys | Sort-Object)) { $o[$k] = $script:Progress[$k] }
        $tmp = "$script:ProgressPath.tmp"
        [IO.File]::WriteAllText($tmp, (ConvertTo-Json -InputObject ([pscustomobject]$o) -Depth 4), (New-Object Text.UTF8Encoding $false))
        Move-Item -LiteralPath $tmp -Destination $script:ProgressPath -Force
    } catch { Write-AppLog "progress.json couldn't be saved: $($_.Exception.Message)" }
}

#  Your own changes to a book's details: book-details.json (the audio files are never changed)
function Import-BookEdit {
    $p = @{}
    if (Test-Path -LiteralPath $script:EditsPath) {
        try {
            $j = Get-Content -LiteralPath $script:EditsPath -Raw -Encoding UTF8 | ConvertFrom-Json
            foreach ($pp in $j.PSObject.Properties) {
                $v = $pp.Value
                $p[$pp.Name] = [pscustomobject]@{ Title = [string]$v.Title; Narrator = [string]$v.Narrator; Company = [string]$v.Company; Type = [string]$v.Type; Hidden = [bool]$v.Hidden }
            }
        } catch { Write-AppLog "book-details.json couldn't be read: $($_.Exception.Message)" }
    }
    return $p
}

function Save-BookEdit {
    try {
        $o = [ordered]@{}
        foreach ($k in ($script:Edits.Keys | Sort-Object)) { $o[$k] = $script:Edits[$k] }
        [IO.File]::WriteAllText($script:EditsPath, (ConvertTo-Json -InputObject ([pscustomobject]$o) -Depth 3), (New-Object Text.UTF8Encoding $false))
    } catch { Write-AppLog "book-details.json couldn't be saved: $($_.Exception.Message)" }
}

function Get-DramaName {
    <# The names in Settings whose releases count as audio dramas. #>
    return @([string]$script:Settings.DramaCompanies -split '[,;\r\n]+' | ForEach-Object { $_.Trim() } | Where-Object { $_ })
}

function Get-AutoType($Book) {
    <# Audio drama if the genre tag says so, or it's released by (or filed under) a name from Settings; else Audiobook. #>
    if ($Book.Genre -match '(?i)drama|radio play|audio play|full[\s-]*cast|radio theat') { return 'Drama' }
    foreach ($n in Get-DramaName) {
        foreach ($v in $Book.Company, $Book.Author) { if ($v -and $v.IndexOf($n, [StringComparison]::OrdinalIgnoreCase) -ge 0) { return 'Drama' } }
    }
    return 'Audiobook'
}

function Update-BookInfo($Book) {
    <# Narrator, company and type: your own changes first, then the tags. #>
    $e = $script:Edits[$Book.Id]
    $byFolder = $script:Settings.TopFolder -eq 'Company' -and $Book.TopFolder
    $Book.Author = if ($byFolder -and $Book.TagAuthor) { $Book.TagAuthor } else { $Book.FolderAuthor }
    $Book.Narrator = if ($e -and $e.Narrator) { $e.Narrator } else { $Book.TagNarrator }
    $Book.Company = if ($e -and $e.Company) { $e.Company } elseif ($byFolder) { $Book.TopFolder } else { $Book.TagCompany }
    $Book.Type = if ($e -and $e.Type -in 'Audiobook', 'Drama') { $e.Type } else { Get-AutoType $Book }
    $Book | Add-Member -NotePropertyName Hidden -NotePropertyValue ([bool]($e -and $e.Hidden)) -Force
}

function Get-TypeName([string]$Type) { if ($Type -eq 'Drama') { 'Audio drama' } else { 'Audiobook' } }

function Get-BookProgress($Book) {
    <# File index, position, seconds heard, percent and finished for a book. #>
    $p = $script:Progress[$Book.Id]
    $r = [pscustomobject]@{ File = 0; Pos = 0.0; Heard = 0.0; Pct = 0; Finished = $false; Updated = [datetime]::MinValue; Started = $false }
    if (-not $p) { return $r }
    $fi = [int]$p.File
    if ($p.Rel) { for ($i = 0; $i -lt $Book.Files.Count; $i++) { if ($Book.Files[$i].Rel -eq $p.Rel) { $fi = $i; break } } }
    if ($fi -lt 0 -or $fi -ge $Book.Files.Count) { $fi = 0 }
    $r.File = $fi; $r.Pos = [Math]::Max(0, [double]$p.Pos); $r.Finished = [bool]$p.Finished
    if ($Book.Offsets.Count -gt $fi) { $r.Heard = $Book.Offsets[$fi] + $r.Pos }
    if ($Book.Length -gt 0) { $r.Pct = [int][Math]::Min(100, [Math]::Floor(100 * $r.Heard / $Book.Length)) }
    if ($r.Finished) { $r.Pct = 100 }
    $r.Started = $r.Heard -ge 1
    try { $r.Updated = [datetime]::Parse($p.Updated, $script:Inv) } catch { Write-Verbose 'no date' }
    return $r
}

function Set-BookProgress($Book, [int]$File, [double]$Pos, [object]$Finished = $null) {
    $old = $script:Progress[$Book.Id]
    $fin = if ($null -ne $Finished) { [bool]$Finished } elseif ($old) { [bool]$old.Finished } else { $false }
    $script:Progress[$Book.Id] = [pscustomobject]@{
        File = $File; Rel = $Book.Files[$File].Rel; Pos = [Math]::Round([Math]::Max(0, $Pos), 1); Finished = $fin
        Updated = (Get-Date).ToString('s'); Title = $Book.Title
    }
}
#endregion PROGRESS

#region PLAYER
# ---------------------------------------------------------------------------
#  The player: Windows' own MediaPlayer, one file at a time
# ---------------------------------------------------------------------------
$script:Player = New-Object Windows.Media.MediaPlayer
$script:Now = [pscustomobject]@{ Book = $null; File = -1; Opening = $false; PendingPos = 0.0; PendingPlay = $false; Playing = $false; Chapter = -1; Path = '' }
$script:Sleep = [pscustomobject]@{ Mode = 'Off'; Until = [datetime]::MinValue; BaseVolume = 1.0; Fading = $false }

function Get-FileUri([string]$Path) {
    <# A file:// address that keeps # and % in file names (a plain [Uri] would cut a name at #). #>
    $p = $Path.Replace('%', '%25').Replace('#', '%23').Replace('\', '/')
    if ($Path.StartsWith('\\')) { return New-Object Uri ('file:' + $p) }
    return New-Object Uri ('file:///' + $p)
}

function Clear-PlayFolder([string]$Keep) {
    <# Takes away the .m4a names made for .m4b books (hard links: the books themselves aren't touched). #>
    if (-not (Test-Path -LiteralPath $script:PlayDir)) { return }
    foreach ($f in @(Get-ChildItem -LiteralPath $script:PlayDir -File -ErrorAction SilentlyContinue)) {
        if ($Keep -and $f.FullName -ieq $Keep) { continue }
        try { Remove-Item -LiteralPath $f.FullName -Force } catch { Write-Verbose "in use: $($f.Name)" }
    }
}

function Get-PlayablePath($Book, [int]$Index) {
    <# The file to give Windows. An .m4b gets an .m4a name first (Windows won't open .m4b):
       a hard link if it's on the same drive, else a copy made in the background ($null until it's ready). #>
    $src = $Book.Files[$Index].Path
    if ([IO.Path]::GetExtension($src) -ine '.m4b') { return $src }
    if (-not (Test-Path -LiteralPath $script:PlayDir)) { New-Item -ItemType Directory -Path $script:PlayDir -Force | Out-Null }
    $target = Join-Path $script:PlayDir ('{0}-{1}.m4a' -f $Book.Id, $Index)
    $srcInfo = Get-Item -LiteralPath $src
    if ((Test-Path -LiteralPath $target) -and (Get-Item -LiteralPath $target).Length -eq $srcInfo.Length) { return $target }
    Clear-PlayFolder
    $sameDrive = -not $src.StartsWith('\\') -and ([IO.Path]::GetPathRoot($src) -ieq [IO.Path]::GetPathRoot($script:PlayDir))
    if ($sameDrive) {
        try { New-Item -ItemType HardLink -Path $target -Value $src -ErrorAction Stop | Out-Null; return $target }
        catch { Write-AppLog "Hard link failed, copying instead: $($_.Exception.Message)" }
    }
    # A copy, on a background thread so the window doesn't freeze.
    $ps = [powershell]::Create()
    [void]$ps.AddScript({ param($a, $b) [IO.File]::Copy($a, "$b.part", $true); [IO.File]::Move("$b.part", $b) }).AddArgument($src).AddArgument($target)
    $script:Copying = [pscustomobject]@{ PS = $ps; Handle = $ps.BeginInvoke(); Target = $target }
    Set-Status ('Getting {0} ready to play (copying the .m4b, {1:0} MB)...' -f $Book.Title, ($srcInfo.Length / 1MB))
    return $null
}

function Update-CopyState {
    $c = $script:Copying
    if (-not $c -or -not $c.Handle.IsCompleted) { return }
    $script:Copying = $null
    $failed = $false
    try { [void]$c.PS.EndInvoke($c.Handle); if ($c.PS.Streams.Error.Count) { $failed = $true; Write-AppLog "Copy: $($c.PS.Streams.Error[0])" } } catch { $failed = $true; Write-AppLog "Copy failed: $($_.Exception.Message)" }
    $c.PS.Dispose()
    $n = $script:Now
    if ($failed -or -not (Test-Path -LiteralPath $c.Target)) { $n.Opening = $false; Set-Status "Couldn't get the .m4b ready to play. Details are in the log." 'Bad'; return }
    if ($n.Book -and $n.Opening) { Open-BookFile $n.Book $n.File $n.PendingPos $n.PendingPlay }
}

function Open-BookFile($Book, [int]$Index, [double]$Pos, [bool]$Play) {
    <# Opens one file of a book; MediaOpened then moves to Pos and plays (or waits). #>
    $n = $script:Now
    $n.Book = $Book; $n.File = $Index; $n.Opening = $true; $n.PendingPos = $Pos; $n.PendingPlay = $Play
    $n.Chapter = Get-ChapterIndex $Book $Index $Pos
    if (-not (Test-Path -LiteralPath $Book.Files[$Index].Path)) {
        $n.Opening = $false; $n.Playing = $false
        Set-Status "Can't find $($Book.Files[$Index].Path). Is the drive connected? Scan again if the book has moved." 'Bad'
        Update-PlayerUi; return
    }
    $path = Get-PlayablePath $Book $Index
    Update-PlayerUi
    if (-not $path) { return }   # a copy is being made; Update-CopyState carries on
    $n.Path = $path
    $script:Player.Open((Get-FileUri $path))
}

function Get-PlayPos {
    $n = $script:Now
    if ($n.Opening) { return $n.PendingPos }
    return $script:Player.Position.TotalSeconds
}

function Save-NowPlaying {
    $n = $script:Now
    if (-not $n.Book -or $n.File -lt 0) { return }
    Set-BookProgress $n.Book $n.File (Get-PlayPos)
    Save-Progress
}

function Start-Book($Book, [int]$Chapter = -1, [switch]$FromStart) {
    <# Plays a book: from a chapter, from the start, or from where you stopped (a few seconds back). #>
    if (-not $Book -or -not $Book.Files.Count) { return }
    if ($script:Now.Book -and $script:Now.Book -ne $Book) { Save-NowPlaying; $script:Player.Stop() }
    $pr = Get-BookProgress $Book
    if ($Chapter -ge 0) {
        $c = $Book.Chapters[$Chapter]; $fi = $c.F; $pos = $c.S
        if ($pr.Finished) { Set-BookProgress $Book $fi $pos $false }
    } elseif ($FromStart -or $pr.Finished -or -not $pr.Started) {
        $fi = 0; $pos = 0.0
        if ($pr.Finished) { Set-BookProgress $Book 0 0 $false; Save-Progress }
    } else {
        $fi = $pr.File; $pos = [Math]::Max(0, $pr.Pos - [double]$script:Settings.BackSeconds)
    }
    if ($script:Now.Book -eq $Book -and $script:Now.File -eq $fi -and -not $script:Now.Opening -and $Chapter -lt 0 -and -not $FromStart -and -not $pr.Finished) {
        # Already open at this file: just play.
        Resume-Playback; return
    }
    Set-SleepMode $script:Sleep.Mode   # restarts a timed sleep from now
    Open-BookFile $Book $fi $pos $true
    Update-AllTiles
    Update-Summary
    Set-Status "Playing $($Book.Title)."
}

function Resume-Playback {
    $n = $script:Now
    if (-not $n.Book) { return }
    if ($n.Opening) { $n.PendingPlay = $true; Update-PlayerUi; return }
    $script:Player.Play()
    $script:Player.SpeedRatio = [double]$script:Settings.Speed
    $n.Playing = $true
    Update-PlayerUi
}

function Suspend-Playback {
    $n = $script:Now
    if (-not $n.Book) { return }
    if ($n.Opening) { $n.PendingPlay = $false; Update-PlayerUi; return }
    $script:Player.Pause()
    $n.Playing = $false
    Save-NowPlaying
    Update-Tile (Find-Tile $n.Book.Id)
    Update-Summary
    Update-PlayerUi
}

function Switch-Playback {
    <# Play/pause: with nothing open, plays the book that's picked. #>
    $n = $script:Now
    if (-not $n.Book) { if ($script:Selected) { Start-Book $script:Selected }; return }
    if ($n.Playing -or ($n.Opening -and $n.PendingPlay)) { Suspend-Playback } else { Resume-Playback }
}

function Move-PlayPos([double]$Delta) {
    <# Back or forward a number of seconds, into the next or last file if need be. #>
    $n = $script:Now
    if (-not $n.Book -or $n.Opening) { return }
    $b = $n.Book
    $pos = (Get-PlayPos) + $Delta
    $dur = [double]$b.Files[$n.File].Dur
    if ($pos -lt 0) {
        if ($n.File -gt 0) { $prev = $n.File - 1; Open-BookFile $b $prev ([Math]::Max(0, [double]$b.Files[$prev].Dur + $pos)) $n.Playing; return }
        $pos = 0
    } elseif ($dur -gt 0 -and $pos -ge $dur) {
        if ($n.File -lt $b.Files.Count - 1) { Open-BookFile $b ($n.File + 1) ($pos - $dur) $n.Playing; return }
        $pos = [Math]::Max(0, $dur - 1)
    }
    $script:Player.Position = [TimeSpan]::FromSeconds($pos)
    $n.Chapter = Get-ChapterIndex $b $n.File $pos
    Update-PlayerUi
}

function Set-Chapter([int]$Index, [bool]$Play) {
    $n = $script:Now
    $b = $n.Book
    if (-not $b -or $Index -lt 0 -or $Index -ge $b.Chapters.Count) { return }
    $c = $b.Chapters[$Index]
    $n.Chapter = $Index
    if ($c.F -ne $n.File -or $n.Opening) { Open-BookFile $b $c.F $c.S $Play; return }
    $script:Player.Position = [TimeSpan]::FromSeconds($c.S)
    if ($Play -and -not $n.Playing) { Resume-Playback }
    Update-PlayerUi
}

function Step-Chapter([int]$Direction) {
    $n = $script:Now
    if (-not $n.Book) { return }
    $cur = Get-ChapterIndex $n.Book $n.File (Get-PlayPos)
    if ($Direction -lt 0) {
        $into = (Get-PlayPos) - $n.Book.Chapters[$cur].S
        if ($into -gt 3 -or $cur -eq 0) { Set-Chapter $cur $n.Playing } else { Set-Chapter ($cur - 1) $n.Playing }
    } elseif ($cur -lt $n.Book.Chapters.Count - 1) { Set-Chapter ($cur + 1) $n.Playing }
}

function Set-SleepMode([string]$Mode) {
    $s = $script:Sleep
    if ($s.Fading) { $script:Player.Volume = $s.BaseVolume; $s.Fading = $false }
    $s.Mode = $Mode
    if ($Mode -match '^\d+$') { $s.Until = (Get-Date).AddMinutes([int]$Mode) }
}

function Stop-ForSleep {
    $s = $script:Sleep
    Suspend-Playback
    if ($s.Fading) { $script:Player.Volume = $s.BaseVolume; $s.Fading = $false }
    $s.Mode = 'Off'
    $script:Loading = $true; $script:UI.CmbSleep.SelectedIndex = 0; $script:Loading = $false
    $script:UI.TxtSleep.Text = ''
    Set-Status ('Sleep timer: paused at {0}. Play carries on from there.' -f (Get-Date).ToString('HH:mm'))
}

function Update-Sleep {
    <# The sleep timer: fades out over the last 8 seconds, then pauses. #>
    $s = $script:Sleep
    $ui = $script:UI
    if ($s.Mode -eq 'Off') { $ui.TxtSleep.Text = ''; return }
    if ($s.Mode -eq 'Chapter') { $ui.TxtSleep.Text = 'at the end of this chapter'; return }
    $left = ($s.Until - (Get-Date)).TotalSeconds
    if (-not $script:Now.Playing) { $s.Until = (Get-Date).AddSeconds([Math]::Max(1, $left)) ; $ui.TxtSleep.Text = '{0} left (paused)' -f (Format-Clock $left); return }
    $ui.TxtSleep.Text = '{0} left' -f (Format-Clock $left)
    if ($left -le 8) {
        if (-not $s.Fading) { $s.Fading = $true; $s.BaseVolume = $script:Player.Volume }
        $script:Player.Volume = $s.BaseVolume * [Math]::Max(0, $left / 8)
        if ($left -le 0) { Stop-ForSleep }
    }
}
#endregion PLAYER

#region FORMS
$script:SettingsXaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Width="640" SizeToContent="Height" ResizeMode="NoResize" ShowInTaskbar="False" WindowStartupLocation="CenterOwner"
        FontFamily="Segoe UI" FontSize="14" Background="{Card}" Foreground="{Ink}">
  <Window.Resources>
STYLES
  </Window.Resources>
  <StackPanel Margin="22,8,22,16">
    <TextBlock Text="Library folders" Style="{StaticResource Section}"/>
    <TextBlock Text="The folders your audiobooks and audio dramas are in. They're only read, never changed." Foreground="{Soft}" FontSize="12.5" TextWrapping="Wrap" Margin="0,0,0,8"/>
    <Border BorderBrush="{Line}" BorderThickness="1" CornerRadius="6" Padding="3">
      <Grid>
        <ListBox x:Name="StFolders" Height="130" BorderThickness="0" Background="Transparent" ScrollViewer.HorizontalScrollBarVisibility="Disabled">
          <ListBox.ItemTemplate><DataTemplate><TextBlock Text="{Binding}" TextTrimming="CharacterEllipsis" ToolTip="{Binding}"/></DataTemplate></ListBox.ItemTemplate>
        </ListBox>
        <TextBlock x:Name="StNoFolders" Text="No folders yet: click Add folder." Foreground="{Soft}" Margin="10,8" IsHitTestVisible="False"/>
      </Grid>
    </Border>
    <StackPanel Orientation="Horizontal" Margin="0,8,0,0">
      <Button x:Name="BtnAddFolder" Content="Add folder" Style="{StaticResource Small}" ToolTip="Add a folder of audiobooks"/>
      <Button x:Name="BtnRemoveFolder" Content="Remove folder" Style="{StaticResource Small}" IsEnabled="False" ToolTip="Take the picked folder off the list (nothing is deleted)"/>
    </StackPanel>
    <TextBlock Text="FFprobe (for chapters inside M4B books)" Style="{StaticResource Section}"/>
    <DockPanel>
      <Button x:Name="BtnFindProbe" DockPanel.Dock="Right" Content="Find it" Style="{StaticResource Small}" Margin="6,0,0,0" ToolTip="Look for ffprobe.exe on this PC"/>
      <Button x:Name="BtnBrowseProbe" DockPanel.Dock="Right" Content="Browse" Style="{StaticResource Small}" Margin="6,0,0,0" ToolTip="Pick ffprobe.exe"/>
      <Button x:Name="BtnClearProbe" DockPanel.Dock="Right" Content="Clear" Style="{StaticResource Small}" Margin="6,0,0,0" ToolTip="Empty the box (it then finds FFprobe by itself)"/>
      <TextBox x:Name="StProbe" Height="32" ToolTip="Where ffprobe.exe is. Leave it empty to let the app find it."/>
    </DockPanel>
    <TextBlock x:Name="StProbeInfo" Foreground="{Soft}" FontSize="12.5" TextWrapping="Wrap" Margin="0,6,0,0"/>
    <TextBlock Text="How your books are filed" Style="{StaticResource Section}"/>
    <TextBlock Text="Books kept in two folders, such as Name\Title: the folder inside your library folder is" Foreground="{Soft}" FontSize="12.5" TextWrapping="Wrap" Margin="0,0,0,4"/>
    <StackPanel Orientation="Horizontal">
      <RadioButton x:Name="StTopAuthor" Content="the author" GroupName="Top" Margin="0,4,22,0"/>
      <RadioButton x:Name="StTopCompany" Content="the company that released it (the author comes from the tags)" GroupName="Top" Margin="0,4,0,0"/>
    </StackPanel>
    <TextBlock Text="Audio dramas" Style="{StaticResource Section}"/>
    <TextBlock Text="Books whose genre tag says drama, radio play or full cast count as audio dramas. So do books released by (or filed under) any of these names; put commas between them:" Foreground="{Soft}" FontSize="12.5" TextWrapping="Wrap" Margin="0,0,0,8"/>
    <DockPanel>
      <Button x:Name="BtnClearDrama" DockPanel.Dock="Right" Content="Clear" Style="{StaticResource Small}" Margin="6,0,0,0" ToolTip="Empty the box"/>
      <TextBox x:Name="StDrama" Height="32" ToolTip="Names of companies whose releases are audio dramas, with commas between them"/>
    </DockPanel>
    <TextBlock Text="Carrying on" Style="{StaticResource Section}"/>
    <StackPanel Orientation="Horizontal">
      <TextBlock Text="Go back" VerticalAlignment="Center" Margin="0,0,10,0"/>
      <ComboBox x:Name="StBack" Width="140">
        <ComboBoxItem Content="no time" Tag="0"/><ComboBoxItem Content="5 seconds" Tag="5"/><ComboBoxItem Content="10 seconds" Tag="10"/>
        <ComboBoxItem Content="15 seconds" Tag="15"/><ComboBoxItem Content="30 seconds" Tag="30"/>
      </ComboBox>
      <TextBlock Text="when you carry on a book, so you don't miss a word." VerticalAlignment="Center" Margin="10,0,0,0" Foreground="{Soft}"/>
    </StackPanel>
    <TextBlock Text="Look" Style="{StaticResource Section}"/>
    <StackPanel Orientation="Horizontal">
      <RadioButton x:Name="StLight" Content="Light" GroupName="Look" Margin="0,4,22,0"/>
      <RadioButton x:Name="StDark" Content="Dark" GroupName="Look" Margin="0,4,22,0"/>
      <RadioButton x:Name="StSystem" Content="The same as Windows" GroupName="Look" Margin="0,4,0,0"/>
    </StackPanel>
    <TextBlock Text="The look is used the next time the app starts." Foreground="{Soft}" FontSize="12" Margin="0,10,0,0"/>
    <DockPanel Margin="0,20,0,0">
      <StackPanel DockPanel.Dock="Right" Orientation="Horizontal">
        <Button x:Name="BtnSave" Content="Save" Style="{StaticResource Accent}" MinWidth="90" IsDefault="True"/>
        <Button x:Name="BtnClose" Content="Close" MinWidth="90" Margin="0" IsCancel="True"/>
      </StackPanel>
      <TextBlock x:Name="StMessage" VerticalAlignment="Center" TextWrapping="Wrap" Margin="0,0,12,0"/>
    </DockPanel>
  </StackPanel>
</Window>
'@

function Show-Settings {
    <# Settings: stays open after Save (house rule); Close shuts it. #>
    $w = New-XamlWindow $script:SettingsXaml $script:Window
    $w.Title = 'Settings'
    $f = @{}
    foreach ($n in 'StFolders', 'StNoFolders', 'BtnAddFolder', 'BtnRemoveFolder', 'StProbe', 'StProbeInfo', 'BtnFindProbe', 'BtnBrowseProbe', 'BtnClearProbe',
                   'StDrama', 'BtnClearDrama', 'StTopAuthor', 'StTopCompany', 'StBack', 'StLight', 'StDark', 'StSystem', 'StMessage', 'BtnSave', 'BtnClose') { $f[$n] = $w.FindName($n) }
    $folders = New-Object Collections.ObjectModel.ObservableCollection[string]
    foreach ($d in @($script:Settings.Folders)) { $folders.Add($d) }
    $f.StFolders.ItemsSource = $folders
    $showFolders = { $f.StNoFolders.Visibility = if ($folders.Count) { 'Collapsed' } else { 'Visible' } }
    & $showFolders
    $f.StProbe.Text = [string]$script:Settings.FfprobePath
    $f.StDrama.Text = [string]$script:Settings.DramaCompanies
    if ($script:Settings.TopFolder -eq 'Company') { $f.StTopCompany.IsChecked = $true } else { $f.StTopAuthor.IsChecked = $true }
    foreach ($rb in $f.StTopAuthor, $f.StTopCompany) { $rb.Add_Click({ $f.StMessage.Text = '' }) }
    $f.StDrama.Add_TextChanged({ $f.StMessage.Text = ''; $f.BtnClearDrama.IsEnabled = [bool]$f.StDrama.Text })
    $f.BtnClearDrama.IsEnabled = [bool]$f.StDrama.Text
    $f.BtnClearDrama.Add_Click({ $f.StDrama.Clear(); [void]$f.StDrama.Focus() })
    $probeInfo = {
        $t = $f.StProbe.Text.Trim()
        if ($t) {
            if (Test-Path -LiteralPath $t -PathType Leaf) { $f.StProbeInfo.Text = 'Found.'; $f.StProbeInfo.Foreground = Get-Brush 'Good' }
            else { $f.StProbeInfo.Text = "There's no file there."; $f.StProbeInfo.Foreground = Get-Brush 'Bad' }
        } else {
            $old = $script:Settings.FfprobePath; $script:Settings.FfprobePath = ''
            $auto = Find-Ffprobe
            $script:Settings.FfprobePath = $old
            $f.StProbeInfo.Foreground = Get-Brush 'Soft'
            $f.StProbeInfo.Text = if ($auto) { "Empty, so it uses the one it found: $auto" } else { 'Not found on this PC. Without it, each M4B book plays as one chapter. See Help for how to get it.' }
        }
        $f.BtnClearProbe.IsEnabled = [bool]$f.StProbe.Text
    }
    & $probeInfo
    $f.StProbe.Add_TextChanged({ & $probeInfo; $f.StMessage.Text = '' })
    $back = [int]$script:Settings.BackSeconds
    $f.StBack.SelectedIndex = 1
    for ($i = 0; $i -lt $f.StBack.Items.Count; $i++) { if ([int]$f.StBack.Items[$i].Tag -eq $back) { $f.StBack.SelectedIndex = $i } }
    switch ($script:Settings.Look) { 'Dark' { $f.StDark.IsChecked = $true } 'Light' { $f.StLight.IsChecked = $true } default { $f.StSystem.IsChecked = $true } }
    $say = { param([string]$Text, [string]$Tone = 'Good') $f.StMessage.Foreground = Get-Brush $Tone; $f.StMessage.Text = $Text }

    $f.StFolders.Add_SelectionChanged({ $f.BtnRemoveFolder.IsEnabled = $null -ne $f.StFolders.SelectedItem })
    $f.BtnAddFolder.Add_Click({
            $dlg = New-Object HomeTools.FolderDialog
            $dlg.Description = 'Pick a folder of audiobooks or audio dramas'
            $dlg.ShowNewFolderButton = $false
            if ($dlg.ShowDialog() -eq 'OK' -and $dlg.SelectedPath) {
                $p = $dlg.SelectedPath
                if (@($folders | Where-Object { $_ -ieq $p }).Count) { & $say 'That folder is on the list already.' 'Warn' }
                else { $folders.Add($p); & $showFolders; & $say 'Added. Click Save to look through it.' 'Soft' }
            }
        })
    $f.BtnRemoveFolder.Add_Click({
            $sel = $f.StFolders.SelectedItem
            if ($sel) { [void]$folders.Remove($sel); & $showFolders; & $say 'Taken off the list (nothing deleted). Click Save to keep it that way.' 'Soft' }
        })
    $f.BtnClearProbe.Add_Click({ $f.StProbe.Clear(); [void]$f.StProbe.Focus() })
    $f.BtnBrowseProbe.Add_Click({
            $dlg = New-Object Microsoft.Win32.OpenFileDialog
            $dlg.Title = 'Where is ffprobe.exe?'; $dlg.Filter = 'ffprobe.exe|ffprobe.exe|Programs (*.exe)|*.exe'
            if ($dlg.ShowDialog($w)) { $f.StProbe.Text = $dlg.FileName }
        })
    $f.BtnFindProbe.Add_Click({
            $old = $script:Settings.FfprobePath; $script:Settings.FfprobePath = ''
            $auto = Find-Ffprobe
            $script:Settings.FfprobePath = $old
            if ($auto) { $f.StProbe.Text = $auto; & $say 'Found FFprobe.' } else { & $say "Couldn't find FFprobe on this PC." 'Warn' }
        })
    foreach ($b in $f.StLight, $f.StDark, $f.StSystem) { $b.Add_Click({ $f.StMessage.Text = '' }) }
    $f.BtnClose.Add_Click({ $w.Close() })
    $f.BtnSave.Add_Click({
            Invoke-Safely {
                $oldFolders = (@($script:Settings.Folders) -join '|').ToLowerInvariant()
                $oldProbe = [string]$script:Settings.FfprobePath
                $script:Settings.Folders = @($folders)
                $script:Settings.FfprobePath = $f.StProbe.Text.Trim()
                if ($f.StBack.SelectedItem) { $script:Settings.BackSeconds = [int]$f.StBack.SelectedItem.Tag }
                $script:Settings.Look = if ($f.StDark.IsChecked) { 'Dark' } elseif ($f.StLight.IsChecked) { 'Light' } else { 'System' }
                $oldDrama = [string]$script:Settings.DramaCompanies + '|' + $script:Settings.TopFolder
                $script:Settings.TopFolder = if ($f.StTopCompany.IsChecked) { 'Company' } else { 'Author' }
                $script:Settings.DramaCompanies = (($f.StDrama.Text -split '[,;]+' | ForEach-Object { $_.Trim() } | Where-Object { $_ }) -join ', ')
                $f.StDrama.Text = $script:Settings.DramaCompanies
                Save-AppSetting
                if ([string]$script:Settings.DramaCompanies + '|' + $script:Settings.TopFolder -ne $oldDrama) { Set-Books $script:AllBooks }
                $msg = 'Saved.'
                if ($script:Settings.Look -ne $script:StartLook) { $msg += ' The new look is used the next time the app starts.' }
                if ((@($script:Settings.Folders) -join '|').ToLowerInvariant() -ne $oldFolders -or $script:Settings.FfprobePath -ne $oldProbe) {
                    $msg += ' Looking through your folders again...'
                    Start-LibraryScan
                }
                & $say $msg
            }
        })
    [void]$w.ShowDialog()
}
$script:EditXaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Width="520" SizeToContent="Height" ResizeMode="NoResize" ShowInTaskbar="False" WindowStartupLocation="CenterOwner"
        FontFamily="Segoe UI" FontSize="14" Background="{Card}" Foreground="{Ink}">
  <Window.Resources>
STYLES
  </Window.Resources>
  <StackPanel Margin="22,8,22,16">
    <TextBlock x:Name="EdBook" FontSize="17" FontWeight="SemiBold" TextWrapping="Wrap" Margin="0,8,0,2"/>
    <TextBlock Text="These are kept by Audiobook Shelf: your audio files aren't changed. Leave a box empty to use what the files' tags say." Foreground="{Soft}" FontSize="12.5" TextWrapping="Wrap"/>
    <TextBlock Text="Read by" Style="{StaticResource Section}"/>
    <DockPanel>
      <Button x:Name="EdClearNarrator" DockPanel.Dock="Right" Content="Clear" Style="{StaticResource Small}" Margin="6,0,0,0" ToolTip="Empty the box (the tags are used)"/>
      <TextBox x:Name="EdNarrator" Height="32" ToolTip="Who reads the book"/>
    </DockPanel>
    <TextBlock x:Name="EdNarratorTag" Foreground="{Soft}" FontSize="12" Margin="0,4,0,0" TextWrapping="Wrap"/>
    <TextBlock Text="Released by" Style="{StaticResource Section}"/>
    <DockPanel>
      <Button x:Name="EdClearCompany" DockPanel.Dock="Right" Content="Clear" Style="{StaticResource Small}" Margin="6,0,0,0" ToolTip="Empty the box (the tags are used)"/>
      <TextBox x:Name="EdCompany" Height="32" ToolTip="The company that released the book"/>
    </DockPanel>
    <TextBlock x:Name="EdCompanyTag" Foreground="{Soft}" FontSize="12" Margin="0,4,0,0" TextWrapping="Wrap"/>
    <TextBlock Text="It's" Style="{StaticResource Section}"/>
    <ComboBox x:Name="EdType" Width="300" HorizontalAlignment="Left">
      <ComboBoxItem x:Name="EdTypeAuto" Tag=""/><ComboBoxItem Content="An audiobook" Tag="Audiobook"/><ComboBoxItem Content="An audio drama" Tag="Drama"/>
    </ComboBox>
    <DockPanel Margin="0,20,0,0">
      <StackPanel DockPanel.Dock="Right" Orientation="Horizontal">
        <Button x:Name="EdSave" Content="Save" Style="{StaticResource Accent}" MinWidth="90" IsDefault="True"/>
        <Button x:Name="EdCancel" Content="Cancel" MinWidth="90" Margin="0" IsCancel="True"/>
      </StackPanel>
      <TextBlock/>
    </DockPanel>
  </StackPanel>
</Window>
'@

function Show-BookEdit($Book) {
    <# Narrator, who released it and audiobook or audio drama, for one book; saved in book-details.json. #>
    if (-not $Book) { return }
    $w = New-XamlWindow $script:EditXaml $script:Window
    $w.Title = 'Edit details'
    $f = @{}
    foreach ($n in 'EdBook', 'EdNarrator', 'EdNarratorTag', 'EdClearNarrator', 'EdCompany', 'EdCompanyTag', 'EdClearCompany', 'EdType', 'EdTypeAuto', 'EdSave', 'EdCancel') { $f[$n] = $w.FindName($n) }
    $e = $script:Edits[$Book.Id]
    $f.EdBook.Text = $Book.Title
    $f.EdNarrator.Text = if ($e) { $e.Narrator } else { '' }
    $f.EdCompany.Text = if ($e) { $e.Company } else { '' }
    $f.EdNarratorTag.Text = if ($Book.TagNarrator) { "The tags say: $($Book.TagNarrator)" } else { 'The tags don''t say.' }
    $f.EdCompanyTag.Text = if ($Book.TagCompany) { "The tags say: $($Book.TagCompany)" } else { 'The tags don''t say.' }
    $f.EdTypeAuto.Content = "Work it out (now: $((Get-TypeName (Get-AutoType $Book)).ToLowerInvariant()))"
    $f.EdType.SelectedIndex = if ($e -and $e.Type -eq 'Audiobook') { 1 } elseif ($e -and $e.Type -eq 'Drama') { 2 } else { 0 }
    $f.EdClearNarrator.Add_Click({ $f.EdNarrator.Clear(); [void]$f.EdNarrator.Focus() })
    $f.EdClearCompany.Add_Click({ $f.EdCompany.Clear(); [void]$f.EdCompany.Focus() })
    $f.EdCancel.Add_Click({ $w.Close() })
    $f.EdSave.Add_Click({
            Invoke-Safely {
                $type = [string]$f.EdType.SelectedItem.Tag
                $nar = $f.EdNarrator.Text.Trim(); $com = $f.EdCompany.Text.Trim()
                if ($nar -or $com -or $type) { $script:Edits[$Book.Id] = [pscustomobject]@{ Title = $Book.Title; Narrator = $nar; Company = $com; Type = $type; Hidden = $false } }
                else { [void]$script:Edits.Remove($Book.Id) }
                Save-BookEdit
                Update-BookInfo $Book
                $w.Close()
                Update-Shelf; Show-Details $Book
                Set-Status "Saved the details for $($Book.Title)." 'Good'
            }
        })
    [void]$w.ShowDialog()
}
function Remove-Book($Book) {
    <# Takes a book off the shelf. Its files stay, unless the box is ticked: then they go to the Recycle Bin (never deleted outright). #>
    if (-not $Book) { return }
    $text = "Take `"$($Book.Title)`" off the shelf?`n`nWhere you'd got to in it is forgotten. Its files stay where they are, and Scan again puts it back."
    if (-not (Show-AppMessage $text -Title 'Remove from shelf' -YesText 'Remove' -NoText 'Cancel' -CheckText 'Also move its files to the Recycle Bin')) { return }
    $recycle = $script:MsgChecked
    # Stop it first if it's the one playing.
    $n = $script:Now
    if ($n.Book -and $n.Book.Id -eq $Book.Id) {
        $script:Player.Pause(); $script:Player.Close()
        $n.Book = $null; $n.File = -1; $n.Playing = $false; $n.Opening = $false; $n.Path = ''
        Clear-PlayFolder
        $ui = $script:UI
        $ui.TxtNowTitle.Text = 'Nothing playing'; $ui.TxtNowChapter.Text = 'Pick a book and press Play'
        $ui.NowCover.Visibility = 'Collapsed'; $ui.NowPlaceholder.Visibility = 'Visible'
        $ui.TxtPos.Text = '0:00'; $ui.TxtLeftChapter.Text = ''; $ui.TxtLeftBook.Text = ''; $ui.SldSeek.Value = 0
    }
    [void]$script:Progress.Remove($Book.Id); Save-Progress
    if ($recycle) {
        # Only the book's own files: never a library folder, and never a folder that holds another book.
        $roots = @($script:Settings.Folders | ForEach-Object { $_.TrimEnd('\') })
        $dir = $Book.Dir.TrimEnd('\')
        $others = @($script:AllBooks | Where-Object { $_.Id -ne $Book.Id -and ($_.Files | Where-Object { $_.Path.StartsWith("$dir\", [StringComparison]::OrdinalIgnoreCase) }) })
        $useFolder = -not $Book.Single -and $roots -notcontains $dir -and -not $others.Count
        Add-Type -AssemblyName Microsoft.VisualBasic
        $fs = [Microsoft.VisualBasic.FileIO.FileSystem]
        try {
            if ($useFolder) { $fs::DeleteDirectory($dir, 'OnlyErrorDialogs', 'SendToRecycleBin') }
            else { foreach ($f in $Book.Files) { if (Test-Path -LiteralPath $f.Path) { $fs::DeleteFile($f.Path, 'OnlyErrorDialogs', 'SendToRecycleBin') } } }
            Write-AppLog "Moved to the Recycle Bin: $(if ($useFolder) { $dir } else { ($Book.Files | ForEach-Object { $_.Path }) -join '; ' })"
            [void]$script:Edits.Remove($Book.Id); Save-BookEdit
            $script:Selected = $null
            Set-Books @($script:AllBooks | Where-Object { $_.Id -ne $Book.Id })
            Show-Details $null
            Set-Status "Moved $($Book.Title) to the Recycle Bin. Open the Recycle Bin and Restore it if you change your mind." 'Good'
            return
        } catch {
            Write-AppLog "Recycle Bin failed for $($Book.Title): $($_.Exception.Message)"
            Show-AppMessage "Couldn't move the files to the Recycle Bin, so the book is just taken off the shelf.`n`n$($_.Exception.Message)" | Out-Null
        }
    }
    $e = $script:Edits[$Book.Id]
    if (-not $e) { $e = [pscustomobject]@{ Title = $Book.Title; Narrator = ''; Company = ''; Type = ''; Hidden = $false }; $script:Edits[$Book.Id] = $e }
    $e.Title = $Book.Title; $e.Hidden = $true
    Save-BookEdit
    $script:Selected = $null
    Set-Books $script:AllBooks
    Show-Details $null
    Set-Status "Took $($Book.Title) off the shelf. Its files are where they were; Scan again puts it back." 'Good'
}
#endregion FORMS

#region SCREEN
# ---------------------------------------------------------------------------
#  Main window: the shelf, the book's details and the player
# ---------------------------------------------------------------------------
$mainXaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Width="1800" Height="1160" MinWidth="1200" MinHeight="760" WindowStartupLocation="CenterScreen"
        FontFamily="Segoe UI" FontSize="14" Background="{Page}" Foreground="{Ink}">
  <Window.Resources>
STYLES
    <Style x:Key="TabPill" TargetType="RadioButton">
      <Setter Property="Foreground" Value="{Ink}"/><Setter Property="Cursor" Value="Hand"/><Setter Property="Margin" Value="0,0,6,0"/><Setter Property="FontSize" Value="14"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="RadioButton">
        <Border x:Name="B" Background="Transparent" BorderBrush="{Line}" BorderThickness="1" CornerRadius="16" Padding="14,6"><ContentPresenter VerticalAlignment="Center"/></Border>
        <ControlTemplate.Triggers>
          <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="B" Property="Background" Value="{Hover}"/></Trigger>
          <Trigger Property="IsChecked" Value="True">
            <Setter TargetName="B" Property="Background" Value="{Fill}"/><Setter TargetName="B" Property="BorderBrush" Value="{Fill}"/>
            <Setter Property="Foreground" Value="{AccentInk}"/>
          </Trigger>
        </ControlTemplate.Triggers></ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style x:Key="ShelfItem" TargetType="ListBoxItem">
      <Setter Property="Cursor" Value="Hand"/><Setter Property="Foreground" Value="{Ink}"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="ListBoxItem">
        <Border x:Name="B" Background="Transparent" BorderBrush="Transparent" BorderThickness="2" CornerRadius="10" Padding="8" Margin="4"><ContentPresenter/></Border>
        <ControlTemplate.Triggers>
          <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="B" Property="Background" Value="{Hover}"/></Trigger>
          <Trigger Property="IsSelected" Value="True"><Setter TargetName="B" Property="Background" Value="{Select}"/><Setter TargetName="B" Property="BorderBrush" Value="{Accent}"/></Trigger>
        </ControlTemplate.Triggers></ControlTemplate></Setter.Value></Setter>
    </Style>
  </Window.Resources>
  <DockPanel x:Name="Root">
    <!-- Top: name, tabs -->
    <Border DockPanel.Dock="Top" Background="{Card}" BorderBrush="{Line}" BorderThickness="0,0,0,1" Padding="18,12">
      <DockPanel>
        <StackPanel DockPanel.Dock="Right" Orientation="Horizontal" VerticalAlignment="Center">
          <RadioButton x:Name="TabContinue" Style="{StaticResource TabPill}" GroupName="Tabs" ToolTip="Books you've started and not finished, the last one you played first"/>
          <RadioButton x:Name="TabAll" Style="{StaticResource TabPill}" GroupName="Tabs" ToolTip="Every book in your library folders"/>
          <RadioButton x:Name="TabFinished" Style="{StaticResource TabPill}" GroupName="Tabs" Margin="0" ToolTip="Books you've heard to the end"/>
        </StackPanel>
        <StackPanel Orientation="Horizontal">
          <Image x:Name="ImgLogo" Width="34" Height="34" Margin="0,0,12,0" RenderOptions.BitmapScalingMode="HighQuality"/>
          <StackPanel VerticalAlignment="Center">
            <TextBlock Text="Audiobook Shelf" FontSize="20" FontWeight="SemiBold"/>
            <TextBlock x:Name="TxtSummary" Foreground="{Soft}" FontSize="12"/>
          </StackPanel>
        </StackPanel>
      </DockPanel>
    </Border>

    <!-- Bottom: status and buttons -->
    <Border DockPanel.Dock="Bottom" Background="{Card}" BorderBrush="{Line}" BorderThickness="0,1,0,0" Padding="18,8">
      <DockPanel VerticalAlignment="Center">
        <StackPanel DockPanel.Dock="Right" Orientation="Horizontal" VerticalAlignment="Center">
          <Button x:Name="BtnSettings" Content="Settings" Style="{StaticResource Small}"/>
          <Button x:Name="BtnHelp" Content="Help" Style="{StaticResource Small}" ToolTip="F1"/>
          <Button x:Name="BtnAbout" Content="About" Style="{StaticResource Small}" Margin="0"/>
        </StackPanel>
        <TextBlock x:Name="TxtStatus" VerticalAlignment="Center" TextTrimming="CharacterEllipsis" Foreground="{Soft}" Margin="0,0,16,0"/>
      </DockPanel>
    </Border>

    <!-- The player -->
    <Border DockPanel.Dock="Bottom" Background="{Card}" BorderBrush="{Line}" BorderThickness="0,1,0,0" Padding="18,12,18,10">
      <Grid>
        <Grid.ColumnDefinitions><ColumnDefinition Width="330"/><ColumnDefinition Width="*"/><ColumnDefinition Width="360"/></Grid.ColumnDefinitions>
        <!-- What's playing -->
        <DockPanel VerticalAlignment="Center">
          <Grid Width="60" Height="60" Margin="0,0,12,0">
            <Border CornerRadius="6" Background="{Fill}" x:Name="NowPlaceholder"><TextBlock Text="&#xE8D6;" FontFamily="Segoe MDL2 Assets" FontSize="22" Foreground="{AccentInk}" HorizontalAlignment="Center" VerticalAlignment="Center"/></Border>
            <Border CornerRadius="6" x:Name="NowCover" Visibility="Collapsed"><Border.Background><ImageBrush x:Name="NowCoverBrush" Stretch="UniformToFill"/></Border.Background></Border>
          </Grid>
          <StackPanel VerticalAlignment="Center">
            <TextBlock x:Name="TxtNowTitle" Text="Nothing playing" FontWeight="SemiBold" FontSize="15" TextTrimming="CharacterEllipsis"/>
            <TextBlock x:Name="TxtNowChapter" Foreground="{Soft}" FontSize="12.5" TextTrimming="CharacterEllipsis" Margin="0,2,0,0" Text="Pick a book and press Play"/>
          </StackPanel>
        </DockPanel>
        <!-- Buttons and the slider -->
        <StackPanel Grid.Column="1" Margin="16,0">
          <StackPanel Orientation="Horizontal" HorizontalAlignment="Center">
            <Button x:Name="BtnPrevChapter" Style="{StaticResource Round}" Content="&#xE892;" ToolTip="Previous chapter (Page Up)"/>
            <Button x:Name="BtnBack30" Style="{StaticResource Round}" Width="56" FontFamily="Segoe UI" FontSize="13" FontWeight="SemiBold" Content="-30s" ToolTip="Back 30 seconds (Left arrow)"/>
            <Button x:Name="BtnPlay" Style="{StaticResource BigRound}" Content="&#xE768;" Margin="8,0" ToolTip="Play or pause (Space)"/>
            <Button x:Name="BtnFwd30" Style="{StaticResource Round}" Width="56" FontFamily="Segoe UI" FontSize="13" FontWeight="SemiBold" Content="+30s" ToolTip="Forward 30 seconds (Right arrow)"/>
            <Button x:Name="BtnNextChapter" Style="{StaticResource Round}" Content="&#xE893;" ToolTip="Next chapter (Page Down)"/>
          </StackPanel>
          <DockPanel Margin="0,6,0,0">
            <TextBlock x:Name="TxtPos" DockPanel.Dock="Left" Width="64" Foreground="{Soft}" FontSize="12.5" VerticalAlignment="Center" Text="0:00"/>
            <TextBlock x:Name="TxtLeftChapter" DockPanel.Dock="Right" Width="64" TextAlignment="Right" Foreground="{Soft}" FontSize="12.5" VerticalAlignment="Center" Text="" ToolTip="Time left in this chapter"/>
            <Slider x:Name="SldSeek" Minimum="0" Maximum="1" Margin="8,0" ToolTip="Drag or click to move within the chapter"/>
          </DockPanel>
          <TextBlock x:Name="TxtLeftBook" HorizontalAlignment="Center" Foreground="{Soft}" FontSize="12" Margin="0,2,0,0"/>
        </StackPanel>
        <!-- Speed, sleep, volume -->
        <Grid Grid.Column="2" VerticalAlignment="Center">
          <Grid.ColumnDefinitions><ColumnDefinition Width="Auto"/><ColumnDefinition Width="*"/></Grid.ColumnDefinitions>
          <Grid.RowDefinitions><RowDefinition/><RowDefinition/><RowDefinition/></Grid.RowDefinitions>
          <TextBlock Text="Speed" Foreground="{Soft}" VerticalAlignment="Center" Margin="0,0,10,0"/>
          <ComboBox x:Name="CmbSpeed" Grid.Column="1" Width="110" HorizontalAlignment="Left" ToolTip="How fast it plays. The voice keeps its normal pitch.">
            <ComboBoxItem Content="0.75x" Tag="0.75"/><ComboBoxItem Content="0.9x" Tag="0.9"/><ComboBoxItem Content="1x" Tag="1"/><ComboBoxItem Content="1.1x" Tag="1.1"/>
            <ComboBoxItem Content="1.25x" Tag="1.25"/><ComboBoxItem Content="1.5x" Tag="1.5"/><ComboBoxItem Content="1.75x" Tag="1.75"/><ComboBoxItem Content="2x" Tag="2"/>
          </ComboBox>
          <TextBlock Grid.Row="1" Text="Sleep" Foreground="{Soft}" VerticalAlignment="Center" Margin="0,6,10,0"/>
          <StackPanel Grid.Row="1" Grid.Column="1" Orientation="Horizontal" Margin="0,6,0,0">
            <ComboBox x:Name="CmbSleep" Width="150" ToolTip="Pause after a while, or at the end of the chapter">
              <ComboBoxItem Content="Off" Tag="Off"/><ComboBoxItem Content="15 minutes" Tag="15"/><ComboBoxItem Content="30 minutes" Tag="30"/>
              <ComboBoxItem Content="45 minutes" Tag="45"/><ComboBoxItem Content="60 minutes" Tag="60"/><ComboBoxItem Content="End of chapter" Tag="Chapter"/>
            </ComboBox>
            <TextBlock x:Name="TxtSleep" Foreground="{Soft}" FontSize="12" VerticalAlignment="Center" Margin="10,0,0,0" TextTrimming="CharacterEllipsis" MaxWidth="140"/>
          </StackPanel>
          <TextBlock Grid.Row="2" Text="&#xE767;" FontFamily="Segoe MDL2 Assets" Foreground="{Soft}" VerticalAlignment="Center" Margin="0,8,10,0" ToolTip="Volume"/>
          <Slider x:Name="SldVolume" Grid.Row="2" Grid.Column="1" Minimum="0" Maximum="1" Width="200" HorizontalAlignment="Left" Margin="0,8,0,0" ToolTip="Volume"/>
        </Grid>
      </Grid>
    </Border>

    <!-- The shelf and the book's details -->
    <Grid Margin="16,12,16,12">
      <Grid.ColumnDefinitions><ColumnDefinition Width="*"/><ColumnDefinition Width="14"/><ColumnDefinition Width="440"/></Grid.ColumnDefinitions>
      <Border Style="{StaticResource Card}">
        <DockPanel>
          <DockPanel DockPanel.Dock="Top" Margin="14,12,14,8">
            <ComboBox x:Name="CmbSearchIn" DockPanel.Dock="Right" Width="150" Margin="8,0,0,0" ToolTip="What the search box looks in">
              <ComboBoxItem Content="Everything" Tag="All"/><ComboBoxItem Content="Title" Tag="Title"/><ComboBoxItem Content="Author" Tag="Author"/>
              <ComboBoxItem Content="Narrator" Tag="Narrator"/><ComboBoxItem Content="Released by" Tag="Company"/>
            </ComboBox>
            <TextBlock DockPanel.Dock="Right" Text="in" Foreground="{Soft}" VerticalAlignment="Center" Margin="12,0,0,0"/>
            <Button x:Name="BtnClearSearch" DockPanel.Dock="Right" Content="Clear" Style="{StaticResource Small}" Margin="8,0,0,0" IsEnabled="False" ToolTip="Empty the search box"/>
            <Grid>
              <TextBox x:Name="TxtSearch" Height="32" ToolTip="Find a book by its title, author, narrator or who released it"/>
              <StackPanel x:Name="TxtSearchHint" Orientation="Horizontal" Margin="11,0,0,0" VerticalAlignment="Center" IsHitTestVisible="False">
                <TextBlock Text="&#xE721;" FontFamily="Segoe MDL2 Assets" FontSize="12" Foreground="{Soft}" VerticalAlignment="Center" Margin="0,1,8,0"/>
                <TextBlock Text="Find a book" Foreground="{Soft}" VerticalAlignment="Center"/>
              </StackPanel>
            </Grid>
          </DockPanel>
          <DockPanel DockPanel.Dock="Top" Margin="14,0,14,6">
            <Button x:Name="BtnScan" DockPanel.Dock="Right" Content="Scan again" Style="{StaticResource Small}" Margin="0" ToolTip="Look through your library folders again for new or changed books"/>
            <StackPanel Orientation="Horizontal">
              <TextBlock Text="Show" Foreground="{Soft}" VerticalAlignment="Center" Margin="0,0,8,0"/>
              <ComboBox x:Name="CmbKind" Width="150" Margin="0,0,8,0" ToolTip="Audiobooks, audio dramas or both">
                <ComboBoxItem Content="Everything" Tag="All"/><ComboBoxItem Content="Audiobooks" Tag="Audiobook"/><ComboBoxItem Content="Audio dramas" Tag="Drama"/>
              </ComboBox>
              <TextBlock Text="Sort" Foreground="{Soft}" VerticalAlignment="Center" Margin="14,0,8,0"/>
              <ComboBox x:Name="CmbSort" Width="150" Margin="0,0,8,0">
                <ComboBoxItem Content="Released by" Tag="Company"/><ComboBoxItem Content="Title" Tag="Title"/><ComboBoxItem Content="Author" Tag="Author"/>
                <ComboBoxItem Content="Last played" Tag="LastPlayed"/><ComboBoxItem Content="Recently added" Tag="Added"/>
              </ComboBox>
            </StackPanel>
          </DockPanel>
          <Grid>
            <ListBox x:Name="LstShelf" IsSynchronizedWithCurrentItem="False" BorderThickness="0" Background="Transparent" Padding="8,0,4,8" ItemContainerStyle="{StaticResource ShelfItem}"
                     ScrollViewer.HorizontalScrollBarVisibility="Disabled" VirtualizingPanel.IsVirtualizing="False">
              <ListBox.ItemsPanel><ItemsPanelTemplate><WrapPanel/></ItemsPanelTemplate></ListBox.ItemsPanel>
              <ListBox.GroupStyle>
                <GroupStyle>
                  <GroupStyle.HeaderTemplate><DataTemplate>
                    <TextBlock Text="{Binding Name}" FontSize="16" FontWeight="SemiBold" Foreground="{Accent}" Margin="6,14,0,4"/>
                  </DataTemplate></GroupStyle.HeaderTemplate>
                </GroupStyle>
              </ListBox.GroupStyle>
              <ListBox.ContextMenu>
                <ContextMenu>
                  <MenuItem x:Name="MnuPlay" Header="Play"/>
                  <MenuItem x:Name="MnuEdit" Header="Edit details"/>
                  <MenuItem x:Name="MnuFolder" Header="Open folder"/>
                  <MenuItem x:Name="MnuRemove" Header="Remove from shelf..."/>
                </ContextMenu>
              </ListBox.ContextMenu>
              <ListBox.ItemTemplate><DataTemplate>
                <StackPanel Width="150">
                  <Grid Width="150" Height="150">
                    <Border CornerRadius="6" Background="{Fill}" Visibility="{Binding PlaceholderVisibility}">
                      <Grid Margin="12">
                        <TextBlock Text="&#xE8D6;" FontFamily="Segoe MDL2 Assets" FontSize="18" Foreground="{AccentInk}" Opacity="0.7" HorizontalAlignment="Left" VerticalAlignment="Top"/>
                        <TextBlock Text="{Binding Title}" Foreground="{AccentInk}" FontSize="15" FontWeight="SemiBold" TextWrapping="Wrap" TextAlignment="Center" VerticalAlignment="Center" TextTrimming="CharacterEllipsis" MaxHeight="100"/>
                      </Grid>
                    </Border>
                    <Border CornerRadius="6" Visibility="{Binding CoverVisibility}"><Border.Background><ImageBrush ImageSource="{Binding Cover}" Stretch="UniformToFill"/></Border.Background></Border>
                    <Border Background="{Fill}" CornerRadius="9" Padding="8,2" Margin="6" HorizontalAlignment="Left" VerticalAlignment="Bottom" Visibility="{Binding PlayingVisibility}">
                      <StackPanel Orientation="Horizontal">
                        <TextBlock Text="&#xE995;" FontFamily="Segoe MDL2 Assets" FontSize="11" Foreground="{AccentInk}" VerticalAlignment="Center" Margin="0,0,5,0"/>
                        <TextBlock Text="Now playing" Foreground="{AccentInk}" FontSize="11" FontWeight="SemiBold"/>
                      </StackPanel>
                    </Border>
                  </Grid>
                  <TextBlock Text="{Binding Title}" FontWeight="SemiBold" TextWrapping="Wrap" TextTrimming="CharacterEllipsis" MaxHeight="38" Margin="0,8,0,0" LineHeight="19"/>
                  <TextBlock Text="{Binding Author}" Foreground="{Soft}" FontSize="12.5" TextTrimming="CharacterEllipsis"/>
                  <ProgressBar Value="{Binding Progress}" Margin="0,7,0,0"/>
                  <TextBlock Text="{Binding ProgressText}" Foreground="{Soft}" FontSize="12" Margin="0,3,0,0"/>
                </StackPanel>
              </DataTemplate></ListBox.ItemTemplate>
            </ListBox>
            <StackPanel x:Name="PanelEmpty" VerticalAlignment="Center" HorizontalAlignment="Center" MaxWidth="460" Visibility="Collapsed">
              <TextBlock x:Name="TxtEmpty" TextWrapping="Wrap" TextAlignment="Center" Foreground="{Soft}" FontSize="15" LineHeight="22"/>
              <Button x:Name="BtnEmptyAdd" Content="Add a library folder" Style="{StaticResource Accent}" HorizontalAlignment="Center" Margin="0,14,0,0" Visibility="Collapsed"/>
            </StackPanel>
          </Grid>
        </DockPanel>
      </Border>

      <!-- Details -->
      <Border Grid.Column="2" Style="{StaticResource Card}">
        <Grid>
          <DockPanel x:Name="PanelDetails" Margin="18,16,10,12" Visibility="Collapsed">
            <StackPanel DockPanel.Dock="Top" Margin="0,0,8,0">
              <Grid Width="200" Height="200" HorizontalAlignment="Left">
                <Border x:Name="DetPlaceholder" CornerRadius="8" Background="{Fill}">
                  <TextBlock x:Name="DetPlaceholderText" Foreground="{AccentInk}" FontSize="17" FontWeight="SemiBold" TextWrapping="Wrap" TextAlignment="Center" VerticalAlignment="Center" Margin="16"/>
                </Border>
                <Border x:Name="DetCover" CornerRadius="8" Visibility="Collapsed"><Border.Background><ImageBrush x:Name="DetCoverBrush" Stretch="UniformToFill"/></Border.Background></Border>
              </Grid>
              <TextBlock x:Name="DetTitle" FontSize="19" FontWeight="SemiBold" TextWrapping="Wrap" Margin="0,12,0,0"/>
              <TextBlock x:Name="DetAuthor" TextWrapping="Wrap" Margin="0,2,0,0"/>
              <TextBlock x:Name="DetInfo" Foreground="{Soft}" FontSize="12.5" TextWrapping="Wrap" Margin="0,4,0,0" LineHeight="19"/>
              <ProgressBar x:Name="DetProgress" Margin="0,10,0,0" Height="6"/>
              <TextBlock x:Name="DetProgressText" Foreground="{Soft}" FontSize="12.5" Margin="0,4,0,0" TextWrapping="Wrap"/>
              <WrapPanel Margin="0,12,0,0">
                <Button x:Name="BtnDetPlay" Content="Play" Style="{StaticResource Accent}" MinWidth="96" Margin="0,0,6,6"/>
                <Button x:Name="BtnDetRestart" Content="Start again" Style="{StaticResource Small}" Margin="0,0,6,6" ToolTip="Back to the beginning of the book"/>
                <Button x:Name="BtnDetFinished" Content="Mark finished" Style="{StaticResource Small}" Margin="0,0,6,6"/>
                <Button x:Name="BtnDetFolder" Content="Open folder" Style="{StaticResource Small}" Margin="0,0,6,6" ToolTip="Open the book's folder in File Explorer"/>
                <Button x:Name="BtnDetRemove" Content="Remove" Style="{StaticResource Small}" Margin="0,0,6,6" ToolTip="Take this book off the shelf (its files stay, unless you tick the box to move them to the Recycle Bin)"/>
                <Button x:Name="BtnDetEdit" Content="Edit details" Style="{StaticResource Small}" Margin="0,0,6,6" ToolTip="Change the narrator, who released it, or whether it's an audiobook or an audio drama (your files aren't changed)"/>
              </WrapPanel>
              <TextBlock x:Name="DetChaptersHead" Text="Chapters" Style="{StaticResource Section}" Margin="0,10,0,4"/>
            </StackPanel>
            <ListBox x:Name="LstChapters" BorderThickness="0" Background="Transparent" ScrollViewer.HorizontalScrollBarVisibility="Disabled" ToolTip="Click a chapter to play from there">
              <ListBox.ItemTemplate><DataTemplate>
                <DockPanel>
                  <TextBlock DockPanel.Dock="Right" Text="{Binding Len}" Foreground="{Soft}" FontSize="12" VerticalAlignment="Center" Margin="8,0,0,0"/>
                  <TextBlock DockPanel.Dock="Left" Text="&#xE768;" FontFamily="Segoe MDL2 Assets" FontSize="10" Foreground="{Accent}" VerticalAlignment="Center" Margin="0,0,6,0" Visibility="{Binding Mark}"/>
                  <TextBlock Text="{Binding Title}" TextTrimming="CharacterEllipsis" VerticalAlignment="Center" FontWeight="{Binding Weight}"/>
                </DockPanel>
              </DataTemplate></ListBox.ItemTemplate>
            </ListBox>
          </DockPanel>
          <TextBlock x:Name="TxtNoDetails" Text="Pick a book to see its details and chapters." Foreground="{Soft}" TextWrapping="Wrap" TextAlignment="Center" VerticalAlignment="Center" Margin="24"/>
        </Grid>
      </Border>
    </Grid>
  </DockPanel>
</Window>
'@

function Set-Status([string]$Text, [string]$Tone = 'Soft') {
    $ui = $script:UI
    if (-not $ui) { return }
    $ui.TxtStatus.Text = $Text
    $ui.TxtStatus.Foreground = Get-Brush $Tone
}

function Invoke-Safely([scriptblock]$Action) {
    try { & $Action }
    catch {
        Write-AppLog "Error: $($_.Exception.Message) $($_.InvocationInfo.PositionMessage)"
        [void](Show-AppMessage "Something went wrong:`n`n$($_.Exception.Message)")
    }
}

function Get-CoverImage([string]$Path, [int]$Width = 320) {
    <# A small frozen copy of a cover (the file isn't kept open). #>
    if (-not $Path -or -not (Test-Path -LiteralPath $Path)) { return $null }
    try {
        $img = New-Object Windows.Media.Imaging.BitmapImage
        $img.BeginInit()
        $img.StreamSource = New-Object IO.MemoryStream (, [IO.File]::ReadAllBytes($Path))
        $img.DecodePixelWidth = $Width
        $img.CacheOption = 'OnLoad'
        $img.EndInit(); $img.Freeze()
        return $img
    } catch { Write-AppLog "Cover couldn't be read: $Path"; return $null }
}

function Find-Tile([string]$Id) {
    if (-not $Id) { return $null }
    return $script:TileById[$Id]
}

function Update-Tile($Tile) {
    if (-not $Tile) { return }
    $b = $Tile.Book
    $pr = Get-BookProgress $b
    if ($script:Now.Book -and $script:Now.Book.Id -eq $b.Id -and -not $pr.Finished -and $b.Length -gt 0) {
        $pr.Heard = $b.Offsets[$script:Now.File] + (Get-PlayPos)
        $pr.Pct = [int][Math]::Min(100, [Math]::Floor(100 * $pr.Heard / $b.Length)); $pr.Started = $pr.Heard -ge 1
    }
    $Tile.Progress = $pr.Pct
    $Tile.ProgressText = if ($pr.Finished) { 'Finished' } elseif (-not $pr.Started) { "New  $([char]0x00B7)  $(Format-Length $b.Length)" } else { "$($pr.Pct)% heard  $([char]0x00B7)  $(Format-Length ($b.Length - $pr.Heard)) left" }
    $Tile.LastPlayed = $pr.Updated
    $Tile.Playing = [bool]($script:Now.Book -and $script:Now.Book.Id -eq $b.Id)
}

function Update-AllTiles {
    foreach ($t in $script:Tiles) { Update-Tile $t }
}

function Set-Books([object[]]$Books) {
    <# Makes the shelf's tiles for a new list of books, keeping the book that's playing and the one picked. #>
    $keepSel = if ($script:Selected) { $script:Selected.Id } else { '' }
    $nowId = if ($script:Now.Book) { $script:Now.Book.Id } else { '' }
    $oldCovers = @{}
    foreach ($t in $script:Tiles) { if ($t.Cover) { $oldCovers["$($t.Id)|$($t.Book.Cover)"] = $t.Cover } }
    $script:Tiles = New-Object Collections.Generic.List[object]
    $script:TileById = @{}
    $script:CoverQueue = New-Object Collections.Generic.Queue[object]
    $script:AllBooks = @($Books)
    foreach ($b in $Books) {
        if ($nowId -and $b.Id -eq $nowId) {
            # Keep the playing book's object; take any new lengths from the fresh one.
            $b = $script:Now.Book
        }
        Update-BookInfo $b
        if ($b.Hidden) { continue }
        $t = New-Object AudiobookShelf.Tile
        $t.Id = $b.Id; $t.Book = $b; $t.Title = $b.Title; $t.Author = $b.Author; $t.Series = $b.Series
        $t.SortTitle = ([regex]::Replace(($b.Title -replace '^(the|a|an)\s+', ''), '\d+', { param($m) $m.Value.PadLeft(8, '0') })).ToLowerInvariant()
        $t.SortAuthor = ([string]$b.Author).ToLowerInvariant()
        $t.Company = if ($b.Company) { $b.Company } else { 'Unknown company' }
        $t.SortCompany = if ($b.Company) { '0' + $b.Company.ToLowerInvariant() } else { '1' }
        $t.Added = if ($b.Added -gt 0) { New-Object DateTime ([long]$b.Added) } else { [datetime]::MinValue }
        $key = "$($b.Id)|$($b.Cover)"
        if ($oldCovers.ContainsKey($key)) { $t.Cover = $oldCovers[$key] } elseif ($b.Cover) { $script:CoverQueue.Enqueue($t) }
        Update-Tile $t
        $script:Tiles.Add($t)
        $script:TileById[$b.Id] = $t
    }
    if ($keepSel -and $script:TileById[$keepSel]) { $script:Selected = $script:TileById[$keepSel].Book } else { $script:Selected = $null }
    Update-Shelf
    Update-Summary
    if ($script:Selected) { Show-Details $script:Selected }
}

function Update-Summary {
    $ui = $script:UI
    $n = $script:Tiles.Count
    $started = @($script:Tiles | Where-Object { $_.Progress -gt 0 -and $_.ProgressText -ne 'Finished' }).Count
    $done = @($script:Tiles | Where-Object { $_.ProgressText -eq 'Finished' }).Count
    $total = 0.0; foreach ($t in $script:Tiles) { $total += $t.Book.Length }
    $ui.TxtSummary.Text = if ($n) { '{0} {1}  {2}  {3} of listening' -f $n, $(if ($n -eq 1) { 'book' } else { 'books' }), [char]0x00B7, (Format-Length $total) } else { 'No books yet' }
    $ui.TabContinue.Content = "Continue listening ($started)"
    $ui.TabAll.Content = "All books ($n)"
    $ui.TabFinished.Content = "Finished ($done)"
}

function Get-TabName {
    $ui = $script:UI
    if ($ui.TabContinue.IsChecked) { return 'Continue' }
    if ($ui.TabFinished.IsChecked) { return 'Finished' }
    return 'All'
}

function Update-Shelf {
    <# Shows the tiles for the tab, search and sort. #>
    $ui = $script:UI
    $tab = Get-TabName
    $q = $ui.TxtSearch.Text.Trim()
    $list = $script:Tiles.ToArray()
    switch ($tab) {
        'Continue' { $list = @($list | Where-Object { $_.Progress -gt 0 -and $_.ProgressText -ne 'Finished' }) }
        'Finished' { $list = @($list | Where-Object { $_.ProgressText -eq 'Finished' }) }
    }
    $kind = $script:Settings.Kind
    if ($kind -in 'Audiobook', 'Drama') { $list = @($list | Where-Object { $_.Book.Type -eq $kind }) }
    if ($q) {
        $in = $script:Settings.SearchIn
        $list = @($list | Where-Object {
                $b = $_.Book
                $text = switch ($in) {
                    'Title' { $b.Title } 'Author' { $b.Author } 'Narrator' { $b.Narrator } 'Company' { $b.Company }
                    default { ($b.Title, $b.Author, $b.Narrator, $b.Company, $b.Series) -join ' | ' }
                }
                ([string]$text).IndexOf($q, [StringComparison]::OrdinalIgnoreCase) -ge 0
            })
    }
    $sort = $script:Settings.Sort
    $ui.CmbSort.IsEnabled = $tab -ne 'Continue'
    if ($tab -eq 'Continue') { $list = @($list | Sort-Object LastPlayed -Descending) }
    else {
        switch ($sort) {
            'Author' { $list = @($list | Sort-Object SortAuthor, SortTitle) }
            'Company' { $list = @($list | Sort-Object SortCompany, SortTitle) }
            'LastPlayed' { $list = @($list | Sort-Object @{ e = 'LastPlayed'; Descending = $true }, @{ e = 'SortTitle'; Descending = $false }) }
            'Added' { $list = @($list | Sort-Object @{ e = 'Added'; Descending = $true }, @{ e = 'SortTitle'; Descending = $false }) }
            default { $list = @($list | Sort-Object SortTitle) }
        }
    }
    # A typed list, so WPF gets the tiles themselves (not PowerShell wrappers) and sees their changes.
    $typed = New-Object 'Collections.Generic.List[AudiobookShelf.Tile]'
    foreach ($t in $list) { $typed.Add($t) }
    $view = New-Object Windows.Data.ListCollectionView (, $typed)
    if ($tab -ne 'Continue' -and $sort -eq 'Company') { $view.GroupDescriptions.Add((New-Object Windows.Data.PropertyGroupDescription 'Company')) }
    $script:ShelfLoading = $true
    $ui.LstShelf.ItemsSource = $view
    if ($script:Selected -and $script:TileById[$script:Selected.Id] -and $list -contains $script:TileById[$script:Selected.Id]) { $ui.LstShelf.SelectedItem = $script:TileById[$script:Selected.Id] }
    $script:ShelfLoading = $false

    # Nothing to show: say why.
    $ui.BtnEmptyAdd.Visibility = 'Collapsed'
    if ($list.Count) { $ui.PanelEmpty.Visibility = 'Collapsed' }
    else {
        $ui.PanelEmpty.Visibility = 'Visible'
        $ui.TxtEmpty.Text = if (-not @($script:Settings.Folders).Count) {
            $ui.BtnEmptyAdd.Visibility = 'Visible'
            "Welcome to Audiobook Shelf.`nTell it where your audiobooks are and they'll appear here as a shelf of covers."
        } elseif (-not $script:Tiles.Count -and @($script:AllBooks).Count) { "Every book has been taken off the shelf.`nScan again puts them back."
        } elseif (-not $script:Tiles.Count) {
            if ($script:Scan) { 'Looking through your library folders...' } else { "No audiobooks found in your library folders.`nA book is a folder of MP3, M4A or M4B files. Settings has the folders; Help says more." }
        } elseif ($q) { "No books match `"$q`"$(if ($script:Settings.SearchIn -ne 'All') { ' in ' + ([string]$ui.CmbSearchIn.SelectedItem.Content).ToLowerInvariant() })." }
        elseif ($kind -ne 'All') { "No $(if ($kind -eq 'Drama') { 'audio dramas' } else { 'audiobooks' }) here. Show has Everything to see the rest." }
        else {
            switch ($tab) {
                'Continue' { "Nothing on the go. Pick a book from All books and press Play: it'll show here until you finish it." }
                'Finished' { "No finished books yet." }
                default { 'No books.' }
            }
        }
    }
}

function Show-Details($Book) {
    <# The book's cover, details, buttons and chapters in the right-hand panel. #>
    $ui = $script:UI
    $script:Selected = $Book
    if (-not $Book) { $ui.PanelDetails.Visibility = 'Collapsed'; $ui.TxtNoDetails.Visibility = 'Visible'; return }
    $ui.PanelDetails.Visibility = 'Visible'; $ui.TxtNoDetails.Visibility = 'Collapsed'
    $tile = Find-Tile $Book.Id
    $img = if ($tile -and $tile.Cover) { $tile.Cover } else { Get-CoverImage $Book.Cover }
    if ($img) { $ui.DetCoverBrush.ImageSource = $img; $ui.DetCover.Visibility = 'Visible'; $ui.DetPlaceholder.Visibility = 'Collapsed' }
    else { $ui.DetCover.Visibility = 'Collapsed'; $ui.DetPlaceholder.Visibility = 'Visible'; $ui.DetPlaceholderText.Text = $Book.Title }
    $ui.DetTitle.Text = $Book.Title
    $ui.DetAuthor.Text = if ($Book.Author) { "by $($Book.Author)" } else { '' }
    $ui.DetAuthor.Visibility = if ($Book.Author) { 'Visible' } else { 'Collapsed' }
    $info = @()
    if ($Book.Narrator) { $info += "Read by $($Book.Narrator)" }
    if ($Book.Company) { $info += "Released by $($Book.Company)" }
    if ($Book.Series) { $info += "Series: $($Book.Series)" }
    $info += Get-TypeName $Book.Type
    $len = Format-Length $Book.Length
    $info += ('{0}  {1}  {2} {3}' -f $(if ($len) { $len } else { 'Length not known' }), [char]0x00B7, $Book.Chapters.Count, $(if ($Book.Chapters.Count -eq 1) { 'chapter' } else { 'chapters' }))
    $ui.DetInfo.Text = $info -join "`n"
    Update-DetailsProgress
    Update-ChapterList
}

function Update-DetailsProgress {
    $ui = $script:UI
    $b = $script:Selected
    if (-not $b) { return }
    $pr = Get-BookProgress $b
    $isNow = $script:Now.Book -and $script:Now.Book.Id -eq $b.Id
    if ($isNow -and -not $pr.Finished) { $pr.File = $script:Now.File; $pr.Pos = Get-PlayPos; $pr.Heard = $b.Offsets[$pr.File] + $pr.Pos; $pr.Started = $pr.Heard -ge 1; if ($b.Length -gt 0) { $pr.Pct = [int][Math]::Min(100, [Math]::Floor(100 * $pr.Heard / $b.Length)) } }
    $ui.DetProgress.Value = $pr.Pct
    $ui.DetProgressText.Text = if ($pr.Finished) { "Finished$(if ($pr.Updated -gt [datetime]::MinValue) { ' on ' + $pr.Updated.ToString('d MMM yyyy') })." }
        elseif ($pr.Started) {
            $ch = $b.Chapters[(Get-ChapterIndex $b $pr.File $pr.Pos)]
            '{0}% heard, {1} left. Stopped in "{2}".' -f $pr.Pct, (Format-Length ($b.Length - $pr.Heard)), $ch.T
        } else { 'Not started.' }
    $playing = $isNow -and ($script:Now.Playing -or ($script:Now.Opening -and $script:Now.PendingPlay))
    $ui.BtnDetPlay.Content = if ($playing) { 'Pause' } elseif ($isNow -and $pr.Started -and -not $pr.Finished) { 'Play' } elseif ($pr.Finished) { 'Play again' } elseif ($pr.Started) { 'Carry on' } else { 'Play' }
    $ui.BtnDetFinished.Content = if ($pr.Finished) { 'Mark not finished' } else { 'Mark finished' }
    $ui.BtnDetRestart.IsEnabled = $pr.Started -or $pr.Finished
}

function Update-ChapterList {
    $ui = $script:UI
    $b = $script:Selected
    if (-not $b) { return }
    $isNow = $script:Now.Book -and $script:Now.Book.Id -eq $b.Id
    $cur = if ($isNow) { $script:Now.Chapter } else { $pr = Get-BookProgress $b; if ($pr.Started -and -not $pr.Finished) { Get-ChapterIndex $b $pr.File $pr.Pos } else { -1 } }
    $items = for ($i = 0; $i -lt $b.Chapters.Count; $i++) {
        [pscustomobject]@{ Index = $i; Title = $b.Chapters[$i].T; Len = (Format-Clock (Get-ChapterLength $b $i)); Mark = $(if ($i -eq $cur) { 'Visible' } else { 'Collapsed' }); Weight = $(if ($i -eq $cur) { 'SemiBold' } else { 'Normal' }) }
    }
    $script:ChapterMark = $cur
    $ui.LstChapters.ItemsSource = @($items)
    $ui.DetChaptersHead.Text = if ($b.Chapters.Count -eq 1) { 'Chapters (one)' } else { "Chapters ($($b.Chapters.Count))" }
    if ($cur -ge 0 -and $cur -lt $b.Chapters.Count) { $ui.LstChapters.ScrollIntoView($ui.LstChapters.Items[$cur]) }
}

function Update-PlayerUi {
    <# The player bar: what's playing, the play button, the slider and the times. #>
    $ui = $script:UI
    if (-not $ui) { return }
    $n = $script:Now
    $b = $n.Book
    $on = [bool]$b
    foreach ($c in $ui.BtnPrevChapter, $ui.BtnBack30, $ui.BtnFwd30, $ui.BtnNextChapter, $ui.SldSeek) { $c.IsEnabled = $on }
    $ui.BtnPlay.IsEnabled = $on -or [bool]$script:Selected
    $playing = $n.Playing -or ($n.Opening -and $n.PendingPlay)
    $ui.BtnPlay.Content = if ($playing) { [string][char]0xE769 } else { [string][char]0xE768 }
    if (-not $on) { return }
    if ($ui.TxtNowTitle.Text -ne $b.Title) {
        $ui.TxtNowTitle.Text = $b.Title
        $tile = Find-Tile $b.Id
        $img = if ($tile -and $tile.Cover) { $tile.Cover } else { Get-CoverImage $b.Cover 120 }
        if ($img) { $ui.NowCoverBrush.ImageSource = $img; $ui.NowCover.Visibility = 'Visible'; $ui.NowPlaceholder.Visibility = 'Collapsed' }
        else { $ui.NowCover.Visibility = 'Collapsed'; $ui.NowPlaceholder.Visibility = 'Visible' }
    }
    $pos = Get-PlayPos
    $ci = Get-ChapterIndex $b $n.File $pos
    $c = $b.Chapters[$ci]
    $len = Get-ChapterLength $b $ci
    $into = [Math]::Max(0, $pos - $c.S)
    $ui.TxtNowChapter.Text = if ($c.T -match '^\s*chapter\s*\d+\s*$') { 'Chapter {0} of {1}' -f ($ci + 1), $b.Chapters.Count } else { 'Chapter {0} of {1}: {2}' -f ($ci + 1), $b.Chapters.Count, $c.T }
    if ($n.Opening -and -not $script:Copying) { $ui.TxtNowChapter.Text = 'Opening...' }
    if (-not $script:Dragging) {
        $script:SettingSlider = $true
        $ui.SldSeek.Maximum = [Math]::Max(1, $len)
        $ui.SldSeek.Value = [Math]::Min($into, $ui.SldSeek.Maximum)
        $script:SettingSlider = $false
        $ui.TxtPos.Text = Format-Clock $into
    }
    $ui.TxtLeftChapter.Text = '-' + (Format-Clock ($len - $into))
    $heard = $b.Offsets[$n.File] + $pos
    $ui.TxtLeftBook.Text = if ($b.Length -gt 0) { '{0} left in the book  {1}  {2}% heard' -f (Format-Length ([Math]::Max(0, $b.Length - $heard))), [char]0x00B7, [int][Math]::Min(100, [Math]::Floor(100 * $heard / $b.Length)) } else { '' }
}

function Invoke-Tick {
    <# Every half second: the player bar, the sleep timer, the end of a chapter, and saving where you are. #>
    Update-ScanState
    Update-CopyState
    $n = $script:Now
    if (-not $n.Book) { return }
    Update-PlayerUi
    if ($n.Opening) { return }
    $ci = Get-ChapterIndex $n.Book $n.File (Get-PlayPos)
    if ($ci -ne $n.Chapter) {
        $old = $n.Chapter
        $n.Chapter = $ci
        if ($n.Playing -and $script:Sleep.Mode -eq 'Chapter' -and $ci -gt $old -and $n.Book.Chapters[$ci].F -eq $n.File) {
            $script:Player.Position = [TimeSpan]::FromSeconds($n.Book.Chapters[$ci].S)
            Stop-ForSleep
        }
        if ($script:Selected -and $script:Selected.Id -eq $n.Book.Id) { Update-ChapterList }
    }
    Update-Sleep
    $script:TickCount++
    if ($script:TickCount % 4 -eq 0) {
        Update-Tile (Find-Tile $n.Book.Id)
        if ($script:TickCount % 20 -eq 0) { Update-Summary }
        if ($script:Selected -and $script:Selected.Id -eq $n.Book.Id) { Update-DetailsProgress }
    }
    if ($n.Playing -and $script:TickCount % 10 -eq 0) { Save-NowPlaying }   # every 5 seconds
}

function Show-NextCovers {
    <# Loads a few covers at a time, so the shelf shows at once and fills in. #>
    $q = $script:CoverQueue
    if (-not $q -or -not $q.Count) { return }
    for ($i = 0; $i -lt 6 -and $q.Count; $i++) {
        $t = $q.Dequeue()
        $t.Cover = Get-CoverImage $t.Book.Cover
    }
}
#endregion SCREEN

# ---------------------------------------------------------------------------
#  Start
# ---------------------------------------------------------------------------
try {
    $window = New-XamlWindow $mainXaml
    $script:Window = $window
    $window.Title = "$script:AppName v$script:AppVersion"   # name and version, so the title bar always shows which build is running
    $area = [Windows.SystemParameters]::WorkArea
    $script:StartWidth = 1800; $script:StartHeight = 1160   # the window's size the first time (and when the saved size is smaller)
    $window.Width  = [Math]::Min($area.Width, $script:StartWidth)
    $window.Height = [Math]::Min($area.Height, $script:StartHeight)
    $saved = @("$($script:Settings.Window)" -split ',' | Where-Object { $_ -ne '' })
    if ($saved.Count -ge 4) {
        $l = [double]$saved[0]; $tp = [double]$saved[1]; $wd = [double]$saved[2]; $ht = [double]$saved[3]
        $vs = [Windows.SystemParameters]::VirtualScreenWidth; $vh = [Windows.SystemParameters]::VirtualScreenHeight
        $vl = [Windows.SystemParameters]::VirtualScreenLeft; $vt = [Windows.SystemParameters]::VirtualScreenTop
        if ($wd -ge $window.MinWidth -and $ht -ge $window.MinHeight -and $l -ge $vl - 50 -and $tp -ge $vt - 50 -and $l + 200 -le $vl + $vs -and $tp + 100 -le $vt + $vh) {
            $window.WindowStartupLocation = 'Manual'; $window.Left = $l; $window.Top = $tp; $window.Width = [Math]::Max($wd, $window.Width); $window.Height = [Math]::Max($ht, $window.Height)
            # Keep it on the screen after making it bigger.
            if ($window.Left + $window.Width -gt $area.Right) { $window.Left = [Math]::Max($area.Left, $area.Right - $window.Width) }
            if ($window.Top + $window.Height -gt $area.Bottom) { $window.Top = [Math]::Max($area.Top, $area.Bottom - $window.Height) }
            if ($saved.Count -ge 5 -and $saved[4] -eq '1') { $window.WindowState = 'Maximized' }
        }
    }
    if ($script:AppIcon) { $window.Icon = $script:AppIcon }
    $ui = @{}
    foreach ($n in 'ImgLogo', 'TxtSummary', 'TabContinue', 'TabAll', 'TabFinished', 'BtnSettings', 'BtnHelp', 'BtnAbout', 'TxtStatus',
                   'NowPlaceholder', 'NowCover', 'NowCoverBrush', 'TxtNowTitle', 'TxtNowChapter', 'BtnPrevChapter', 'BtnBack30', 'BtnPlay', 'BtnFwd30', 'BtnNextChapter',
                   'TxtPos', 'TxtLeftChapter', 'SldSeek', 'TxtLeftBook', 'CmbSpeed', 'CmbSleep', 'TxtSleep', 'SldVolume',
                   'CmbSort', 'CmbKind', 'CmbSearchIn', 'BtnDetEdit', 'BtnDetRemove', 'MnuPlay', 'MnuEdit', 'MnuFolder', 'MnuRemove', 'BtnScan', 'BtnClearSearch', 'TxtSearch', 'TxtSearchHint', 'LstShelf', 'PanelEmpty', 'TxtEmpty', 'BtnEmptyAdd',
                   'PanelDetails', 'DetPlaceholder', 'DetPlaceholderText', 'DetCover', 'DetCoverBrush', 'DetTitle', 'DetAuthor', 'DetInfo', 'DetProgress', 'DetProgressText',
                   'BtnDetPlay', 'BtnDetRestart', 'BtnDetFinished', 'BtnDetFolder', 'DetChaptersHead', 'LstChapters', 'TxtNoDetails') { $ui[$n] = $window.FindName($n) }
    $script:UI = $ui
    $ui.ImgLogo.Source = Get-AssetImage 'Audiobook-Shelf.png'
    $script:Tiles = New-Object Collections.Generic.List[object]
    $script:TileById = @{}
    $script:Progress = Import-Progress
    $script:Edits = Import-BookEdit
    $script:TickCount = 0

    # Speed, volume, sort, tab from last time.
    $script:Loading = $true
    $ui.CmbSpeed.SelectedIndex = 2
    for ($i = 0; $i -lt $ui.CmbSpeed.Items.Count; $i++) { if ([Math]::Abs([double]::Parse([string]$ui.CmbSpeed.Items[$i].Tag, $script:Inv) - [double]$script:Settings.Speed) -lt 0.01) { $ui.CmbSpeed.SelectedIndex = $i } }
    $ui.CmbSleep.SelectedIndex = 0
    $ui.SldVolume.Value = [double]$script:Settings.Volume
    $script:Player.Volume = [double]$script:Settings.Volume
    for ($i = 0; $i -lt $ui.CmbSort.Items.Count; $i++) { if ($ui.CmbSort.Items[$i].Tag -eq $script:Settings.Sort) { $ui.CmbSort.SelectedIndex = $i } }
    for ($i = 0; $i -lt $ui.CmbKind.Items.Count; $i++) { if ($ui.CmbKind.Items[$i].Tag -eq $script:Settings.Kind) { $ui.CmbKind.SelectedIndex = $i } }
    for ($i = 0; $i -lt $ui.CmbSearchIn.Items.Count; $i++) { if ($ui.CmbSearchIn.Items[$i].Tag -eq $script:Settings.SearchIn) { $ui.CmbSearchIn.SelectedIndex = $i } }
    $script:Loading = $false

    # The player's own events.
    $script:Player.Add_MediaOpened({
            Invoke-Safely {
                $n = $script:Now
                if (-not $n.Opening -or -not $n.Book) { return }
                $n.Opening = $false
                $p = $script:Player
                if ($p.NaturalDuration.HasTimeSpan -and $p.NaturalDuration.TimeSpan.TotalSeconds -gt 0) {
                    $d = $p.NaturalDuration.TimeSpan.TotalSeconds
                    if ([Math]::Abs($d - [double]$n.Book.Files[$n.File].Dur) -gt 1) { $n.Book.Files[$n.File].Dur = $d; Update-BookLength $n.Book }
                }
                $p.Pause()
                $p.Position = [TimeSpan]::FromSeconds($n.PendingPos)
                if ($n.PendingPlay) { $p.Play(); $p.SpeedRatio = [double]$script:Settings.Speed; $n.Playing = $true } else { $n.Playing = $false }
                $n.Chapter = Get-ChapterIndex $n.Book $n.File $n.PendingPos
                Update-PlayerUi
                if ($script:Selected -and $script:Selected.Id -eq $n.Book.Id) { Update-DetailsProgress; Update-ChapterList }
            }
        })
    $script:Player.Add_MediaFailed({
            param($s, $e)
            $n = $script:Now
            $n.Opening = $false; $n.Playing = $false
            $file = if ($n.Book) { $n.Book.Files[$n.File].Path } else { '' }
            Write-AppLog "Couldn't play $file : $($e.ErrorException.Message)"
            Set-Status "Windows couldn't play $(Split-Path -Leaf $file): $($e.ErrorException.Message)" 'Bad'
            Update-PlayerUi
        })
    $script:Player.Add_MediaEnded({
            Invoke-Safely {
                $n = $script:Now
                $b = $n.Book
                if (-not $b) { return }
                if ($n.File -lt $b.Files.Count - 1) {
                    $stop = $script:Sleep.Mode -eq 'Chapter'
                    Open-BookFile $b ($n.File + 1) 0 (-not $stop)
                    if ($stop) { $n.Playing = $false; Stop-ForSleep }
                } else {
                    $n.Playing = $false
                    $script:Player.Stop()
                    Set-BookProgress $b ($b.Files.Count - 1) 0 $true
                    Save-Progress
                    Update-Tile (Find-Tile $b.Id); Update-Summary
                    if ($script:Selected -and $script:Selected.Id -eq $b.Id) { Update-DetailsProgress }
                    Update-PlayerUi
                    Set-Status "Finished $($b.Title)." 'Good'
                }
            }
        })

    # Tabs, search, sort, scan.
    $tabStart = switch ($script:Settings.Tab) { 'All' { $ui.TabAll } 'Finished' { $ui.TabFinished } 'Continue' { $ui.TabContinue } default { $null } }
    foreach ($tb in $ui.TabContinue, $ui.TabAll, $ui.TabFinished) {
        $tb.Add_Checked({ if ($script:Loading) { return }; $script:Settings.Tab = Get-TabName; Invoke-Safely { Update-Shelf } })
    }
    $ui.TxtSearch.Add_TextChanged({
            $ui.BtnClearSearch.IsEnabled = [bool]$ui.TxtSearch.Text
            $ui.TxtSearchHint.Visibility = if ($ui.TxtSearch.Text) { 'Collapsed' } else { 'Visible' }
            Invoke-Safely { Update-Shelf }
        })
    $ui.TxtSearch.Add_PreviewKeyDown({ param($s, $e) if ($e.Key -eq 'Escape' -and $ui.TxtSearch.Text) { $e.Handled = $true; $ui.TxtSearch.Clear() } })
    $ui.BtnClearSearch.Add_Click({ $ui.TxtSearch.Clear(); [void]$ui.TxtSearch.Focus() })
    $ui.CmbSort.Add_SelectionChanged({
            if ($script:Loading -or -not $ui.CmbSort.SelectedItem) { return }
            $script:Settings.Sort = [string]$ui.CmbSort.SelectedItem.Tag
            Invoke-Safely { Update-Shelf }
        })
    $ui.CmbKind.Add_SelectionChanged({
            if ($script:Loading -or -not $ui.CmbKind.SelectedItem) { return }
            $script:Settings.Kind = [string]$ui.CmbKind.SelectedItem.Tag
            Invoke-Safely { Update-Shelf }
        })
    $ui.CmbSearchIn.Add_SelectionChanged({
            if ($script:Loading -or -not $ui.CmbSearchIn.SelectedItem) { return }
            $script:Settings.SearchIn = [string]$ui.CmbSearchIn.SelectedItem.Tag
            if ($ui.TxtSearch.Text) { Invoke-Safely { Update-Shelf } }
        })
    $ui.BtnScan.Add_Click({
            Invoke-Safely {
                # Scan again also puts back any books taken off the shelf.
                $back = @($script:Edits.Keys | Where-Object { $script:Edits[$_].Hidden })
                foreach ($id in $back) {
                    $e = $script:Edits[$id]; $e.Hidden = $false
                    if (-not ($e.Narrator -or $e.Company -or $e.Type)) { [void]$script:Edits.Remove($id) }
                }
                if ($back.Count) { Save-BookEdit; Set-Books $script:AllBooks; Write-AppLog "Scan again put back $($back.Count) removed book(s)." }
                Start-LibraryScan
            }
        })
    $ui.BtnDetEdit.Add_Click({ Invoke-Safely { Show-BookEdit $script:Selected } })
    $ui.BtnDetRemove.Add_Click({ Invoke-Safely { Remove-Book $script:Selected } })
    $ui.MnuPlay.Add_Click({ if ($script:Selected) { Invoke-Safely { Start-Book $script:Selected } } })
    $ui.MnuEdit.Add_Click({ Invoke-Safely { Show-BookEdit $script:Selected } })
    $ui.MnuFolder.Add_Click({ $ui.BtnDetFolder.RaiseEvent((New-Object Windows.RoutedEventArgs ([Windows.Controls.Button]::ClickEvent))) })
    $ui.MnuRemove.Add_Click({ Invoke-Safely { Remove-Book $script:Selected } })
    # Right-click picks the book under the mouse first.
    $ui.LstShelf.Add_PreviewMouseRightButtonDown({
            param($s, $e)
            $o = $e.OriginalSource
            while ($o -and -not ($o -is [Windows.Controls.ListBoxItem])) { $o = [Windows.Media.VisualTreeHelper]::GetParent($o) }
            if ($o) { $o.IsSelected = $true }
        })
    $ui.LstShelf.Add_ContextMenuOpening({ param($s, $e) if (-not $ui.LstShelf.SelectedItem) { $e.Handled = $true } })
    $ui.BtnEmptyAdd.Add_Click({ Invoke-Safely { Show-Settings } })

    # The shelf: click for details, double-click or Enter to play.
    $ui.LstShelf.Add_SelectionChanged({
            if ($script:ShelfLoading -or -not $ui.LstShelf.SelectedItem) { return }
            Invoke-Safely { Show-Details $ui.LstShelf.SelectedItem.Book; Update-PlayerUi }
        })
    $ui.LstShelf.Add_MouseDoubleClick({
            param($s, $e)
            $o = $e.OriginalSource
            while ($o -and -not ($o -is [Windows.Controls.ListBoxItem])) { $o = [Windows.Media.VisualTreeHelper]::GetParent($o) }
            if ($o) { Invoke-Safely { Start-Book $o.DataContext.Book } }
        })
    $ui.LstShelf.Add_PreviewKeyDown({ param($s, $e) if ($e.Key -eq 'Enter' -and $ui.LstShelf.SelectedItem) { $e.Handled = $true; Invoke-Safely { Start-Book $ui.LstShelf.SelectedItem.Book } } })

    # Details buttons.
    $ui.BtnDetPlay.Add_Click({
            Invoke-Safely {
                $b = $script:Selected
                if (-not $b) { return }
                if ($script:Now.Book -and $script:Now.Book.Id -eq $b.Id -and -not (Get-BookProgress $b).Finished) { Switch-Playback } else { Start-Book $b }
                Update-DetailsProgress
            }
        })
    $ui.BtnDetRestart.Add_Click({
            Invoke-Safely {
                $b = $script:Selected
                if (-not $b) { return }
                if (-not (Show-AppMessage "Start $($b.Title) again from the beginning?" -YesText 'Start again' -NoText 'Cancel')) { return }
                Set-BookProgress $b 0 0 $false; Save-Progress
                if ($script:Now.Book -and $script:Now.Book.Id -eq $b.Id) { Set-Chapter 0 $script:Now.Playing }
                Update-Tile (Find-Tile $b.Id); Update-Summary; Update-DetailsProgress; Update-ChapterList
                Set-Status "$($b.Title) will start from the beginning."
            }
        })
    $ui.BtnDetFinished.Add_Click({
            Invoke-Safely {
                $b = $script:Selected
                if (-not $b) { return }
                $pr = Get-BookProgress $b
                if ($pr.Finished) {
                    Set-BookProgress $b $pr.File $pr.Pos $false
                    Set-Status "$($b.Title) is marked not finished."
                } else {
                    if ($script:Now.Book -and $script:Now.Book.Id -eq $b.Id) { Suspend-Playback }
                    $pr = Get-BookProgress $b
                    Set-BookProgress $b $pr.File $pr.Pos $true
                    Set-Status "$($b.Title) is marked finished." 'Good'
                }
                Save-Progress
                Update-Tile (Find-Tile $b.Id); Update-Summary; Update-DetailsProgress; Update-ChapterList
            }
        })
    $ui.BtnDetFolder.Add_Click({
            $b = $script:Selected
            if ($b -and (Test-Path -LiteralPath $b.Files[0].Path)) { Start-Process -FilePath 'explorer.exe' -ArgumentList "/select,`"$($b.Files[0].Path)`"" }
            elseif ($b) { Set-Status "Can't find $($b.Dir)." 'Bad' }
        })
    $ui.LstChapters.Add_PreviewMouseLeftButtonUp({
            param($s, $e)
            $o = $e.OriginalSource
            while ($o -and -not ($o -is [Windows.Controls.ListBoxItem])) { $o = [Windows.Media.VisualTreeHelper]::GetParent($o) }
            if (-not $o) { return }
            $idx = [int]$o.DataContext.Index
            Invoke-Safely {
                $b = $script:Selected
                if ($script:Now.Book -and $script:Now.Book.Id -eq $b.Id) { Set-Chapter $idx $true; Resume-Playback } else { Start-Book $b -Chapter $idx }
                Update-ChapterList; Update-DetailsProgress
            }
        })

    # The player bar.
    $ui.BtnPlay.Add_Click({ Invoke-Safely { Switch-Playback; Update-DetailsProgress } })
    $ui.BtnBack30.Add_Click({ Invoke-Safely { Move-PlayPos -30 } })
    $ui.BtnFwd30.Add_Click({ Invoke-Safely { Move-PlayPos 30 } })
    $ui.BtnPrevChapter.Add_Click({ Invoke-Safely { Step-Chapter -1 } })
    $ui.BtnNextChapter.Add_Click({ Invoke-Safely { Step-Chapter 1 } })
    $script:Dragging = $false
    $seekTo = {
        $n = $script:Now
        if (-not $n.Book -or $n.Opening) { return }
        $ci = Get-ChapterIndex $n.Book $n.File (Get-PlayPos)
        $c = $n.Book.Chapters[$ci]
        $script:Player.Position = [TimeSpan]::FromSeconds($c.S + $ui.SldSeek.Value)
        Update-PlayerUi
    }
    $ui.SldSeek.AddHandler([Windows.Controls.Primitives.Thumb]::DragStartedEvent, [Windows.Controls.Primitives.DragStartedEventHandler] { $script:Dragging = $true })
    $ui.SldSeek.AddHandler([Windows.Controls.Primitives.Thumb]::DragCompletedEvent,[Windows.Controls.Primitives.DragCompletedEventHandler] { $script:Dragging = $false; Invoke-Safely $seekTo })
    $ui.SldSeek.Add_ValueChanged({
            if ($script:SettingSlider) { return }
            if ($script:Dragging) { $ui.TxtPos.Text = Format-Clock $ui.SldSeek.Value; return }
            Invoke-Safely $seekTo
        })
    $ui.SldVolume.Add_ValueChanged({
            if ($script:Loading) { return }
            $script:Player.Volume = $ui.SldVolume.Value
            if ($script:Sleep.Fading) { $script:Sleep.BaseVolume = $ui.SldVolume.Value }
            $script:Settings.Volume = [Math]::Round($ui.SldVolume.Value, 2)
        })
    $ui.CmbSpeed.Add_SelectionChanged({
            if ($script:Loading -or -not $ui.CmbSpeed.SelectedItem) { return }
            $script:Settings.Speed = [double]::Parse([string]$ui.CmbSpeed.SelectedItem.Tag, $script:Inv)
            if ($script:Now.Playing) { $script:Player.SpeedRatio = $script:Settings.Speed }
        })
    $ui.CmbSleep.Add_SelectionChanged({
            if ($script:Loading -or -not $ui.CmbSleep.SelectedItem) { return }
            $m = [string]$ui.CmbSleep.SelectedItem.Tag
            Set-SleepMode $m
            Update-Sleep
            if ($m -ne 'Off') { Set-Status $(if ($m -eq 'Chapter') { 'Sleep timer: it will pause at the end of this chapter.' } else { "Sleep timer: it will pause in $m minutes." }) }
        })

    $ui.BtnSettings.Add_Click({ Invoke-Safely { Show-Settings } })
    $ui.BtnHelp.Add_Click({ Show-Help })
    $ui.BtnAbout.Add_Click({ Show-About -Owner $window })

    # Keys: Space play/pause, Left/Right 30 seconds, Page Up/Down chapters, media keys, F1 Help.
    $window.Add_PreviewKeyDown({
            param($s, $e)
            if ($e.Key -eq 'F1') { $e.Handled = $true; Show-Help; return }
            switch ($e.Key) {
                'MediaPlayPause' { $e.Handled = $true; Invoke-Safely { Switch-Playback; Update-DetailsProgress }; return }
                'MediaNextTrack' { $e.Handled = $true; Invoke-Safely { Step-Chapter 1 }; return }
                'MediaPreviousTrack' { $e.Handled = $true; Invoke-Safely { Step-Chapter -1 }; return }
            }
            if ([Windows.Input.Keyboard]::FocusedElement -is [Windows.Controls.TextBox]) { return }
            if ([Windows.Input.Keyboard]::FocusedElement -is [Windows.Controls.ComboBox] -or [Windows.Input.Keyboard]::FocusedElement -is [Windows.Controls.ComboBoxItem]) { return }
            if ([Windows.Input.Keyboard]::Modifiers -ne [Windows.Input.ModifierKeys]::None) { return }
            switch ($e.Key) {
                'Space' { $e.Handled = $true; Invoke-Safely { Switch-Playback; Update-DetailsProgress } }
                'Left' { $e.Handled = $true; Invoke-Safely { Move-PlayPos -30 } }
                'Right' { $e.Handled = $true; Invoke-Safely { Move-PlayPos 30 } }
                'PageUp' { $e.Handled = $true; Invoke-Safely { Step-Chapter -1 } }
                'PageDown' { $e.Handled = $true; Invoke-Safely { Step-Chapter 1 } }
            }
        })

    $timer = New-Object Windows.Threading.DispatcherTimer
    $timer.Interval = [TimeSpan]::FromMilliseconds(500)
    $timer.Add_Tick({ try { Invoke-Tick } catch { Write-AppLog "Tick: $($_.Exception.Message) $($_.InvocationInfo.PositionMessage)" } })
    $coverTimer = New-Object Windows.Threading.DispatcherTimer
    $coverTimer.Interval = [TimeSpan]::FromMilliseconds(40)
    $coverTimer.Add_Tick({ try { Show-NextCovers } catch { Write-Verbose 'cover' } })

    $window.Add_ContentRendered({
            Invoke-Safely {
                Clear-PlayFolder
                $cached = Import-LibraryCache
                $script:Loading = $true
                if ($tabStart) { $tabStart.IsChecked = $true }
                elseif (@($script:Progress.Values | Where-Object { (-not $_.Finished) -and ($_.Pos -gt 0 -or $_.File -gt 0) }).Count) { $ui.TabContinue.IsChecked = $true }
                else { $ui.TabAll.IsChecked = $true }
                $script:Loading = $false
                Set-Books $cached
                Update-PlayerUi
                $timer.Start(); $coverTimer.Start()
                Start-LibraryScan
                if ($env:ABS_TEST_HOOK) { . $env:ABS_TEST_HOOK }
            }
        })
    $window.Add_Closing({
            try { Save-NowPlaying; $script:Player.Close() } catch { Write-Verbose 'player' }
            Clear-PlayFolder
            $b = $window.RestoreBounds
            if ($b.Width -gt 0 -and $b.Height -gt 0) {
                $script:Settings.Window = '{0},{1},{2},{3},{4}' -f [int]$b.Left, [int]$b.Top, [int]$b.Width, [int]$b.Height, $(if ($window.WindowState -eq 'Maximized') { 1 } else { 0 })
            }
            Save-AppSetting
            if ($script:Scan) { try { $script:Scan.PS.Stop() } catch { Write-Verbose 'scan' } }
        })
    Write-AppLog "Started v$script:AppVersion from $script:ProgramDir"
    [void]$window.ShowDialog()
} catch {
    $inner = $_.Exception.InnerException
    $where = if ($inner -and $inner.ErrorRecord) { $inner.ErrorRecord.InvocationInfo.PositionMessage + ' ' + $inner.ErrorRecord.ScriptStackTrace } else { $_.InvocationInfo.PositionMessage }
    Write-AppLog "Error: $($_.Exception.Message) $where"
    [void](Show-AppMessage "$script:AppName couldn't start:`n`n$($_.Exception.Message)`n`nDetails are in $script:LogPath" -Owner $null)
    exit 1
}
