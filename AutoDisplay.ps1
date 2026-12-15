# AutoDisplay 0.1.0-preview (based on v6). Per-display Windows recommendations; external-first clone policy. Dry run unless -Apply is specified.
param([switch]$Apply, [switch]$Background)
$ErrorActionPreference = 'Stop'
$script:logPath = Join-Path $PSScriptRoot 'AutoDisplay.log'
$script:scaleCachePath = Join-Path $PSScriptRoot 'AutoDisplay-scales.xml'
$script:scaleCache = @{}
if (Test-Path -LiteralPath $script:scaleCachePath) {
    try {
        $saved = Import-Clixml -LiteralPath $script:scaleCachePath
        if ($saved -is [hashtable]) { $script:scaleCache = $saved }
    } catch { Write-Warning 'Ignoring unreadable scaling cache.' }
}
$script:scaleSteps = @(100,125,150,175,200,225,250,300,350,400,450,500)

function Write-Log([string]$Message) {
    $line = '{0:yyyy-MM-dd HH:mm:ss} {1}' -f (Get-Date), $Message
    Write-Host $line
    if ($Background) {
        try {
            if ((Test-Path -LiteralPath $script:logPath) -and
                (Get-Item -LiteralPath $script:logPath).Length -ge 1MB) {
                Move-Item -LiteralPath $script:logPath -Destination ($script:logPath + '.1') -Force
            }
            Add-Content -LiteralPath $script:logPath -Value $line -Encoding UTF8
        } catch {
            Write-Warning "Log write failed: $($_.Exception.Message)"
        }
    }
}
trap {
    Write-Log "FATAL: $($_.Exception.Message)"
    exit 1
}
Import-Module DisplayConfig -RequiredVersion 6.1.0 -ErrorAction Stop
Add-Type -AssemblyName System.Windows.Forms
Add-Type -ReferencedAssemblies System.Windows.Forms,System.Drawing -TypeDefinition @'
using System;
using System.Windows.Forms;
public sealed class AutoDisplayTestWindow : Form {
    private readonly Timer debounce;
    public event EventHandler CheckRequested;
    public AutoDisplayTestWindow() {
        Text = "AutoDisplay - close to stop";
        Width = 420;
        Height = 120;
        debounce = new Timer();
        debounce.Interval = 5000;
        debounce.Tick += delegate {
            debounce.Stop();
            if (CheckRequested != null) CheckRequested(this, EventArgs.Empty);
        };
    }
    protected override void WndProc(ref Message m) {
        long code = m.WParam.ToInt64();
        if (debounce != null && (m.Msg == 0x007E || m.Msg == 0x0219 ||
            (m.Msg == 0x0218 && (code == 7 || code == 18)))) {
            debounce.Stop();
            debounce.Start();
        }
        base.WndProc(ref m);
    }
    protected override void Dispose(bool disposing) {
        if (disposing && debounce != null) debounce.Dispose();
        base.Dispose(disposing);
    }
}
'@

function Get-Snapshot {
    $profile = [string](Get-DisplayProfile -ErrorAction Stop)
    if ($profile -notin @('Internal', 'Clone', 'Extend', 'External')) {
        throw "Unrecognized projection profile '$profile'; refusing to act."
    }
    $config = Get-DisplayConfig
    $displays = @(Get-DisplayInfo -DisplayConfig $config | Where-Object Active)
    if ($displays.Count -eq 0) { throw 'No active displays; refusing to act.' }
    $paths = @($displays | ForEach-Object { $_.DevicePath })
    if (@($paths | Where-Object { [string]::IsNullOrWhiteSpace($_) }).Count -gt 0 -or
        @($paths | Sort-Object -Unique).Count -ne $displays.Count) {
        throw 'Missing or duplicate physical monitor identity; refusing to act.'
    }
    $sources = @($displays | ForEach-Object { $_.GdiDeviceName })
    if (@($sources | Where-Object { [string]::IsNullOrWhiteSpace($_) }).Count -gt 0) {
        throw 'Missing display source identity; refusing to act.'
    }
    $mirrored = ($profile -eq 'Clone') -or (@($sources | Sort-Object -Unique).Count -lt $displays.Count)
    $key = (($paths | Sort-Object) -join '|') + '|Profile=' + $profile + '|Mirrored=' + $mirrored
    [pscustomobject]@{ Config = $config; Displays = $displays; Key = $key; Profile = $profile; Mirrored = $mirrored }

}
function Get-CheckedSnapshot([string]$ExpectedKey) {
    $snapshot = Get-Snapshot
    if ($snapshot.Key -ne $ExpectedKey -or $snapshot.Mirrored) { throw 'Monitor set or projection mode changed during processing; stopping this pass.' }
    $snapshot
}
function Test-InternalDisplay($Display) {
    # Match Windows connection technology, not a machine-specific panel name.
    $path = [string]$Display.DevicePath
    if ($path -notmatch '^\\\\\?\\DISPLAY#([^#]+)#([^#]+)#') { throw 'Unrecognized monitor device path.' }
    $instance = 'DISPLAY\' + $Matches[1] + '\' + $Matches[2]
    $rows = @(Get-CimInstance -Namespace root\wmi -ClassName WmiMonitorConnectionParams -ErrorAction Stop |
        Where-Object { ($_.InstanceName -replace '_\d+$','') -eq $instance })
    if ($rows.Count -ne 1) { throw 'Monitor connection type unavailable or ambiguous; refusing to act.' }
    $technology = [long]$rows[0].VideoOutputTechnology
    if ($technology -in @(6,11,13,2147483648,-2147483648)) { return $true }
    if ($technology -in @(0,1,2,3,4,5,8,9,10,12,14,16,18)) { return $false }
    throw "Unsupported monitor connection technology ($technology); refusing to act."
}
function Get-PolicyPrimary($Snapshot) {
    if ($Snapshot.Profile -eq 'Internal') {
        if ($Snapshot.Displays.Count -ne 1) {
            throw 'Unexpected internal-only display identity; refusing to act.'
        }
        return $Snapshot.Displays[0]
    }
    $external = @($Snapshot.Displays | Where-Object { -not (Test-InternalDisplay $_) })
    if ($Snapshot.Profile -eq 'Extend' -and $external.Count -eq 0) {
        throw 'No external display identified in Extend mode; refusing to act.'
    }
    if ($Snapshot.Profile -eq 'External' -and $external.Count -ne $Snapshot.Displays.Count) {
        throw 'Unexpected internal panel in External mode; refusing to act.'
    }
    $existing = @($external | Where-Object Primary)
    if ($existing.Count -eq 1) { return $existing[0] }
    if ($external.Count -eq 0) { throw 'No eligible primary display.' }
    return ($external | Sort-Object DevicePath | Select-Object -First 1)
}
function Get-PolicyScale($Display, $Scale) {
    # Use Windows' recommendation independently for every active display.
    return [uint32]$Scale.RecommendedScale
}
# Cache only genuine Windows recommendations observed at the preferred
# resolution outside Clone mode. Never cache a mirrored-source recommendation.
function Get-ScaleCacheKey($Display, $Preferred) {
    '{0}|{1}x{2}' -f $Display.DevicePath,$Preferred.Width,$Preferred.Height
}
function Save-IndependentScale($Display, $Current, $Preferred, $Scale) {
    try { $internal = Test-InternalDisplay $Display } catch { return }
    if ($internal -or $Current.Width -ne $Preferred.Width -or
        $Current.Height -ne $Preferred.Height -or
        [int]$Scale.RecommendedScale -notin $script:scaleSteps) { return }
    $key = Get-ScaleCacheKey $Display $Preferred
    $value = [int]$Scale.RecommendedScale
    if ($script:scaleCache[$key] -eq $value) { return }
    $script:scaleCache[$key] = $value
    if ($Apply) {
        try { $script:scaleCache | Export-Clixml -LiteralPath $script:scaleCachePath -ErrorAction Stop }
        catch { Write-Log "WARNING: Could not persist scale cache: $($_.Exception.Message)" }
    }
}
function Get-MonitorPhysicalSize($Display) {
    # Device interface path: \\?\DISPLAY#vendor#instance#{GUID}
    # WMI instance: DISPLAY\vendor\instance_0. Require an exact match.
    $path = [string]$Display.DevicePath
    if ($path -notmatch '^\\\\\?\\DISPLAY#([^#]+)#([^#]+)#') { return }
    $instance = 'DISPLAY\' + $Matches[1] + '\' + $Matches[2]
    $rows = @(Get-CimInstance -Namespace root\wmi -ClassName WmiMonitorBasicDisplayParams -ErrorAction Stop |
        Where-Object { ($_.InstanceName -replace '_\d+$','') -eq $instance })
    if ($rows.Count -ne 1) { return }
    $w = [double]$rows[0].MaxHorizontalImageSize
    $h = [double]$rows[0].MaxVerticalImageSize
    if ($w -le 0 -or $h -le 0) { return }
    $inches = [math]::Sqrt($w*$w + $h*$h) / 2.54
    if ($inches -lt 5 -or $inches -gt 150) { return }
    [pscustomobject]@{ Inches = $inches }
}
function Get-CloneScaleTarget($Display, $Preferred) {
    $key = Get-ScaleCacheKey $Display $Preferred
    $cached = $script:scaleCache[$key]
    if ($null -ne $cached -and [int]$cached -in $script:scaleSteps) {
        return [pscustomobject]@{ Value = [int]$cached; Basis = 'cached independent Windows recommendation' }
    }
    try { $size = Get-MonitorPhysicalSize $Display }
    catch { Write-Log "WARNING: Monitor size unavailable: $($_.Exception.Message)"; return }
    if ($null -eq $size) { return }
    $ppi = [math]::Sqrt([double]$Preferred.Width * $Preferred.Width + [double]$Preferred.Height * $Preferred.Height) / $size.Inches
    # Desktop heuristic, NOT a Windows recommendation. Target ~110 logical PPI,
    # choose nearest standard scale; never less than 100 percent.
    $raw = $ppi / 110 * 100
    $value = $script:scaleSteps | Sort-Object @{Expression={ [math]::Abs($_ - $raw) }}, @{Expression={$_}} | Select-Object -First 1
    [pscustomobject]@{ Value = [int]$value; Basis = ('estimated from {0:N1} inch, {1:N0} PPI; 110 logical PPI target' -f $size.Inches,$ppi) }
}
function Get-CloneSource($Snapshot) {
    # In Clone, display 2 previously failed the DPI call. Probe the built-in
    # path first, then other active paths; use only one working shared source.
    $ordered = @($Snapshot.Displays | Sort-Object @{Expression={ if (Test-InternalDisplay $_) { 0 } else { 1 } }}, DevicePath)
    foreach ($d in $ordered) {
        try {
            $scale = Get-DisplayScale -DisplayId $d.DisplayId -ErrorAction Stop
            if ($null -eq $scale -or [int]$scale.CurrentScale -notin $script:scaleSteps) { continue }
            return [pscustomobject]@{ Display = $d; Scale = $scale }
        } catch { Write-Log "Clone DPI path $($d.DisplayId) unavailable: $($_.Exception.Message)" }
    }
    throw 'No readable clone DPI source; settings left unchanged.'
}
function Get-CloneSnapshot([string]$ExpectedKey) {
    $snapshot = Get-Snapshot
    if ($snapshot.Key -ne $ExpectedKey -or $snapshot.Profile -ne 'Clone') {
        throw 'Monitor set or projection mode changed; stopping clone pass.'
    }
    if ($snapshot.Displays.Count -ne 2) { throw 'Only two-display Clone mode is supported in this preview.' }
    if (@($snapshot.Displays | Where-Object { [int]$_.Rotation -ne 1 }).Count -gt 0) {
        throw 'Rotated clone displays are not supported; settings left unchanged.'
    }
    $snapshot
}
function Get-ClonePlan($Snapshot) {
    if ($Snapshot.Profile -ne 'Clone') { throw 'Mixed mirrored/extended topology is unsupported.' }
    $fresh = Get-CloneSnapshot $Snapshot.Key
    $external = Get-PolicyPrimary $fresh
    if (Test-InternalDisplay $external) { throw 'No external clone target identified.' }
    $preferred = $fresh.Config.GetPreferredMode($external.DisplayId)
    if ($preferred.Width -le 0 -or $preferred.Height -le 0) { throw 'External preferred resolution unavailable.' }
    $source = Get-CloneSource $fresh
    $current = $fresh.Config.GetDisplayResolution($source.Display.DisplayId)
    # Clone paths must currently share a desktop resolution. Refuse ambiguous modes.
    foreach ($d in $fresh.Displays) {
        $mode = $fresh.Config.GetDisplayResolution($d.DisplayId)
        if ($mode.Width -ne $current.Width -or $mode.Height -ne $current.Height) {
            throw 'Clone paths disagree on desktop resolution; settings left unchanged.'
        }
    }
    $target = Get-CloneScaleTarget $external $preferred
    [pscustomobject]@{ Snapshot = $fresh; External = $external; Source = $source; Preferred = $preferred; Current = $current; Target = $target }
}
function Show-ClonePlan($Plan) {
    Write-Log ('CLONE: external priority {0}; shared resolution {1}x{2} -> {3}x{4}; DPI source {5}' -f $Plan.External.DisplayName,$Plan.Current.Width,$Plan.Current.Height,$Plan.Preferred.Width,$Plan.Preferred.Height,$Plan.Source.Display.DisplayName)
    if ($null -eq $Plan.Target) { Write-Log 'CLONE: external scale unavailable; leave scaling unchanged.' }
    else { Write-Log ('CLONE: shared scale {0}% -> {1}% ({2})' -f $Plan.Source.Scale.CurrentScale,$Plan.Target.Value,$Plan.Target.Basis) }
}
function Invoke-CloneRecommendations($Snapshot) {
    $plan = Get-ClonePlan $Snapshot
    Show-ClonePlan $plan
    $key = $Snapshot.Key
    if ($plan.Current.Width -ne $plan.Preferred.Width -or $plan.Current.Height -ne $plan.Preferred.Height) {
        $fresh = Get-CloneSnapshot $key
        $source = Get-CloneSource $fresh
        Write-Log 'CLONE: correcting shared desktop resolution; no projection change requested.'
        # DisplayConfig updates paths sharing the desktop position. Do not allow
        # Windows to relax the requested mode/refresh rate on our behalf.
        Set-DisplayResolution -DisplayId $source.Display.DisplayId -Width $plan.Preferred.Width -Height $plan.Preferred.Height -ErrorAction Stop
        Start-Sleep -Seconds 3
    }
    $fresh = Get-CloneSnapshot $key
    foreach ($d in $fresh.Displays) {
        $mode = $fresh.Config.GetDisplayResolution($d.DisplayId)
        if ($mode.Width -ne $plan.Preferred.Width -or $mode.Height -ne $plan.Preferred.Height) {
            throw 'Clone resolution verification failed; not applying scale. Check Windows Settings.'
        }
    }
    if ($null -eq $plan.Target) { Write-Log 'CLONE: resolution verified; scaling not optimized.'; return }
    $source = Get-CloneSource $fresh
    $target = [int]$plan.Target.Value
    if ($target -gt [int]$source.Scale.MaxScale) { Write-Log "CLONE: requested $target% exceeds shared DPI limit; scale unchanged."; return }
    if ($source.Scale.CurrentScale -ne $target) {
        Write-Log "CLONE: correcting shared scale to $target%."
        Set-DisplayScale -DisplayId $source.Display.DisplayId -Scale $target -ErrorAction Stop
        Start-Sleep -Seconds 2
    }
    $final = Get-CloneSnapshot $key
    $verified = Get-CloneSource $final
    if ($verified.Scale.CurrentScale -ne $target) { throw 'Clone scale verification failed; check Windows Settings.' }
    foreach ($d in $final.Displays) {
        $mode = $final.Config.GetDisplayResolution($d.DisplayId)
        if ($mode.Width -ne $plan.Preferred.Width -or $mode.Height -ne $plan.Preferred.Height) { throw 'Clone final resolution verification failed.' }
    }
    Write-Log ('CLONE: API verification passed: {0}x{1}, {2}%; profile remains Clone. Confirm visually.' -f $plan.Preferred.Width,$plan.Preferred.Height,$target)
}
function Show-Recommendations($Snapshot) {
    if ($Snapshot.Profile -eq 'Clone') { Show-ClonePlan (Get-ClonePlan $Snapshot); return }
    if ($Snapshot.Mirrored) { Write-Log 'SKIP: mixed mirrored/extended topology.'; return }
    $primary = Get-PolicyPrimary $Snapshot
    Write-Log "Primary target: $($primary.DisplayName)"
    foreach ($d in $Snapshot.Displays) {
        $current = $Snapshot.Config.GetDisplayResolution($d.DisplayId)
        $preferred = $Snapshot.Config.GetPreferredMode($d.DisplayId)
        $scale = Get-DisplayScale -DisplayId $d.DisplayId
        $targetScale = Get-PolicyScale $d $scale
        Save-IndependentScale $d $current $preferred $scale
        Write-Log ('{0}: {1}x{2} -> {3}x{4}; scale {5}% -> {6}% (Windows recommends {7}%); primary {8}; rotation {9}' -f $d.DisplayName,$current.Width,$current.Height,$preferred.Width,$preferred.Height,$scale.CurrentScale,$targetScale,$scale.RecommendedScale,$d.Primary,$d.Rotation)
    }
}
function Invoke-Recommendations($Snapshot) {
    if ($Snapshot.Profile -eq 'Clone') { Invoke-CloneRecommendations $Snapshot; return }
    if ($Snapshot.Mirrored) { Write-Log 'SKIP: mixed mirrored/extended topology.'; return }
    if (@($Snapshot.Displays | Where-Object { [int]$_.Rotation -ne 1 }).Count -gt 0) {
        throw 'Rotated displays are not supported; settings left unchanged.'
    }
    $key = $Snapshot.Key
    $primaryPath = (Get-PolicyPrimary $Snapshot).DevicePath
    $fresh = Get-CheckedSnapshot $key
    $primary = $fresh.Displays | Where-Object DevicePath -eq $primaryPath
    if (-not $primary.Primary) {
        Write-Log "Setting primary display: $($primary.DisplayName)"
        Set-DisplayPrimary -DisplayId $primary.DisplayId -ErrorAction Stop
        Start-Sleep -Seconds 3
    }
    foreach ($path in @($Snapshot.Displays.DevicePath)) {
        $fresh = Get-CheckedSnapshot $key
        $d = $fresh.Displays | Where-Object DevicePath -eq $path
        $current = $fresh.Config.GetDisplayResolution($d.DisplayId)
        $preferred = $fresh.Config.GetPreferredMode($d.DisplayId)
        if ($current.Width -ne $preferred.Width -or $current.Height -ne $preferred.Height) {
            Write-Log "Correcting resolution: $($d.DisplayName)"
            Set-DisplayResolution -DisplayId $d.DisplayId -Width $preferred.Width -Height $preferred.Height -ErrorAction Stop
            Start-Sleep -Seconds 3
        }
    }
    foreach ($path in @($Snapshot.Displays.DevicePath)) {
        $fresh = Get-CheckedSnapshot $key
        $d = $fresh.Displays | Where-Object DevicePath -eq $path
        $scale = Get-DisplayScale -DisplayId $d.DisplayId
        $targetScale = Get-PolicyScale $d $scale
        if ($scale.CurrentScale -ne $targetScale) {
            Write-Log "Correcting scale: $($d.DisplayName) to $targetScale%"
            Set-DisplayScale -DisplayId $d.DisplayId -Recommended -ErrorAction Stop
        }
    }
    Start-Sleep -Seconds 2
    $final = Get-CheckedSnapshot $key
    $primary = @($final.Displays | Where-Object Primary)
    if ($primary.Count -ne 1 -or $primary[0].DevicePath -ne $primaryPath) {
        throw 'Primary display verification failed. Check Windows Settings.'
    }
    foreach ($d in $final.Displays) {
        $current = $final.Config.GetDisplayResolution($d.DisplayId)
        $preferred = $final.Config.GetPreferredMode($d.DisplayId)
        $scale = Get-DisplayScale -DisplayId $d.DisplayId
        Save-IndependentScale $d $current $preferred $scale
        if ($current.Width -ne $preferred.Width -or $current.Height -ne $preferred.Height -or
            $scale.CurrentScale -ne (Get-PolicyScale $d $scale)) {
            throw "Verification failed for $($d.DisplayName). Check Windows Settings."
        }
    }
    Write-Log 'API verification passed; confirm Windows Settings visually.'
    Show-Recommendations $final
}

$initial = Get-Snapshot
$script:baseline = $initial.Key
Write-Log "START 0.1.0-preview: $($initial.Displays.Count) active display(s). Profile=$($initial.Profile). Apply=$Apply"
try {
    Show-Recommendations $initial
    if ($Apply -and ($initial.Profile -eq 'Clone' -or -not $initial.Mirrored)) {
        Write-Log 'Applying policy at startup.'
        Invoke-Recommendations $initial
    }
} catch { Write-Log "ERROR: $($_.Exception.Message); monitoring will continue." }
Write-Log 'Monitoring for topology changes.' 
$form = New-Object AutoDisplayTestWindow
$form.add_CheckRequested({
    try {
        $snapshot = Get-Snapshot
        if ($snapshot.Key -eq $script:baseline) {
            Write-Log 'Event received: active monitor set and projection profile unchanged; ignored.'
        } else {
            $script:baseline = $snapshot.Key
            Write-Log "Topology changed: $($snapshot.Displays.Count) active display(s). Profile=$($snapshot.Profile)."
            Show-Recommendations $snapshot
            if ($snapshot.Mirrored -and $snapshot.Profile -ne 'Clone') { return }
            if ($script:Apply) { Invoke-Recommendations $snapshot }
            else { Write-Log 'DRY RUN: no settings changed.' }
        }
    } catch {
        Write-Log "ERROR: $($_.Exception.Message)"
    }
})
try {
    if ($Background) {
        # Create an ordinary top-level window handle without displaying the form.
        # The Windows Forms message loop receives native broadcast notifications.
        $null = $form.Handle
        Write-Log 'BACKGROUND: hidden listener ready.'
        [System.Windows.Forms.Application]::Run()
    } else {
        [System.Windows.Forms.Application]::Run($form)
    }
}
finally { $form.Dispose() }
Write-Log 'STOP: listener closed.'
