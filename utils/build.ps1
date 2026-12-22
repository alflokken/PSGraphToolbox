<#
.SYNOPSIS
    Build script for PSGraphToolbox module.

.DESCRIPTION
    Concatenates all .ps1 files from src/ into a single .psm1 module file
    and generates a module manifest (.psd1) with exported functions and aliases.

    Only top-level functions (no indentation) are exported.

    After the build the offline test suite (tests\Invoke-Tests.ps1) runs against the new module. A failing test stops
    the build before the package is created. The live integration tests need a tenant and only run with -RunIntegration.

.PARAMETER ModuleVersion
    Version number for the module manifest (e.g., "1.0.0").

.PARAMETER RunIntegration
    Also run the live, read-only integration tests (connects to Microsoft Graph if not connected).

.EXAMPLE
    .\build.ps1 -ModuleVersion "1.0.0"

.EXAMPLE
    .\build.ps1 -ModuleVersion "1.0.0" -RunIntegration
#>
param (
    [Parameter(Mandatory)]
    [string]$ModuleVersion,

    [switch]$RunIntegration
)

if ( $PSVersionTable.PSVersion.Major -ne 5 ) { throw "build and test should be run in PowerShell 5.1" }

$ErrorActionPreference = "Stop"
$moduleName = "PsGraphToolbox"
$basePath = Split-Path $PSScriptRoot -Parent
$srcPath = Join-Path $basePath "src"
$outputPsm1 = Join-Path $basePath "$moduleName.psm1"
$outputPsd1 = Join-Path $basePath "$moduleName.psd1"

Write-Host "Building $moduleName v$ModuleVersion..." -ForegroundColor Cyan

# Get all .ps1 files recursively (exclude READMEs and other non-code files)
$files = Get-ChildItem -Path $srcPath -Filter "*.ps1" -Recurse | Sort-Object FullName
Write-Host "  Found $($files.Count) source files"

# Process files - concatenate content and extract exports
$moduleContent = @()
$functionsToExport = @()

foreach ($file in $files) {
    $content = Get-Content -Path $file.FullName -Raw
    $moduleContent += "# Source: $($file.Name)"
    $moduleContent += $content
    $moduleContent += ""
    
    $lines = Get-Content -Path $file.FullName
    # top-level PS function (avoid JS functions which has parentheses)
    foreach ($line in $lines) {
        if ($line -match "^function\s+([A-Za-z][\w-]+)" -and $line -notmatch '\(') { 
            $obj = New-Object -TypeName PSObject
            $obj | Add-Member -NotePropertyName Name -NotePropertyValue $Matches[1]
            $obj | Add-Member -NotePropertyName Category -NotePropertyValue (Split-Path -Path $file.DirectoryName -Leaf)
            $functionsToExport += $obj
        }
    }
}

# Write module file
$moduleContent | Set-Content -Path $outputPsm1 -Encoding UTF8
Write-Host "  Created: $outputPsm1" -ForegroundColor Green

# Build manifest
$manifestParams = @{
    Path              = $outputPsd1
    RootModule        = "$moduleName.psm1"
    ModuleVersion     = $ModuleVersion
    Author            = "Alf Lokken"
    Description       = "PowerShell toolkit for Microsoft Graph and Entra ID operations"
    Tags              =  @("Graph", "Entra", "Toolbox", "Automation")
    LicenseUri        = "https://raw.githubusercontent.com/alflokken/PSGraphToolbox/main/LICENSE.txt"
    ProjectUri        = "https://github.com/alflokken/PSGraphToolbox"
    Copyright         = "(c) Alf Lokken. All rights reserved."
    PowerShellVersion = "5.1"
    FunctionsToExport = $functionsToExport.Name
    AliasesToExport   = @()
    CmdletsToExport   = @()
    VariablesToExport = @()
    RequiredModules   = @("Microsoft.Graph.Authentication")
    GUID              = "a1f1337a-5a61-490a-8748-8af6bd836b52"
}

New-ModuleManifest @manifestParams
Write-Host "  Created: $outputPsd1" -ForegroundColor Green

# Summary
Write-Host "`nBuild complete!" -ForegroundColor Green
Write-Host "  Functions exported: $($functionsToExport.Count)" -ForegroundColor Gray

# Generate docs with platyPS
Write-Host "`nGenerating documentation..." -ForegroundColor Cyan

# Ensure platyPS is present
if ( !(Get-Module -ListAvailable -Name "platyPS") ) { Install-Module platyPS -Repository PSGallery -Force -Scope CurrentUser }
Import-Module platyPS -ErrorAction Stop
Import-Module $outputPsd1 -Force -ErrorAction Stop

foreach ( $func in $functionsToExport ) {
    try { New-MarkdownHelp -Command $func.Name -OutputFolder (join-path $basePath "docs\$($func.Category)") -Force | Out-Null }
    catch { throw $_ }
}

Write-Host "  Documentation generated in: $($basePath)\docs" -ForegroundColor Green

# tests: the offline suite is a gate; a failing test stops the build before the package is created
Write-Host "`nRunning tests (offline suite)..." -ForegroundColor Cyan
$testResult = & (Join-Path $basePath "tests\Invoke-Tests.ps1") -PassThru
$failedTests = $testResult.FailedCount + $testResult.FailedBlocksCount + $testResult.FailedContainersCount
if ( $failedTests -gt 0 ) { throw "Tests failed ($failedTests). Package not created. Fix the tests (or the code) and build again." }
Write-Host "  Tests passed: $($testResult.PassedCount)" -ForegroundColor Green

# live tests need a tenant, so they only run on request
if ( $RunIntegration ) {
    Write-Host "`nRunning integration tests (live, read-only)..." -ForegroundColor Cyan
    # no -Scopes: use whatever access the account already has (an explicit scope list forces a consent prompt for exactly those scopes)
    if ( !(Get-MgContext) ) { Connect-MgGraph -NoWelcome }
    $liveResult = & (Join-Path $basePath "tests\Invoke-Tests.ps1") -Integration -PassThru
    $failedLive = $liveResult.FailedCount + $liveResult.FailedBlocksCount + $liveResult.FailedContainersCount
    if ( $failedLive -gt 0 ) { throw "Integration tests failed ($failedLive). Package not created." }
}
else {
    Write-Host "`nTip: the integration tests (live, read-only) were not run." -ForegroundColor Yellow
    Write-Host "  Before a release, run them against your tenant:" -ForegroundColor Yellow
    Write-Host "    Connect-MgGraph        (any account with read access to users, groups, directory and organization)" -ForegroundColor Yellow
    Write-Host "    .\tests\Invoke-Tests.ps1 -Integration -Output Detailed" -ForegroundColor Yellow
    Write-Host "  or build with:  .\utils\build.ps1 -ModuleVersion $ModuleVersion -RunIntegration" -ForegroundColor Yellow
}

# Package (zip architecture: moduleName/moduleVersion/psm1 and psd1)
$zipPath = Join-Path $basePath "$moduleName.zip"
Write-Host "`nCreating package $zipPath ..." -ForegroundColor Cyan
$outputPsm1, $outputPsd1 | Compress-Archive -DestinationPath $zipPath -Force
Write-Host "  Package created: $zipPath" -ForegroundColor Green