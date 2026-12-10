# Saves the window titled -Title as a PNG, even when other windows cover it. For the probes
# (RILL_ZOOM_PROBE=feature): -Log watches a probe's log and takes one picture per "zoom: shot <name>".
param([string]$Title = 'Rill zoom probe', [string]$Log, [Parameter(Mandatory)][string]$Out, [int]$Seconds = 300)

Add-Type -AssemblyName System.Drawing
Add-Type @'
using System;
using System.Runtime.InteropServices;
public static class Win {
  [StructLayout(LayoutKind.Sequential)] public struct RECT { public int Left, Top, Right, Bottom; }
  [DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern IntPtr FindWindow(string cls, string title);
  [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr h, out RECT r);
  [DllImport("user32.dll")] public static extern bool PrintWindow(IntPtr h, IntPtr dc, uint flags);
  [DllImport("user32.dll")] public static extern bool SetProcessDPIAware();
}
'@
[void][Win]::SetProcessDPIAware()
New-Item -ItemType Directory -Force $Out | Out-Null

function Save-Window([string]$Name) {
  $h = [Win]::FindWindow([NullString]::Value, $Title)
  if ($h -eq [IntPtr]::Zero) { Write-Output "no window for $Name"; return }
  $r = New-Object Win+RECT
  [void][Win]::GetWindowRect($h, [ref]$r)
  $bmp = New-Object System.Drawing.Bitmap ($r.Right - $r.Left), ($r.Bottom - $r.Top)
  $g = [System.Drawing.Graphics]::FromImage($bmp)
  $dc = $g.GetHdc()
  [void][Win]::PrintWindow($h, $dc, 2)
  $g.ReleaseHdc($dc)
  $g.Dispose()
  $bmp.Save((Join-Path $Out "$Name.png"))
  $bmp.Dispose()
  Write-Output "saved $Name"
}

$taken = @{}
$end = (Get-Date).AddSeconds($Seconds)
while ((Get-Date) -lt $end) {
  foreach ($line in (Get-Content $Log -ErrorAction SilentlyContinue)) {
    if ($line -match 'zoom: shot (\S+)' -and -not $taken[$Matches[1]]) {
      $taken[$Matches[1]] = $true
      Start-Sleep -Milliseconds 700
      Save-Window $Matches[1]
    }
    if ($line -match 'zoom probe: failed') { return }
  }
  if ($taken['hdr-auto']) { return }
  Start-Sleep -Milliseconds 300
}
