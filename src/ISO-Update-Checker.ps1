<#
.SYNOPSIS
    ISO Update Checker - Checks your folder of disc images for newer versions and downloads them, checksum checked.

.DESCRIPTION
    PowerShell/WPF tool for checking ISO images for newer versions.

    Project layout (house style):
        <project>\Source\               the git repo (this script is in Source\src\)
        <project>\Source\assets\        icon (.ico) and logo (.png)
        <project>\Builds\               "ISO Update Checker v<version>\" release folders, their zips and
                                        "ISO Update Checker.lnk", made by Build.cmd (no exe)
    Settings and data: %APPDATA%\ISO Update Checker

.NOTES
    Author:    Jason Rhodes
    Copyright: (c) 2026 Jason Rhodes - MIT licence (see LICENSE)
    Version:   see $script:AppVersion below and CHANGELOG.md
    Runs in Windows PowerShell 5.1 on an STA thread (WPF needs it).
#>

#Requires -Version 5.1

$ErrorActionPreference = 'Stop'

# The version lives here and in CHANGELOG.md; Build.cmd stops if they disagree.
# Two-digit minor: 1.00, 1.01 ... 1.10. The release folder is "ISO Update Checker v<version>".
$script:AppName     = 'ISO Update Checker'
$script:AppVersion  = '1.08'
$script:Description = 'PowerShell/WPF tool for checking disc images for newer versions and downloading them'
$script:Copyright   = 'Copyright (c) 2026 Jason Rhodes'
$script:RepoUrl     = 'https://github.com/jason4bury/ISO-Update-Checker'
$script:IsPrivate   = $false   # private tools keep their data in <project>\Data, inside the vault
$script:AppId       = 'jason4bury.ISO-Update-Checker'   # taskbar ID; the shortcut made by New-ISOUpdateCheckerShortcut.ps1 uses the same one

# ---------------------------------------------------------------------------
#  Where is everything? No exe: this script runs from Source\src\ (while
#  developing) or from a release folder, Builds\ISO Update Checker v<version>\ (or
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
$script:AssetsDir  = @((Join-Path $script:ProgramDir 'assets'), (Join-Path (Split-Path -Parent $script:ProgramDir) 'assets')) |
    Where-Object { Test-Path -LiteralPath $_ } | Select-Object -First 1
if (-not $script:AssetsDir) { $script:AssetsDir = Join-Path $script:ProgramDir 'assets' }

function Get-DataDir {
    <# Public tools: %APPDATA%\<App Name>. Private tools: <project>\Data, beside Source\ and
       Builds\, so nothing is written to the unencrypted drive. Never inside Source\ (keeps
       personal data out of git) or a release folder (each version has its own, so data kept
       there would be left behind by the next version). #>
    if (-not $script:IsPrivate) { return (Join-Path $env:APPDATA $script:AppName) }
    $up = Split-Path -Parent $script:ProgramDir
    # Source\src\<script> or Builds\<App> v<x.yy>\<script>: <project> is two levels up.
    if (@('Source', 'Builds') -contains (Split-Path -Leaf $up)) { return (Join-Path (Split-Path -Parent $up) 'Data') }
    return (Join-Path $script:ProgramDir 'Data')   # an unpacked release zip somewhere else
}
$script:DataDir      = Get-DataDir
$script:SettingsPath = Join-Path $script:DataDir 'settings.json'
$script:LogPath      = Join-Path $script:DataDir "$($script:AppName).log"
if (-not (Test-Path -LiteralPath $script:DataDir)) { New-Item -ItemType Directory -Path $script:DataDir -Force | Out-Null }


Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase, System.Windows.Forms, Microsoft.VisualBasic, System.IO.Compression, System.IO.Compression.FileSystem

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


# ---------------------------------------------------------------------------
#  Small helpers
# ---------------------------------------------------------------------------
function Write-AppLog {
    param([string]$Message)
    try { Add-Content -LiteralPath $script:LogPath -Value ('{0}  {1}' -f (Get-Date).ToString('yyyy-MM-dd HH:mm:ss'), $Message) -Encoding UTF8 }
    catch { Write-Verbose "Couldn't write the log: $($_.Exception.Message)" }
}

function Get-AssetImage {
    <# A frozen BitmapImage for a WPF Image or window Icon, or $null if the asset is missing. #>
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
        Look = 'System'          # Light, Dark or System (the same as Windows)
        Folders = @()            # folders of disc images
        Window = ''              # where the window was last: left,top,width,height,maximised
        UupLang = ''             # Windows ISOs made with UUP dump: language (en-gb ...) and editions
        UupEditions = 'CORE;PROFESSIONAL'
        Ignored = @()            # images not to check (full paths)
    }
    if (Test-Path -LiteralPath $script:SettingsPath) {
        try {
            $j = Get-Content -LiteralPath $script:SettingsPath -Raw -Encoding UTF8 | ConvertFrom-Json
            foreach ($p in $j.PSObject.Properties) {
                if (-not $s.Contains($p.Name)) { continue }
                if ($p.Name -in 'Folders', 'Ignored') { $s[$p.Name] = @($p.Value | ForEach-Object { $_ } | Where-Object { $_ } | ForEach-Object { [string]$_ }) }
                else { $s[$p.Name] = [string]$p.Value }
            }
        } catch { Write-AppLog "settings.json couldn't be read: $($_.Exception.Message)" }
    }
    return $s
}

function Save-AppSetting {
    # Folders and Ignored are always written as lists (one folder must not turn into a plain string).
    $o = [pscustomobject]@{ Look = $script:Settings.Look; Folders = [object[]]@($script:Settings.Folders | Where-Object { $_ })
        Window = $script:Settings.Window; UupLang = $script:Settings.UupLang; UupEditions = $script:Settings.UupEditions
        Ignored = [object[]]@($script:Settings.Ignored | Where-Object { $_ }) }
    try { ConvertTo-Json -InputObject $o -Depth 4 | Set-Content -LiteralPath $script:SettingsPath -Encoding UTF8 }
    catch { Write-AppLog "settings.json couldn't be saved: $($_.Exception.Message)" }
}
# ---------------------------------------------------------------------------
#  Look: Light, Dark or System (follow Windows). Used from the next start. The colour (Teal) is fixed.
# ---------------------------------------------------------------------------
$script:Settings = Get-AppSetting
function Test-DarkLook {
    switch ($script:Settings.Look) {
        'Dark' { return $true }
        'Light' { return $false }
        default {
            try { return ([int](Get-ItemProperty 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize' -Name AppsUseLightTheme -ErrorAction Stop).AppsUseLightTheme -eq 0) }
            catch { return $false }  # no Windows look setting saved: use the light look
        }
    }
}
$script:Dark = Test-DarkLook
$script:Colour = @{ L = @{ Accent = '#0E7A77'; Select = '#D3EEEC'; Hover = '#EAF6F5'; Band = '#DDEFEE' }; D = @{ Accent = '#37BDB6'; Select = '#173B3A'; Hover = '#18292A'; Band = '#142425' } }   # Teal
$tint = if ($script:Dark) { $script:Colour.D } else { $script:Colour.L }
$script:Palette = if ($script:Dark) {
    @{ Page = '#121418'; Card = '#1A1D23'; Line = '#2C313A'; ScrollThumb = '#2C313A'; Ink = '#E6E9EF'; Soft = '#9AA2B1'; AccentInk = '#FFFFFF'
       Field = '#101216'; Good = '#4CC38A'; Warn = '#E8A93E'; Bad = '#F07178'; Gold = '#F2B33D' }
} else {
    @{ Page = '#F4F5F8'; Card = '#FFFFFF'; Line = '#D9DCE4'; ScrollThumb = '#868C99'; Ink = '#1B1F27'; Soft = '#5A6170'; AccentInk = '#FFFFFF'
       Field = '#FFFFFF'; Good = '#1E8A57'; Warn = '#9A5B00'; Bad = '#B3261E'; Gold = '#B7791F' }
}
foreach ($k in $tint.Keys) { $script:Palette[$k] = $tint[$k] }
$script:BrushConv = New-Object Windows.Media.BrushConverter
function Get-Brush([string]$Key) { return $script:BrushConv.ConvertFromString($script:Palette[$Key]) }

function Set-TitleBar([Windows.Window]$Window) {
    <# A dark title bar in the dark look (Windows 10 20H1 and later; older Windows ignores it). #>
    if (-not $script:Dark) { return }
    try {
        if (-not ('IucDwm' -as [type])) { Add-Type -Namespace '' -Name 'IucDwm' -MemberDefinition '[DllImport("dwmapi.dll")] public static extern int DwmSetWindowAttribute(System.IntPtr h, int a, ref int v, int s);' }
        $h = (New-Object Windows.Interop.WindowInteropHelper $Window).EnsureHandle()
        $on = 1; [void][IucDwm]::DwmSetWindowAttribute($h, 20, [ref]$on, 4)
    } catch { Write-Verbose 'no dark title bar' }
}

function Expand-Xaml([string]$Xaml) {
    <# Puts the look's colours into a window's XAML ({Page}, {Ink} ...). #>
    foreach ($k in $script:Palette.Keys) { $Xaml = $Xaml.Replace("{$k}", $script:Palette[$k]) }
    return $Xaml
}

function New-XamlWindow {
    param([Parameter(Mandatory)][string]$Xaml, [Windows.Window]$Owner)
    $w = [Windows.Markup.XamlReader]::Load((New-Object System.Xml.XmlNodeReader ([xml](Expand-Xaml $Xaml))))
    if ($Owner) { $w.Owner = $Owner; $w.Icon = $Owner.Icon }
    $w.Add_SourceInitialized({ Set-TitleBar $this })
    return $w
}

# Shared styles: rounded buttons (normal and accent), slim scroll bars, text boxes, tick boxes,
# drop-down lists and list rows.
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
      <Setter Property="Background" Value="{Accent}"/><Setter Property="Foreground" Value="{AccentInk}"/><Setter Property="BorderBrush" Value="{Accent}"/><Setter Property="FontWeight" Value="SemiBold"/>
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
    <Style x:Key="Icon" TargetType="Button" BasedOn="{StaticResource {x:Type Button}}">
      <Setter Property="Padding" Value="8,5"/><Setter Property="Margin" Value="0,0,4,0"/><Setter Property="FontFamily" Value="Segoe MDL2 Assets"/><Setter Property="FontSize" Value="13"/>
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
    <Style TargetType="CheckBox">
      <Setter Property="Foreground" Value="{Ink}"/><Setter Property="Margin" Value="0,8,0,0"/><Setter Property="Cursor" Value="Hand"/>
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
            <Setter TargetName="Box" Property="Background" Value="{Accent}"/><Setter TargetName="Box" Property="BorderBrush" Value="{Accent}"/>
            <Setter TargetName="Tick" Property="Visibility" Value="Visible"/>
          </Trigger>
          <Trigger Property="IsEnabled" Value="False"><Setter Property="Opacity" Value="0.5"/></Trigger>
        </ControlTemplate.Triggers></ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style x:Key="ComboToggle" TargetType="ToggleButton">
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="ToggleButton">
        <Border x:Name="B" Background="{Field}" BorderBrush="{Line}" BorderThickness="1" CornerRadius="6">
          <TextBlock Text="&#xE70D;" FontFamily="Segoe MDL2 Assets" FontSize="10" Foreground="{Soft}" HorizontalAlignment="Right" VerticalAlignment="Center" Margin="0,0,12,0"/>
        </Border>
        <ControlTemplate.Triggers>
          <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="B" Property="BorderBrush" Value="{Accent}"/></Trigger>
        </ControlTemplate.Triggers>
      </ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style TargetType="ComboBox">
      <Setter Property="Foreground" Value="{Ink}"/><Setter Property="Height" Value="32"/><Setter Property="Cursor" Value="Hand"/><Setter Property="Margin" Value="0,4,0,0"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="ComboBox">
        <Grid>
          <ToggleButton Style="{StaticResource ComboToggle}" Focusable="False" ClickMode="Press"
                        IsChecked="{Binding IsDropDownOpen, Mode=TwoWay, RelativeSource={RelativeSource TemplatedParent}}"/>
          <ContentPresenter Content="{TemplateBinding SelectionBoxItem}" Margin="10,0,32,0" VerticalAlignment="Center" IsHitTestVisible="False"/>
          <Popup IsOpen="{TemplateBinding IsDropDownOpen}" Placement="Bottom" AllowsTransparency="True" Focusable="False" PopupAnimation="Fade">
            <Border Background="{Card}" BorderBrush="{Line}" BorderThickness="1" CornerRadius="6" Padding="4" Margin="0,4,0,0"
                    MinWidth="{Binding ActualWidth, RelativeSource={RelativeSource TemplatedParent}}">
              <ScrollViewer MaxHeight="360" VerticalScrollBarVisibility="Auto"><ItemsPresenter/></ScrollViewer>
            </Border>
          </Popup>
        </Grid>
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
      <Setter Property="Padding" Value="0"/><Setter Property="HorizontalContentAlignment" Value="Stretch"/><Setter Property="Foreground" Value="{Ink}"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="ListBoxItem">
        <Border x:Name="B" Background="Transparent" Padding="10,7" CornerRadius="6" Margin="0,0,0,2"><ContentPresenter/></Border>
        <ControlTemplate.Triggers>
          <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="B" Property="Background" Value="{Hover}"/></Trigger>
          <Trigger Property="IsSelected" Value="True"><Setter TargetName="B" Property="Background" Value="{Select}"/></Trigger>
        </ControlTemplate.Triggers></ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style TargetType="ContextMenu">
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="ContextMenu">
        <Border Background="{Card}" BorderBrush="{Line}" BorderThickness="1" CornerRadius="6" Padding="4"><StackPanel IsItemsHost="True"/></Border>
      </ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style TargetType="MenuItem">
      <Setter Property="Foreground" Value="{Ink}"/><Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="MenuItem">
        <Border x:Name="B" Background="Transparent" Padding="12,7" CornerRadius="4"><ContentPresenter ContentSource="Header"/></Border>
        <ControlTemplate.Triggers>
          <Trigger Property="IsHighlighted" Value="True"><Setter TargetName="B" Property="Background" Value="{Hover}"/></Trigger>
          <Trigger Property="IsEnabled" Value="False"><Setter Property="Opacity" Value="0.5"/></Trigger>
        </ControlTemplate.Triggers>
      </ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style x:Key="Head" TargetType="TextBlock">
      <Setter Property="FontSize" Value="15"/><Setter Property="FontWeight" Value="SemiBold"/>
    </Style>
    <Style x:Key="Label" TargetType="TextBlock">
      <Setter Property="Foreground" Value="{Soft}"/><Setter Property="Margin" Value="0,10,0,4"/>
    </Style>
    <Style x:Key="Card" TargetType="Border">
      <Setter Property="Background" Value="{Card}"/><Setter Property="BorderBrush" Value="{Line}"/><Setter Property="BorderThickness" Value="1"/><Setter Property="CornerRadius" Value="8"/>
    </Style>
    <!-- The date calendar, in the app's own look (Windows' one stays light in the dark look) -->
    <Style x:Key="CalNav" TargetType="Button">
      <Setter Property="Foreground" Value="{Ink}"/><Setter Property="Cursor" Value="Hand"/><Setter Property="Focusable" Value="False"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="Button">
        <Border x:Name="B" Background="Transparent" CornerRadius="4" Padding="8,5"><ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/></Border>
        <ControlTemplate.Triggers>
          <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="B" Property="Background" Value="{Hover}"/></Trigger>
          <Trigger Property="IsEnabled" Value="False"><Setter TargetName="B" Property="Opacity" Value="0.4"/></Trigger>
        </ControlTemplate.Triggers>
      </ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style x:Key="CalDay" TargetType="CalendarDayButton">
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="CalendarDayButton">
        <Border x:Name="B" Background="Transparent" BorderBrush="Transparent" BorderThickness="1" CornerRadius="4" Margin="1" MinWidth="32" MinHeight="30">
          <TextBlock x:Name="T" Text="{TemplateBinding Content}" Foreground="{Ink}" HorizontalAlignment="Center" VerticalAlignment="Center"/>
        </Border>
        <ControlTemplate.Triggers>
          <Trigger Property="IsInactive" Value="True"><Setter TargetName="T" Property="Foreground" Value="{Soft}"/><Setter TargetName="T" Property="Opacity" Value="0.55"/></Trigger>
          <Trigger Property="IsToday" Value="True"><Setter TargetName="B" Property="BorderBrush" Value="{Accent}"/></Trigger>
          <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="B" Property="Background" Value="{Hover}"/></Trigger>
          <Trigger Property="IsSelected" Value="True"><Setter TargetName="B" Property="Background" Value="{Accent}"/><Setter TargetName="T" Property="Foreground" Value="{AccentInk}"/><Setter TargetName="T" Property="Opacity" Value="1"/></Trigger>
          <Trigger Property="IsBlackedOut" Value="True"><Setter TargetName="T" Property="Opacity" Value="0.3"/></Trigger>
        </ControlTemplate.Triggers>
      </ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style x:Key="CalMonth" TargetType="CalendarButton">
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="CalendarButton">
        <Border x:Name="B" Background="Transparent" CornerRadius="4" Margin="2" MinWidth="54" MinHeight="44">
          <TextBlock x:Name="T" Text="{TemplateBinding Content}" Foreground="{Ink}" HorizontalAlignment="Center" VerticalAlignment="Center"/>
        </Border>
        <ControlTemplate.Triggers>
          <Trigger Property="IsInactive" Value="True"><Setter TargetName="T" Property="Foreground" Value="{Soft}"/></Trigger>
          <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="B" Property="Background" Value="{Hover}"/></Trigger>
          <Trigger Property="HasSelectedDays" Value="True"><Setter TargetName="B" Property="Background" Value="{Select}"/></Trigger>
        </ControlTemplate.Triggers>
      </ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style x:Key="CalItem" TargetType="CalendarItem">
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="CalendarItem">
        <ControlTemplate.Resources>
          <DataTemplate x:Key="{x:Static CalendarItem.DayTitleTemplateResourceKey}">
            <TextBlock Text="{Binding}" Foreground="{Soft}" FontSize="12" HorizontalAlignment="Center" Margin="0,4,0,4"/>
          </DataTemplate>
        </ControlTemplate.Resources>
        <Grid x:Name="PART_Root">
          <StackPanel>
            <DockPanel Margin="0,0,0,4">
              <Button x:Name="PART_PreviousButton" DockPanel.Dock="Left" Style="{StaticResource CalNav}" Content="&#xE76B;" FontFamily="Segoe MDL2 Assets" FontSize="11"/>
              <Button x:Name="PART_NextButton" DockPanel.Dock="Right" Style="{StaticResource CalNav}" Content="&#xE76C;" FontFamily="Segoe MDL2 Assets" FontSize="11"/>
              <Button x:Name="PART_HeaderButton" Style="{StaticResource CalNav}" FontWeight="SemiBold"/>
            </DockPanel>
            <Grid>
            <Grid x:Name="PART_MonthView" Visibility="Visible">
              <Grid.RowDefinitions><RowDefinition/><RowDefinition/><RowDefinition/><RowDefinition/><RowDefinition/><RowDefinition/><RowDefinition/></Grid.RowDefinitions>
              <Grid.ColumnDefinitions><ColumnDefinition/><ColumnDefinition/><ColumnDefinition/><ColumnDefinition/><ColumnDefinition/><ColumnDefinition/><ColumnDefinition/></Grid.ColumnDefinitions>
            </Grid>
            <Grid x:Name="PART_YearView" Visibility="Hidden">
              <Grid.RowDefinitions><RowDefinition/><RowDefinition/><RowDefinition/></Grid.RowDefinitions>
              <Grid.ColumnDefinitions><ColumnDefinition/><ColumnDefinition/><ColumnDefinition/><ColumnDefinition/></Grid.ColumnDefinitions>
            </Grid>
            </Grid>
          </StackPanel>
          <Rectangle x:Name="PART_DisabledVisual" Visibility="Collapsed"/>
        </Grid>
        <ControlTemplate.Triggers>
          <DataTrigger Binding="{Binding DisplayMode, RelativeSource={RelativeSource FindAncestor, AncestorType={x:Type Calendar}}}" Value="Year">
            <Setter TargetName="PART_MonthView" Property="Visibility" Value="Collapsed"/><Setter TargetName="PART_YearView" Property="Visibility" Value="Visible"/>
          </DataTrigger>
          <DataTrigger Binding="{Binding DisplayMode, RelativeSource={RelativeSource FindAncestor, AncestorType={x:Type Calendar}}}" Value="Decade">
            <Setter TargetName="PART_MonthView" Property="Visibility" Value="Collapsed"/><Setter TargetName="PART_YearView" Property="Visibility" Value="Visible"/>
          </DataTrigger>
        </ControlTemplate.Triggers>
      </ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style TargetType="Calendar">
      <Setter Property="CalendarItemStyle" Value="{StaticResource CalItem}"/>
      <Setter Property="CalendarDayButtonStyle" Value="{StaticResource CalDay}"/>
      <Setter Property="CalendarButtonStyle" Value="{StaticResource CalMonth}"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="Calendar">
        <StackPanel x:Name="PART_Root" Margin="4"><CalendarItem x:Name="PART_CalendarItem" Style="{TemplateBinding CalendarItemStyle}"/></StackPanel>
      </ControlTemplate></Setter.Value></Setter>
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
    <TextBox x:Name="MsgInput" Height="34" Margin="0,12,0,0" Visibility="Collapsed"/>
    <StackPanel Orientation="Horizontal" HorizontalAlignment="Right" Margin="0,18,0,0">
      <Button x:Name="MsgYes" Style="{StaticResource Accent}" MinWidth="84" IsDefault="True"/>
      <Button x:Name="MsgNo" MinWidth="84" Margin="0" IsCancel="True"/>
    </StackPanel>
  </StackPanel>
</Window>
'@.Replace('STYLES', $script:Styles)

function Show-AppMessage {
    <# A message, or a question (with -NoText: $true for the first button). #>
    param([Parameter(Mandatory)][string]$Text, [string]$Title = $script:AppName, [string]$YesText = 'OK', [string]$NoText,
          [Windows.Window]$Owner = $script:Window)
    $w = New-XamlWindow $script:MessageXaml $Owner
    $w.Title = $Title
    $w.FindName('MsgText').Text = $Text
    $yes = $w.FindName('MsgYes'); $no = $w.FindName('MsgNo')
    $yes.Content = $YesText
    if ($NoText) { $no.Content = $NoText } else { $no.Visibility = 'Collapsed'; $yes.Margin = '0'; $yes.IsCancel = $true }
    $script:MsgAnswer = $false
    $yes.Add_Click({ $script:MsgAnswer = $true; $w.Close() })
    $no.Add_Click({ $w.Close() })
    [void]$w.ShowDialog()
    return $script:MsgAnswer
}

function Read-AppText {
    <# Asks for a line of text. Returns it, or $null when cancelled. #>
    param([string]$Text, [string]$Title = $script:AppName, [string]$Value = '', [string]$YesText = 'OK', [Windows.Window]$Owner = $script:Window)
    $w = New-XamlWindow $script:MessageXaml $Owner
    $w.Title = $Title
    $w.FindName('MsgText').Text = $Text
    $box = $w.FindName('MsgInput'); $box.Visibility = 'Visible'; $box.Text = $Value
    $yes = $w.FindName('MsgYes'); $no = $w.FindName('MsgNo')
    $yes.Content = $YesText; $no.Content = 'Cancel'
    $script:MsgAnswer = $null
    $yes.Add_Click({ $script:MsgAnswer = $box.Text; $w.Close() })
    $no.Add_Click({ $w.Close() })
    $w.Add_ContentRendered({ $box.Focus(); $box.SelectAll() })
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
  <StackPanel Margin="22" MaxWidth="440">
    <StackPanel Orientation="Horizontal">
      <Image x:Name="AboutLogo" Width="64" Height="64" Margin="0,0,16,0" RenderOptions.BitmapScalingMode="HighQuality"/>
      <StackPanel VerticalAlignment="Center">
        <TextBlock x:Name="AboutName" FontSize="20" FontWeight="SemiBold"/>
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
'@.Replace('STYLES', $script:Styles)

function Show-About {
    param([Windows.Window]$Owner)
    $w = New-XamlWindow $script:AboutXaml $Owner
    $w.Title = "About $script:AppName"
    $w.FindName('AboutLogo').Source       = Get-AssetImage 'ISO-Update-Checker.png'
    $w.FindName('AboutName').Text         = $script:AppName
    $w.FindName('AboutVersion').Text      = "Version $script:AppVersion"
    $w.FindName('AboutDescription').Text  = $script:Description
    $w.FindName('AboutData').Text         = "Settings and data: $script:DataDir"
    $w.FindName('AboutRepoText').Text     = $script:RepoUrl
    $w.FindName('AboutRepo').NavigateUri  = [Uri]$script:RepoUrl
    $w.FindName('AboutRepo').Add_RequestNavigate({ param($s, $e) Start-Process $e.Uri.AbsoluteUri; $e.Handled = $true })
    $w.FindName('AboutCopyright').Text    = "$script:Copyright  ·  MIT licence"
    $w.FindName('AboutClose').Add_Click({ [Windows.Window]::GetWindow($this).Close() })
    [void]$w.ShowDialog()
}
#endregion ABOUT-BOX

# ---------------------------------------------------------------------------
#  Where each kind of image is checked (also loaded into each background check)
# ---------------------------------------------------------------------------
$script:SourcesPath = Join-Path $script:ProgramDir 'ISO-Update-Checker-Sources.ps1'
. $script:SourcesPath

# ---------------------------------------------------------------------------
#  Help
# ---------------------------------------------------------------------------
$script:HelpText = @'
=== Getting started
## What it does
ISO Update Checker looks through your folders of disc images (ISOs, and a few zips such as Unraid's) and checks each one against the project's own release list, the same place you'd download it from. It tells you which are out of date, and downloads the new ones for you with the checksum checked, named the way you name them.
## Folders
Add folder... adds a folder of images (folders inside it are looked through too); Remove folder takes it off the list (the files aren't touched). Look again reads the folders again after you've added or removed files.
## Showing
Each folder of images has a tab of its own, named after the folder (D:\ISO\Linux gives a Linux tab, with the folders inside Linux included). Inside a tab, each kind of image has a heading of its own, named after the folder under the tab's folder (Linux\Kubuntu gives a Kubuntu heading); images straight in the tab's folder come first. All shows every image, under a heading for each folder.
- Show picks All, Newer, Up to date, Not checked, Wrong folder? or Ignored.
- Find shows only the images with all the words you type (Clear empties it).

=== Checking
## Check now
Check now asks each project what it offers now (a few at a time; Stop ends it). The answers are remembered, so the list shows straight away next time, and each image says under its state when it was last checked (checked today, 09:45).
- Newer (amber): a newer release of the same version, such as Ubuntu 24.04.5 for 24.04.4.
- New release (accent colour): a whole new version, such as Ubuntu 26.10 when your newest is 26.04. It's shown on your newest one only, and not at all when you already have that version.
- Up to date (green): yours is the newest. "No longer supported" means the project has stopped updating that version.
- Not checked (grey): images the app doesn't know, or that can't be checked (ESXi needs a Broadcom sign-in, Office and old Windows aren't updated, and so on). The panel on the right says why.
- Couldn't check (red): the project's release list didn't answer. Try again later.
## One image
Pick an image to see more about it on the right: Check this one checks just that image, Download page opens the project's own download page, and Show in folder shows the image in File Explorer.
## What can be checked
Ubuntu and its flavours (Kubuntu, Xubuntu, Budgie, MATE, Studio, Cinnamon, Lubuntu ...), Debian, Arch, Fedora, FreeBSD, openSUSE, CentOS Stream, Linux Mint, Manjaro, KDE neon, Linux Lite, GParted, Clonezilla, Rescuezilla, Hiren's BootCD PE, OpenMediaVault, TrueNAS, XigmaNAS, Unraid, XCP-ng, VMware Tools, Daphile, and Windows 10 and 11.
## Wrong folder?
A file that looks out of place is marked, such as Ubuntu Budgie in the Ubuntu MATE folder, or 24.04 in a folder called 26.04.
## Ignore
Ignore (in the panel on the right) leaves the picked image out of Check now and Download all newer, such as an old version you want to keep as it is. It shows faded, marked Ignored. Stop ignoring brings it back. Show > Ignored lists them.

=== Downloading
## Download
Download asks where to save it and what to call it first. It's named the way you named the old one, with the new version in place of the old ("kubuntu-24.04.4-desktop-amd64.iso" becomes "kubuntu-24.04.5-desktop-amd64.iso").
- A newer release of the same version goes in the same folder, and the old one can go to the Recycle Bin.
- A new version goes in a new folder beside the old one when your folders are named by version (26.04 then 26.10), and the old one is kept.
## Checksums
The checksum the project publishes (SHA-256, or MD5 for SourceForge downloads) is checked as the file comes in, and a file that doesn't match is thrown away. A few projects publish only a signature, not a checksum (KDE neon, VMware Tools, Daphile): those are downloaded without the check, and the panel says so. A download that stops part-way carries on from there next time.
## Downloading several
- Download all newer queues every newer release of a version you have.
- Tick the images you want (the tick box shows on each one with something newer), then Download ticked: they're downloaded one after another in the order they're listed, after one question. Untick all takes the ticks off.
- A newer release of the same version replaces the old file (it goes to the Recycle Bin); a new version goes in its own folder and the old one is kept.
## The download queue
Only one image downloads at a time. Press Download on another while one is coming in and it joins the queue: they're downloaded one after another, in the order you picked them. The list marks the one downloading now and the ones waiting (Next in the queue, In the queue: 2 ...).
- Under the progress bar, the download queue shows the one coming in now and lists the ones waiting in order: the arrow moves one up, the cross takes it out of the queue.
- Pause stops the download coming in and holds the queue; Resume carries on from where it got to (the part downloaded so far is kept).
- Stop ends the download and empties the queue.

=== Windows
## Windows builds
Windows 10 and 11 images are checked by their build number in the name (such as Windows_11_25H2_26200.7171.iso) against the builds UUP dump lists from Windows Update. A newer build of your version, or a newer Windows version (26H2 after 25H2), is shown.
## Make ISO with UUP dump
Make ISO with UUP dump... makes an up-to-date ISO from Microsoft's own update files, with the free UUP dump tools:
1. Pick the language and editions and press Make the ISO (Open on UUP dump opens the same build on UUP dump's website instead).
2. A window opens that downloads the files and builds the ISO (it asks for administrator rights, needs about 20 GB free and takes a while).
3. When the ISO is ready the app names it your way and puts it in the folder.
While it's being built, a bar at the top says so; Stop watching stops the app waiting for it (close the UUP dump window yourself to stop the build). UUP dump is a third-party service: if it's busy or Microsoft changes something, the build can fail; just try again later.

=== More
## Look
The Look button switches between Light, Dark and the same as Windows, from the next start.
## Opening Help
Press F1 (or the Help button) to open this Help.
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
'@.Replace('STYLES', $script:Styles)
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

#region CORE
# ---------------------------------------------------------------------------
#  A list row that updates itself when it changes (C#)
# ---------------------------------------------------------------------------
if (-not ('IucCore.Image' -as [type])) {
    Add-Type -TypeDefinition @'
using System;
using System.ComponentModel;
using System.Globalization;

namespace IucCore {
public class Image : INotifyPropertyChanged {
    public event PropertyChangedEventHandler PropertyChanged;
    public void Raise(string n) { PropertyChangedEventHandler h = PropertyChanged; if (h != null) h(this, new PropertyChangedEventArgs(n)); }

    public string Path { get; set; }
    public string FileName { get { return System.IO.Path.GetFileName(Path); } }
    public string Folder { get { return System.IO.Path.GetDirectoryName(Path); } }
    public long Size { get; set; }
    public DateTime Modified { get; set; }
    public string Family { get; set; }
    public string Group { get; set; }     // its tab: the first folder under an added folder
    public string Section { get; set; }   // its heading inside the tab: the folder under that ("" = straight in the tab's folder)
    public string Track { get; set; }
    public string Version { get; set; }
    public string Shape { get; set; }
    string label; public string Label { get { return string.IsNullOrEmpty(label) ? FileName : label; } set { label = value; Raise("Label"); } }
    public string Info {
        get {
            string size = Size >= 1L << 30 ? (Size / 1073741824.0).ToString("0.00", CultureInfo.CurrentCulture) + " GB" : (Size / 1048576.0).ToString("0", CultureInfo.CurrentCulture) + " MB";
            return FileName + "  ·  " + size + "  ·  " + Modified.ToString("d MMM yyyy", CultureInfo.CurrentCulture);
        }
    }
    string state, stateText, note, warning, checkedOn, newest; object stateBrush, offer, result;
    /// <summary>Newer, NewRelease, Current, Unknown, Error, Checking or "" (not checked yet).</summary>
    public string State { get { return state ?? ""; } set { state = value; Raise("State"); } }
    public string StateText { get { return stateText ?? ""; } set { stateText = value; Raise("StateText"); } }
    public object StateBrush { get { return stateBrush; } set { stateBrush = value; Raise("StateBrush"); } }
    public string Note { get { return note ?? ""; } set { note = value; Raise("Note"); } }
    public string Warning { get { return warning ?? ""; } set { warning = value; Raise("Warning"); Raise("HasWarning"); } }
    public bool HasWarning { get { return !string.IsNullOrEmpty(warning); } }
    public string CheckedOn { get { return checkedOn ?? ""; } set { checkedOn = value; Raise("CheckedOn"); Raise("CheckedText"); } }
    // "checked today, 09:45", "checked yesterday", "checked 3 Dec": shown under the state in the list
    public string CheckedText { get {
        DateTime d;
        if (string.IsNullOrEmpty(checkedOn) || !DateTime.TryParse(checkedOn, System.Globalization.CultureInfo.InvariantCulture, System.Globalization.DateTimeStyles.None, out d)) return "";
        if (d.Date == DateTime.Today) return "checked today, " + d.ToString("HH:mm");
        if (d.Date == DateTime.Today.AddDays(-1)) return "checked yesterday, " + d.ToString("HH:mm");
        return "checked " + d.ToString(d.Year == DateTime.Today.Year ? "d MMM" : "d MMM yyyy");
    } }
    public string Newest { get { return newest ?? ""; } set { newest = value; Raise("Newest"); } }
    /// <summary>The release to download (a newer one of this version, or a new version), or null.</summary>
    public object Offer { get { return offer; } set { offer = value; Raise("Offer"); } }
    public string OfferKind { get; set; }
    bool ticked; public bool Ticked { get { return ticked; } set { ticked = value; Raise("Ticked"); } }
    bool canTick; public bool CanTick { get { return canTick; } set { canTick = value; Raise("CanTick"); if (!value && ticked) Ticked = false; } }
    bool ignored; public bool Ignored { get { return ignored; } set { ignored = value; Raise("Ignored"); } }
    /// <summary>A new version (26.10 after 26.04) shown on the newest image of its kind, or null.</summary>
    public object NewTrack { get; set; }
    /// <summary>The last answer from the check (kept in results.json).</summary>
    public object Result { get { return result; } set { result = value; Raise("Result"); } }
}
}
'@
}
#endregion CORE

#region IMAGES
# ---------------------------------------------------------------------------
#  Reading the folders
# ---------------------------------------------------------------------------
$script:Items = New-Object 'System.Collections.ObjectModel.ObservableCollection[IucCore.Image]'
$script:Tab = ''   # the section tab showing ('' = All)
$script:TabsLoading = $false
$script:ResultsPath = Join-Path $script:DataDir 'results.json'
$script:Results = @{}   # path -> the last answer for that file

function Read-Results {
    $script:Results = @{}
    if (-not (Test-Path -LiteralPath $script:ResultsPath)) { return }
    try { foreach ($r in @(Get-Content -LiteralPath $script:ResultsPath -Raw -Encoding UTF8 | ConvertFrom-Json | ForEach-Object { $_ })) { if ($r.Path) { $script:Results[$r.Path] = $r } } }
    catch { Write-AppLog "results.json couldn't be read: $($_.Exception.Message)" }
}

function Save-Results {
    try { ConvertTo-Json -InputObject @($script:Results.Values) -Depth 5 | Set-Content -LiteralPath $script:ResultsPath -Encoding UTF8 }
    catch { Write-AppLog "results.json couldn't be saved: $($_.Exception.Message)" }
}

function Get-Folders { return @($script:Settings.Folders | Where-Object { $_ }) }

function Read-Images([scriptblock]$Then) {
    <# Reads the folders in the background (a NAS can take a while); $Then runs once the list is ready. #>
    $ui = $script:UI
    Show-Folders
    if ($script:ReadJob) { return }
    $folders = @(Get-Folders)
    $sync = [hashtable]::Synchronized(@{ Found = 0; Current = ''; Stop = $false })
    $ps = [PowerShell]::Create()
    [void]$ps.AddScript(". '$($script:SourcesPath.Replace("'", "''"))'").AddScript({
        param($Folders, $Sync)
        foreach ($f in $Folders) {
            if (-not (Test-Path -LiteralPath $f)) { continue }
            $Sync.Current = $f
            foreach ($file in (Get-ChildItem -LiteralPath $f -Recurse -File -ErrorAction SilentlyContinue)) {
                if ($Sync.Stop) { return }
                $ext = $file.Extension.ToLowerInvariant()
                if ($ext -notin '.iso', '.img', '.zip') { continue }
                $info = Get-IucInfo -Name $file.Name -Modified $file.LastWriteTime
                if ($ext -ne '.iso' -and -not $info) { continue }   # other zips and floppy images: only the ones the app knows
                $Sync.Found++; $Sync.Current = $file.Name
                [pscustomobject]@{ Path = $file.FullName; Size = $file.Length; Modified = $file.LastWriteTime
                    Family = $(if ($info) { $info.Family } else { '' }); Label = $(if ($info) { $info.Label } else { '' })
                    Version = $(if ($info) { $info.Version } else { '' }); Track = $(if ($info) { $info.Track } else { '' })
                    Shape = $(if ($info) { $info.Shape } else { '' }); Mixup = (Test-IucFolderMixup -Path $file.FullName -Info $info) }
            }
        }
    }).AddArgument($folders).AddArgument($sync)
    $script:ReadJob = @{ PS = $ps; Async = $ps.BeginInvoke(); Sync = $sync; Then = $Then }
    if (-not $script:CheckJob -and -not $script:DownloadJob) {
        $ui.WorkPanel.Visibility = 'Visible'; $ui.WorkBar.IsIndeterminate = $true
        $ui.WorkLabel.Text = "Reading $($folders.Count) folder$(if ($folders.Count -ne 1) { 's' })..."
    }
    $ui.BtnCheck.IsEnabled = $false; $ui.BtnRescan.IsEnabled = $false
    Set-Status 'Reading the folders...'
    $script:ReadTimer.Start()
}

function Update-Read {
    $j = $script:ReadJob
    if (-not $j) { return }
    $ui = $script:UI
    if (-not $j.Async.IsCompleted) {
        $ui.WorkLabel.Text = "Reading the folders: $($j.Sync.Found) image$(if ($j.Sync.Found -ne 1) { 's' }) found  ·  $($j.Sync.Current)"
        return
    }
    $script:ReadTimer.Stop()
    $script:ReadJob = $null
    $found = @()
    try { $found = @($j.PS.EndInvoke($j.Async)) } catch { Write-AppLog "Reading folders: $($_.Exception.Message)" } finally { $j.PS.Dispose() }
    if (-not $script:DownloadJob -and -not $script:CheckJob) { $ui.WorkPanel.Visibility = 'Collapsed'; $ui.WorkBar.IsIndeterminate = $false }
    if ($script:Paused -and -not $script:DownloadJob) { Show-Paused }
    $ui.BtnCheck.IsEnabled = -not $script:CheckJob; $ui.BtnRescan.IsEnabled = $true
    $keep = $ui.LstItems.SelectedItem
    # Long names, as the files come back with them (a short 8.3 name such as C:\PROGRA~1 would match nothing)
    $folderList = @(Get-Folders | ForEach-Object { $g = Get-Item -LiteralPath $_ -ErrorAction SilentlyContinue; if ($g) { $g.FullName } else { $_ } })
    $script:Items.Clear()
    foreach ($f in $found) {
        if (-not $f.Path) { continue }
        $it = New-Object IucCore.Image
        $it.Path = $f.Path; $it.Size = $f.Size; $it.Modified = $f.Modified
        $it.Family = $f.Family; $it.Label = $f.Label; $it.Version = $f.Version; $it.Track = $f.Track; $it.Shape = $f.Shape
        $it.Warning = $f.Mixup
        $parts = Get-GroupName -Path $f.Path -Folders $folderList
        $it.Ignored = @($script:Settings.Ignored) -contains $it.Path
        $it.Group = $parts[0]; $it.Section = $parts[1]
        $r = $script:Results[$it.Path]
        if ($r -and [long]$r.Size -eq $it.Size) { $it.Result = $r }
        $script:Items.Add($it)
    }
    Update-Tabs
    Set-AllStates
    if ($keep) { $again = @($script:Items | Where-Object { $_.Path -eq $keep.Path })[0]; if ($again) { $ui.LstItems.SelectedItem = $again } }
    Set-Status "Found $($script:Items.Count) image$(if ($script:Items.Count -ne 1) { 's' })."
    if ($j.Then) { & $j.Then }
}

function Set-State([IucCore.Image]$It, [string]$State, [string]$Text, [string]$Tone) {
    $It.State = $State; $It.StateText = $Text; $It.StateBrush = Get-Brush $Tone
}

function Set-AllStates {
    <# Each image's state from its last answer. A new version (26.10) is shown only on the newest image of
       its kind, and not when that version is already in the folders. #>
    $groups = @{}
    foreach ($it in $script:Items) {
        if (-not $it.Shape) { continue }
        $k = $it.Shape   # the name with the version left open: the same for every version of one kind
        if (-not $groups[$k]) { $groups[$k] = New-Object Collections.ArrayList }
        [void]$groups[$k].Add($it)
    }
    foreach ($it in $script:Items) {
        $r = $it.Result
        $it.Offer = $null; $it.OfferKind = ''; $it.Newest = ''; $it.Note = ''; $it.CheckedOn = ''
        if ($it.Ignored) { $it.NewTrack = $null; Set-State $it 'Ignored' 'Ignored' 'Soft'; continue }   # its last answer is kept for when it's back
        if (-not $r) {
            if (-not $it.Family) { Set-FromAnswer $it (Find-IucUpdate -Name $it.FileName -Modified $it.Modified) $false; continue }
            Set-State $it '' 'Not checked yet' 'Soft'; continue
        }
        $it.CheckedOn = [string]$r.Checked; $it.Newest = [string]$r.Newest; $it.Note = [string]$r.Note
        # (if, not switch: "continue" inside a switch doesn't go on to the next image)
        if ($r.State -eq 'Unknown') { Set-State $it 'Unknown' 'Not checked' 'Soft'; continue }
        if ($r.State -eq 'Error') { Set-State $it 'Error' "Couldn't check" 'Bad'; continue }
        $it.NewTrack = $null
        if ($r.NewTrack) {
            $mates = @($groups[$it.Shape])
            $tracks = @($mates | ForEach-Object { $_.Track })
            $top = @(Get-IucSortedVersion $tracks)[-1]
            if ($it.Track -eq $top -and $tracks -notcontains $r.NewTrack.Track) { $it.NewTrack = $r.NewTrack }
        }
        if ($r.Point) {
            $it.Offer = $r.Point; $it.OfferKind = 'point'
            Set-State $it 'Newer' "Newer: $($r.Point.Version)$(if ($it.NewTrack) { "  (and $($it.NewTrack.Track))" })" 'Warn'; continue
        }
        if ($it.NewTrack) {
            $it.Offer = $it.NewTrack; $it.OfferKind = 'new'
            Set-State $it 'NewRelease' "New release: $($it.NewTrack.Track)" 'Accent'; continue
        }
        if ($it.Note -match 'no longer supported') { Set-State $it 'Current' 'Up to date (no longer supported)' 'Soft' }
        else { Set-State $it 'Current' 'Up to date' 'Good' }
    }
    foreach ($it in $script:Items) { $it.CanTick = $it.OfferKind -in 'point', 'new' -and $it.Offer -and $it.Offer.Kind -ne 'uup' -and -not $it.Ignored }
    Update-QueueMarks
    Show-Items
}

function Set-FromAnswer([IucCore.Image]$It, $Answer, [bool]$Keep = $true) {
    <# Keeps a check's answer for an image (results.json) as plain data. #>
    $plain = { param($o) if (-not $o) { return $null }
        [pscustomobject]@{ Name = $o.Name; Url = $o.Url; Hash = $o.Hash; Algo = $o.Algo; Version = $o.Version; NewName = $o.NewName; Note = $o.Note; Page = $o.Page; Kind = $o.Kind; Track = $o.Track } }
    $r = [pscustomobject]@{ Path = $It.Path; Size = $It.Size; Checked = (Get-Date).ToString('s'); State = $Answer.State; Newest = $Answer.Newest; Note = $Answer.Note; Page = $Answer.Page
        Point = (& $plain $Answer.Point); NewTrack = (& $plain $Answer.NewTrack) }
    if (-not $Keep) { $r.Checked = '' }
    $It.Result = $r
    if ($Keep) { $script:Results[$It.Path] = $r }
    if (-not $Keep) {
        $It.Note = $Answer.Note
        Set-State $It 'Unknown' 'Not checked' 'Soft'
    }
}

function Show-Folders {
    $ui = $script:UI
    $items = @(Get-Folders | ForEach-Object {
        $there = Test-Path -LiteralPath $_
        [pscustomobject]@{ Path = $_; Name = $(if (Split-Path -Leaf $_) { Split-Path -Leaf $_ } else { $_ }); Info = $(if ($there) { $_ } else { "Not found: $_" }); InfoBrush = (Get-Brush $(if ($there) { 'Soft' } else { 'Warn' })) } })
    $ui.LstFolders.ItemsSource = $items
    $ui.TxtNoFolders.Visibility = if ($items.Count) { 'Collapsed' } else { 'Visible' }
    $ui.BtnRemoveFolder.IsEnabled = [bool]$ui.LstFolders.SelectedItem
}

function Add-Folder {
    Add-Type -AssemblyName System.Windows.Forms
    $dlg = New-Object HomeTools.FolderDialog
    $dlg.Description = 'Choose a folder of disc images. Folders inside it are looked through too.'
    if ($dlg.ShowDialog() -ne 'OK') { return }
    $f = $dlg.SelectedPath.TrimEnd('\'); if ($f.Length -eq 2) { $f += '\' }
    if (@(Get-Folders) -contains $f) { Set-Status 'That folder is on the list already.'; return }
    $script:Settings.Folders = @(Get-Folders) + $f
    Save-AppSetting
    Read-Images { Start-Check -OnlyNew }
}

function Remove-Folder {
    $sel = $script:UI.LstFolders.SelectedItem
    if (-not $sel) { return }
    if (-not (Show-AppMessage "Take $($sel.Path) off the list? The files in it aren't touched." 'Remove folder' 'Remove folder' 'Cancel')) { return }
    $script:Settings.Folders = @(Get-Folders | Where-Object { $_ -ne $sel.Path })
    Save-AppSetting
    Read-Images
}

function Get-GroupName([string]$Path, $Folders) {
    <# The image's tab and its heading in the tab, from the folders it's in under an added folder: with D:\ISO added,
       D:\ISO\Linux\Kubuntu\26.04\x.iso is tab "Linux", heading "Kubuntu". Images straight in a tab's folder have no
       heading (""), and images straight in an added folder go under that folder's own name. #>
    $dir = Split-Path -Parent $Path
    $root = @($Folders | Where-Object { $dir -eq $_.TrimEnd('\') -or $dir.StartsWith($_.TrimEnd('\') + '\', [StringComparison]::OrdinalIgnoreCase) -or $dir -eq $_ } | Sort-Object Length -Descending)[0]
    if (-not $root) { return @((Split-Path -Leaf $dir), '') }
    $name = Split-Path -Leaf $root.TrimEnd('\'); if (-not $name) { $name = $root.TrimEnd('\') }
    $rest = $dir.Substring([Math]::Min($dir.Length, $root.TrimEnd('\').Length)).Trim('\')
    if (-not $rest) { return @($name, '') }
    $bits = @($rest -split '\\')
    return @($bits[0], $(if ($bits.Count -gt 1) { $bits[1] } else { '' }))
}

function Update-Tabs {
    <# One tab for each section the images are in, after All. The number is how many images it has. #>
    $ui = $script:UI
    $tabs = @([pscustomobject]@{ Key = ''; Name = 'All'; Count = $script:Items.Count })
    foreach ($g in @($script:Items | Group-Object Group | Sort-Object Name)) { $tabs += [pscustomobject]@{ Key = $g.Name; Name = $g.Name; Count = $g.Count } }
    $script:TabsLoading = $true
    $ui.LstTabs.ItemsSource = $tabs
    $again = @($tabs | Where-Object { $_.Key -eq $script:Tab })[0]
    if (-not $again) { $script:Tab = ''; $again = $tabs[0] }
    $ui.LstTabs.SelectedItem = $again
    $ui.LstTabs.Visibility = if ($script:Items.Count) { 'Visible' } else { 'Collapsed' }
    $script:TabsLoading = $false
}

function Show-Items {
    $ui = $script:UI
    $view = [Windows.Data.CollectionViewSource]::GetDefaultView($script:Items)
    $view.SortDescriptions.Clear()
    $view.GroupDescriptions.Clear()
    if (-not $script:Tab) {
        # All: under a heading for each section, in order of their names.
        $view.GroupDescriptions.Add((New-Object Windows.Data.PropertyGroupDescription 'Group'))
        $view.SortDescriptions.Add((New-Object ComponentModel.SortDescription 'Group', 'Ascending'))
    }
    # A heading for each kind of image inside the tab (the folder under the tab's folder); loose images first, with no heading.
    $view.GroupDescriptions.Add((New-Object Windows.Data.PropertyGroupDescription 'Section'))
    $view.SortDescriptions.Add((New-Object ComponentModel.SortDescription 'Section', 'Ascending'))
    $view.SortDescriptions.Add((New-Object ComponentModel.SortDescription 'Path', 'Ascending'))
    $view.Refresh()
    $all = @($script:Items)
    $newer = @($all | Where-Object { $_.State -in 'Newer', 'NewRelease' }).Count
    $cur = @($all | Where-Object { $_.State -eq 'Current' }).Count
    $nc = @($all | Where-Object { $_.State -in 'Unknown', 'Error' }).Count
    $parts = @("$($all.Count) image$(if ($all.Count -ne 1) { 's' })")
    if ($newer) { $parts += "$newer with a newer release" }
    if ($cur) { $parts += "$cur up to date" }
    if ($nc) { $parts += "$nc not checked" }
    $ign = @($all | Where-Object { $_.Ignored }).Count
    if ($ign) { $parts += "$ign ignored" }
    $last = @($all | Where-Object { $_.CheckedOn } | Sort-Object CheckedOn -Descending)[0]
    if ($last) { $parts += "checked $([datetime]::Parse($last.CheckedOn, [Globalization.CultureInfo]::InvariantCulture).ToString('d MMM, HH:mm'))" }
    $ui.TxtSummary.Text = $parts -join '  ·  '
    $ui.TxtSummary.Foreground = Get-Brush $(if ($newer) { 'Warn' } else { 'Soft' })
    $ui.TxtNoItems.Visibility = if ($all.Count) { 'Collapsed' } else { 'Visible' }
    $ui.TxtNoItems.Text = if (Get-Folders) { 'No disc images (.iso) in these folders.' } else { 'No folders yet. Add folder... picks a folder of disc images.' }
    $ui.BtnDownloadAll.IsEnabled = [bool](@($all | Where-Object { $_.OfferKind -eq 'point' -and $_.Offer.Kind -ne 'uup' }).Count) -and -not $script:CheckJob
    Show-Detail
}
#endregion IMAGES

#region CHECK
# ---------------------------------------------------------------------------
#  Checking: one background job per kind of image, four at a time
# ---------------------------------------------------------------------------
function Start-Check {
    param([IucCore.Image[]]$Only, [switch]$OnlyNew)
    if ($script:CheckJob) { return }
    $list = if ($Only) { @($Only) } elseif ($OnlyNew) { @($script:Items | Where-Object { $_.Family -and -not $_.Ignored -and -not $_.CheckedOn }) } else { @($script:Items | Where-Object { $_.Family -and -not $_.Ignored }) }
    if (-not $list.Count) { if (-not $OnlyNew) { Set-Status 'Nothing to check.' }; return }
    $byFamily = @{}
    foreach ($it in $list) {
        if (-not $byFamily[$it.Family]) { $byFamily[$it.Family] = New-Object Collections.ArrayList }
        [void]$byFamily[$it.Family].Add([pscustomobject]@{ Path = $it.Path; Name = $it.FileName; Modified = $it.Modified })
        Set-State $it 'Checking' 'Checking...' 'Soft'
    }
    $cache = [hashtable]::Synchronized(@{})
    $sync = [hashtable]::Synchronized(@{ Done = 0; Stop = $false; Now = [hashtable]::Synchronized(@{}) })
    $pool = [RunspaceFactory]::CreateRunspacePool(1, 4); $pool.Open()
    $runs = @()
    foreach ($fam in $byFamily.Keys) {
        $ps = [PowerShell]::Create(); $ps.RunspacePool = $pool
        [void]$ps.AddScript({
            param($Sources, $Files, $Cache, $Sync)
            $script:IucWebCache = $Cache
            . $Sources
            foreach ($f in $Files) {
                if ($Sync.Stop) { break }
                $a = $null
                $Sync.Now[$f.Path] = $f.Name   # shown in the status line while its project is slow to answer
                try { $a = Find-IucUpdate -Name $f.Name -Modified $f.Modified }
                catch { $a = [pscustomobject]@{ State = 'Error'; Newest = ''; Note = "The check failed: $($_.Exception.Message)"; Page = ''; Point = $null; NewTrack = $null } }
                finally { $Sync.Now.Remove($f.Path) }
                $Sync.Done++
                [pscustomobject]@{ Path = $f.Path; Answer = $a }
            }
        }).AddArgument($script:SourcesPath).AddArgument(@($byFamily[$fam])).AddArgument($cache).AddArgument($sync)
        $runs += @{ PS = $ps; Async = $ps.BeginInvoke(); Done = $false }
    }
    $script:CheckJob = @{ Pool = $pool; Runs = $runs; Total = $list.Count; Sync = $sync }
    $ui = $script:UI
    $ui.WorkPanel.Visibility = 'Visible'; $ui.WorkBar.IsIndeterminate = $false; $ui.WorkBar.Maximum = $list.Count; $ui.WorkBar.Value = 0
    $ui.WorkLabel.Text = "Checking $($list.Count) image$(if ($list.Count -ne 1) { 's' })..."
    $ui.BtnCheck.IsEnabled = $false; $ui.BtnDownloadAll.IsEnabled = $false
    $script:CheckTimer.Start()
}

function Update-Check {
    $j = $script:CheckJob
    if (-not $j) { return }
    $ui = $script:UI
    foreach ($r in $j.Runs) {
        if ($r.Done -or -not $r.Async.IsCompleted) { continue }
        $r.Done = $true
        try {
            foreach ($res in @($r.PS.EndInvoke($r.Async))) {
                $it = @($script:Items | Where-Object { $_.Path -eq $res.Path })[0]
                if ($it) { Set-FromAnswer $it $res.Answer }
            }
        } catch { Write-AppLog "Check: $($_.Exception.Message)" } finally { $r.PS.Dispose() }
    }
    $done = [int]$j.Sync.Done
    $ui.WorkBar.Value = [Math]::Min($done, $j.Total)
    $label = "Checking: $done of $($j.Total) done"
    # When only a few are left, say which ones it is waiting for, so a slow project doesn't look like a hang.
    $now = @(try { $j.Sync.Now.Values | Sort-Object } catch { Write-Verbose 'list changed while reading' })
    if ($now.Count -and ($j.Total - $done) -le 4) { $label += "  ·  waiting for an answer about $($now -join ', ')" }
    $ui.WorkLabel.Text = $label
    if (@($j.Runs | Where-Object { -not $_.Done }).Count) { return }
    $script:CheckTimer.Stop()
    $script:CheckJob = $null
    $j.Pool.Close(); $j.Pool.Dispose()
    foreach ($it in @($script:Items | Where-Object { $_.State -eq 'Checking' })) { Set-State $it '' 'Not checked yet' 'Soft' }
    if (-not $script:DownloadJob) { $ui.WorkPanel.Visibility = 'Collapsed' }
    if ($script:Paused -and -not $script:DownloadJob) { Show-Paused }
    $ui.BtnCheck.IsEnabled = $true
    Save-Results
    Set-AllStates
    $newer = @($script:Items | Where-Object { $_.State -in 'Newer', 'NewRelease' }).Count
    $bad = @($script:Items | Where-Object { $_.State -eq 'Error' }).Count
    Write-AppLog "Checked $done image(s); $newer with a newer release, $bad couldn't be checked"
    $msg = if ($j.Sync.Stop) { "Stopped after $done of $($j.Total)." }
        elseif ($newer) { "$newer image$(if ($newer -ne 1) { 's have' } else { ' has' }) a newer release. Pick one and press Download, or Download all newer." }
        else { 'Checked: everything is up to date.' }
    if ($bad) { $msg += " $bad couldn't be checked (the project didn't answer)." }
    Set-Status $msg $(if ($newer -or $bad) { 'Warn' } else { 'Good' })
}
#endregion CHECK

#region DOWNLOAD
# ---------------------------------------------------------------------------
#  Downloading, one at a time (a queue)
# ---------------------------------------------------------------------------
$script:Queue = New-Object Collections.ArrayList
$script:Pausing = $false   # Pause pressed: the download stops, keeps its part and waits at the front of the queue
$script:PausedTotal = 0L
$script:Paused = $false    # downloads are paused (the first in the queue is the one that was coming in)

function Get-TargetFolder([IucCore.Image]$It) {
    <# A new version goes in a new folder beside the old one when the folders are named by version
       (Ubuntu\26.04 -> Ubuntu\26.10, Debian\13 -> Debian\14); everything else goes beside the old file. #>
    if ($It.OfferKind -eq 'new' -and $It.Offer.Track) {
        $leaf = Split-Path -Leaf $It.Folder
        if ($leaf -eq $It.Track -or ($leaf -match '^\d+$' -and $It.Track -like "$leaf*")) { return (Join-Path (Split-Path -Parent $It.Folder) $(if ($leaf -match '^\d+$' -and $It.Track -ne $leaf) { ($It.Offer.Track -split '\.')[0] } else { $It.Offer.Track })) }
    }
    return $It.Folder
}

function Show-SaveAs([IucCore.Image]$It) {
    <# Before a download: the name (the user's own naming, new version in), the folder and whether the old
       image goes to the Recycle Bin. Returns $null when cancelled. #>
    $o = $It.Offer
    $x = @"
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        SizeToContent="Height" Width="640" ResizeMode="NoResize" ShowInTaskbar="False" WindowStartupLocation="CenterOwner"
        FontFamily="Segoe UI" FontSize="14" Background="{Card}" Foreground="{Ink}">
  <Window.Resources>
STYLES
  </Window.Resources>
  <StackPanel Margin="22,18,22,16">
    <TextBlock x:Name="SHead" Style="{StaticResource Head}" FontSize="17" TextWrapping="Wrap"/>
    <TextBlock x:Name="SFrom" Foreground="{Soft}" TextWrapping="Wrap" Margin="0,6,0,0"/>
    <TextBlock Text="Save as" Style="{StaticResource Label}"/>
    <DockPanel>
      <Button x:Name="SNameClear" DockPanel.Dock="Right" Content="Clear" Style="{StaticResource Small}" Margin="8,0,0,0" ToolTip="Empty the name box"/>
      <TextBox x:Name="SName" Height="34"/>
    </DockPanel>
    <TextBlock Text="In the folder" Style="{StaticResource Label}"/>
    <DockPanel>
      <Button x:Name="SBrowse" DockPanel.Dock="Right" Content="Browse..." Style="{StaticResource Small}" Margin="8,0,0,0"/>
      <Button x:Name="SFolderClear" DockPanel.Dock="Right" Content="Clear" Style="{StaticResource Small}" Margin="8,0,0,0" ToolTip="Empty the folder box"/>
      <TextBox x:Name="SFolder" Height="34"/>
    </DockPanel>
    <TextBlock x:Name="SFolderNote" Foreground="{Soft}" FontSize="12.5" TextWrapping="Wrap" Margin="2,6,0,0"/>
    <CheckBox x:Name="SRecycle" Margin="0,14,0,0"/>
    <TextBlock x:Name="SCheck" Foreground="{Soft}" FontSize="12.5" TextWrapping="Wrap" Margin="0,12,0,0"/>
    <StackPanel Orientation="Horizontal" HorizontalAlignment="Right" Margin="0,18,0,0">
      <Button x:Name="SGo" Content="Download" Style="{StaticResource Accent}" MinWidth="110" IsDefault="True"/>
      <Button x:Name="SCancel" Content="Cancel" MinWidth="84" Margin="0" IsCancel="True"/>
    </StackPanel>
  </StackPanel>
</Window>
"@.Replace('STYLES', $script:Styles)
    $w = New-XamlWindow $x $script:Window
    $w.Title = 'Download'
    $name = $w.FindName('SName'); $folder = $w.FindName('SFolder'); $recycle = $w.FindName('SRecycle')
    $w.FindName('SHead').Text = "Download $($It.Label -replace [regex]::Escape($It.Version), $o.Version)"
    $w.FindName('SFrom').Text = "From $(([Uri]$o.Url).Host): $($o.Name)"
    $name.Text = $o.NewName
    $target = Get-TargetFolder $It
    $folder.Text = $target
    $w.FindName('SFolderNote').Text = if ($target -ne $It.Folder) { "A new folder beside $(Split-Path -Leaf $It.Folder), the way your folders are named by version. It's made if it isn't there." } else { 'The same folder as the old one.' }
    $recycle.Content = "Then move the old one ($($It.FileName)) to the Recycle Bin"
    $recycle.IsChecked = ($target -eq $It.Folder)
    $w.FindName('SCheck').Text = if ($o.Hash) { "Its $($o.Algo) checksum is checked as it downloads; a file that doesn't match is thrown away." }
        elseif ($o.Note -eq 'sha256 at download') { 'Its SHA-256 checksum is fetched and checked as it downloads.' }
        else { "$($o.Note)" }
    $w.FindName('SNameClear').Add_Click({ $name.Text = ''; [void]$name.Focus() })
    $w.FindName('SFolderClear').Add_Click({ $folder.Text = ''; [void]$folder.Focus() })
    $w.FindName('SBrowse').Add_Click({
        Add-Type -AssemblyName System.Windows.Forms
        $d = New-Object HomeTools.FolderDialog
        $d.Description = 'Where should the new image go?'
        if (Test-Path -LiteralPath $folder.Text) { $d.SelectedPath = $folder.Text }
        if ($d.ShowDialog() -eq 'OK') { $folder.Text = $d.SelectedPath }
    })
    $script:SaveAnswer = $null
    $w.FindName('SGo').Add_Click({
        $n = $name.Text.Trim(); $f = $folder.Text.Trim()
        if (-not $n -or $n.IndexOfAny([IO.Path]::GetInvalidFileNameChars()) -ge 0) { [void](Show-AppMessage 'Type a file name (without \ / : * ? " < > |).' -Owner $w); return }
        if (-not $f -or -not [IO.Path]::IsPathRooted($f)) { [void](Show-AppMessage 'Choose a folder for it.' -Owner $w); return }
        if ((Test-Path -LiteralPath (Join-Path $f $n)) -and (Join-Path $f $n) -ne $It.Path) {
            if (-not (Show-AppMessage "$n is already in that folder. Replace it?" 'Download' 'Replace' 'Cancel' -Owner $w)) { return }
        }
        $script:SaveAnswer = [pscustomobject]@{ Name = $n; Folder = $f; Recycle = [bool]$recycle.IsChecked }
        $w.Close()
    })
    $w.FindName('SCancel').Add_Click({ $w.Close() })
    $w.Add_ContentRendered({ [void]$name.Focus(); $name.SelectAll() })
    [void]$w.ShowDialog()
    return $script:SaveAnswer
}

function Update-QueueMarks {
    <# Marks the image downloading now and the ones waiting their turn, in order, so the list shows the queue. #>
    $j = $script:DownloadJob
    if ($j -and $j.Entry.Item) { Set-State $j.Entry.Item 'Downloading' 'Downloading now' 'Accent'; $j.Entry.Item.CanTick = $false }
    $n = 0
    $waiting = @($script:Queue)
    if ($script:Paused -and $waiting.Count) { Set-State $waiting[0].Item 'Paused' 'Paused' 'Warn'; $waiting[0].Item.CanTick = $false; $waiting = @($waiting | Select-Object -Skip 1) }
    foreach ($e in $waiting) { $n++; Set-State $e.Item 'Queued' "$(if ($n -eq 1) { 'Next in the queue' } else { "In the queue: $n" })" 'Soft'; $e.Item.CanTick = $false }
    Update-TickButton
    $ui = $script:UI
    if ($ui -and $ui.LstQueue) {
        $n = 0
        $rows = @()
        # The one coming in now (or paused) first, then the ones waiting, in order.
        $now = if ($j) { $j.Entry } elseif ($script:Paused -and $script:Queue.Count) { $script:Queue[0] } else { $null }
        if ($now) { $rows += [pscustomobject]@{ Key = ''; Pos = $(if ($j) { 'Now' } else { 'Paused' }); Name = $now.Name; Folder = $now.Folder; CanUp = $false; Waiting = $false } }
        foreach ($e in $waiting) { $n++; $rows += [pscustomobject]@{ Key = $e.Item.Path; Pos = "$n."; Name = $e.Name; Folder = $e.Folder; CanUp = ($n -gt 1); Waiting = $true } }
        $ui.LstQueue.ItemsSource = $rows
        $ui.QueueHead.Text = if ($waiting.Count) { "Download queue: $($waiting.Count) waiting, in this order" } else { 'Download queue: nothing else waiting. Download another, or tick some and Download ticked, to add to it.' }
        $ui.QueuePanel.Visibility = if ($script:DownloadJob -or $script:Paused) { 'Visible' } else { 'Collapsed' }
    }
}

function Show-Paused {
    $ui = $script:UI
    $e = $script:Queue[0]
    $part = Join-Path $e.Folder "$($e.Name).part"
    $have = if (Test-Path -LiteralPath $part) { (Get-Item -LiteralPath $part).Length } else { 0 }
    $ui.WorkPanel.Visibility = 'Visible'; $ui.WorkBar.IsIndeterminate = $false
    if ($script:PausedTotal -gt 0) { $ui.WorkBar.Maximum = 1000; $ui.WorkBar.Value = [Math]::Min(1000, [Math]::Floor(1000.0 * $have / $script:PausedTotal)) }
    $ui.WorkLabel.Text = "Paused: $($e.Name)$(if ($have -and $script:PausedTotal -gt 0) { ' ({0:N0} of {1:N0} MB)' -f ($have / 1MB), ($script:PausedTotal / 1MB) } elseif ($have) { ' ({0:N0} MB so far)' -f ($have / 1MB) })"
    $ui.BtnPauseWork.Content = 'Resume'; $ui.BtnPauseWork.Visibility = 'Visible'
    Set-Status 'Downloads paused. Resume carries on from where it got to; Stop empties the queue.'
}

function Switch-Pause {
    <# Pause: stop the download coming in (its part is kept) and hold the queue. Resume: carry on. #>
    if ($script:Paused) {
        $script:Paused = $false
        Set-Status 'Downloads carry on.'
        Start-NextDownload
        Set-AllStates
    } elseif ($script:DownloadJob) {
        $script:Pausing = $true
        $script:DownloadJob.Sync.Stop = $true
        $script:UI.WorkLabel.Text = 'Pausing...'
    }
}

function Edit-Queue([string]$Action, [string]$Key) {
    <# Move a waiting download up the queue, or take it out. #>
    $i = -1
    for ($k = 0; $k -lt $script:Queue.Count; $k++) { if ($script:Queue[$k].Item.Path -eq $Key) { $i = $k; break } }
    if ($i -lt 0) { return }
    $e = $script:Queue[$i]
    if ($Action -eq 'up' -and $i -gt 0) { $script:Queue.RemoveAt($i); $script:Queue.Insert($i - 1, $e) }
    elseif ($Action -eq 'rm') { $script:Queue.RemoveAt($i); Set-Status "Taken out of the queue: $($e.Name)." }
    Set-AllStates
}

function Add-Download([IucCore.Image]$It, $Answer) {
    [void]$script:Queue.Add([pscustomobject]@{ Item = $It; Offer = $It.Offer; Family = $It.Family; Name = $Answer.Name; Folder = $Answer.Folder; Recycle = $Answer.Recycle })
    if ($script:DownloadJob -or $script:Paused) {
        Set-Status "Added to the queue: $($Answer.Name). It starts when the download before it has finished$(if ($script:Paused) { ' (downloads are paused: Resume starts them again)' }) ($($script:Queue.Count) waiting)."
        Update-QueueMarks; Show-Detail
    }
    else { Start-NextDownload }
}

function Start-Download {
    $it = $script:UI.LstItems.SelectedItem
    if (-not $it -or -not $it.Offer) { return }
    if ($it.Offer.Kind -eq 'uup') { Show-UupDialog $it; return }
    if (@($script:Queue | Where-Object { $_.Item -eq $it }).Count -or ($script:DownloadJob -and $script:DownloadJob.Entry.Item -eq $it)) { Set-Status 'That one is already downloading or in the queue.'; return }
    $a = Show-SaveAs $it
    if ($a) { Add-Download $it $a }
}

function Update-TickButton {
    <# "Download ticked" shows how many are ticked, and is there only when some are. #>
    $ui = $script:UI
    if (-not $ui) { return }
    $n = @($script:Items | Where-Object { $_.Ticked -and $_.CanTick }).Count
    $ui.BtnDownloadTicked.Content = "Download ticked ($n)"
    $ui.BtnDownloadTicked.Visibility = if ($n) { 'Visible' } else { 'Collapsed' }
    $ui.BtnClearTicks.Visibility = $ui.BtnDownloadTicked.Visibility
}

$script:DownloadListXaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        SizeToContent="Height" Width="580" ResizeMode="NoResize" ShowInTaskbar="False" WindowStartupLocation="CenterOwner"
        FontFamily="Segoe UI" FontSize="14" Background="{Card}" Foreground="{Ink}">
  <Window.Resources>
STYLES
  </Window.Resources>
  <StackPanel Margin="22,18,22,16">
    <TextBlock x:Name="DlHead" TextWrapping="Wrap"/>
    <ScrollViewer MaxHeight="380" VerticalScrollBarVisibility="Auto" Margin="0,12,0,0">
      <ItemsControl x:Name="DlList">
        <ItemsControl.ItemTemplate><DataTemplate>
          <Border BorderBrush="{Line}" BorderThickness="0,0,0,1" Padding="0,8,6,8">
            <StackPanel>
              <TextBlock Text="{Binding Title}" FontWeight="SemiBold" TextTrimming="CharacterEllipsis"/>
              <TextBlock Text="{Binding Old}" Foreground="{Soft}" FontSize="13" TextTrimming="CharacterEllipsis" ToolTip="{Binding Old}" Margin="18,3,0,0"/>
              <DockPanel Margin="18,2,0,0">
                <TextBlock DockPanel.Dock="Left" Text="&#x2192;" Foreground="{Accent}" FontWeight="SemiBold" Margin="0,0,8,0"/>
                <TextBlock Text="{Binding New}" FontSize="13" TextTrimming="CharacterEllipsis" ToolTip="{Binding New}"/>
              </DockPanel>
              <TextBlock Text="{Binding Note}" Foreground="{Soft}" FontSize="12" FontStyle="Italic" Margin="18,3,0,0">
                <TextBlock.Style><Style TargetType="TextBlock"><Style.Triggers><DataTrigger Binding="{Binding Note}" Value=""><Setter Property="Visibility" Value="Collapsed"/></DataTrigger></Style.Triggers></Style></TextBlock.Style>
              </TextBlock>
            </StackPanel>
          </Border>
        </DataTemplate></ItemsControl.ItemTemplate>
      </ItemsControl>
    </ScrollViewer>
    <TextBlock x:Name="DlNote" Foreground="{Soft}" FontSize="13" TextWrapping="Wrap" Margin="0,12,0,0" Text="Each download is checksum checked. Replaced files go to the Recycle Bin."/>
    <StackPanel Orientation="Horizontal" HorizontalAlignment="Right" Margin="0,18,0,0">
      <Button x:Name="DlYes" Style="{StaticResource Accent}" MinWidth="110" IsDefault="True"/>
      <Button x:Name="DlNo" Content="Cancel" MinWidth="84" Margin="0" IsCancel="True"/>
    </StackPanel>
  </StackPanel>
</Window>
'@.Replace('STYLES', $script:Styles)

function Show-DownloadList {
    <# Asks before downloading several: one block per image (its name, the old file, an arrow and the new file),
       with "Download N" on the button. Returns $true to go ahead. #>
    param([Parameter(Mandatory)]$List, [string]$Title, [string]$Head)
    $w = New-XamlWindow $script:DownloadListXaml $script:Window
    $w.Title = $Title
    $w.FindName('DlHead').Text = $Head
    $n = 0
    $w.FindName('DlList').ItemsSource = @(foreach ($it in $List) {
        $n++
        $note = if ($it.OfferKind -eq 'new') { "New version: goes in $(Split-Path -Leaf (Get-TargetFolder $it)), and the old one is kept." } else { '' }
        [pscustomobject]@{ Title = "$n.  $($it.Label)"; Old = $it.FileName; New = $it.Offer.NewName; Note = $note }
    })
    $yes = $w.FindName('DlYes')
    $yes.Content = "Download $(@($List).Count)"
    $script:MsgAnswer = $false
    $yes.Add_Click({ $script:MsgAnswer = $true; $w.Close() })
    $w.FindName('DlNo').Add_Click({ $w.Close() })
    [void]$w.ShowDialog()
    return $script:MsgAnswer
}

function Start-DownloadTicked {
    <# The ticked images, one at a time in the order they're listed, with the usual names and folders.
       A newer release replaces the old one (to the Recycle Bin); a new version goes beside it and the old is kept. #>
    $view = [Windows.Data.CollectionViewSource]::GetDefaultView($script:Items)
    # In the order shown; ticked ones hidden by Find or Show come after.
    $seen = New-Object 'Collections.Generic.HashSet[string]'
    $list = @(foreach ($it in (@($view) + @($script:Items))) { if ($it.Ticked -and $it.CanTick -and $seen.Add($it.Path)) { $it } })
    if (-not $list.Count) { Set-Status 'Tick the images to download first.'; return }
    $head = "Download $(if ($list.Count -eq 1) { 'this image' } else { "these $($list.Count) images, one at a time, in this order" })?"
    if (-not (Show-DownloadList -List $list -Title 'Download ticked' -Head $head)) { return }
    foreach ($it in $list) {
        $it.Ticked = $false
        Add-Download $it ([pscustomobject]@{ Name = $it.Offer.NewName; Folder = (Get-TargetFolder $it); Recycle = ($it.OfferKind -eq 'point') })
    }
    Update-TickButton
}

function Start-DownloadAll {
    <# Every newer release of a version the user has (not new versions, not Windows), with the usual names. #>
    $list = @($script:Items | Where-Object { $_.OfferKind -eq 'point' -and $_.Offer.Kind -ne 'uup' } | Where-Object { $it = $_; -not @($script:Queue | Where-Object { $_.Item -eq $it }).Count })
    if (-not $list.Count) { Set-Status 'Nothing newer to download.'; return }
    $head = "Download the newer release of $(if ($list.Count -eq 1) { 'this image' } else { "these $($list.Count) images, one at a time" }), into the same folders?"
    if (-not (Show-DownloadList -List $list -Title 'Download all newer' -Head $head)) { return }
    foreach ($it in $list) { Add-Download $it ([pscustomobject]@{ Name = $it.Offer.NewName; Folder = $it.Folder; Recycle = $true }) }
}

function Start-NextDownload {
    if ($script:DownloadJob -or $script:Paused -or -not $script:Queue.Count) { return }
    $e = $script:Queue[0]; $script:Queue.RemoveAt(0)
    if (-not (Test-Path -LiteralPath $e.Folder)) { New-Item -ItemType Directory -Path $e.Folder -Force | Out-Null }
    $target = Join-Path $e.Folder $e.Name
    $sync = [hashtable]::Synchronized(@{ Done = 0L; Total = 0L; Stage = 'Starting'; Stop = $false })
    $ps = [PowerShell]::Create()
    [void]$ps.AddScript({
        param($Sources, $Offer, $Family, $Target, $Sync)
        . $Sources
        $Offer = Get-IucHashFor $Offer $Family
        Save-IucDownload -Url $Offer.Url -Target $Target -Hash $Offer.Hash -Algo $Offer.Algo -Sync $Sync
    }).AddArgument($script:SourcesPath).AddArgument($e.Offer).AddArgument($e.Family).AddArgument($target).AddArgument($sync)
    $script:DownloadJob = @{ PS = $ps; Async = $ps.BeginInvoke(); Entry = $e; Target = $target; Sync = $sync; Started = Get-Date; LastDone = 0L; LastTime = Get-Date; Speed = 0.0 }
    $ui = $script:UI
    $ui.WorkPanel.Visibility = 'Visible'; $ui.WorkBar.IsIndeterminate = $true
    $ui.WorkLabel.Text = "Downloading $($e.Name)..."
    $ui.BtnPauseWork.Content = 'Pause'; $ui.BtnPauseWork.Visibility = 'Visible'
    $script:DownloadTimer.Start()
    Update-QueueMarks
    Show-Detail
}

function Update-Download {
    $j = $script:DownloadJob
    if (-not $j) { return }
    $ui = $script:UI
    $s = $j.Sync
    if (-not $j.Async.IsCompleted) {
        $now = Get-Date
        $secs = ($now - $j.LastTime).TotalSeconds
        if ($secs -ge 1) { $j.Speed = 0.7 * $j.Speed + 0.3 * (($s.Done - $j.LastDone) / $secs); $j.LastDone = $s.Done; $j.LastTime = $now }
        $q = if ($script:Queue.Count) { "  ·  $($script:Queue.Count) more waiting" } else { '' }
        if ($s.Total -gt 0 -and $s.Stage -eq 'Downloading') {
            $ui.WorkBar.IsIndeterminate = $false; $ui.WorkBar.Maximum = 1000; $ui.WorkBar.Value = [Math]::Floor(1000.0 * $s.Done / $s.Total)
            $left = if ($j.Speed -gt 1000) { $sec = ($s.Total - $s.Done) / $j.Speed; if ($sec -ge 3600) { '{0}h {1}m left' -f [int][Math]::Floor($sec / 3600), [int](($sec % 3600) / 60) } elseif ($sec -ge 60) { '{0} min left' -f [int][Math]::Ceiling($sec / 60) } else { 'under a minute left' } } else { '' }
            $ui.WorkLabel.Text = ('Downloading {0}: {1:N0} of {2:N0} MB ({3:0}%)  ·  {4:N1} MB/s  {5}{6}' -f $j.Entry.Name, ($s.Done / 1MB), ($s.Total / 1MB), (100.0 * $s.Done / $s.Total), ($j.Speed / 1MB), $left, $q)
        } else { $ui.WorkBar.IsIndeterminate = $true; $ui.WorkLabel.Text = "$($s.Stage) $($j.Entry.Name)$q" }
        return
    }
    $script:DownloadTimer.Stop()
    $script:DownloadJob = $null
    $res = $null
    try { $res = @($j.PS.EndInvoke($j.Async))[-1] } catch { $res = [pscustomobject]@{ Ok = $false; Stopped = $false; Message = $_.Exception.Message } } finally { $j.PS.Dispose() }
    $e = $j.Entry
    if ($res -and $res.Ok) {
        Write-AppLog "Downloaded $($j.Target) from $($e.Offer.Url): $($res.Message)"
        if ($e.Recycle -and (Test-Path -LiteralPath $e.Item.Path) -and $e.Item.Path -ne $j.Target) {
            try { Add-Type -AssemblyName Microsoft.VisualBasic; [Microsoft.VisualBasic.FileIO.FileSystem]::DeleteFile($e.Item.Path, 'OnlyErrorDialogs', 'SendToRecycleBin'); Write-AppLog "Recycled $($e.Item.Path)" }
            catch { Write-AppLog "Couldn't recycle $($e.Item.Path): $($_.Exception.Message)" }
        }
        # The new file is the newest there is: remember it as checked and up to date.
        $script:Results[$j.Target] = [pscustomobject]@{ Path = $j.Target; Size = (Get-Item -LiteralPath $j.Target).Length; Checked = (Get-Date).ToString('s'); State = 'Current'; Newest = $e.Offer.Version; Note = ''; Page = ''; Point = $null; NewTrack = $null }
        $script:Results.Remove($e.Item.Path)
        Save-Results
        $script:LastDownloaded = $j.Target
        $script:LastStatus = "Downloaded $($e.Name). $($res.Message)"
        Set-Status "Downloaded $($e.Name). $($res.Message)" 'Good'
    } else {
        $msg = if ($res) { $res.Message } else { 'The download failed.' }
        Write-AppLog $(if ($res -and $res.Stopped -and $script:Pausing) { "Paused the download of $($e.Offer.Url)" } else { "Download of $($e.Offer.Url) failed: $msg" })
        if (-not ($res -and $res.Stopped)) { [void](Show-AppMessage "$($e.Name) wasn't downloaded.`n`n$msg") }
        if ($res -and $res.Stopped -and $script:Pausing) { $msg = 'Paused. Resume carries on from where it got to.' }
        Set-Status "$($e.Name): $msg" $(if ($res -and $res.Stopped) { 'Soft' } else { 'Bad' })
        if ($res -and $res.Stopped -and $script:Pausing) {
            # Paused: back to the front of the queue, to carry on from its part when Resume is pressed.
            $script:Pausing = $false; $script:Paused = $true
            $script:PausedTotal = [long]$j.Sync.Total
            $script:Queue.Insert(0, $e)
            Show-Paused
            Set-AllStates
            return
        }
        if ($res -and $res.Stopped) { $script:Queue.Clear() }
        Set-AllStates
    }
    if ($script:Queue.Count) { Start-NextDownload; return }
    $ui.QueuePanel.Visibility = 'Collapsed'; $ui.BtnPauseWork.Visibility = 'Collapsed'
    $ui.WorkPanel.Visibility = 'Collapsed'; $ui.WorkBar.IsIndeterminate = $false
    Read-Images {
        if ($script:LastDownloaded) { $n = @($script:Items | Where-Object { $_.Path -eq $script:LastDownloaded })[0]; if ($n) { $script:UI.LstItems.SelectedItem = $n }; $script:LastDownloaded = $null }
        if ($script:LastStatus) { Set-Status $script:LastStatus 'Good'; $script:LastStatus = $null }
    }
}
#endregion DOWNLOAD

#region UUP
# ---------------------------------------------------------------------------
#  Windows: an up-to-date ISO made with UUP dump
# ---------------------------------------------------------------------------
function Show-UupDialog([IucCore.Image]$It) {
    if ($script:UupJob) { [void](Show-AppMessage 'A Windows ISO is already being made. Wait for it to finish first.'); return }
    $o = $It.Offer
    $x = @"
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        SizeToContent="Height" Width="660" ResizeMode="NoResize" ShowInTaskbar="False" WindowStartupLocation="CenterOwner"
        FontFamily="Segoe UI" FontSize="14" Background="{Card}" Foreground="{Ink}">
  <Window.Resources>
STYLES
  </Window.Resources>
  <StackPanel Margin="22,18,22,16">
    <TextBlock x:Name="UHead" Style="{StaticResource Head}" FontSize="17" TextWrapping="Wrap"/>
    <TextBlock Foreground="{Soft}" TextWrapping="Wrap" Margin="0,6,0,0" LineHeight="20"
               Text="UUP dump (a free, third-party service) gets Microsoft's own update files from Windows Update and builds an ISO from them. A window opens that downloads the files and builds the ISO: it asks for administrator rights, needs about 20 GB free on the drive below, and takes from 20 minutes to an hour or so."/>
    <TextBlock Text="Language" Style="{StaticResource Label}"/>
    <ComboBox x:Name="ULang" DisplayMemberPath="Name"/>
    <TextBlock Text="Editions" Style="{StaticResource Label}"/>
    <WrapPanel x:Name="UEditions"/>
    <TextBlock x:Name="UEdNote" Foreground="{Soft}" FontSize="12.5" Margin="2,4,0,0"/>
    <TextBlock Text="Save as" Style="{StaticResource Label}"/>
    <DockPanel>
      <Button x:Name="UNameClear" DockPanel.Dock="Right" Content="Clear" Style="{StaticResource Small}" Margin="8,0,0,0" ToolTip="Empty the name box"/>
      <TextBox x:Name="UName" Height="34"/>
    </DockPanel>
    <TextBlock Text="Work folder (UUP dump's files; deleted when the ISO is made)" Style="{StaticResource Label}"/>
    <DockPanel>
      <Button x:Name="UBrowse" DockPanel.Dock="Right" Content="Browse..." Style="{StaticResource Small}" Margin="8,0,0,0"/>
      <Button x:Name="UWorkClear" DockPanel.Dock="Right" Content="Clear" Style="{StaticResource Small}" Margin="8,0,0,0" ToolTip="Empty the folder box"/>
      <TextBox x:Name="UWork" Height="34"/>
    </DockPanel>
    <CheckBox x:Name="URecycle" Margin="0,14,0,0"/>
    <TextBlock x:Name="UInfo" Foreground="{Soft}" FontSize="12.5" TextWrapping="Wrap" Margin="0,12,0,0"/>
    <StackPanel Orientation="Horizontal" HorizontalAlignment="Right" Margin="0,18,0,0">
      <Button x:Name="UPage" Content="Open on UUP dump" Style="{StaticResource Small}" Margin="0,0,24,0"/>
      <Button x:Name="UGo" Content="Make the ISO" Style="{StaticResource Accent}" MinWidth="120" IsDefault="True" IsEnabled="False"/>
      <Button x:Name="UCancel" Content="Cancel" MinWidth="84" Margin="0" IsCancel="True"/>
    </StackPanel>
  </StackPanel>
</Window>
"@.Replace('STYLES', $script:Styles)
    $w = New-XamlWindow $x $script:Window
    $w.Title = 'Make ISO with UUP dump'
    $lang = $w.FindName('ULang'); $eds = $w.FindName('UEditions'); $name = $w.FindName('UName'); $work = $w.FindName('UWork'); $info = $w.FindName('UInfo'); $go = $w.FindName('UGo')
    $w.FindName('UHead').Text = "Make $($o.NewName -replace '\.iso$', '')"
    $name.Text = $o.NewName
    $work.Text = Join-Path $It.Folder 'UUP dump work'
    $recycle = $w.FindName('URecycle'); $recycle.Content = "Then move the old one ($($It.FileName)) to the Recycle Bin"; $recycle.IsChecked = $true
    $w.FindName('UNameClear').Add_Click({ $name.Text = ''; [void]$name.Focus() })
    $w.FindName('UWorkClear').Add_Click({ $work.Text = ''; [void]$work.Focus() })
    $w.FindName('UBrowse').Add_Click({
        Add-Type -AssemblyName System.Windows.Forms
        $d = New-Object HomeTools.FolderDialog
        $d.Description = 'A folder on a drive with about 20 GB free, for UUP dump''s files.'
        if ($d.ShowDialog() -eq 'OK') { $work.Text = Join-Path $d.SelectedPath 'UUP dump work' }
    })
    $w.FindName('UPage').Add_Click({ Start-Process $o.Page })
    $loadEditions = {
        $eds.Children.Clear(); $go.IsEnabled = $false
        $l = $lang.SelectedItem
        if (-not $l) { return }
        $w.Cursor = [Windows.Input.Cursors]::Wait
        try {
            $want = @("$($script:Settings.UupEditions)" -split ';' | Where-Object { $_ })
            foreach ($e in @(Get-IucUupEditions $o.Url $l.Code)) {
                $cb = New-Object Windows.Controls.CheckBox
                $cb.Content = $e.Name; $cb.Tag = $e.Code; $cb.Margin = '0,6,18,0'; $cb.IsChecked = ($want -contains $e.Code)
                $cb.Add_Click({ $go.IsEnabled = [bool](@($eds.Children | Where-Object { $_.IsChecked }).Count) })
                [void]$eds.Children.Add($cb)
            }
            $go.IsEnabled = [bool](@($eds.Children | Where-Object { $_.IsChecked }).Count)
            $w.FindName('UEdNote').Text = if ($eds.Children.Count) { 'Each edition you tick is in the one ISO; Windows Setup asks which to install.' } else { 'No editions found for this language.' }
        } finally { $w.Cursor = $null }
    }
    $lang.Add_SelectionChanged($loadEditions)
    $w.Add_ContentRendered({
        $w.Cursor = [Windows.Input.Cursors]::Wait
        try {
            $langs = @(Get-IucUupLanguages $o.Url)
            if (-not $langs.Count) { $info.Text = 'UUP dump didn''t answer. It may be busy: try again in a few minutes.'; return }
            $lang.ItemsSource = $langs
            $pref = if ($script:Settings.UupLang) { $script:Settings.UupLang } else { (Get-Culture).Name.ToLowerInvariant() }
            $pick = @($langs | Where-Object { $_.Code -eq $pref })[0]
            if (-not $pick) { $pick = @($langs | Where-Object { $_.Code -eq 'en-us' })[0] }
            $lang.SelectedItem = $pick
            $info.Text = "Build $($o.Version) from Windows Update ($($o.Note))."
        } finally { $w.Cursor = $null }
    })
    $script:UupAnswer = $null
    $go.Add_Click({
        $n = $name.Text.Trim(); $wk = $work.Text.Trim()
        if (-not $n -or $n.IndexOfAny([IO.Path]::GetInvalidFileNameChars()) -ge 0) { [void](Show-AppMessage 'Type a file name (without \ / : * ? " < > |).' -Owner $w); return }
        if (-not $wk -or -not [IO.Path]::IsPathRooted($wk)) { [void](Show-AppMessage 'Choose a work folder.' -Owner $w); return }
        if ((Test-Path -LiteralPath $wk) -and @(Get-ChildItem -LiteralPath $wk -Force -ErrorAction SilentlyContinue).Count) {
            if (-not (Show-AppMessage "$wk isn't empty (an earlier build, perhaps). Use it anyway? UUP dump carries on with files already there." 'Work folder' 'Use it' 'Cancel' -Owner $w)) { return }
        }
        $free = 0; try { $free = (New-Object IO.DriveInfo ([IO.Path]::GetPathRoot($wk))).AvailableFreeSpace } catch { $free = 0 }
        if ($free -gt 0 -and $free -lt 20GB) { if (-not (Show-AppMessage ("That drive has {0:N1} GB free; about 20 GB is needed. Go on anyway?" -f ($free / 1GB)) 'Space' 'Go on' 'Cancel' -Owner $w)) { return } }
        $edList = @($eds.Children | Where-Object { $_.IsChecked } | ForEach-Object { [string]$_.Tag })
        $script:UupAnswer = [pscustomobject]@{ Lang = $lang.SelectedItem.Code; Editions = $edList; Name = $n; Work = $wk; Recycle = [bool]$recycle.IsChecked }
        $w.Close()
    })
    $w.FindName('UCancel').Add_Click({ $w.Close() })
    [void]$w.ShowDialog()
    $a = $script:UupAnswer
    if (-not $a) { return }
    $script:Settings.UupLang = $a.Lang; $script:Settings.UupEditions = ($a.Editions -join ';'); Save-AppSetting
    Start-Uup $It $a
}

function Start-Uup([IucCore.Image]$It, $A) {
    $ui = $script:UI
    Set-Status 'Getting the UUP dump package...'
    $window = $script:Window
    $window.Cursor = [Windows.Input.Cursors]::Wait
    try { [void](New-IucUupPackage -Id $It.Offer.Url -Lang $A.Lang -Editions $A.Editions -Folder $A.Work) }
    catch { Write-AppLog "UUP package: $($_.Exception.Message)"; [void](Show-AppMessage "The UUP dump package couldn't be got.`n`n$($_.Exception.Message)"); Set-Status 'UUP dump: not started.' 'Bad'; return }
    finally { $window.Cursor = $null }
    $cmd = Join-Path $A.Work 'uup_download_windows.cmd'
    if (-not (Test-Path -LiteralPath $cmd)) { [void](Show-AppMessage "The UUP dump package didn't have its download script ($cmd)."); return }
    Start-Process -FilePath (Join-Path $env:SystemRoot 'System32\cmd.exe') -ArgumentList '/c', "`"$cmd`"" -WorkingDirectory $A.Work
    Write-AppLog "UUP dump started for $($It.Offer.Version) ($($A.Lang), $($A.Editions -join ';')) in $($A.Work)"
    $script:UupJob = @{ Item = $It; Answer = $A; Started = Get-Date; Seen = @{} }
    $ui.UupPanel.Visibility = 'Visible'
    $ui.UupLabel.Text = "Making $($A.Name): the UUP dump window is downloading Windows' files and building the ISO. This can take an hour; the app picks the ISO up when it's ready."
    $script:UupTimer.Start()
    Set-Status 'UUP dump is making the Windows ISO in its own window.'
}

function Update-Uup {
    <# Watches the work folder for the finished ISO (its size stays the same and nothing is writing to it). #>
    $j = $script:UupJob
    if (-not $j) { return }
    $iso = @(Get-ChildItem -LiteralPath $j.Answer.Work -Filter '*.iso' -File -ErrorAction SilentlyContinue | Sort-Object LastWriteTime -Descending)[0]
    $mins = [int]((Get-Date) - $j.Started).TotalMinutes
    $script:UI.UupTime.Text = "Started $mins minute$(if ($mins -ne 1) { 's' }) ago."
    if (-not $iso) { return }
    $key = $iso.FullName
    $prev = $j.Seen[$key]
    $j.Seen[$key] = $iso.Length
    if ($null -eq $prev -or $prev -ne $iso.Length) { return }
    try { $fs = [IO.File]::Open($iso.FullName, 'Open', 'Read', 'None'); $fs.Dispose() } catch { return }   # still being written
    $script:UupTimer.Stop()
    $script:UupJob = $null
    $script:UI.UupPanel.Visibility = 'Collapsed'
    $target = Join-Path $j.Item.Folder $j.Answer.Name
    try {
        if (Test-Path -LiteralPath $target) { Add-Type -AssemblyName Microsoft.VisualBasic; [Microsoft.VisualBasic.FileIO.FileSystem]::DeleteFile($target, 'OnlyErrorDialogs', 'SendToRecycleBin') }
        Move-Item -LiteralPath $iso.FullName -Destination $target -ErrorAction Stop
    } catch { [void](Show-AppMessage "The ISO was made ($($iso.FullName)) but couldn't be moved: $($_.Exception.Message)"); return }
    Write-AppLog "UUP dump made $target"
    if ($j.Answer.Recycle -and (Test-Path -LiteralPath $j.Item.Path) -and $j.Item.Path -ne $target) {
        try { Add-Type -AssemblyName Microsoft.VisualBasic; [Microsoft.VisualBasic.FileIO.FileSystem]::DeleteFile($j.Item.Path, 'OnlyErrorDialogs', 'SendToRecycleBin') } catch { Write-AppLog "Couldn't recycle $($j.Item.Path): $($_.Exception.Message)" }
    }
    try { Remove-Item -LiteralPath $j.Answer.Work -Recurse -Force -ErrorAction Stop } catch { Write-AppLog "Work folder left: $($j.Answer.Work)" }
    $script:Results[$target] = [pscustomobject]@{ Path = $target; Size = (Get-Item -LiteralPath $target).Length; Checked = (Get-Date).ToString('s'); State = 'Current'; Newest = $j.Item.Offer.Version; Note = ''; Page = ''; Point = $null; NewTrack = $null }
    Save-Results
    Set-Status "Made $($j.Answer.Name) with UUP dump." 'Good'
    Read-Images
}

function Stop-Uup {
    $j = $script:UupJob
    if (-not $j) { return }
    if (-not (Show-AppMessage "Stop watching for the ISO? Close the UUP dump window yourself to stop it building. The work folder ($($j.Answer.Work)) is left as it is." 'Stop' 'Stop watching' 'Keep watching')) { return }
    $script:UupTimer.Stop(); $script:UupJob = $null
    $script:UI.UupPanel.Visibility = 'Collapsed'
    Set-Status 'Stopped watching for the Windows ISO.'
}
#endregion UUP

#region DETAIL
function Show-Detail {
    $ui = $script:UI
    $it = $ui.LstItems.SelectedItem
    $ui.DetailPanel.Visibility = if ($it) { 'Visible' } else { 'Collapsed' }
    $ui.TxtPick.Visibility = if ($it) { 'Collapsed' } else { 'Visible' }
    if (-not $it) { return }
    $ui.DetailPanel.DataContext = $null; $ui.DetailPanel.DataContext = $it
    $ui.TxtFacts.Text = "$($it.Info)$(if ($it.CheckedOn) { "`nChecked $([datetime]::Parse($it.CheckedOn, [Globalization.CultureInfo]::InvariantCulture).ToString('d MMM yyyy, HH:mm'))" })"
    $o = $it.Offer
    $lines = @()
    if ($o) {
        $lines += $(if ($it.OfferKind -eq 'new') { "New version: $($o.Version)" } else { "Newer release: $($o.Version)" })
        if ($o.Kind -eq 'uup') { $lines += "$($o.Note)" } else { $lines += "File: $($o.Name)" }
        $lines += "Saved as: $($o.NewName)"
        if ($it.OfferKind -eq 'new') { $tf = Get-TargetFolder $it; if ($tf -ne $it.Folder) { $lines += "In: $tf" } }
        $lines += $(if ($o.Kind -eq 'uup') { 'Made with UUP dump from Windows Update files.' } elseif ($o.Hash) { "Checked with its $($o.Algo) checksum." } elseif ($o.Note -eq 'sha256 at download') { 'Checked with its SHA-256 checksum.' } else { $o.Note })
        if ($it.OfferKind -eq 'point' -and $it.NewTrack) { $lines += "Also out: $($it.NewTrack.Version), a new version (Get $($it.NewTrack.Track) downloads that instead)." }
    } elseif ($it.State -eq 'Current' -and $it.Newest) { $lines += "Newest: $($it.Newest)" }
    if ($it.Note -and -not ($o -and $o.Kind -eq 'uup')) { $lines += $it.Note }
    if (-not $it.Family -and -not $it.Note) { $lines += 'Not a download this app knows, so it isn''t checked.' }
    if ($it.Ignored) { $lines = @("You've chosen to ignore this one, so it isn't checked or downloaded. Stop ignoring checks it again.") }
    $ui.TxtOffer.Text = ($lines | Where-Object { $_ }) -join "`n"
    $busy = $script:DownloadJob -and $script:DownloadJob.Entry.Item -eq $it
    $queued = [bool]@($script:Queue | Where-Object { $_.Item -eq $it }).Count
    $ui.BtnDownload.Visibility = if ($o) { 'Visible' } else { 'Collapsed' }
    $ui.BtnDownload.IsEnabled = -not $busy -and -not $queued
    $ui.BtnDownload.Content = if ($busy) { 'Downloading now' } elseif ($queued) { 'In the queue' } elseif ($o -and $o.Kind -eq 'uup') { 'Make ISO with UUP dump...' } elseif ($o) { "Download $($o.Version)" } else { 'Download' }
    $ui.BtnNewTrack.Visibility = if ($it.OfferKind -eq 'point' -and $it.NewTrack -and $it.NewTrack.Kind -ne 'uup') { 'Visible' } else { 'Collapsed' }
    if ($it.NewTrack) { $ui.BtnNewTrack.Content = "Get $($it.NewTrack.Track)" }
    $page = if ($o -and $o.Page) { $o.Page } elseif ($it.Result -and $it.Result.Page) { $it.Result.Page } else { '' }
    $ui.BtnPage.IsEnabled = [bool]$page; $ui.BtnPage.Tag = $page
    $ui.BtnCheckOne.IsEnabled = [bool]$it.Family -and -not $script:CheckJob -and -not $it.Ignored
    $ui.BtnIgnore.Content = if ($it.Ignored) { 'Stop ignoring' } else { 'Ignore' }
    $ui.BtnIgnore.ToolTip = if ($it.Ignored) { 'Check this image again from now on' } else { 'Leave this image out of checks and downloads (such as an old version you want to keep as it is)' }
}

function Switch-Ignore {
    <# Ignore the picked image (left out of Check now and Download all newer), or stop ignoring it. Kept in settings by its path. #>
    $it = $script:UI.LstItems.SelectedItem
    if (-not $it) { return }
    $it.Ignored = -not $it.Ignored
    $script:Settings.Ignored = @(@($script:Settings.Ignored) | Where-Object { $_ -and $_ -ne $it.Path })
    if ($it.Ignored) { $script:Settings.Ignored += $it.Path }
    Save-AppSetting
    Set-AllStates
    $script:UI.LstItems.SelectedItem = $it
    Set-Status $(if ($it.Ignored) { "Ignoring $($it.FileName): it isn't checked or downloaded. Stop ignoring brings it back." } else { "$($it.FileName) is checked again from now on." })
}
#endregion DETAIL


# ---------------------------------------------------------------------------
#  Main window
# ---------------------------------------------------------------------------
$mainXaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Width="1280" Height="780" MinWidth="980" MinHeight="560" WindowStartupLocation="CenterScreen"
        FontFamily="Segoe UI" FontSize="14" Background="{Page}" Foreground="{Ink}">
  <Window.Resources>
STYLES
  </Window.Resources>
  <DockPanel x:Name="Root">
    <Border DockPanel.Dock="Top" Background="{Card}" BorderBrush="{Line}" BorderThickness="0,0,0,1" Padding="18,12">
      <DockPanel>
        <StackPanel DockPanel.Dock="Right" Orientation="Horizontal" VerticalAlignment="Center">
          <Button x:Name="BtnRescan" Content="Look again" ToolTip="Read the folders again"/>
          <Button x:Name="BtnClearTicks" Content="Untick all" Visibility="Collapsed" ToolTip="Take the ticks off"/>
          <Button x:Name="BtnDownloadTicked" Content="Download ticked" Style="{StaticResource Accent}" Visibility="Collapsed" ToolTip="Download the ticked images one at a time, in the order they're listed"/>
          <Button x:Name="BtnDownloadAll" Content="Download all newer" ToolTip="Download the newer release of every image that has one, one at a time"/>
          <Button x:Name="BtnCheck" Style="{StaticResource Accent}" Margin="0" ToolTip="Check every image against its project's release list">
            <StackPanel Orientation="Horizontal"><TextBlock Text="&#xE72C;" FontFamily="Segoe MDL2 Assets" VerticalAlignment="Center" Margin="0,0,8,0"/><TextBlock Text="Check now"/></StackPanel>
          </Button>
        </StackPanel>
        <DockPanel>
          <Image x:Name="ImgLogo" DockPanel.Dock="Left" Width="34" Height="34" Margin="0,0,12,0" RenderOptions.BitmapScalingMode="HighQuality"/>
          <StackPanel VerticalAlignment="Center">
            <TextBlock Text="ISO Update Checker" FontSize="20" FontWeight="SemiBold"/>
            <TextBlock x:Name="TxtSummary" Foreground="{Soft}" FontSize="12" TextWrapping="Wrap" Margin="0,0,12,0"/>
          </StackPanel>
        </DockPanel>
      </DockPanel>
    </Border>
    <Border DockPanel.Dock="Bottom" Background="{Card}" BorderBrush="{Line}" BorderThickness="0,1,0,0" Padding="18,10">
      <DockPanel VerticalAlignment="Center">
        <StackPanel DockPanel.Dock="Right" Orientation="Horizontal" VerticalAlignment="Center">
          <Button x:Name="BtnLook" Style="{StaticResource Small}"/>
          <Button x:Name="BtnHelp" Content="Help" ToolTip="Help (F1)" Style="{StaticResource Small}"/>
          <Button x:Name="BtnAbout" Content="About" Style="{StaticResource Small}" Margin="0"/>
        </StackPanel>
        <TextBlock x:Name="TxtStatus" VerticalAlignment="Center" TextWrapping="Wrap" Foreground="{Soft}" Margin="0,0,16,0"/>
      </DockPanel>
    </Border>
    <Grid Margin="16,14,16,14">
      <Grid.ColumnDefinitions><ColumnDefinition Width="240"/><ColumnDefinition Width="14"/><ColumnDefinition Width="*"/><ColumnDefinition Width="14"/><ColumnDefinition Width="370"/></Grid.ColumnDefinitions>

      <!-- Folders -->
      <Border Style="{StaticResource Card}">
        <DockPanel Margin="12">
          <TextBlock DockPanel.Dock="Top" Text="Folders" Style="{StaticResource Head}" Margin="4,2,0,8"/>
          <WrapPanel DockPanel.Dock="Bottom" Margin="0,8,0,0">
            <Button x:Name="BtnAddFolder" Content="Add folder..." Style="{StaticResource Small}" Margin="0,0,6,6"/>
            <Button x:Name="BtnRemoveFolder" Content="Remove folder" Style="{StaticResource Small}" Margin="0,0,0,6"/>
          </WrapPanel>
          <Grid>
            <TextBlock x:Name="TxtNoFolders" Text="No folders yet." Foreground="{Soft}" Margin="6,6"/>
            <ListBox x:Name="LstFolders" BorderThickness="0" Background="Transparent" ScrollViewer.HorizontalScrollBarVisibility="Disabled">
              <ListBox.ItemTemplate><DataTemplate>
                <StackPanel ToolTip="{Binding Path}">
                  <TextBlock Text="{Binding Name}" FontWeight="SemiBold" TextTrimming="CharacterEllipsis"/>
                  <TextBlock Text="{Binding Info}" Foreground="{Binding InfoBrush}" FontSize="12" TextTrimming="CharacterEllipsis"/>
                </StackPanel>
              </DataTemplate></ListBox.ItemTemplate>
            </ListBox>
          </Grid>
        </DockPanel>
      </Border>

      <!-- Images -->
      <DockPanel Grid.Column="2">
        <ListBox x:Name="LstTabs" DockPanel.Dock="Top" BorderThickness="0" Background="Transparent" Margin="0,0,0,8" ScrollViewer.HorizontalScrollBarVisibility="Disabled" Visibility="Collapsed">
          <ListBox.ItemsPanel><ItemsPanelTemplate><WrapPanel/></ItemsPanelTemplate></ListBox.ItemsPanel>
          <ListBox.ItemContainerStyle>
            <Style TargetType="ListBoxItem">
              <Setter Property="Cursor" Value="Hand"/><Setter Property="Foreground" Value="{Ink}"/><Setter Property="FontSize" Value="14"/>
              <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="ListBoxItem">
                <Border x:Name="P" Background="Transparent" CornerRadius="6" Padding="8,5,8,3" Margin="0,0,2,4">
                  <StackPanel>
                    <ContentPresenter Margin="0,0,0,4"/>
                    <Border x:Name="U" Height="3" CornerRadius="2" Background="Transparent"/>
                  </StackPanel>
                </Border>
                <ControlTemplate.Triggers>
                  <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="P" Property="Background" Value="{Hover}"/></Trigger>
                  <Trigger Property="IsSelected" Value="True"><Setter Property="FontWeight" Value="SemiBold"/><Setter TargetName="U" Property="Background" Value="{Accent}"/><Setter TargetName="P" Property="Background" Value="{Card}"/></Trigger>
                </ControlTemplate.Triggers>
              </ControlTemplate></Setter.Value></Setter>
            </Style>
          </ListBox.ItemContainerStyle>
          <ListBox.ItemTemplate><DataTemplate>
            <StackPanel Orientation="Horizontal">
              <TextBlock Text="{Binding Name}"/>
              <TextBlock Text="{Binding Count}" FontSize="12" FontWeight="Normal" Foreground="{Ink}" Opacity="0.7" VerticalAlignment="Center" Margin="6,1,0,0"/>
            </StackPanel>
          </DataTemplate></ListBox.ItemTemplate>
        </ListBox>
        <DockPanel DockPanel.Dock="Top" Margin="0,0,0,10">
          <StackPanel DockPanel.Dock="Right" Orientation="Horizontal" VerticalAlignment="Center">
            <TextBlock Text="Show" Foreground="{Soft}" VerticalAlignment="Center" Margin="12,0,8,0"/>
            <ComboBox x:Name="CmbShow" Width="150" Margin="0" SelectedIndex="0">
              <ComboBoxItem Content="All"/><ComboBoxItem Content="Newer"/><ComboBoxItem Content="Up to date"/><ComboBoxItem Content="Not checked"/><ComboBoxItem Content="Wrong folder?"/><ComboBoxItem Content="Ignored"/>
            </ComboBox>
          </StackPanel>
          <Button x:Name="BtnClearFind" DockPanel.Dock="Right" Content="Clear" Style="{StaticResource Small}" Margin="8,0,0,0" VerticalAlignment="Center" IsEnabled="False" ToolTip="Empty the find box"/>
          <Grid>
            <TextBox x:Name="TxtFind" Height="32" ToolTip="Show only images with these words"/>
            <StackPanel x:Name="TxtFindHint" Orientation="Horizontal" Margin="11,0,0,0" VerticalAlignment="Center" IsHitTestVisible="False">
              <TextBlock Text="&#xE721;" FontFamily="Segoe MDL2 Assets" FontSize="12" Foreground="{Soft}" VerticalAlignment="Center" Margin="0,1,8,0"/>
              <TextBlock Text="Find an image" Foreground="{Soft}" VerticalAlignment="Center"/>
            </StackPanel>
          </Grid>
        </DockPanel>
        <Border x:Name="UupPanel" DockPanel.Dock="Top" Style="{StaticResource Card}" Padding="14,10" Margin="0,0,0,10" Visibility="Collapsed">
          <DockPanel>
            <Button x:Name="BtnStopUup" DockPanel.Dock="Right" Content="Stop watching" Style="{StaticResource Small}" Margin="14,0,0,0" VerticalAlignment="Center"/>
            <StackPanel VerticalAlignment="Center">
              <TextBlock x:Name="UupLabel" FontWeight="SemiBold" TextWrapping="Wrap"/>
              <TextBlock x:Name="UupTime" Foreground="{Soft}" FontSize="12" Margin="0,4,0,0"/>
            </StackPanel>
          </DockPanel>
        </Border>
        <Border x:Name="WorkPanel" DockPanel.Dock="Top" Style="{StaticResource Card}" Padding="14,10" Margin="0,0,0,10" Visibility="Collapsed">
          <DockPanel>
            <Button x:Name="BtnStopWork" DockPanel.Dock="Right" Content="Stop" Style="{StaticResource Small}" Margin="6,0,0,0" VerticalAlignment="Top"/>
            <Button x:Name="BtnPauseWork" DockPanel.Dock="Right" Content="Pause" Style="{StaticResource Small}" Margin="14,0,0,0" VerticalAlignment="Top" Visibility="Collapsed" ToolTip="Pause the downloads; Resume carries on from where they got to"/>
            <StackPanel VerticalAlignment="Center">
              <TextBlock x:Name="WorkLabel" FontWeight="SemiBold" TextTrimming="CharacterEllipsis"/>
              <ProgressBar x:Name="WorkBar" Height="8" Margin="0,8,0,0" Foreground="{Accent}" Background="{Band}" BorderThickness="0"/>
              <StackPanel x:Name="QueuePanel" Margin="0,10,0,0" Visibility="Collapsed">
                <TextBlock x:Name="QueueHead" Foreground="{Soft}" FontSize="12" Margin="0,0,0,4" TextWrapping="Wrap"/>
                <ScrollViewer MaxHeight="150" VerticalScrollBarVisibility="Auto">
                  <ItemsControl x:Name="LstQueue">
                    <ItemsControl.ItemTemplate><DataTemplate>
                      <DockPanel Margin="0,2">
                        <Button DockPanel.Dock="Right" Uid="rm" Tag="{Binding Key}" Style="{StaticResource Small}" Padding="6,2" Margin="4,0,0,0" ToolTip="Take this one out of the queue">
                          <Button.Visibility><Binding Path="Waiting"><Binding.Converter><BooleanToVisibilityConverter/></Binding.Converter></Binding></Button.Visibility>
                          <TextBlock Text="&#xE711;" FontFamily="Segoe MDL2 Assets" FontSize="11"/>
                        </Button>
                        <Button DockPanel.Dock="Right" Uid="up" Tag="{Binding Key}" Style="{StaticResource Small}" Padding="6,2" Margin="4,0,0,0" ToolTip="Move up the queue" IsEnabled="{Binding CanUp}">
                          <Button.Visibility><Binding Path="Waiting"><Binding.Converter><BooleanToVisibilityConverter/></Binding.Converter></Binding></Button.Visibility>
                          <TextBlock Text="&#xE74A;" FontFamily="Segoe MDL2 Assets" FontSize="11"/>
                        </Button>
                        <TextBlock Text="{Binding Pos}" Foreground="{Soft}" Width="48" VerticalAlignment="Center"/>
                        <TextBlock Text="{Binding Name}" ToolTip="{Binding Folder}" TextTrimming="CharacterEllipsis" VerticalAlignment="Center"/>
                      </DockPanel>
                    </DataTemplate></ItemsControl.ItemTemplate>
                  </ItemsControl>
                </ScrollViewer>
              </StackPanel>
            </StackPanel>
          </DockPanel>
        </Border>
        <Border Style="{StaticResource Card}" Padding="6">
          <Grid>
            <TextBlock x:Name="TxtNoItems" Foreground="{Soft}" TextWrapping="Wrap" Margin="10,8"/>
            <ListBox x:Name="LstItems" BorderThickness="0" Background="Transparent" ScrollViewer.HorizontalScrollBarVisibility="Disabled"
                     VirtualizingPanel.IsVirtualizing="True" VirtualizingPanel.VirtualizationMode="Recycling" VirtualizingPanel.IsVirtualizingWhenGrouping="True">
              <ListBox.GroupStyle>
                <GroupStyle>
                  <GroupStyle.HeaderTemplate>
                    <DataTemplate>
                      <Border BorderBrush="{Line}" BorderThickness="0,0,0,1" Margin="4,12,4,6" Padding="2,0,0,6">
                        <Border.Style><Style TargetType="Border"><Style.Triggers><DataTrigger Binding="{Binding Name}" Value=""><Setter Property="Visibility" Value="Collapsed"/></DataTrigger></Style.Triggers></Style></Border.Style>
                        <StackPanel Orientation="Horizontal">
                          <TextBlock Text="&#xE8B7;" FontFamily="Segoe MDL2 Assets" FontSize="14" Foreground="{Gold}" VerticalAlignment="Center" Margin="0,0,8,0"/>
                          <TextBlock Text="{Binding Name}" Foreground="{Ink}" FontWeight="SemiBold" FontSize="15" VerticalAlignment="Center"/>
                          <TextBlock Text="{Binding ItemCount, StringFormat='({0})'}" Foreground="{Ink}" Opacity="0.7" FontSize="12" VerticalAlignment="Center" Margin="6,1,0,0"/>
                        </StackPanel>
                      </Border>
                    </DataTemplate>
                  </GroupStyle.HeaderTemplate>
                </GroupStyle>
                <GroupStyle>
                  <GroupStyle.HeaderTemplate>
                    <DataTemplate>
                      <Border Margin="14,8,4,2">
                        <Border.Style><Style TargetType="Border"><Style.Triggers><DataTrigger Binding="{Binding Name}" Value=""><Setter Property="Visibility" Value="Collapsed"/></DataTrigger></Style.Triggers></Style></Border.Style>
                        <StackPanel Orientation="Horizontal">
                          <TextBlock Text="{Binding Name}" Foreground="{Accent}" FontWeight="SemiBold" FontSize="13.5" VerticalAlignment="Center"/>
                          <TextBlock Text="{Binding ItemCount, StringFormat='({0})'}" Foreground="{Ink}" Opacity="0.7" FontSize="12" VerticalAlignment="Center" Margin="6,1,0,0"/>
                        </StackPanel>
                      </Border>
                    </DataTemplate>
                  </GroupStyle.HeaderTemplate>
                </GroupStyle>
              </ListBox.GroupStyle>
              <ListBox.ItemTemplate><DataTemplate>
                <DockPanel>
                  <DockPanel.Style><Style TargetType="DockPanel"><Style.Triggers><DataTrigger Binding="{Binding Ignored}" Value="True"><Setter Property="Opacity" Value="0.55"/></DataTrigger></Style.Triggers></Style></DockPanel.Style>
                  <CheckBox DockPanel.Dock="Left" IsChecked="{Binding Ticked, Mode=TwoWay}" VerticalAlignment="Center" Margin="0,0,6,0" ToolTip="Tick to download with Download ticked">
                    <CheckBox.Style><Style TargetType="CheckBox" BasedOn="{StaticResource {x:Type CheckBox}}"><Setter Property="Visibility" Value="Hidden"/><Style.Triggers><DataTrigger Binding="{Binding CanTick}" Value="True"><Setter Property="Visibility" Value="Visible"/></DataTrigger></Style.Triggers></Style></CheckBox.Style>
                  </CheckBox>
                  <TextBlock DockPanel.Dock="Left" Text="&#xE958;" FontFamily="Segoe MDL2 Assets" FontSize="20" Foreground="{Accent}" VerticalAlignment="Center" Margin="2,0,12,0"/>
                  <StackPanel DockPanel.Dock="Right" VerticalAlignment="Center" Margin="12,0,6,0">
                    <TextBlock Text="{Binding StateText}" Foreground="{Binding StateBrush}" FontWeight="SemiBold" FontSize="12.5" HorizontalAlignment="Right"/>
                    <TextBlock Text="{Binding CheckedText}" Foreground="{Soft}" FontSize="11" HorizontalAlignment="Right" Margin="0,2,0,0">
                      <TextBlock.Style><Style TargetType="TextBlock"><Style.Triggers><DataTrigger Binding="{Binding CheckedText}" Value=""><Setter Property="Visibility" Value="Collapsed"/></DataTrigger></Style.Triggers></Style></TextBlock.Style>
                    </TextBlock>
                  </StackPanel>
                  <StackPanel>
                    <TextBlock Text="{Binding Label}" FontWeight="SemiBold" TextTrimming="CharacterEllipsis"/>
                    <TextBlock Text="{Binding Info}" Foreground="{Soft}" FontSize="12" TextTrimming="CharacterEllipsis" Margin="0,2,0,0"/>
                    <TextBlock Text="{Binding Warning}" Foreground="{Warn}" FontSize="12" TextTrimming="CharacterEllipsis" Margin="0,2,0,0">
                      <TextBlock.Style><Style TargetType="TextBlock"><Style.Triggers><DataTrigger Binding="{Binding HasWarning}" Value="False"><Setter Property="Visibility" Value="Collapsed"/></DataTrigger></Style.Triggers></Style></TextBlock.Style>
                    </TextBlock>
                  </StackPanel>
                </DockPanel>
              </DataTemplate></ListBox.ItemTemplate>
            </ListBox>
          </Grid>
        </Border>
      </DockPanel>

      <!-- Details -->
      <Border Grid.Column="4" Style="{StaticResource Card}">
        <Grid Margin="16,14">
          <TextBlock x:Name="TxtPick" Text="Pick an image to see what its project offers now." Foreground="{Soft}" TextWrapping="Wrap"/>
          <ScrollViewer x:Name="DetailPanel" VerticalScrollBarVisibility="Auto" Visibility="Collapsed">
            <StackPanel Margin="0,0,6,0">
              <TextBlock Text="{Binding Label}" FontSize="16" FontWeight="SemiBold" TextWrapping="Wrap"/>
              <TextBlock Text="{Binding Folder}" Foreground="{Soft}" FontSize="12" TextWrapping="Wrap" Margin="0,4,0,0"/>
              <TextBlock x:Name="TxtFacts" TextWrapping="Wrap" LineHeight="20" Margin="0,10,0,0"/>
              <TextBlock Text="{Binding Warning}" Foreground="{Warn}" TextWrapping="Wrap" Margin="0,8,0,0">
                <TextBlock.Style><Style TargetType="TextBlock"><Style.Triggers><DataTrigger Binding="{Binding HasWarning}" Value="False"><Setter Property="Visibility" Value="Collapsed"/></DataTrigger></Style.Triggers></Style></TextBlock.Style>
              </TextBlock>
              <TextBlock Text="{Binding StateText}" Foreground="{Binding StateBrush}" FontWeight="SemiBold" FontSize="15" TextWrapping="Wrap" Margin="0,10,0,0"/>
              <TextBlock x:Name="TxtOffer" TextWrapping="Wrap" LineHeight="20" Margin="0,8,0,0"/>
              <WrapPanel Margin="0,14,0,0">
                <Button x:Name="BtnDownload" Style="{StaticResource Accent}" Margin="0,0,6,6"/>
                <Button x:Name="BtnNewTrack" Style="{StaticResource Small}" Margin="0,0,6,6" Visibility="Collapsed" ToolTip="Download the new version instead, into its own folder"/>
                <Button x:Name="BtnPage" Content="Download page" Style="{StaticResource Small}" Margin="0,0,6,6" ToolTip="Open the project's download page"/>
                <Button x:Name="BtnShowFile" Content="Show in folder" Style="{StaticResource Small}" Margin="0,0,6,6"/>
                <Button x:Name="BtnCheckOne" Content="Check this one" Style="{StaticResource Small}" Margin="0,0,6,6"/>
                <Button x:Name="BtnIgnore" Content="Ignore" Style="{StaticResource Small}" Margin="0,0,6,6"/>
              </WrapPanel>
            </StackPanel>
          </ScrollViewer>
        </Grid>
      </Border>
    </Grid>
  </DockPanel>
</Window>
'@.Replace('STYLES', $script:Styles)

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

# ---------------------------------------------------------------------------
#  Start
# ---------------------------------------------------------------------------
try {
    $window = New-XamlWindow $mainXaml
    $script:Window = $window
    $window.Title = "$script:AppName v$script:AppVersion"
    $area = [Windows.SystemParameters]::WorkArea
    $window.Width  = [Math]::Min($area.Width, [Math]::Max(1280, $area.Width * 0.74))
    $window.Height = [Math]::Min($area.Height, [Math]::Max(780, $area.Height * 0.8))
    $saved = @("$($script:Settings.Window)" -split ',' | Where-Object { $_ -ne '' })
    if ($saved.Count -ge 4) {
        $l = [double]$saved[0]; $tp = [double]$saved[1]; $wd = [double]$saved[2]; $ht = [double]$saved[3]
        $vs = [Windows.SystemParameters]::VirtualScreenWidth; $vh = [Windows.SystemParameters]::VirtualScreenHeight
        $vl = [Windows.SystemParameters]::VirtualScreenLeft; $vt = [Windows.SystemParameters]::VirtualScreenTop
        if ($wd -ge 900 -and $ht -ge 500 -and $l -ge $vl - 50 -and $tp -ge $vt - 50 -and $l + 200 -le $vl + $vs -and $tp + 100 -le $vt + $vh) {
            $window.WindowStartupLocation = 'Manual'; $window.Left = $l; $window.Top = $tp; $window.Width = $wd; $window.Height = $ht
            if ($saved.Count -ge 5 -and $saved[4] -eq '1') { $window.WindowState = 'Maximized' }
        }
    }
    $zoom = [Math]::Max(1.0, [Math]::Min(1.3, $area.Width / 1900.0))
    if ($zoom -gt 1.01) { $window.FindName('Root').LayoutTransform = New-Object Windows.Media.ScaleTransform $zoom, $zoom }
    $icon = Get-AssetImage 'ISO-Update-Checker.ico'
    if ($icon) { $window.Icon = $icon }
    $ui = @{}
    foreach ($n in 'ImgLogo', 'TxtSummary', 'BtnRescan', 'BtnDownloadAll', 'BtnDownloadTicked', 'BtnClearTicks', 'BtnCheck', 'BtnLook', 'BtnHelp', 'BtnAbout', 'TxtStatus', 'BtnAddFolder', 'BtnRemoveFolder', 'TxtNoFolders', 'LstFolders',
                   'CmbShow', 'TxtFind', 'BtnClearFind', 'TxtFindHint', 'UupPanel', 'BtnStopUup', 'UupLabel', 'UupTime', 'WorkPanel', 'BtnStopWork', 'BtnPauseWork', 'WorkLabel', 'WorkBar', 'QueuePanel', 'QueueHead', 'LstQueue', 'TxtNoItems', 'LstItems', 'LstTabs',
                   'TxtPick', 'DetailPanel', 'TxtFacts', 'TxtOffer', 'BtnDownload', 'BtnNewTrack', 'BtnPage', 'BtnShowFile', 'BtnCheckOne', 'BtnIgnore') { $ui[$n] = $window.FindName($n) }
    $script:UI = $ui
    $ui.ImgLogo.Source = Get-AssetImage 'ISO-Update-Checker.png'

    $script:CheckTimer = New-Object Windows.Threading.DispatcherTimer
    $script:CheckTimer.Interval = [TimeSpan]::FromMilliseconds(300); $script:CheckTimer.Add_Tick({ Invoke-Safely { Update-Check } })
    $script:ReadTimer = New-Object Windows.Threading.DispatcherTimer
    $script:ReadTimer.Interval = [TimeSpan]::FromMilliseconds(200); $script:ReadTimer.Add_Tick({ Invoke-Safely { Update-Read } })
    $script:DownloadTimer = New-Object Windows.Threading.DispatcherTimer
    $script:DownloadTimer.Interval = [TimeSpan]::FromMilliseconds(500); $script:DownloadTimer.Add_Tick({ Invoke-Safely { Update-Download } })
    $script:UupTimer = New-Object Windows.Threading.DispatcherTimer
    $script:UupTimer.Interval = [TimeSpan]::FromSeconds(10); $script:UupTimer.Add_Tick({ Invoke-Safely { Update-Uup } })

    $ui.LstItems.ItemsSource = $script:Items
    $view = [Windows.Data.CollectionViewSource]::GetDefaultView($script:Items)
    $view.Filter = [Predicate[object]]{
        param($i)
        if ($script:Tab -and $i.Group -ne $script:Tab) { return $false }
        switch ($script:UI.CmbShow.SelectedIndex) {
            1 { if ($i.State -notin 'Newer', 'NewRelease', 'Queued', 'Downloading', 'Paused') { return $false } }
            2 { if ($i.State -ne 'Current') { return $false } }
            3 { if ($i.State -notin 'Unknown', 'Error', '') { return $false } }
            4 { if (-not $i.HasWarning) { return $false } }
            5 { if (-not $i.Ignored) { return $false } }
        }
        $q = $script:UI.TxtFind.Text.Trim().ToLowerInvariant()
        if (-not $q) { return $true }
        $all = "$($i.Label) $($i.FileName) $($i.Folder)".ToLowerInvariant()
        foreach ($w in ($q -split '\s+')) { if (-not $all.Contains($w)) { return $false } }
        return $true
    }

    $setLook = { $ui.BtnLook.Content = switch ($script:Settings.Look) { 'Dark' { 'Look: Dark' } 'Light' { 'Look: Light' } default { 'Look: Auto' } } }
    & $setLook
    $ui.BtnLook.ToolTip = 'Light, dark, or the same as Windows (Auto). Used the next time the app starts.'
    $ui.BtnLook.Add_Click({
        $script:Settings.Look = switch ($script:Settings.Look) { 'Light' { 'Dark' } 'Dark' { 'System' } default { 'Light' } }
        Save-AppSetting; & $setLook
        Set-Status 'Look saved. It is used the next time the app starts.'
    })
    $ui.BtnHelp.Add_Click({ Show-Help })
    $window.Add_PreviewKeyDown({ param($s, $e) if ($e.Key -eq 'F1') { $e.Handled = $true; Show-Help } })
    $ui.BtnAbout.Add_Click({ Show-About -Owner $window })

    $ui.BtnAddFolder.Add_Click({ Invoke-Safely { Add-Folder } })
    $ui.BtnRemoveFolder.Add_Click({ Invoke-Safely { Remove-Folder } })
    $ui.LstFolders.Add_SelectionChanged({ $ui.BtnRemoveFolder.IsEnabled = [bool]$ui.LstFolders.SelectedItem })
    $ui.BtnRescan.Add_Click({ Invoke-Safely { Read-Images } })
    $ui.BtnCheck.Add_Click({ Invoke-Safely { Start-Check } })
    $ui.BtnDownloadAll.Add_Click({ Invoke-Safely { Start-DownloadAll } })
    $ui.BtnDownloadTicked.Add_Click({ Invoke-Safely { Start-DownloadTicked } })
    $ui.BtnClearTicks.Add_Click({ foreach ($i in $script:Items) { $i.Ticked = $false }; Update-TickButton })
    # A tick box in the list was clicked: update the Download ticked button.
    $ui.LstItems.AddHandler([Windows.Controls.Primitives.ToggleButton]::ClickEvent, [Windows.RoutedEventHandler]{ Update-TickButton })
    # The queue's Move up and Remove buttons.
    $ui.LstQueue.AddHandler([Windows.Controls.Primitives.ButtonBase]::ClickEvent, [Windows.RoutedEventHandler]{
        param($src, $e)
        $b = $e.OriginalSource
        while ($b -and -not ($b -is [Windows.Controls.Button])) { $b = [Windows.Media.VisualTreeHelper]::GetParent($b) }
        if ($b) { Invoke-Safely { Edit-Queue $b.Uid ([string]$b.Tag) } }
    })
    $ui.BtnStopWork.Add_Click({
        if ($script:ReadJob) { $script:ReadJob.Sync.Stop = $true; $ui.WorkLabel.Text = 'Stopping...' }
        if ($script:CheckJob) { $script:CheckJob.Sync.Stop = $true; $ui.WorkLabel.Text = 'Stopping...' }
        if ($script:DownloadJob) { $script:Pausing = $false; $script:DownloadJob.Sync.Stop = $true; $ui.WorkLabel.Text = 'Stopping the download...' }
        elseif ($script:Paused) {
            # Stop while paused: empty the queue (the part downloaded so far stays, for next time).
            $script:Paused = $false; $script:Queue.Clear()
            $ui.QueuePanel.Visibility = 'Collapsed'; $ui.BtnPauseWork.Visibility = 'Collapsed'; $ui.WorkPanel.Visibility = 'Collapsed'
            Set-Status 'Downloads stopped. A part downloaded so far is kept, and the next download of it carries on from there.'
            Set-AllStates
        } })
    $ui.BtnPauseWork.Add_Click({ Invoke-Safely { Switch-Pause } })
    $ui.BtnStopUup.Add_Click({ Invoke-Safely { Stop-Uup } })
    $ui.BtnClearFind.Add_Click({ $ui.TxtFind.Text = ''; $ui.TxtFind.Focus() | Out-Null })
    $ui.TxtFind.Add_TextChanged({ $ui.BtnClearFind.IsEnabled = [bool]$ui.TxtFind.Text; $ui.TxtFindHint.Visibility = if ($ui.TxtFind.Text) { 'Collapsed' } else { 'Visible' }; [Windows.Data.CollectionViewSource]::GetDefaultView($script:Items).Refresh() })
    $ui.CmbShow.Add_SelectionChanged({ if ($script:UI) { [Windows.Data.CollectionViewSource]::GetDefaultView($script:Items).Refresh() } })
    $ui.LstItems.Add_SelectionChanged({ Invoke-Safely { Show-Detail } })
    $ui.LstTabs.Add_SelectionChanged({ if ($script:TabsLoading -or -not $ui.LstTabs.SelectedItem) { return }; $script:Tab = $ui.LstTabs.SelectedItem.Key; Invoke-Safely { Show-Items } })
    $ui.BtnDownload.Add_Click({ Invoke-Safely { Start-Download } })
    $ui.BtnNewTrack.Add_Click({ Invoke-Safely {
        $it = $ui.LstItems.SelectedItem
        if (-not $it -or -not $it.NewTrack) { return }
        $it.Offer = $it.NewTrack; $it.OfferKind = 'new'
        try { Start-Download } finally { if ($it.Result -and $it.Result.Point -and -not @($script:Queue | Where-Object { $_.Item -eq $it }).Count) { $it.Offer = $it.Result.Point; $it.OfferKind = 'point' } }
    } })
    $ui.BtnPage.Add_Click({ if ($ui.BtnPage.Tag) { Start-Process ([string]$ui.BtnPage.Tag) } })
    $ui.BtnShowFile.Add_Click({ $it = $ui.LstItems.SelectedItem; if ($it) { Start-Process explorer.exe "/select,`"$($it.Path)`"" } })
    $ui.BtnIgnore.Add_Click({ Invoke-Safely { Switch-Ignore } })
    $ui.BtnCheckOne.Add_Click({ Invoke-Safely { $it = $ui.LstItems.SelectedItem; if ($it) { Start-Check -Only @($it) } } })

    $window.Add_ContentRendered({
        Invoke-Safely {
            Read-Results
            if (-not (Get-Folders)) { Show-Folders; Show-Items; Set-Status 'Add a folder of disc images to start (Add folder...).' }
            else {
                Read-Images {
                    if (@($script:Items | Where-Object { $_.Family -and -not $_.CheckedOn }).Count) { Start-Check -OnlyNew }
                    else { Set-Status 'These are the answers from the last check. Check now asks again.' }
                }
            }
        }
    })
    $window.Add_Closing({ param($s, $e)
        if ($script:DownloadJob) {
            $e.Cancel = -not (Show-AppMessage 'A download is still going on. Close anyway? (It carries on from where it got to next time.)' 'Close' 'Close' 'Keep open')
            if ($e.Cancel) { return }
            $script:DownloadJob.Sync.Stop = $true
        }
        if ($script:UupJob) {
            $e.Cancel = -not (Show-AppMessage 'A Windows ISO is still being made in the UUP dump window. If you close the app, move the ISO from the work folder yourself when it is done. Close anyway?' 'Close' 'Close' 'Keep open')
            if ($e.Cancel) { return }
        }
        if ($script:CheckJob) { $script:CheckJob.Sync.Stop = $true }
        $b = $window.RestoreBounds
        if ($b.Width -gt 0 -and $b.Height -gt 0) {
            $script:Settings.Window = '{0},{1},{2},{3},{4}' -f [int]$b.Left, [int]$b.Top, [int]$b.Width, [int]$b.Height, $(if ($window.WindowState -eq 'Maximized') { 1 } else { 0 })
            Save-AppSetting
        }
    })
    Write-AppLog "Started v$script:AppVersion from $script:ProgramDir"
    if ($env:ISO_UPDATE_CHECKER_NOSHOW) { return }   # tests: everything set up, window not shown
    [void]$window.ShowDialog()
} catch {
    $inner = $_.Exception.InnerException
    $where = if ($inner -and $inner.ErrorRecord) { $inner.ErrorRecord.InvocationInfo.PositionMessage + ' ' + $inner.ErrorRecord.ScriptStackTrace } else { $_.InvocationInfo.PositionMessage }
    Write-AppLog "Error: $($_.Exception.Message) $where"
    [void][Windows.MessageBox]::Show("$script:AppName couldn't start:`n`n$($_.Exception.Message)`n`nDetails are in $script:LogPath", $script:AppName, 'OK', 'Error')
    exit 1
}
