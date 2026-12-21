BeforeAll {
    $launcher = Join-Path $PSScriptRoot '..\Start-AzureToolLauncher.ps1'
    . $launcher

    function New-TestToolFile {
        param([string]$Path, [string]$Content = '# Test fixture')
        $null = New-Item -ItemType Directory -Path (Split-Path $Path) -Force
        Set-Content -LiteralPath $Path -Value $Content
        return $Path
    }

    $root = Join-Path $TestDrive "Tools with spaces [demo] O'Brien"
    $config = @{
        ALZScript = New-TestToolFile (Join-Path $root 'ALZ\Start-ALZDelivery.ps1')
        FinOpsToolkitRoot = Join-Path $root 'finops-toolkit'
        ResourceTaggerScript = New-TestToolFile (Join-Path $root 'Tagger\Start-ResourceTagger.ps1')
        FinOpsDemoScript = New-TestToolFile (Join-Path $root 'FinOps Demo\Start-Demo.ps1') @'
$env:LAUNCHER_TEST_DEMO = 'invoked'
$env:LAUNCHER_TEST_HUB = if ($env:FINOPS_HUB_KUSTO_URI) { 'inherited' } else { 'cleared' }
'@
        LocalHubScript = New-TestToolFile (Join-Path $root 'Local Hub\Start-LocalHub.ps1') @'
param([string]$Customer, [switch]$Load, [switch]$List)
if ($List) {
    [pscustomobject]@{ Customer = 'contoso'; Folder = 'unused' }
    [pscustomobject]@{ Customer = 'fabrikam'; Folder = 'unused' }
    return
}
$env:LAUNCHER_TEST_CUSTOMER = $Customer
$env:LAUNCHER_TEST_LOAD = [string]$Load
$env:FINOPS_HUB_KUSTO_URI = 'http://127.0.0.1:8082'
$env:FINOPS_HUB_KUSTO_DB = 'Hub'
'@
    }
    $starter = New-TestToolFile (Join-Path $config.FinOpsToolkitRoot 'src\powershell\Public\Start-FinOpsExplorer.ps1') @'
function Start-FinOpsExplorer {
    $env:LAUNCHER_TEST_TUI = 'invoked'
    $env:LAUNCHER_TEST_HUB = if ($env:FINOPS_HUB_KUSTO_URI) { 'inherited' } else { 'cleared' }
    $env:LAUNCHER_TEST_HUB_URI = $env:FINOPS_HUB_KUSTO_URI
}
'@
    $null = New-TestToolFile (Join-Path $config.FinOpsToolkitRoot 'src\powershell\Private\FinOpsMultitool\Invoke-FinOpsMultitool.ps1')
    $null = New-TestToolFile (Join-Path $config.FinOpsToolkitRoot 'src\powershell\Private\FinOpsMultitool\FinOpsMultitool.psm1')
    $demoFiles = @('_DemoSafety.ps1', '_FakeAzModules\Az.Accounts\Az.Accounts.psd1', 'Public\Start-FinOpsExplorer.ps1', 'Private\FinOpsExplorer\Invoke-FinOpsExplorer.ps1', 'Private\FinOpsExplorer\FinOpsExplorer.psm1')
    foreach ($path in $demoFiles) {
        $null = New-TestToolFile (Join-Path $root "FinOps Demo\$path")
    }
    foreach ($path in @('Initialize-LocalHub.ps1', 'Repair-FinOpsHubLocalCostPolicy.ps1', 'Import-FinOpsHubLocalCsv.ps1')) {
        $null = New-TestToolFile (Join-Path $root "Local Hub\$path")
    }

    function Clear-LauncherTestVariable {
        foreach ($name in 'TUI', 'HUB', 'HUB_URI', 'DEMO', 'REPO', 'CUSTOMER', 'LOAD') { Remove-Item "Env:LAUNCHER_TEST_$name" -ErrorAction SilentlyContinue }
    }
}

Describe 'Portable configuration' {
    It 'resolves a relative config filename from the PowerShell working directory' {
        $path = New-TestToolFile (Join-Path $TestDrive 'relative-settings\launcher.local.psd1') "@{ ALZScript = '..\ALZ\Start-ALZDelivery.ps1' }"
        Push-Location -LiteralPath (Split-Path $path)
        try {
            (Read-LauncherConfiguration -Path '.\launcher.local.psd1').ALZScript |
                Should -Be (Join-Path $TestDrive 'ALZ\Start-ALZDelivery.ps1')
        }
        finally { Pop-Location }
    }

    It 'resolves relative paths against the config folder, not the current directory' {
        $path = New-TestToolFile (Join-Path $TestDrive 'settings\launcher.local.psd1') @'
@{
    ALZScript = '..\ALZ\Start-ALZDelivery.ps1'
    FinOpsToolkitRoot = '..\finops-toolkit'
    ResourceTaggerScript = '..\Tagger\Start-ResourceTagger.ps1'
    FinOpsDemoScript = ''
}
'@
        $result = Read-LauncherConfiguration -Path $path
        $result.ALZScript | Should -Be (Join-Path $TestDrive 'ALZ\Start-ALZDelivery.ps1')
        $result.FinOpsDemoScript | Should -Be ''
    }

    It 'still loads a configuration that sets the retired FTKLocalScript, with a warning' {
        $path = New-TestToolFile (Join-Path $TestDrive 'retired\launcher.local.psd1') "@{ ALZScript = 'ALZ\Start-ALZDelivery.ps1'; FTKLocalScript = 'FTKLocal\Start-DemoEnvironment.ps1' }"
        $result = Read-LauncherConfiguration -Path $path -WarningVariable warnings -WarningAction SilentlyContinue
        $result.ALZScript | Should -Be (Join-Path $TestDrive 'retired\ALZ\Start-ALZDelivery.ps1')
        $result.ContainsKey('FTKLocalScript') | Should -BeFalse
        $warnings | Should -HaveCount 1
        "$warnings" | Should -BeLike "*'FTKLocalScript'*no longer used*"
    }

    It 'preserves absolute paths containing spaces, apostrophes and brackets' {
        $path = New-TestToolFile (Join-Path $TestDrive 'absolute.psd1') (
            "@{ ALZScript = '$($config.ALZScript.Replace("'", "''"))' }"
        )
        (Read-LauncherConfiguration -Path $path).ALZScript | Should -Be $config.ALZScript
    }

    It 'explains how to create a missing local configuration' {
        { Read-LauncherConfiguration -Path (Join-Path $TestDrive 'missing.psd1') } |
            Should -Throw '*launcher.example.psd1*'
    }

    It 'rejects misspelled keys instead of silently ignoring them' {
        $path = New-TestToolFile (Join-Path $TestDrive 'typo.psd1') "@{ FinOpsRoot = 'x' }"
        { Read-LauncherConfiguration -Path $path } | Should -Throw '*Unknown configuration key*'
    }

    It 'rejects non-string path values' {
        $path = New-TestToolFile (Join-Path $TestDrive 'invalid.psd1') '@{ ALZScript = 42 }'
        { Read-LauncherConfiguration -Path $path } | Should -Throw '*must be a string*'
    }
}

Describe 'Tool resolution and execution' {
    BeforeEach {
        # These tests run tool stand-ins in-process, so the real sign-in prompt must never open.
        Mock Select-LauncherAzureSignIn { $true }
        # A hub window you have open must not block the local customer hub tests.
        $script:leasePath = Join-Path $TestDrive 'local-hub.lock'
        Mock Get-LauncherLocalHubLeasePath { $script:leasePath }
    }

    It 'selects the public TUI function file' {
        $target = Get-LauncherTarget -Tool FinOps -Configuration $config
        $target.Script | Should -Be $starter
        $target.Function | Should -Be 'Start-FinOpsExplorer'
        $target.Script | Should -Not -Match 'AzureFinOpsScanner'
    }

    It 'retains the ALZ and ResourceTagger entry points' {
        (Get-LauncherTarget -Tool ALZ -Configuration $config).Script | Should -Be $config.ALZScript
        (Get-LauncherTarget -Tool ResourceTagger -Configuration $config).Script | Should -Be $config.ResourceTaggerScript
    }

    It 'recognizes a complete standalone public preview download' {
        $standalone = $config.Clone()
        $standalone.FinOpsToolkitRoot = Join-Path $TestDrive 'standalone preview'
        $public = New-TestToolFile (Join-Path $standalone.FinOpsToolkitRoot 'Public\Start-FinOpsExplorer.ps1')
        $null = New-TestToolFile (Join-Path $standalone.FinOpsToolkitRoot 'Private\FinOpsMultitool\Invoke-FinOpsMultitool.ps1')
        $null = New-TestToolFile (Join-Path $standalone.FinOpsToolkitRoot 'Private\FinOpsMultitool\FinOpsMultitool.psm1')
        $target = Get-LauncherTarget -Tool FinOps -Configuration $standalone
        $target.Script | Should -Be $public
        $target.Function | Should -Be 'Start-FinOpsExplorer'
    }

    It 'recognizes a download with the renamed FinOps Explorer runtime' {
        $renamed = $config.Clone()
        $renamed.FinOpsToolkitRoot = Join-Path $TestDrive 'renamed runtime'
        $public = New-TestToolFile (Join-Path $renamed.FinOpsToolkitRoot 'Public\Start-FinOpsExplorer.ps1')
        $null = New-TestToolFile (Join-Path $renamed.FinOpsToolkitRoot 'Private\FinOpsExplorer\Invoke-FinOpsExplorer.ps1')
        $null = New-TestToolFile (Join-Path $renamed.FinOpsToolkitRoot 'Private\FinOpsExplorer\FinOpsExplorer.psm1')
        $target = Get-LauncherTarget -Tool FinOps -Configuration $renamed
        $target.Script | Should -Be $public
        $target.Function | Should -Be 'Start-FinOpsExplorer'
        (Get-LauncherTarget -Tool LocalHub -Configuration $renamed).Starter | Should -Be $public
    }

    It 'names the current runtime files when a download is missing them' {
        $incomplete = $config.Clone()
        $incomplete.FinOpsToolkitRoot = Join-Path $TestDrive 'renamed runtime without module'
        $null = New-TestToolFile (Join-Path $incomplete.FinOpsToolkitRoot 'Public\Start-FinOpsExplorer.ps1')
        $null = New-TestToolFile (Join-Path $incomplete.FinOpsToolkitRoot 'Private\FinOpsExplorer\Invoke-FinOpsExplorer.ps1')
        { Get-LauncherTarget -Tool FinOps -Configuration $incomplete } | Should -Throw '*Private\FinOpsExplorer\FinOpsExplorer.psm1*'
        $empty = $config.Clone()
        $empty.FinOpsToolkitRoot = Join-Path $TestDrive 'explorer without runtime'
        $null = New-TestToolFile (Join-Path $empty.FinOpsToolkitRoot 'Public\Start-FinOpsExplorer.ps1')
        { Get-LauncherTarget -Tool FinOps -Configuration $empty } | Should -Throw '*Private\FinOpsExplorer\Invoke-FinOpsExplorer.ps1*'
    }

    It 'falls back to the legacy public entry point when Explorer is absent' {
        $legacyOnly = $config.Clone()
        $legacyOnly.FinOpsToolkitRoot = Join-Path $TestDrive 'legacy-only TUI'
        $legacy = New-TestToolFile (Join-Path $legacyOnly.FinOpsToolkitRoot 'Public\Start-FinOpsMultitool.ps1')
        $null = New-TestToolFile (Join-Path $legacyOnly.FinOpsToolkitRoot 'Private\FinOpsMultitool\Invoke-FinOpsMultitool.ps1')
        $null = New-TestToolFile (Join-Path $legacyOnly.FinOpsToolkitRoot 'Private\FinOpsMultitool\FinOpsMultitool.psm1')
        $target = Get-LauncherTarget -Tool FinOps -Configuration $legacyOnly
        $target.Script | Should -Be $legacy
        $target.Function | Should -Be 'Start-FinOpsMultitool'
    }

    It 'rejects a standalone download missing its private implementation' {
        $standalone = $config.Clone()
        $standalone.FinOpsToolkitRoot = Join-Path $TestDrive 'incomplete standalone'
        $null = New-TestToolFile (Join-Path $standalone.FinOpsToolkitRoot 'Public\Start-FinOpsMultitool.ps1')
        { Get-LauncherTarget -Tool FinOps -Configuration $standalone } |
            Should -Throw '*Invoke-FinOpsMultitool.ps1*'
    }

    It 'prefers source layout over standalone layout when both are present' {
        $null = New-TestToolFile (Join-Path $config.FinOpsToolkitRoot 'Public\Start-FinOpsMultitool.ps1')
        (Get-LauncherTarget -Tool FinOps -Configuration $config).Script | Should -Be $starter
    }

    It 'runs the synthetic demo from its own harness, not the configured TUI' {
        $target = Get-LauncherTarget -Tool FinOpsDemo -Configuration $config
        $target.Script | Should -Be $config.FinOpsDemoScript
        $target.Script | Should -Not -BeLike "$($config.FinOpsToolkitRoot)*"
    }

    It 'treats the synthetic demo as optional but fails clearly when selected unconfigured' {
        $withoutDemo = $config.Clone()
        $withoutDemo.FinOpsDemoScript = ''
        { Get-LauncherTarget -Tool FinOpsDemo -Configuration $withoutDemo } | Should -Throw '*FinOpsDemoScript*'
        { Get-LauncherTarget -Tool FinOps -Configuration $withoutDemo } | Should -Not -Throw
    }

    It 'treats the local customer hub as optional but fails clearly when selected unconfigured' {
        $withoutHub = $config.Clone()
        $withoutHub.LocalHubScript = ''
        { Get-LauncherTarget -Tool LocalHub -Configuration $withoutHub } | Should -Throw '*LocalHubScript*'
        { Get-LauncherTarget -Tool FinOps -Configuration $withoutHub } | Should -Not -Throw
    }

    It 'resolves the local customer hub with the TUI it starts and the scripts it needs' {
        $target = Get-LauncherTarget -Tool LocalHub -Configuration $config
        $target.Script | Should -Be $config.LocalHubScript
        $target.Starter | Should -Be $starter
        $target.Function | Should -Be 'Start-FinOpsExplorer'
        $incomplete = $config.Clone()
        $incomplete.LocalHubScript = New-TestToolFile (Join-Path $TestDrive 'hub without loader\Start-LocalHub.ps1')
        foreach ($path in @('Initialize-LocalHub.ps1', 'Repair-FinOpsHubLocalCostPolicy.ps1')) {
            $null = New-TestToolFile (Join-Path $TestDrive "hub without loader\$path")
        }
        { Get-LauncherTarget -Tool LocalHub -Configuration $incomplete } | Should -Throw '*Import-FinOpsHubLocalCsv.ps1*'
    }

    It 'rejects a demo without its Azure stand-ins or safety check' {
        $incomplete = $config.Clone()
        $incomplete.FinOpsDemoScript = New-TestToolFile (Join-Path $TestDrive 'demo without fakes\Start-Demo.ps1')
        foreach ($path in $demoFiles | Where-Object { $_ -notlike '_FakeAzModules*' }) {
            $null = New-TestToolFile (Join-Path $TestDrive "demo without fakes\$path")
        }
        { Get-LauncherTarget -Tool FinOpsDemo -Configuration $incomplete } | Should -Throw '*Az.Accounts.psd1*'
        $null = New-TestToolFile (Join-Path $TestDrive 'demo without fakes\_FakeAzModules\Az.Accounts\Az.Accounts.psd1')
        Remove-Item -LiteralPath (Join-Path $TestDrive 'demo without fakes\_DemoSafety.ps1')
        { Get-LauncherTarget -Tool FinOpsDemo -Configuration $incomplete } | Should -Throw '*_DemoSafety.ps1*'
    }

    It 'rejects a demo still on the older Multitool layout' {
        $older = $config.Clone()
        $older.FinOpsDemoScript = New-TestToolFile (Join-Path $TestDrive 'older demo\Start-Demo.ps1')
        foreach ($path in @('_DemoAzureMocks.ps1', 'Public\Start-FinOpsMultitool.ps1', 'Private\FinOpsMultitool\Invoke-FinOpsMultitool.ps1', 'Private\FinOpsMultitool\FinOpsMultitool.psm1')) {
            $null = New-TestToolFile (Join-Path $TestDrive "older demo\$path")
        }
        { Get-LauncherTarget -Tool FinOpsDemo -Configuration $older } | Should -Throw '*Missing file for FinOpsDemo*'
    }

    It 'rejects an incomplete FinOps source checkout' {
        $incomplete = $config.Clone()
        $incomplete.FinOpsToolkitRoot = Join-Path $TestDrive 'incomplete'
        $null = New-TestToolFile (Join-Path $incomplete.FinOpsToolkitRoot 'src\powershell\Public\Start-FinOpsMultitool.ps1')
        { Get-LauncherTarget -Tool FinOps -Configuration $incomplete } | Should -Throw '*Invoke-FinOpsMultitool.ps1*'
    }

    It 'does not treat a directory as an executable script' {
        $invalid = $config.Clone()
        $invalid.ALZScript = $root
        { Get-LauncherTarget -Tool ALZ -Configuration $invalid } | Should -Throw '*Missing file*'
    }

    It 'actually calls the TUI function and clears inherited local hub overrides only during the run' {
        $oldUri = $env:FINOPS_HUB_KUSTO_URI
        $oldDb = $env:FINOPS_HUB_KUSTO_DB
        $location = Get-Location
        try {
            $env:FINOPS_HUB_KUSTO_URI = 'http://localhost:8082'
            $env:FINOPS_HUB_KUSTO_DB = 'Hub'
            Invoke-LauncherTool -Tool FinOps -Target (Get-LauncherTarget -Tool FinOps -Configuration $config)
            $env:LAUNCHER_TEST_TUI | Should -Be 'invoked'
            $env:LAUNCHER_TEST_HUB | Should -Be 'cleared'
            $env:FINOPS_HUB_KUSTO_URI | Should -Be 'http://localhost:8082'
            $env:FINOPS_HUB_KUSTO_DB | Should -Be 'Hub'
            (Get-Location).Path | Should -Be $location.Path
        }
        finally {
            $env:FINOPS_HUB_KUSTO_URI = $oldUri
            $env:FINOPS_HUB_KUSTO_DB = $oldDb
            $env:LAUNCHER_TEST_TUI = $null
            $env:LAUNCHER_TEST_HUB = $null
        }
    }

    It 'runs the synthetic demo with inherited local hub overrides cleared only during the run' {
        $oldUri = $env:FINOPS_HUB_KUSTO_URI
        $oldDb = $env:FINOPS_HUB_KUSTO_DB
        $location = Get-Location
        try {
            $env:FINOPS_HUB_KUSTO_URI = 'http://localhost:8082'
            $env:FINOPS_HUB_KUSTO_DB = 'Hub'
            Invoke-LauncherTool -Tool FinOpsDemo -Target (Get-LauncherTarget -Tool FinOpsDemo -Configuration $config)
            $env:LAUNCHER_TEST_DEMO | Should -Be 'invoked'
            $env:LAUNCHER_TEST_HUB | Should -Be 'cleared'
            $env:FINOPS_HUB_KUSTO_URI | Should -Be 'http://localhost:8082'
            $env:FINOPS_HUB_KUSTO_DB | Should -Be 'Hub'
            (Get-Location).Path | Should -Be $location.Path
        }
        finally {
            $env:FINOPS_HUB_KUSTO_URI = $oldUri
            $env:FINOPS_HUB_KUSTO_DB = $oldDb
            $env:LAUNCHER_TEST_DEMO = $null
            $env:LAUNCHER_TEST_HUB = $null
        }
    }

    It 'starts the chosen customer''s hub with a load and runs the TUI on it, restoring overrides afterward' {
        Mock Write-Host {}
        $script:choices = [System.Collections.Generic.Queue[string]]::new()
        foreach ($choice in @('3', '2')) { $script:choices.Enqueue($choice) }
        Mock Read-LauncherChoice { $script:choices.Dequeue() }
        $oldUri = $env:FINOPS_HUB_KUSTO_URI
        $oldDb = $env:FINOPS_HUB_KUSTO_DB
        $location = Get-Location
        try {
            $env:FINOPS_HUB_KUSTO_URI = 'https://previous.example'
            $env:FINOPS_HUB_KUSTO_DB = 'Previous'
            Invoke-LauncherTool -Tool LocalHub -Target (Get-LauncherTarget -Tool LocalHub -Configuration $config)
            $env:LAUNCHER_TEST_CUSTOMER | Should -Be 'fabrikam'
            $env:LAUNCHER_TEST_LOAD | Should -Be 'True'
            $env:LAUNCHER_TEST_TUI | Should -Be 'invoked'
            $env:LAUNCHER_TEST_HUB_URI | Should -Be 'http://127.0.0.1:8082'
            $env:FINOPS_HUB_KUSTO_URI | Should -Be 'https://previous.example'
            $env:FINOPS_HUB_KUSTO_DB | Should -Be 'Previous'
            (Get-Location).Path | Should -Be $location.Path
            $script:choices.Count | Should -Be 0
            Should -Invoke Write-Host -ParameterFilter { $Object -like '*Not a valid choice*' } -Times 1 -Exactly
        }
        finally {
            $env:FINOPS_HUB_KUSTO_URI = $oldUri
            $env:FINOPS_HUB_KUSTO_DB = $oldDb
            Clear-LauncherTestVariable
        }
    }

    It 'starts a new customer''s hub from a typed name, asking again for an invalid one' {
        Mock Write-Host {}
        $script:choices = [System.Collections.Generic.Queue[string]]::new()
        foreach ($choice in @('N', 'BAD NAME!', 'CONTOSO-WEST')) { $script:choices.Enqueue($choice) }
        Mock Read-LauncherChoice { $script:choices.Dequeue() }
        try {
            Invoke-LauncherTool -Tool LocalHub -Target (Get-LauncherTarget -Tool LocalHub -Configuration $config)
            $env:LAUNCHER_TEST_CUSTOMER | Should -Be 'contoso-west'
            $env:LAUNCHER_TEST_TUI | Should -Be 'invoked'
            Should -Invoke Write-Host -ParameterFilter { $Object -like '*Use up to 40 letters*' } -Times 1 -Exactly
        }
        finally { Clear-LauncherTestVariable }
    }

    It 'refuses Windows device names as a new customer name and asks again' {
        Mock Write-Host {}
        $script:choices = [System.Collections.Generic.Queue[string]]::new()
        foreach ($choice in @('N', 'CON', 'nul', 'COM1', 'CONTOSO')) { $script:choices.Enqueue($choice) }
        Mock Read-LauncherChoice { $script:choices.Dequeue() }
        try {
            Invoke-LauncherTool -Tool LocalHub -Target (Get-LauncherTarget -Tool LocalHub -Configuration $config)
            $env:LAUNCHER_TEST_CUSTOMER | Should -Be 'contoso'
            Should -Invoke Write-Host -ParameterFilter { $Object -like "*Windows can't use*" } -Times 3 -Exactly
        }
        finally { Clear-LauncherTestVariable }
    }

    It 'starts nothing while another window holds the local customer hub, then works once it closes' {
        Mock Write-Host {}
        Mock Read-LauncherChoice { '2' }
        $other = [System.IO.FileStream]::new($script:leasePath, 'OpenOrCreate', 'ReadWrite', 'None')
        try {
            $target = Get-LauncherTarget -Tool LocalHub -Configuration $config
            Invoke-LauncherTool -Tool LocalHub -Target $target
            $env:LAUNCHER_TEST_CUSTOMER | Should -BeNullOrEmpty
            $env:LAUNCHER_TEST_TUI | Should -BeNullOrEmpty
            Should -Invoke Read-LauncherChoice -Times 0 -Exactly
            Should -Invoke Write-Host -ParameterFilter { $Object -like '*Another launcher window*' } -Times 1 -Exactly
            $other.Dispose()
            Invoke-LauncherTool -Tool LocalHub -Target $target
            $env:LAUNCHER_TEST_CUSTOMER | Should -Be 'fabrikam'
        }
        finally {
            $other.Dispose()
            Clear-LauncherTestVariable
        }
    }

    It 'releases the local customer hub when the run is cancelled or the hub script fails' {
        Mock Write-Host {}
        Mock Read-LauncherChoice { 'Q' }
        $failing = $config.Clone()
        $failing.LocalHubScript = New-TestToolFile (Join-Path $TestDrive 'failing hub\Start-LocalHub.ps1') @'
param([string]$Customer, [switch]$Load, [switch]$List)
if ($List) { [pscustomobject]@{ Customer = 'contoso'; Folder = 'unused' }; return }
throw 'Hub failed'
'@
        foreach ($path in @('Initialize-LocalHub.ps1', 'Repair-FinOpsHubLocalCostPolicy.ps1', 'Import-FinOpsHubLocalCsv.ps1')) {
            $null = New-TestToolFile (Join-Path $TestDrive "failing hub\$path")
        }
        Invoke-LauncherTool -Tool LocalHub -Target (Get-LauncherTarget -Tool LocalHub -Configuration $config)
        [System.IO.FileStream]::new($script:leasePath, 'OpenOrCreate', 'ReadWrite', 'None').Dispose()
        Mock Read-LauncherChoice { '1' }
        { Invoke-LauncherTool -Tool LocalHub -Target (Get-LauncherTarget -Tool LocalHub -Configuration $failing) } | Should -Throw '*Hub failed*'
        [System.IO.FileStream]::new($script:leasePath, 'OpenOrCreate', 'ReadWrite', 'None').Dispose()
    }

    It 'starts nothing when the customer choice is cancelled' {
        Mock Write-Host {}
        $script:choices = [System.Collections.Generic.Queue[string]]::new()
        foreach ($choice in @('Q', 'N', 'Q')) { $script:choices.Enqueue($choice) }
        Mock Read-LauncherChoice { $script:choices.Dequeue() }
        try {
            $target = Get-LauncherTarget -Tool LocalHub -Configuration $config
            Invoke-LauncherTool -Tool LocalHub -Target $target
            Invoke-LauncherTool -Tool LocalHub -Target $target
            $env:LAUNCHER_TEST_CUSTOMER | Should -BeNullOrEmpty
            $env:LAUNCHER_TEST_TUI | Should -BeNullOrEmpty
            Should -Invoke Write-Host -ParameterFilter { $Object -like '*Cancelled*' } -Times 2 -Exactly
            Should -Invoke Select-LauncherAzureSignIn -Times 0 -Exactly
        }
        finally { Clear-LauncherTestVariable }
    }

    It 'propagates child tool errors and restores the working directory' {
        $bad = New-TestToolFile (Join-Path $TestDrive 'bad\Start-ALZDelivery.ps1') "throw 'Tool failed'"
        $location = Get-Location
        { Invoke-LauncherTool -Tool ALZ -Target @{ Script = $bad } } | Should -Throw '*Tool failed*'
        (Get-Location).Path | Should -Be $location.Path
    }

    It 'asks which Azure sign-in to use only for the live TUI and the local customer hub' {
        Mock Write-Host {}
        Mock Read-LauncherChoice { '1' }
        try {
            Invoke-LauncherTool -Tool FinOps -Target (Get-LauncherTarget -Tool FinOps -Configuration $config)
            Invoke-LauncherTool -Tool LocalHub -Target (Get-LauncherTarget -Tool LocalHub -Configuration $config)
            Should -Invoke Select-LauncherAzureSignIn -Times 2 -Exactly
            Invoke-LauncherTool -Tool FinOpsDemo -Target (Get-LauncherTarget -Tool FinOpsDemo -Configuration $config)
            Invoke-LauncherTool -Tool ALZ -Target (Get-LauncherTarget -Tool ALZ -Configuration $config)
            Invoke-LauncherTool -Tool ResourceTagger -Target (Get-LauncherTarget -Tool ResourceTagger -Configuration $config)
            Should -Invoke Select-LauncherAzureSignIn -Times 2 -Exactly
        }
        finally { Clear-LauncherTestVariable }
    }

    It 'starts nothing when the sign-in prompt is cancelled' {
        Mock Select-LauncherAzureSignIn { $false }
        Mock Write-Host {}
        Mock Read-LauncherChoice { '1' }
        try {
            Invoke-LauncherTool -Tool FinOps -Target (Get-LauncherTarget -Tool FinOps -Configuration $config)
            Invoke-LauncherTool -Tool LocalHub -Target (Get-LauncherTarget -Tool LocalHub -Configuration $config)
            $env:LAUNCHER_TEST_TUI | Should -BeNullOrEmpty
            $env:LAUNCHER_TEST_CUSTOMER | Should -BeNullOrEmpty
            Should -Invoke Write-Host -ParameterFilter { $Object -like '*Cancelled*' } -Times 2 -Exactly
        }
        finally { Clear-LauncherTestVariable }
    }
}

Describe 'Azure sign-in selection' {
    BeforeAll {
        function New-TestAzureContext {
            param([string]$Name, [string]$Account, [string]$Tenant, [string]$HomeTenant)
            [pscustomobject]@{
                Name    = $Name
                Account = [pscustomobject]@{
                    Id                 = $Account
                    ExtendedProperties = if ($HomeTenant) { @{ HomeAccountId = "00000000-0000-0000-0000-000000000000.$HomeTenant" } } else { @{} }
                }
                Tenant  = [pscustomobject]@{ Id = $Tenant }
            }
        }
        $tenantA = 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa'
        $tenantB = 'bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb'
        $tenantC = 'cccccccc-cccc-cccc-cccc-cccccccccccc'
        $customer = New-TestAzureContext 'customer-1' 'customer-account' $tenantA $tenantA
        $customerSecond = New-TestAzureContext 'customer-2' 'customer-account' $tenantA $tenantA
        # The guest context sorts first by name, so only the home-tenant rule can pick the work context.
        $guest = New-TestAzureContext 'guest-1' 'work-account' $tenantC $tenantB
        $work = New-TestAzureContext 'work-1' 'work-account' $tenantB $tenantB
    }

    It 'lists one choice per account in a stable order and marks the saved default' {
        $choices = @(Get-LauncherSignInChoice -Context @($work, $guest, $customerSecond, $customer) -Default $customerSecond)
        ($choices.Account -join '|') | Should -Be 'customer-account|work-account'
        ($choices.IsDefault -join '|') | Should -Be 'True|False'
        $choices[0].Context.Name | Should -Be 'customer-2'
    }

    It 'starts a non-default account in its home tenant when that context is saved' {
        $choices = @(Get-LauncherSignInChoice -Context @($guest, $work) -Default $customer)
        $choices.Count | Should -Be 1
        $choices[0].Context.Name | Should -Be 'work-1'
        $choices[0].IsDefault | Should -BeFalse
    }

    It 'falls back to the first saved context when the home tenant has none' {
        $choices = @(Get-LauncherSignInChoice -Context @($guest) -Default $null)
        $choices[0].Context.Name | Should -Be 'guest-1'
    }

    It 'copes with contexts that record no home tenant' {
        $bare = New-TestAzureContext 'bare-1' 'bare-account' $tenantA
        @(Get-LauncherSignInChoice -Context @($bare) -Default $null)[0].Context.Name | Should -Be 'bare-1'
    }

    Context 'prompting' {
        BeforeEach {
            $script:answers = [System.Collections.Generic.Queue[string]]::new()
            $script:azure = [pscustomobject]@{ Default = $customer; All = @($customer, $work, $guest) }
            Mock Write-Host {}
            Mock Test-LauncherInteractive { $true }
            Mock Get-LauncherAzureContext { $script:azure }
            Mock Switch-LauncherAzureContext {}
            Mock Read-LauncherChoice { $script:answers.Dequeue() }
        }

        It 'does not ask when the console is not interactive' {
            Mock Test-LauncherInteractive { $false }
            Select-LauncherAzureSignIn | Should -BeTrue
            Should -Invoke Get-LauncherAzureContext -Times 0 -Exactly
            Should -Invoke Read-LauncherChoice -Times 0 -Exactly
        }

        It 'does not ask when Az.Accounts is unavailable' {
            $script:azure = $null
            Select-LauncherAzureSignIn | Should -BeTrue
            Should -Invoke Read-LauncherChoice -Times 0 -Exactly
        }

        It 'does not ask when every saved context belongs to one account, even across tenants' {
            $script:azure = [pscustomobject]@{ Default = $work; All = @($work, $guest) }
            Select-LauncherAzureSignIn | Should -BeTrue
            Should -Invoke Read-LauncherChoice -Times 0 -Exactly
        }

        It 'keeps asking until a listed number is entered because Enter is not a default' {
            foreach ($answer in @('', 'x', '0', '3', '1')) { $script:answers.Enqueue($answer) }
            Select-LauncherAzureSignIn | Should -BeTrue
            Should -Invoke Read-LauncherChoice -Times 5 -Exactly
            Should -Invoke Switch-LauncherAzureContext -Times 0 -Exactly
        }

        It 'switches only this window to a different saved account' {
            $script:answers.Enqueue('2')
            Select-LauncherAzureSignIn | Should -BeTrue
            Should -Invoke Switch-LauncherAzureContext -Times 1 -Exactly -ParameterFilter { $Context.Name -eq 'work-1' }
        }

        It 'cancels without switching when Q is entered' {
            $script:answers.Enqueue('Q')
            Select-LauncherAzureSignIn | Should -BeFalse
            Should -Invoke Switch-LauncherAzureContext -Times 0 -Exactly
        }
    }
}

Describe 'Process launch and menu' {
    BeforeEach {
        Mock Start-Process { [pscustomobject]@{ Id = 12345 } }
        Mock Write-Host {}
        Mock Read-LauncherChoice { 'Q' }
    }

    It 'quotes the launcher and config paths and starts a clean STA PowerShell window' {
        Start-LauncherWindow -Tool FinOps -Configuration $config -ConfigPath 'C:\My tools\launcher.local.psd1' -LauncherPath 'C:\My tools\Start-AzureToolLauncher.ps1'
        Should -Invoke Start-Process -Times 1 -Exactly -ParameterFilter {
            $FilePath -eq (Join-Path $PSHOME 'pwsh.exe') -and
            $ArgumentList -contains '-NoProfile' -and
            $ArgumentList -contains '-STA' -and
            $ArgumentList -contains '-NoExit' -and
            $ArgumentList -contains '"C:\My tools\Start-AzureToolLauncher.ps1"' -and
            $ArgumentList -contains '"C:\My tools\launcher.local.psd1"' -and
            $ArgumentList -contains 'FinOps'
        }
    }

    It 'does not spawn a process for a missing tool' {
        $invalid = $config.Clone()
        $invalid.ALZScript = Join-Path $TestDrive 'absent.ps1'
        { Start-LauncherWindow -Tool ALZ -Configuration $invalid -ConfigPath 'x' -LauncherPath $launcher } |
            Should -Throw '*Missing file*'
        Should -Invoke Start-Process -Times 0 -Exactly
    }

    It 'does not spawn a process under WhatIf' {
        Start-LauncherWindow -Tool FinOps -Configuration $config -ConfigPath 'x' -LauncherPath $launcher -WhatIf
        Should -Invoke Start-Process -Times 0 -Exactly
    }

    It 'surfaces process creation failure' {
        Mock Start-Process { throw 'Process creation failed' }
        { Start-LauncherWindow -Tool FinOps -Configuration $config -ConfigPath 'x' -LauncherPath $launcher } |
            Should -Throw '*Process creation failed*'
    }

    It 'routes each menu choice and returns from the FinOps submenu' {
        $script:choices = [System.Collections.Generic.Queue[string]]::new()
        foreach ($choice in @('invalid', '1', '2', 'bad', '1', '2', '2', '2', '3', '2', 'B', '3', 'Q')) {
            $script:choices.Enqueue($choice)
        }
        Mock Read-LauncherChoice { $script:choices.Dequeue() }
        Mock Start-LauncherWindow {}
        Show-LauncherMenu -Configuration $config -ConfigPath 'x' -LauncherPath $launcher
        foreach ($expected in @('ALZ', 'FinOps', 'FinOpsDemo', 'LocalHub', 'ResourceTagger')) {
            Should -Invoke Start-LauncherWindow -Times 1 -Exactly -ParameterFilter { $Tool -eq $expected }
        }
        $script:choices.Count | Should -Be 0
    }

    It 'returns to the menu after a launch error' {
        $script:choices = [System.Collections.Generic.Queue[string]]::new()
        foreach ($choice in @('1', '', 'Q')) { $script:choices.Enqueue($choice) }
        Mock Read-LauncherChoice { $script:choices.Dequeue() }
        Mock Start-LauncherWindow { throw 'Unavailable' }
        { Show-LauncherMenu -Configuration $config -ConfigPath 'x' -LauncherPath $launcher } | Should -Not -Throw
        Should -Invoke Write-Host -ParameterFilter { $Object -like '*Unavailable*' } -Times 1
    }
}

Describe 'Real child-process smoke tests (stub tools only)' {
    BeforeAll {
        $integrationRoot = Join-Path $TestDrive "Portable install [test] O'Brien"
        $integrationConfig = New-TestToolFile (Join-Path $integrationRoot 'launcher.local.psd1') @'
@{
    ALZScript = 'ALZ\Start-ALZDelivery.ps1'
    FinOpsToolkitRoot = 'finops-toolkit'
    ResourceTaggerScript = 'Tagger\Start-ResourceTagger.ps1'
    FinOpsDemoScript = 'FinOps Demo\Start-Demo.ps1'
    LocalHubScript = 'Local Hub\Start-LocalHub.ps1'
}
'@
        $stub = @'
@{
    File = $PSCommandPath
    WorkingDirectory = (Get-Location).Path
    Apartment = [System.Threading.Thread]::CurrentThread.GetApartmentState().ToString()
} | ConvertTo-Json -Compress
'@
        foreach ($path in @('ALZ\Start-ALZDelivery.ps1', 'Tagger\Start-ResourceTagger.ps1', 'FinOps Demo\Start-Demo.ps1')) {
            $null = New-TestToolFile (Join-Path $integrationRoot $path) $stub
        }
        $null = New-TestToolFile (Join-Path $integrationRoot 'finops-toolkit\src\powershell\Public\Start-FinOpsExplorer.ps1') @'
function Start-FinOpsExplorer {
    @{
        Function = 'Start-FinOpsExplorer'
        HubOverride = $env:FINOPS_HUB_KUSTO_URI
        WorkingDirectory = (Get-Location).Path
        Apartment = [System.Threading.Thread]::CurrentThread.GetApartmentState().ToString()
    } | ConvertTo-Json -Compress
}
'@
        foreach ($path in @(
            'finops-toolkit\src\powershell\Private\FinOpsMultitool\Invoke-FinOpsMultitool.ps1',
            'finops-toolkit\src\powershell\Private\FinOpsMultitool\FinOpsMultitool.psm1',
            'FinOps Demo\_DemoSafety.ps1', 'FinOps Demo\_FakeAzModules\Az.Accounts\Az.Accounts.psd1', 'FinOps Demo\Public\Start-FinOpsExplorer.ps1',
            'FinOps Demo\Private\FinOpsExplorer\Invoke-FinOpsExplorer.ps1', 'FinOps Demo\Private\FinOpsExplorer\FinOpsExplorer.psm1',
            'Local Hub\Initialize-LocalHub.ps1', 'Local Hub\Repair-FinOpsHubLocalCostPolicy.ps1', 'Local Hub\Import-FinOpsHubLocalCsv.ps1'
        )) { $null = New-TestToolFile (Join-Path $integrationRoot $path) }
        $null = New-TestToolFile (Join-Path $integrationRoot 'Local Hub\Start-LocalHub.ps1') @'
param([string]$Customer, [switch]$Load, [switch]$List)
if ($List) { [pscustomobject]@{ Customer = 'contoso'; Folder = 'unused' }; return }
$env:FINOPS_HUB_KUSTO_URI = "http://127.0.0.1:8082/$Customer"
Write-Host "Stub hub for $Customer, load: $Load"
'@
        $pwsh = Join-Path $PSHOME 'pwsh.exe'
    }

    It 'executes the <Name> route correctly across a real pwsh boundary' -ForEach @(
        @{ Name = 'ALZ'; RelativePath = 'ALZ\Start-ALZDelivery.ps1' }
        @{ Name = 'ResourceTagger'; RelativePath = 'Tagger\Start-ResourceTagger.ps1' }
        @{ Name = 'FinOpsDemo'; RelativePath = 'FinOps Demo\Start-Demo.ps1' }
        @{ Name = 'FinOps'; RelativePath = 'finops-toolkit\src\powershell\Public\Start-FinOpsExplorer.ps1' }
    ) {
        $output = & $pwsh -NoLogo -NoProfile -STA -File $launcher -ConfigPath $integrationConfig -Tool $Name
        $LASTEXITCODE | Should -Be 0
        ($output -join "`n") | Should -Match ([regex]::Escape("Starting $Name from $(Join-Path $integrationRoot $RelativePath)"))
        $result = $output | Where-Object { $_ -like '{*' } | ConvertFrom-Json
        $result.Apartment | Should -Be 'STA'
        $result.WorkingDirectory | Should -Be (Split-Path (Join-Path $integrationRoot $RelativePath))
        if ($Name -eq 'FinOps') {
            $result.Function | Should -Be 'Start-FinOpsExplorer'
            $result.HubOverride | Should -BeNullOrEmpty
        }
        else {
            $result.File | Should -Be (Join-Path $integrationRoot $RelativePath)
        }
    }

    It 'validates paths without running any stub' {
        $output = & $pwsh -NoProfile -File $launcher -ConfigPath $integrationConfig -Check
        $LASTEXITCODE | Should -Be 0
        ($output -join "`n") | Should -Match 'Ready'
        ($output -join "`n") | Should -Not -Match 'WorkingDirectory'
    }

    It 'reports an unconfigured synthetic demo as optional during -Check' {
        $withoutDemo = New-TestToolFile (Join-Path $integrationRoot 'without-demo.local.psd1') ((Get-Content -LiteralPath $integrationConfig -Raw) -replace "(?m)^\s*FinOpsDemoScript = .*$", "    FinOpsDemoScript = ''")
        $output = & $pwsh -NoProfile -File $launcher -ConfigPath $withoutDemo -Check
        $LASTEXITCODE | Should -Be 0
        ($output -join "`n") | Should -Match 'FinOpsDemo\s+Optional / not configured'
    }

    It 'executes the local customer hub route across a real pwsh boundary' {
        $oldTmp, $oldTemp = $env:TMP, $env:TEMP
        try {
            # The lease lives in the temp folder; keep this run clear of a hub window you have open.
            $env:TMP = $env:TEMP = $TestDrive
            $output = '1' | & $pwsh -NoLogo -NoProfile -STA -File $launcher -ConfigPath $integrationConfig -Tool LocalHub
        }
        finally { $env:TMP, $env:TEMP = $oldTmp, $oldTemp }
        $LASTEXITCODE | Should -Be 0
        $text = $output -join "`n"
        $text | Should -Match ([regex]::Escape("Starting LocalHub from $(Join-Path $integrationRoot 'Local Hub\Start-LocalHub.ps1')"))
        $text | Should -Match 'Stub hub for contoso, load: True'
        $result = $output | Where-Object { $_ -like '{*' } | ConvertFrom-Json
        $result.Function | Should -Be 'Start-FinOpsExplorer'
        $result.HubOverride | Should -Be 'http://127.0.0.1:8082/contoso'
        $result.Apartment | Should -Be 'STA'
        $result.WorkingDirectory | Should -Be (Join-Path $integrationRoot 'finops-toolkit\src\powershell\Public')
    }

    It 'refuses a second local customer hub window while another process holds the lease' {
        $oldTmp, $oldTemp = $env:TMP, $env:TEMP
        $held = $null
        try {
            $env:TMP = $env:TEMP = $TestDrive
            $held = [System.IO.FileStream]::new((Join-Path $TestDrive 'AzureToolLauncher-LocalHub.lock'), 'OpenOrCreate', 'ReadWrite', 'None')
            $output = '1' | & $pwsh -NoLogo -NoProfile -STA -File $launcher -ConfigPath $integrationConfig -Tool LocalHub
        }
        finally {
            $held.Dispose()
            $env:TMP, $env:TEMP = $oldTmp, $oldTemp
        }
        $LASTEXITCODE | Should -Be 0
        $text = $output -join "`n"
        $text | Should -Match 'Another launcher window is running a local customer hub'
        $text | Should -Not -Match 'Stub hub for'
        $text | Should -Not -Match 'Start-FinOpsExplorer'
    }

    It 'reports the local customer hub as ready, or as optional when unconfigured, during -Check' {
        $output = & $pwsh -NoProfile -File $launcher -ConfigPath $integrationConfig -Check
        $LASTEXITCODE | Should -Be 0
        ($output -join "`n") | Should -Match 'LocalHub\s+Ready'
        $withoutHub = New-TestToolFile (Join-Path $integrationRoot 'without-hub.local.psd1') ((Get-Content -LiteralPath $integrationConfig -Raw) -replace "(?m)^\s*LocalHubScript = .*$", "    LocalHubScript = ''")
        $output = & $pwsh -NoProfile -File $launcher -ConfigPath $withoutHub -Check
        $LASTEXITCODE | Should -Be 0
        ($output -join "`n") | Should -Match 'LocalHub\s+Optional / not configured'
    }

    It 'executes the standalone preview TUI across a real pwsh boundary' {
        $standaloneConfig = New-TestToolFile (Join-Path $integrationRoot 'standalone.local.psd1') @'
@{ FinOpsToolkitRoot = 'standalone preview' }
'@
        $moduleRoot = Join-Path $integrationRoot 'standalone preview'
        $null = New-TestToolFile (Join-Path $moduleRoot 'Public\Start-FinOpsExplorer.ps1') @'
function Start-FinOpsExplorer {
    @{ Function = 'Standalone TUI'; WorkingDirectory = (Get-Location).Path } | ConvertTo-Json -Compress
}
'@
        foreach ($path in @('Private\FinOpsMultitool\Invoke-FinOpsMultitool.ps1', 'Private\FinOpsMultitool\FinOpsMultitool.psm1')) {
            $null = New-TestToolFile (Join-Path $moduleRoot $path)
        }
        $output = & $pwsh -NoLogo -NoProfile -STA -File $launcher -ConfigPath $standaloneConfig -Tool FinOps
        $LASTEXITCODE | Should -Be 0
        $result = $output | Where-Object { $_ -like '{*' } | ConvertFrom-Json
        $result.Function | Should -Be 'Standalone TUI'
        $result.WorkingDirectory | Should -Be (Join-Path $moduleRoot 'Public')
    }

    It 'executes an older legacy-only TUI installation across a real pwsh boundary' {
        $legacyConfig = New-TestToolFile (Join-Path $integrationRoot 'legacy.local.psd1') "@{ FinOpsToolkitRoot = 'legacy preview' }"
        $legacyRoot = Join-Path $integrationRoot 'legacy preview'
        $null = New-TestToolFile (Join-Path $legacyRoot 'Public\Start-FinOpsMultitool.ps1') "function Start-FinOpsMultitool { @{ Function = 'Legacy TUI'; WorkingDirectory = (Get-Location).Path } | ConvertTo-Json -Compress }"
        foreach ($path in @('Private\FinOpsMultitool\Invoke-FinOpsMultitool.ps1', 'Private\FinOpsMultitool\FinOpsMultitool.psm1')) {
            $null = New-TestToolFile (Join-Path $legacyRoot $path)
        }
        $output = & $pwsh -NoLogo -NoProfile -STA -File $launcher -ConfigPath $legacyConfig -Tool FinOps
        $LASTEXITCODE | Should -Be 0
        $result = $output | Where-Object { $_ -like '{*' } | ConvertFrom-Json
        $result.Function | Should -Be 'Legacy TUI'
        $result.WorkingDirectory | Should -Be (Join-Path $legacyRoot 'Public')
    }

    It 'exits nonzero when a configuration is missing' {
        $output = & $pwsh -NoProfile -File $launcher -ConfigPath (Join-Path $TestDrive 'not-there.psd1') -Check 2>&1
        $LASTEXITCODE | Should -Not -Be 0
        ($output -join "`n") | Should -Match 'Configuration not found'
    }

    It 'opens a fresh download without personal settings and reports a missing tool when selected' {
        $freshRoot = Join-Path $TestDrive 'fresh download\AzureToolLauncher'
        $null = New-Item -ItemType Directory -Path $freshRoot -Force
        Copy-Item -LiteralPath $launcher, (Join-Path $PSScriptRoot '..\launcher.example.psd1') -Destination $freshRoot
        $output = "1`n`nq" | & $pwsh -NoProfile -File (Join-Path $freshRoot 'Start-AzureToolLauncher.ps1') 2>&1
        $LASTEXITCODE | Should -Be 0
        $text = $output -join "`n"
        $text | Should -Match 'Using launcher\.example\.psd1'
        $text | Should -Match 'Launch failed: Missing file for ALZ'
        Test-Path -LiteralPath (Join-Path $freshRoot 'launcher.local.psd1') | Should -BeFalse
    }

    It 'prefers personal settings over the example when -ConfigPath is omitted' {
        $personalRoot = Join-Path $TestDrive 'personal settings\AzureToolLauncher'
        $null = New-Item -ItemType Directory -Path $personalRoot -Force
        Copy-Item -LiteralPath $launcher, (Join-Path $PSScriptRoot '..\launcher.example.psd1') -Destination $personalRoot
        $alz = Join-Path $integrationRoot 'ALZ\Start-ALZDelivery.ps1'
        $null = New-TestToolFile (Join-Path $personalRoot 'launcher.local.psd1') "@{ ALZScript = '$($alz -replace "'", "''")' }"
        $output = & $pwsh -NoLogo -NoProfile -STA -File (Join-Path $personalRoot 'Start-AzureToolLauncher.ps1') -Tool ALZ
        $LASTEXITCODE | Should -Be 0
        ($output -join "`n") | Should -Not -Match 'Using launcher\.example\.psd1'
        ($output | Where-Object { $_ -like '{*' } | ConvertFrom-Json).File | Should -Be $alz
    }

    It 'handles redirected menu input, lowercase choices, invalid selections and Back' {
        $output = "invalid`n2`nb`nq" | & $pwsh -NoProfile -File $launcher -ConfigPath $integrationConfig
        $LASTEXITCODE | Should -Be 0
        ($output -join "`n") | Should -Match 'Not a valid choice'
        ($output -join "`n") | Should -Match 'FinOps Explorer TUI'
    }

    It 'fails instead of looping forever at redirected end-of-input' {
        $output = '' | & $pwsh -NoProfile -File $launcher -ConfigPath $integrationConfig 2>&1
        $LASTEXITCODE | Should -Not -Be 0
        ($output -join "`n") | Should -Match 'input closed'
    }
}

Describe 'Portable desktop shortcut' {
    BeforeAll {
        $shortcutScript = Join-Path $PSScriptRoot '..\New-LauncherShortcut.ps1'
        $shortcutConfig = New-TestToolFile (Join-Path $TestDrive 'shortcut config.psd1') '@{}'
    }

    It 'creates a shortcut with quoted paths and a tool-independent icon' {
        $path = Join-Path $TestDrive 'Azure Tool Launcher.lnk'
        $null = & $shortcutScript -ShortcutPath $path -ConfigPath $shortcutConfig
        $shell = New-Object -ComObject WScript.Shell
        $shortcut = $null
        try {
            $shortcut = $shell.CreateShortcut($path)
            $shortcut.TargetPath | Should -Be (Join-Path $PSHOME 'pwsh.exe')
            $shortcut.Arguments | Should -BeLike '*-NoProfile*'
            $shortcut.Arguments | Should -BeLike "*-ConfigPath `"$shortcutConfig`"*"
            $shortcut.IconLocation | Should -Be "$(Join-Path $PSHOME 'pwsh.exe'),0"
        }
        finally {
            if ($null -ne $shortcut) { $null = [Runtime.InteropServices.Marshal]::ReleaseComObject($shortcut) }
            $null = [Runtime.InteropServices.Marshal]::ReleaseComObject($shell)
        }
        { & $shortcutScript -ShortcutPath $path -ConfigPath $shortcutConfig } | Should -Throw '*already exists*'
        { & $shortcutScript -ShortcutPath $path -ConfigPath $shortcutConfig -Force } | Should -Not -Throw
    }

    It 'honors WhatIf without writing a shortcut' {
        $path = Join-Path $TestDrive 'Not created.lnk'
        & $shortcutScript -ShortcutPath $path -ConfigPath $shortcutConfig -WhatIf
        Test-Path -LiteralPath $path | Should -BeFalse
    }
}
