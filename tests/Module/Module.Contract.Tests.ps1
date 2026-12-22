#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.5.0' }
<#
.SYNOPSIS
    Contract tests for the built module: it must match src/, export what src/ declares, and keep the safety conventions.
.DESCRIPTION
    - The tests in the other files run against the generated PsGraphToolbox.psm1. 'Built module matches src' fails when that
      file is stale, so a forgotten rebuild cannot make the suite test old code.
    - 'Safety conventions' finds every function that writes to Graph (POST/PATCH/PUT/DELETE) by static analysis, so a new
      mutating function without -WhatIf is caught without anyone remembering to add a test.
#>

BeforeDiscovery {
    . (Join-Path $PSScriptRoot '..\TestSupport.ps1')
    $sourceFileCases = @(Get-GtSourceFiles | ForEach-Object { @{ Name = $_.Name; Path = $_.FullName } })
    $nonAsciiFileCases = @(Get-GtSourceFiles | Where-Object { (Get-Content -Path $_.FullName -Raw -Encoding UTF8) -match '[^\x00-\x7F]' } | ForEach-Object { @{ Name = $_.Name; Path = $_.FullName } })
    $sourceFunctions = @(Get-GtSourceFunctions)
    $aliasCases = @($sourceFunctions | ForEach-Object { $fn = $_; foreach ( $alias in $fn.Aliases ) { @{ Alias = $alias; Function = $fn.Name } } })
    # POST is also used to read (batch, getByIds); activating one's own eligible PIM role is confirmed by the explicit call itself
    $notMutatingOrExempt = @{
        'Get-GtGraphDirectoryObjectsByIds' = 'POST getByIds is a read'
        'Invoke-GtGraphSingleBatchRequest' = 'POST $batch carries reads'
        'Invoke-GtPimRoleSelfActivation'   = 'activates the caller''s own eligible role; the explicit call is the confirmation'
    }
    $writerCases = @($sourceFunctions | Where-Object { $_.WriteMethods.Count -gt 0 -and -not $notMutatingOrExempt.ContainsKey($_.Name) } | ForEach-Object { @{ Name = $_.Name; Methods = ($_.WriteMethods -join '/') } })
    $confirmCases = @($sourceFunctions | Where-Object { $_.WriteMethods.Count -gt 0 -and -not $notMutatingOrExempt.ContainsKey($_.Name) -and $_.Parameters -contains 'Confirm' } | ForEach-Object { @{ Name = $_.Name } })
}

BeforeAll {
    . (Join-Path $PSScriptRoot '..\TestSupport.ps1')
    Import-GtTestModule
    $script:psm1Path = [System.IO.Path]::ChangeExtension((Get-GtTestModulePath), '.psm1')
    # newline and non-ASCII differences are ignored here: the encoding of the build is checked by its own test below
    function ConvertTo-ComparableText { param([string]$Text) return (($Text -replace "`r`n", "`n") -replace '[^\x00-\x7F]', '') }
    $script:psm1 = ConvertTo-ComparableText (Get-Content -Path $script:psm1Path -Raw -Encoding UTF8)
    $script:psm1Raw = Get-Content -Path $script:psm1Path -Raw -Encoding UTF8
    $script:sourceFunctions = @(Get-GtSourceFunctions)
    $script:module = Get-Module PsGraphToolbox

    # Exported functions that have no test yet, each group with the reason. THIS LIST MAY ONLY SHRINK:
    #  - a new function needs a test, not an entry here (an entry needs a reason and a reviewer's agreement);
    #  - when a function on the list gets a test, the test 'lists only functions without tests' fails until it is removed here.
    $script:untestedAllowlist = @(
        # simple search wrappers around Invoke-GtGraphRequest
        'Find-GtApplication', 'Find-GtDevice', 'Find-GtGroup', 'Find-GtServicePrincipal', 'Find-GtUser'
        # simple readers: build a query, call Invoke-GtGraphRequest / Invoke-GtGraphBatchRequest, shape the result
        'Get-GtAgentIdentities', 'Get-GtAgentUsers', 'Get-GtAuditLogsByObjectId', 'Get-GtAuditLogsPimActivations', 'Get-GtDevice'
        'Get-GtDomains', 'Get-GtGroup', 'Get-GtGroupMembers', 'Get-GtPimRoleAssignments', 'Get-GtTenantIdFromDomainName'
        'Get-GtTenantInfo', 'Get-GtTenantInformationByTenantId', 'Get-GtUser', 'Get-GtUserAuthenticationMethods'
        'Get-GtUserGroupMemberships', 'Get-GtUserOwnedDevices', 'Get-GtUserOwnedObjects', 'Get-GtUserSignIns'
        # reports: follow the pattern of Reports\Get-GtAppPermissionsReport.Tests.ps1 when one of them gains logic
        'Get-GtAppCredentialReport', 'Get-GtConditionalAccessPolicyReport', 'Get-GtDirectoryRecommendations'
        'Get-GtDirectoryRoleMemberReport', 'Get-GtSamlCertificateReport', 'Get-GtUserReport'
        # one-line wrapper around Write-Verbose
        'Write-GtVerbose'
    )
    # tests that run in the gate; live tests never run there, so a mention in them does not count (nor does this file)
    $testsRoot = Split-Path $PSScriptRoot -Parent
    $script:gateTestText = (Get-ChildItem -Path $testsRoot -Recurse -Filter '*.Tests.ps1' |
        Where-Object { $_.FullName -notmatch '\\Integration\\' -and $_.Name -ne 'Module.Contract.Tests.ps1' } |
        ForEach-Object { Get-Content -Path $_.FullName -Raw }) -join "`n"
    function Test-IsMentionedInTests { param([string]$Name) return ($script:gateTestText -match ('(?<![\w-])' + [regex]::Escape($Name) + '(?![\w-])')) }
}

AfterAll { Remove-GtTestModule }

Describe 'Built module matches src' -Tag 'Unit', 'Module' {
    It 'contains the current content of <Name>' -ForEach $sourceFileCases {
        $source = ConvertTo-ComparableText (Get-Content -Path $Path -Raw -Encoding UTF8)
        $script:psm1.Contains($source) | Should -BeTrue -Because "PsGraphToolbox.psm1 is stale: rebuild with utils\build.ps1 (or Invoke-Tests.ps1 -BuildFromSource)"
    }

    It 'keeps the non-ASCII characters of <Name> intact' -ForEach $nonAsciiFileCases -Tag 'KnownBug' {
        # build.ps1 reads the sources with Get-Content -Raw (no -Encoding UTF8) in Windows PowerShell 5.1, which turns UTF-8 text into mojibake
        $source = (Get-Content -Path $Path -Raw -Encoding UTF8) -replace "`r`n", "`n"
        ($script:psm1Raw -replace "`r`n", "`n").Contains($source) | Should -BeTrue
    }
}

Describe 'Exports' -Tag 'Unit', 'Module' {
    It 'exports every top-level function of src and nothing else (manifest)' {
        $manifest = Import-PowerShellDataFile -Path (Get-GtTestModulePath)
        $diff = Compare-Object -ReferenceObject @($sourceFunctions.Name) -DifferenceObject @($manifest.FunctionsToExport)
        $diff | Should -BeNullOrEmpty -Because "differences: $(($diff | ForEach-Object { "$($_.InputObject) ($($_.SideIndicator))" }) -join ', ') ('<=' only in src, '=>' only in manifest)"
    }

    It 'makes every function of the manifest available after import' {
        $diff = Compare-Object -ReferenceObject @($sourceFunctions.Name) -DifferenceObject @($module.ExportedFunctions.Keys)
        $diff | Should -BeNullOrEmpty
    }

    It 'has no duplicate function names across source files' {
        $duplicates = $sourceFunctions | Group-Object Name | Where-Object Count -gt 1
        $duplicates | Should -BeNullOrEmpty -Because "$($duplicates.Name -join ', ') defined twice: the later file silently wins"
    }

    It 'documents the aliases it declares: <Alias> for <Function> is exported' -ForEach $aliasCases -Tag 'KnownBug' {
        # the manifest sets AliasesToExport = @(), so the [Alias()] attributes of src/ never reach the user
        $module.ExportedAliases.Keys | Should -Contain $Alias
    }
}

Describe 'Test coverage of exported functions' -Tag 'Unit', 'Module' {
    It 'gives every exported function a test, or a reason in the allowlist' {
        $missing = @($sourceFunctions.Name | Where-Object { $_ -notin $untestedAllowlist -and -not (Test-IsMentionedInTests $_) })
        $missing | Should -BeNullOrEmpty -Because "no gate test mentions: $($missing -join ', '). Add a test file in the matching tests\ folder (Mutating\ for anything that writes to Graph). Only simple readers may go on the allowlist, with a reason."
    }

    It 'lists only functions without tests (remove a function from the allowlist once it has a test)' {
        $nowTested = @($untestedAllowlist | Where-Object { Test-IsMentionedInTests $_ })
        $nowTested | Should -BeNullOrEmpty -Because "these are tested now, remove them from the allowlist: $($nowTested -join ', ')"
    }

    It 'lists only functions that exist in src' {
        $unknown = @($untestedAllowlist | Where-Object { $_ -notin $sourceFunctions.Name })
        $unknown | Should -BeNullOrEmpty -Because "not in src any more, remove them from the allowlist: $($unknown -join ', ')"
    }

    It 'lists no function twice' {
        $duplicates = @($untestedAllowlist | Group-Object | Where-Object Count -gt 1 | ForEach-Object Name)
        $duplicates | Should -BeNullOrEmpty
    }

    It 'never allowlists a function that writes to Graph' {
        $writers = @($sourceFunctions | Where-Object { $_.WriteMethods.Count -gt 0 -and $_.Name -in $untestedAllowlist } | ForEach-Object Name)
        $writers | Should -BeNullOrEmpty -Because "functions that write to Graph always need tests: $($writers -join ', ')"
    }
}

Describe 'Safety conventions' -Tag 'Unit', 'Module', 'Safety' {
    It '<Name> (writes with <Methods>) offers -WhatIf' -ForEach $writerCases {
        $fn = $sourceFunctions | Where-Object Name -eq $Name
        $fn.Parameters | Should -Contain 'WhatIf' -Because 'every function that changes tenant state must support a dry run'
    }

    It '<Name> asks for confirmation by default (-Confirm defaults to $true)' -ForEach $confirmCases {
        $fn = $sourceFunctions | Where-Object Name -eq $Name
        $fn.ConfirmDefault | Should -Be '$true'
    }

    It 'does not use the real ShouldProcess pattern (not available in Constrained Language Mode)' {
        $hits = foreach ( $fn in $sourceFunctions ) {
            $fn.Ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.MemberExpressionAst] -and $n.Member.Extent.Text -eq 'ShouldProcess' }, $true)
        }
        @($hits) | Should -HaveCount 0
    }
}

Describe 'Constrained Language Mode compatibility' -Tag 'Unit', 'Module' {
    BeforeAll {
        $script:risky = foreach ( $file in (Get-GtSourceFiles) ) {
            $tokens = $null; $parseErrors = $null
            $ast = [System.Management.Automation.Language.Parser]::ParseFile($file.FullName, [ref]$tokens, [ref]$parseErrors)
            $nodes = $ast.FindAll({
                param($n)
                ($n -is [System.Management.Automation.Language.ConvertExpressionAst] -and $n.Type.TypeName.Name -ieq 'PSCustomObject' -and $n.Child -is [System.Management.Automation.Language.HashtableAst]) -or
                ($n -is [System.Management.Automation.Language.CommandAst] -and $n.GetCommandName() -in 'Add-Type') -or
                ($n -is [System.Management.Automation.Language.CommandParameterAst] -and $n.ParameterName -eq 'ComObject') -or
                ($n -is [System.Management.Automation.Language.InvokeMemberExpressionAst] -and $n.Static -and $n.Expression.Extent.Text -match '^\[(System\.)?(IO\.File|Guid|DateTime|Reflection\.Assembly)\]$')
            }, $true)
            foreach ( $node in $nodes ) { "$($file.Name):$($node.Extent.StartLineNumber): $($node.Extent.Text)" }
        }
    }

    It 'uses none of the constructs the project forbids (PSCustomObject literals, Add-Type, COM, static File/Guid/DateTime/Assembly calls)' {
        @($risky) | Should -HaveCount 0 -Because ("found: " + (@($risky) -join '; '))
    }
}
