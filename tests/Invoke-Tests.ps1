#Requires -Version 5.1
<#
.SYNOPSIS
    Runs the PSGraphToolbox tests.

.DESCRIPTION
    Default run = the gate: all offline tests, without Integration and KnownBug tests.

    -Integration  runs only the live tests (needs Connect-MgGraph; read-only).
    -KnownBugs    runs only the tests that describe defects that still exist. They are expected to fail; the script lists
                  the ones that unexpectedly pass (the defect is fixed: remove the KnownBug tag from that test).
    -BuildFromSource  builds the module from src\ into tests\.build and tests that build, so no Graph connection,
                  platyPS or utils\build.ps1 is needed (suited to a pipeline). Without it the tests use PsGraphToolbox.psd1 in the
                  repository root, and 'Built module matches src' fails if that file is stale.

.PARAMETER Path
    Test files or folders. Default: all of tests.

.PARAMETER Tag
    Run only tests with these tags (Unit, Safety, Module, Integration, KnownBug).

.PARAMETER ResultPath
    Write an NUnit XML result file (for a pipeline to publish).

.PARAMETER PassThru
    Return the Pester result object. Without it the script sets exit code 1 when a test failed (default run), so it can gate a pipeline.

.EXAMPLE
    .\tests\Invoke-Tests.ps1 -BuildFromSource
    Builds the module from src\ and runs the offline tests.

.EXAMPLE
    .\tests\Invoke-Tests.ps1 -Path .\tests\Mutating -Output Detailed
    Runs one folder with detailed output against PsGraphToolbox.psd1.

.EXAMPLE
    .\tests\Invoke-Tests.ps1 -KnownBugs
    Lists which known defects are still reproducible.
#>
[CmdletBinding()]
param(
    [string[]]$Path,
    [string[]]$Tag,
    [switch]$Integration,
    [switch]$KnownBugs,
    [switch]$BuildFromSource,
    [string]$ResultPath,
    [ValidateSet('None', 'Minimal', 'Normal', 'Detailed', 'Diagnostic')]
    [string]$Output = 'Normal',
    [switch]$PassThru
)

$ErrorActionPreference = 'Stop'
$testsRoot = $PSScriptRoot
$repoRoot = Split-Path $testsRoot -Parent
. (Join-Path $testsRoot 'TestSupport.ps1')

Import-Module Pester -MinimumVersion 5.5.0 -ErrorAction Stop

if ( $BuildFromSource ) {
    $buildDir = Join-Path $testsRoot '.build\PsGraphToolbox'
    if ( Test-Path $buildDir ) { Remove-Item $buildDir -Recurse -Force }
    New-Item -ItemType Directory -Path $buildDir -Force | Out-Null

    # same layout as utils\build.ps1: every src file in path order, preceded by a "# Source:" line, UTF-8 read explicitly
    $content = foreach ( $file in (Get-GtSourceFiles) ) {
        "# Source: $($file.Name)"
        Get-Content -Path $file.FullName -Raw -Encoding UTF8
        ''
    }
    $psm1 = Join-Path $buildDir 'PsGraphToolbox.psm1'
    $content | Set-Content -Path $psm1 -Encoding UTF8

    $manifest = @{
        Path              = (Join-Path $buildDir 'PsGraphToolbox.psd1')
        RootModule        = 'PsGraphToolbox.psm1'
        ModuleVersion     = '0.0.0'
        PowerShellVersion = '5.1'
        FunctionsToExport = @(Get-GtSourceFunctions | ForEach-Object { $_.Name })
        AliasesToExport   = @()
        CmdletsToExport   = @()
        VariablesToExport = @()
        RequiredModules   = @('Microsoft.Graph.Authentication')
    }
    New-ModuleManifest @manifest
    $env:PSGT_MODULE_PATH = $manifest.Path
    Write-Host "Built module from src\ -> $($manifest.Path)" -ForegroundColor Cyan
}
elseif ( -not (Test-Path (Join-Path $repoRoot 'PsGraphToolbox.psd1')) ) {
    throw 'PsGraphToolbox.psd1 not found. Run utils\build.ps1 or use -BuildFromSource.'
}

if ( [TimeZoneInfo]::Local.BaseUtcOffset -eq [TimeSpan]::Zero ) {
    Write-Warning 'The local time zone is UTC: UTC -> local conversion tests cannot detect a missing time shift here. Use another zone (CI does).'
}

$config = New-PesterConfiguration
$config.Run.Path = if ( $Path ) { $Path } else { $testsRoot }
$config.Run.PassThru = $true
$config.Output.Verbosity = $Output
$config.Filter.ExcludeTag = @('Integration', 'KnownBug')
if ( $Integration ) { $config.Filter.Tag = @('Integration'); $config.Filter.ExcludeTag = @() }
elseif ( $KnownBugs ) { $config.Filter.Tag = @('KnownBug'); $config.Filter.ExcludeTag = @() }
if ( $Tag ) { $config.Filter.Tag = $Tag }
if ( $ResultPath ) {
    $resultDir = Split-Path $ResultPath -Parent
    if ( $resultDir -and -not (Test-Path $resultDir) ) { New-Item -ItemType Directory -Path $resultDir -Force | Out-Null }
    $config.TestResult.Enabled = $true
    $config.TestResult.OutputPath = $ResultPath
}

$result = Invoke-Pester -Configuration $config

if ( $KnownBugs ) {
    Write-Host "`nKnown defects still reproducible: $($result.FailedCount)" -ForegroundColor Yellow
    foreach ( $test in $result.Passed ) { Write-Host "  FIXED? $($test.ExpandedPath) - remove its KnownBug tag" -ForegroundColor Green }
    if ( $PassThru ) { return $result }
    return
}

$broken = $result.FailedCount + $result.FailedBlocksCount + $result.FailedContainersCount
if ( $result.InconclusiveCount -gt 0 ) {
    Write-Warning "$($result.InconclusiveCount) test(s) were inconclusive (missing data or environment); they are not counted as passed:"
    foreach ( $test in $result.Inconclusive ) { Write-Host "  [?] $($test.ExpandedPath) $($test.ErrorRecord)" -ForegroundColor Yellow }
}
if ( $PassThru ) { return $result }
if ( $broken -gt 0 ) { exit 1 }
