#Requires -Version 7.4
<#
.SYNOPSIS
    Console launcher for ALZ AutoPilot, FinOps Explorer TUI and Azure ResourceTagger.
.DESCRIPTION
    Uses existing local tool installations. Each tool gets its own PowerShell
    window. FTKLocal, the synthetic demo, and the local customer hub are optional;
    tools retain their own authentication and checks. When several Azure accounts
    are saved, the FinOps live, FTKLocal, and local customer hub windows ask which
    one to use before the TUI starts.
.PARAMETER ConfigPath
    Local PSD1 configuration. Relative tool paths resolve against this file.
    When omitted and launcher.local.psd1 doesn't exist, launcher.example.psd1 is used.
.PARAMETER Tool
    Open the menu (default), or execute one tool in the current process.
.PARAMETER Check
    Validate configured entry points without launching tools or contacting Azure.
.EXAMPLE
    .\Start-AzureToolLauncher.ps1 -Check
#>
[CmdletBinding()]
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidUsingWriteHost', '', Justification = 'This is an interactive colored console menu; status is intentionally host output.')]
param(
    [string]$ConfigPath = (Join-Path $PSScriptRoot 'launcher.local.psd1'),
    [ValidateSet('Menu', 'ALZ', 'FinOps', 'FTKLocal', 'FinOpsDemo', 'LocalHub', 'ResourceTagger')]
    [string]$Tool = 'Menu',
    [switch]$Check
)

function Read-LauncherConfiguration {
    param([Parameter(Mandatory)][string]$Path)

    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) {
        throw "Configuration not found: $Path. Copy launcher.example.psd1 to launcher.local.psd1 and set your tool paths."
    }
    $settings = Import-PowerShellDataFile -LiteralPath $Path -ErrorAction Stop
    $directory = Split-Path ([System.IO.Path]::GetFullPath($Path, $PWD.ProviderPath))
    $keys = @('ALZScript', 'FinOpsToolkitRoot', 'ResourceTaggerScript', 'FTKLocalScript', 'FinOpsDemoScript', 'LocalHubScript')
    foreach ($key in $settings.Keys) {
        if ($key -notin $keys) { throw "Unknown configuration key '$key' in $Path." }
        if ($settings[$key] -isnot [string]) { throw "Configuration value '$key' must be a string." }
    }
    $result = @{}
    foreach ($key in $keys) {
        $value = $settings[$key]
        $result[$key] = if ([string]::IsNullOrWhiteSpace($value)) {
            ''
        }
        else {
            [System.IO.Path]::GetFullPath($value, $directory)
        }
    }
    return $result
}

function Get-LauncherTarget {
    param(
        [Parameter(Mandatory)][ValidateSet('ALZ', 'FinOps', 'FTKLocal', 'FinOpsDemo', 'LocalHub', 'ResourceTagger')][string]$Tool,
        [Parameter(Mandatory)][hashtable]$Configuration
    )

    $key = switch ($Tool) {
        ALZ { 'ALZScript' }
        FinOps { 'FinOpsToolkitRoot' }
        FTKLocal { 'FTKLocalScript' }
        FinOpsDemo { 'FinOpsDemoScript' }
        LocalHub { 'LocalHubScript' }
        ResourceTagger { 'ResourceTaggerScript' }
    }
    if ([string]::IsNullOrWhiteSpace($Configuration[$key])) {
        throw "Set '$key' in your local configuration before launching $Tool."
    }
    $target = @{ Script = $Configuration[$key] }
    $required = @()
    if ($Tool -in @('FinOps', 'FTKLocal', 'LocalHub')) {
        $repo = $Configuration.FinOpsToolkitRoot
        if ([string]::IsNullOrWhiteSpace($repo)) { throw 'Set FinOpsToolkitRoot to a standalone TUI download or FinOps toolkit source checkout.' }
        $moduleRoot = Join-Path $repo 'src\powershell'
        $sourceExplorerStarter = Join-Path $moduleRoot 'Public\Start-FinOpsExplorer.ps1'
        $sourceLegacyStarter = Join-Path $moduleRoot 'Public\Start-FinOpsMultitool.ps1'
        if (-not (Test-Path -LiteralPath $sourceExplorerStarter -PathType Leaf) -and
            -not (Test-Path -LiteralPath $sourceLegacyStarter -PathType Leaf)) {
            if ($Tool -eq 'FTKLocal') {
                throw 'FTKLocal requires FinOpsToolkitRoot to use the toolkit source layout (src\powershell). The standalone TUI download supports the live option only; leave FTKLocalScript empty if not used.'
            }
            $moduleRoot = $repo
        }
        $explorerStarter = Join-Path $moduleRoot 'Public\Start-FinOpsExplorer.ps1'
        $legacyStarter = Join-Path $moduleRoot 'Public\Start-FinOpsMultitool.ps1'
        $starter = if (Test-Path -LiteralPath $explorerStarter -PathType Leaf) { $explorerStarter } else { $legacyStarter }
        $target.Function = if ($starter -eq $explorerStarter) { 'Start-FinOpsExplorer' } else { 'Start-FinOpsMultitool' }
        $required += $starter
        # Current installations keep the runtime in Private\FinOpsExplorer; older ones use Private\FinOpsMultitool.
        $runtime = Join-Path $moduleRoot 'Private\FinOpsExplorer'
        $legacyRuntime = Join-Path $moduleRoot 'Private\FinOpsMultitool'
        $useLegacyRuntime = if (Test-Path -LiteralPath $runtime -PathType Container) { $false }
        elseif (Test-Path -LiteralPath $legacyRuntime -PathType Container) { $true }
        else { $starter -ne $explorerStarter }
        if ($useLegacyRuntime) {
            $required += Join-Path $legacyRuntime 'Invoke-FinOpsMultitool.ps1'
            $required += Join-Path $legacyRuntime 'FinOpsMultitool.psm1'
        }
        else {
            $required += Join-Path $runtime 'Invoke-FinOpsExplorer.ps1'
            $required += Join-Path $runtime 'FinOpsExplorer.psm1'
        }
        $target.ToolkitRoot = $repo
        if ($Tool -eq 'FinOps') { $target.Script = $starter }
        if ($Tool -eq 'LocalHub') { $target.Starter = $starter }
    }
    if ($Tool -eq 'FTKLocal') {
        $demoRoot = Split-Path $target.Script
        $required += Join-Path $demoRoot 'Start-LocalHubTUI.ps1'
        $required += Join-Path $demoRoot 'Setup-LocalFinOpsHub.ps1'
    }
    if ($Tool -eq 'LocalHub') {
        # Start-LocalHub sets up hubs and loads exports with the scripts beside it.
        $hubRoot = Split-Path $target.Script
        $required += Join-Path $hubRoot 'Initialize-LocalHub.ps1'
        $required += Join-Path $hubRoot 'Repair-FinOpsHubLocalCostPolicy.ps1'
        $required += Join-Path $hubRoot 'Import-FinOpsHubLocalCsv.ps1'
    }
    if ($Tool -eq 'FinOpsDemo') {
        # The harness runs its own TUI copy; the mocks are what keep it off Azure.
        $demoRoot = Split-Path $target.Script
        $required += Join-Path $demoRoot '_DemoAzureMocks.ps1'
        $required += Join-Path $demoRoot 'Public\Start-FinOpsMultitool.ps1'
        $required += Join-Path $demoRoot 'Private\FinOpsMultitool\Invoke-FinOpsMultitool.ps1'
        $required += Join-Path $demoRoot 'Private\FinOpsMultitool\FinOpsMultitool.psm1'
    }
    $required += $target.Script
    foreach ($file in $required) {
        if (-not (Test-Path -LiteralPath $file -PathType Leaf)) {
            throw "Missing file for ${Tool}: $file. Check your configuration and tool installation."
        }
    }
    return $target
}

function Test-LauncherInteractive {
    return -not [Console]::IsInputRedirected -and -not [Console]::IsOutputRedirected
}

function Get-LauncherAzureContext {
    # Az.Accounts is optional here; the TUI reports a missing module itself.
    if (-not (Get-Command -Name Get-AzContext -ErrorAction SilentlyContinue)) { return $null }
    [pscustomobject]@{
        Default = Get-AzContext -WarningAction SilentlyContinue -ErrorAction SilentlyContinue
        All     = @(Get-AzContext -ListAvailable -WarningAction SilentlyContinue -ErrorAction SilentlyContinue)
    }
}

function Get-LauncherSignInChoice {
    param(
        [AllowNull()][object[]]$Context,
        [AllowNull()][object]$Default
    )

    $choices = foreach ($group in @($Context | Where-Object { $_ } | Group-Object { [string]$_.Account.Id })) {
        $members = @($group.Group | Sort-Object Name)
        # The saved default stands for its own account so keeping it changes nothing.
        $pick = $members | Where-Object { $Default -and $_.Name -eq $Default.Name } | Select-Object -First 1
        $isDefault = $null -ne $pick
        if (-not $isDefault) {
            # Start the TUI's tenant list in the account's home tenant when a context for it is saved.
            $extended = $members[0].Account.ExtendedProperties
            $homeTenantId = if ($extended -and @($extended.Keys) -contains 'HomeAccountId') { ([string]$extended['HomeAccountId'] -split '\.')[-1] }
            $pick = $members | Where-Object { $_.Tenant.Id -eq $homeTenantId } | Select-Object -First 1
            if (-not $pick) { $pick = $members[0] }
        }
        [pscustomobject]@{
            Account   = [string]$group.Name
            IsDefault = $isDefault
            Context   = $pick
        }
    }
    return @($choices | Sort-Object Account)
}

function Switch-LauncherAzureContext {
    param([Parameter(Mandatory)][object]$Context)

    # Process scope leaves the saved default sign-in alone for other windows and tools.
    $null = Select-AzContext -InputObject $Context -Scope Process -ErrorAction Stop
}

function Select-LauncherAzureSignIn {
    # Returns $false only when the user cancels. Skipping the prompt is not a cancel.
    $azure = if (Test-LauncherInteractive) { Get-LauncherAzureContext }
    $choices = if ($azure) { @(Get-LauncherSignInChoice -Context $azure.All -Default $azure.Default) } else { @() }
    if ($choices.Count -lt 2) { return $true }

    Write-Host "`n  --- Azure account for this window ---" -ForegroundColor Cyan
    Write-Host '  More than one account is saved. Azure PowerShell would use the last one, so choose.'
    Write-Host "  The TUI shows that account's tenants next." -ForegroundColor DarkGray
    for ($i = 0; $i -lt $choices.Count; $i++) {
        $choice = $choices[$i]
        $last = if ($choice.IsDefault) { '  <- last signed in' } else { '' }
        Write-Host ('  [{0}] {1}{2}' -f ($i + 1), $choice.Account, $last) -ForegroundColor $(if ($choice.IsDefault) { 'Yellow' } else { 'White' })
    }
    Write-Host '  [Q] Cancel'
    # No Enter default: the point is that the account is chosen, not inherited.
    while ($true) {
        $answer = Read-LauncherChoice "  Select an account (1-$($choices.Count))"
        if ($answer -eq 'Q') { return $false }
        $number = 0
        if ([int]::TryParse($answer, [ref]$number) -and $number -ge 1 -and $number -le $choices.Count) { break }
        Write-Host '  Not a valid choice.' -ForegroundColor Yellow
    }
    $chosen = $choices[$number - 1]
    if (-not $chosen.IsDefault) { Switch-LauncherAzureContext -Context $chosen.Context }
    Write-Host "  Using $($chosen.Account) in this window only." -ForegroundColor Green
    return $true
}

function Select-LauncherLocalHubCustomer {
    # Returns the customer's name, or $null when the user cancels.
    param([Parameter(Mandatory)][string]$Script)

    # Start-LocalHub knows where customer hubs live, so it lists them.
    $hubs = @(& $Script -List)
    Write-Host "`n  --- Local customer hub ---" -ForegroundColor Cyan
    for ($i = 0; $i -lt $hubs.Count; $i++) { Write-Host ('  [{0}] {1}' -f ($i + 1), $hubs[$i].Customer) }
    Write-Host '  [N] New customer'
    Write-Host '  [Q] Cancel'
    while ($true) {
        $answer = Read-LauncherChoice '  Select a customer'
        if ($answer -eq 'Q') { return $null }
        $number = 0
        if ([int]::TryParse($answer, [ref]$number) -and $number -ge 1 -and $number -le $hubs.Count) { return [string]$hubs[$number - 1].Customer }
        if ($answer -eq 'N') { break }
        Write-Host '  Not a valid choice.' -ForegroundColor Yellow
    }
    while ($true) {
        $answer = Read-LauncherChoice '  Customer name, or Q to cancel'
        if ($answer -eq 'Q') { return $null }
        # The same rule Start-LocalHub applies; checking here lets the user try again.
        if ($answer -match '^[A-Z0-9][A-Z0-9-]{0,39}$') { return $answer.ToLowerInvariant() }
        Write-Host '  Use up to 40 letters, numbers, and hyphens, starting with a letter or number.' -ForegroundColor Yellow
    }
}

function Invoke-LauncherTool {
    param(
        [Parameter(Mandatory)][ValidateSet('ALZ', 'FinOps', 'FTKLocal', 'FinOpsDemo', 'LocalHub', 'ResourceTagger')][string]$Tool,
        [Parameter(Mandatory)][hashtable]$Target
    )

    $customer = $null
    if ($Tool -eq 'LocalHub') {
        $customer = Select-LauncherLocalHubCustomer -Script $Target.Script
        if (-not $customer) {
            Write-Host '  Cancelled. Nothing was started.' -ForegroundColor Yellow
            return
        }
    }
    if (($Tool -in @('FinOps', 'FTKLocal', 'LocalHub')) -and -not (Select-LauncherAzureSignIn)) {
        Write-Host '  Cancelled. Nothing was started.' -ForegroundColor Yellow
        return
    }
    Write-Host "  Starting $Tool from $($Target.Script)" -ForegroundColor DarkGray
    Push-Location -LiteralPath (Split-Path $Target.Script) -ErrorAction Stop
    try {
        switch ($Tool) {
            { $_ -in 'FinOps', 'FinOpsDemo' } {
                $oldUri = $env:FINOPS_HUB_KUSTO_URI
                $oldDatabase = $env:FINOPS_HUB_KUSTO_DB
                try {
                    # Live and synthetic sessions must not inherit a previous local-demo endpoint.
                    $env:FINOPS_HUB_KUSTO_URI = $null
                    $env:FINOPS_HUB_KUSTO_DB = $null
                    if ($Tool -eq 'FinOps') {
                        . $Target.Script
                        & $Target.Function
                    }
                    else { & $Target.Script }
                }
                finally {
                    $env:FINOPS_HUB_KUSTO_URI = $oldUri
                    $env:FINOPS_HUB_KUSTO_DB = $oldDatabase
                }
            }
            LocalHub {
                $oldUri = $env:FINOPS_HUB_KUSTO_URI
                $oldDatabase = $env:FINOPS_HUB_KUSTO_DB
                try {
                    # Start-LocalHub points this process at the customer's hub, so the TUI uses it as its data source.
                    & $Target.Script -Customer $customer -Load
                    Push-Location -LiteralPath (Split-Path $Target.Starter) -ErrorAction Stop
                    try {
                        . $Target.Starter
                        & $Target.Function
                    }
                    finally { Pop-Location }
                }
                finally {
                    $env:FINOPS_HUB_KUSTO_URI = $oldUri
                    $env:FINOPS_HUB_KUSTO_DB = $oldDatabase
                }
            }
            FTKLocal { & $Target.Script -RepoRoot $Target.ToolkitRoot }
            default { & $Target.Script }
        }
    }
    finally { Pop-Location }
}

function Start-LauncherWindow {
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter(Mandatory)][ValidateSet('ALZ', 'FinOps', 'FTKLocal', 'FinOpsDemo', 'LocalHub', 'ResourceTagger')][string]$Tool,
        [Parameter(Mandatory)][hashtable]$Configuration,
        [Parameter(Mandatory)][string]$ConfigPath,
        [Parameter(Mandatory)][string]$LauncherPath
    )

    $target = Get-LauncherTarget -Tool $Tool -Configuration $Configuration
    # Re-enter via -File so configured paths are data, never interpolated PowerShell code.
    $arguments = @(
        '-NoLogo', '-NoProfile', '-STA', '-NoExit',
        '-File', "`"$LauncherPath`"", '-ConfigPath', "`"$ConfigPath`"", '-Tool', $Tool
    )
    if ($PSCmdlet.ShouldProcess($target.Script, 'Launch in a separate PowerShell window')) {
        $process = Start-Process -FilePath (Join-Path $PSHOME 'pwsh.exe') -ArgumentList $arguments `
            -WorkingDirectory (Split-Path $target.Script) -PassThru -ErrorAction Stop
        Write-Host "  Opened $Tool from $($target.Script) in a separate window (PID $($process.Id)). Check that window for startup errors." -ForegroundColor Green
    }
}

function Read-LauncherChoice {
    param([string]$Prompt)
    if ([Console]::IsInputRedirected) {
        $value = [Console]::ReadLine()
        if ($null -eq $value) { throw 'Launcher input closed before Quit was selected.' }
    }
    else { $value = Read-Host $Prompt }
    return ([string]$value).Trim().ToUpperInvariant()
}

function Show-LauncherMenu {
    param(
        [Parameter(Mandatory)][hashtable]$Configuration,
        [Parameter(Mandatory)][string]$ConfigPath,
        [Parameter(Mandatory)][string]$LauncherPath
    )
    while ($true) {
        Write-Host "`n  ================================================================" -ForegroundColor Cyan
        Write-Host '   AZURE TOOL LAUNCHER' -ForegroundColor Cyan
        Write-Host '  ================================================================' -ForegroundColor Cyan
        Write-Host '  [1] ALZ AutoPilot        - guided ALZ Accelerator delivery'
        Write-Host '  [2] FinOps Explorer TUI  - terminal UI (+ optional demos)'
        Write-Host '  [3] Azure ResourceTagger - scan and bulk-apply resource tags'
        Write-Host '  [Q] Quit'
        $selection = switch (Read-LauncherChoice '  Select a tool') {
            '1' { 'ALZ' }
            '2' {
                while ($true) {
                    Write-Host "`n  --- FinOps Explorer TUI ---" -ForegroundColor Cyan
                    Write-Host '  [1] Live / connected environment - choose data source in the TUI'
                    Write-Host '  [2] Local demo (FTKLocal)'
                    Write-Host '      Hub data is synthetic; other scans can query your REAL Azure tenant.' -ForegroundColor Yellow
                    Write-Host '      First run may download images/data and create a local container.'
                    Write-Host '  [3] Synthetic demo (Contoso) - invented data from the demo harness'
                    Write-Host '  [4] Local customer hub - customer exports loaded into a hub on this computer'
                    Write-Host '      Cost scans read the loaded exports; other scans query the Azure tenant you select.' -ForegroundColor Yellow
                    Write-Host '      Needs Docker Desktop. A new customer''s first start takes a few minutes.'
                    Write-Host '  [B] Back'
                    $choice = Read-LauncherChoice '  Select an option'
                    if ($choice -eq '1') { 'FinOps'; break }
                    if ($choice -eq '2') { 'FTKLocal'; break }
                    if ($choice -eq '3') { 'FinOpsDemo'; break }
                    if ($choice -eq '4') { 'LocalHub'; break }
                    if ($choice -eq 'B') { break }
                    Write-Host '  Not a valid choice.' -ForegroundColor Yellow
                }
            }
            '3' { 'ResourceTagger' }
            'Q' { return }
            default { Write-Host '  Not a valid choice.' -ForegroundColor Yellow }
        }
        if ($selection) {
            try {
                Start-LauncherWindow -Tool $selection -Configuration $Configuration -ConfigPath $ConfigPath -LauncherPath $LauncherPath
            }
            catch {
                Write-Host "  Launch failed: $($_.Exception.Message)" -ForegroundColor Red
                $null = Read-LauncherChoice '  Press Enter to return to the menu'
            }
        }
    }
}

if ($MyInvocation.InvocationName -eq '.') { return }
$ErrorActionPreference = 'Stop'
if (-not $IsWindows) { throw 'This launcher requires Windows (Azure ResourceTagger uses WPF).' }
$ConfigPath = [System.IO.Path]::GetFullPath($ConfigPath, $PWD.ProviderPath)
if (-not $PSBoundParameters.ContainsKey('ConfigPath') -and -not (Test-Path -LiteralPath $ConfigPath -PathType Leaf)) {
    # A fresh download has no personal settings yet, so start with the shipped example layout.
    $ConfigPath = Join-Path $PSScriptRoot 'launcher.example.psd1'
    Write-Host '  No launcher.local.psd1 found. Using launcher.example.psd1; copy it to launcher.local.psd1 to set your own paths.' -ForegroundColor Yellow
}
$configuration = Read-LauncherConfiguration -Path $ConfigPath
if ($Check) {
    $failed = $false
    $optional = @{ FTKLocal = 'FTKLocalScript'; FinOpsDemo = 'FinOpsDemoScript'; LocalHub = 'LocalHubScript' }
    foreach ($name in @('ALZ', 'FinOps', 'ResourceTagger', 'FTKLocal', 'FinOpsDemo', 'LocalHub')) {
        if ($optional.ContainsKey($name) -and -not $configuration[$optional[$name]]) {
            [pscustomobject]@{ Tool = $name; Status = 'Optional / not configured'; Detail = '' }
            continue
        }
        try {
            $target = Get-LauncherTarget -Tool $name -Configuration $configuration
            [pscustomobject]@{ Tool = $name; Status = 'Ready'; Detail = $target.Script }
        }
        catch {
            $failed = $true
            [pscustomobject]@{ Tool = $name; Status = 'Unavailable'; Detail = $_.Exception.Message }
        }
    }
    if ($failed) { throw 'One or more configured tools are unavailable. Correct the reported paths.' }
}
elseif ($Tool -eq 'Menu') {
    Show-LauncherMenu -Configuration $configuration -ConfigPath $ConfigPath -LauncherPath $PSCommandPath
}
else {
    Invoke-LauncherTool -Tool $Tool -Target (Get-LauncherTarget -Tool $Tool -Configuration $configuration)
}
