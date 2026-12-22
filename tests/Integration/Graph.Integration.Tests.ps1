#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.5.0' }
<#
.SYNOPSIS
    Live tests against a real tenant (read-only). Run with: tests\Invoke-Tests.ps1 -Integration
.DESCRIPTION
    Needs Connect-MgGraph with at least User.Read.All, Group.Read.All, Directory.Read.All, Organization.Read.All.
    Without a connection the whole file is reported as Skipped.

    Differences to the old integration tests: every test asserts something that can fail (no `$true | Should -BeTrue`), and
    a test that needs data the tenant does not have (e.g. fewer than two users) ends as Inconclusive with the reason, not as
    a silent pass.
#>

BeforeDiscovery {
    $connected = [bool](Get-Command Get-MgContext -ErrorAction SilentlyContinue) -and [bool](Get-MgContext)
}

BeforeAll {
    . (Join-Path $PSScriptRoot '..\TestSupport.ps1')
    Import-GtTestModule
    $script:context = Get-MgContext
    if ( $script:context ) {
        Write-Host "Connected to tenant: $($script:context.TenantId)" -ForegroundColor Cyan
        $script:users = @(Invoke-GtGraphRequest -ResourcePath 'users' -Select 'id,displayName,userPrincipalName' -Top 3 -PageLimit 1 -WarningAction SilentlyContinue)
        $script:groups = @(Invoke-GtGraphRequest -ResourcePath 'groups' -Select 'id,displayName' -Top 2 -PageLimit 1 -WarningAction SilentlyContinue)
    }
}

AfterAll { Remove-GtTestModule }

Describe 'Invoke-GtGraphRequest (live)' -Tag 'Integration' -Skip:(-not $connected) {
    It 'returns the signed-in tenant''s organization' {
        $org = @(Invoke-GtGraphRequest -ResourcePath 'organization' -Select 'id,displayName')
        $org | Should -HaveCount 1
        $org[0].id | Should -Be $context.TenantId
    }

    It 'returns only the selected properties and no @odata.* properties' {
        $result = @(Invoke-GtGraphRequest -ResourcePath 'users' -Select 'id,displayName' -Top 2 -PageLimit 1 -WarningAction SilentlyContinue)
        $result | Should -Not -BeNullOrEmpty
        foreach ( $user in $result ) { ($user.PSObject.Properties.Name | Where-Object { $_ -notin 'id', 'displayName' }) | Should -BeNullOrEmpty }
    }

    It 'follows pages: -Top 1 -PageLimit 2 returns exactly two users' {
        if ( $users.Count -lt 2 ) { Set-ItResult -Inconclusive -Because 'the tenant needs at least 2 users'; return }
        $result = @(Invoke-GtGraphRequest -ResourcePath 'users' -Select 'id' -Top 1 -PageLimit 2 -WarningAction SilentlyContinue)
        $result | Should -HaveCount 2
    }

    It 'applies -Filter on the server' {
        $result = @(Invoke-GtGraphRequest -ResourcePath 'users' -Filter 'accountEnabled eq true' -Select 'id,accountEnabled' -Top 5 -PageLimit 1 -WarningAction SilentlyContinue)
        $result | Should -Not -BeNullOrEmpty
        $result.accountEnabled | Should -Not -Contain $false
    }

    It 'finds a known user with -Search (ConsistencyLevel is added automatically)' {
        $sample = $users | Where-Object { $_.displayName -and $_.displayName -notmatch '"' } | Select-Object -First 1
        if ( -not $sample ) { Set-ItResult -Inconclusive -Because 'no user with a usable displayName'; return }
        $found = @(Invoke-GtGraphRequest -ResourcePath 'users' -Search ('"displayName:{0}"' -f $sample.displayName) -Select 'id' -PageLimit 1 -WarningAction SilentlyContinue)
        $found.id | Should -Contain $sample.id
    }

    It 'returns dateTime values in local time' {
        if ( $groups.Count -eq 0 ) { Set-ItResult -Inconclusive -Because 'the tenant needs at least one group'; return }
        $g = Invoke-GtGraphRequest -ResourcePath "groups/$($groups[0].id)" -Select 'id,createdDateTime'
        $g.createdDateTime | Should -BeOfType [datetime]
        $g.createdDateTime.Kind | Should -Be 'Local'
    }

    It 'works against the beta endpoint' {
        $result = @(Invoke-GtGraphRequest -ResourcePath 'users' -ApiVersion beta -Select 'id,createdDateTime' -Top 1 -PageLimit 1 -WarningAction SilentlyContinue)
        $result | Should -HaveCount 1
        $result[0].id | Should -Not -BeNullOrEmpty
    }

    It 'throws for an unknown resource' {
        { Invoke-GtGraphRequest -ResourcePath 'invalidResource123' } | Should -Throw
    }

    It 'throws for an invalid filter' {
        { Invoke-GtGraphRequest -ResourcePath 'users' -Filter 'invalid filter syntax!!!' } | Should -Throw
    }
}

Describe 'Invoke-GtGraphBatchRequest (live)' -Tag 'Integration' -Skip:(-not $connected) {
    It 'returns every requested user under its request id' {
        if ( $users.Count -eq 0 ) { Set-ItResult -Inconclusive -Because 'the tenant needs at least one user'; return }
        $requests = @($users | ForEach-Object { @{ id = "u-$($_.id)"; method = 'GET'; url = "users/$($_.id)?`$select=id,displayName" } })
        $results = Invoke-GtGraphBatchRequest -Requests $requests
        $results.Count | Should -Be $users.Count
        foreach ( $user in $users ) { $results["u-$($user.id)"].id | Should -Be $user.id }
    }

    It 'leaves a 404 out of the result with a warning and without an error' {
        $requests = @( @{ id = 'missing'; method = 'GET'; url = 'users/00000000-0000-0000-0000-000000000000?$select=id' } )
        $results = Invoke-GtGraphBatchRequest -Requests $requests -ErrorAction SilentlyContinue -ErrorVariable batchErrors -WarningVariable warnings -WarningAction SilentlyContinue
        $results.ContainsKey('missing') | Should -BeFalse
        $batchErrors | Should -BeNullOrEmpty
        ($warnings -join '') | Should -Match 'Request missing returned 404'
    }

    It 'follows @odata.nextLink up to -PageLimit' {
        if ( $users.Count -lt 3 ) { Set-ItResult -Inconclusive -Because 'the tenant needs at least 3 users'; return }
        $requests = @( @{ id = 'paged'; method = 'GET'; url = 'users?$select=id&$top=1' } )
        $results = Invoke-GtGraphBatchRequest -Requests $requests -PageLimit 3 -WarningAction SilentlyContinue
        @($results['paged']) | Should -HaveCount 3
    }

    It 'returns dateTime values in local time for single and collection responses' {
        if ( $groups.Count -eq 0 ) { Set-ItResult -Inconclusive -Because 'the tenant needs at least one group'; return }
        $requests = @(
            @{ id = 'single'; method = 'GET'; url = "groups/$($groups[0].id)?`$select=id,createdDateTime" }
            @{ id = 'many'; method = 'GET'; url = 'groups?$select=id,createdDateTime&$top=2' }
        )
        $results = Invoke-GtGraphBatchRequest -Requests $requests -PageLimit 1 -WarningAction SilentlyContinue
        $results['single'].createdDateTime | Should -BeOfType [datetime]
        $results['single'].createdDateTime.Kind | Should -Be 'Local'
        @($results['many'])[0].createdDateTime.Kind | Should -Be 'Local'
    }
}

Describe 'Get-GtGraphDirectoryObjectsByIds (live)' -Tag 'Integration' -Skip:(-not $connected) {
    It 'resolves user ids to the same users' {
        if ( $users.Count -eq 0 ) { Set-ItResult -Inconclusive -Because 'the tenant needs at least one user'; return }
        $resolved = @(Get-GtGraphDirectoryObjectsByIds -Type user -Ids $users.id)
        ($resolved.id | Sort-Object) | Should -Be ($users.id | Sort-Object)
        $resolved[0].displayName | Should -Not -BeNullOrEmpty
    }

    It 'accepts more than 1000 ids (two getByIds calls) and returns nothing for ids that do not exist' {
        $unknown = 1..1100 | ForEach-Object { [guid]::NewGuid().ToString() }
        @(Get-GtGraphDirectoryObjectsByIds -Type user -Ids $unknown) | Should -HaveCount 0
    }

    It 'returns dateTime values in local time' {
        if ( $groups.Count -eq 0 ) { Set-ItResult -Inconclusive -Because 'the tenant needs at least one group'; return }
        $resolved = @(Get-GtGraphDirectoryObjectsByIds -Type group -Ids $groups[0].id)
        $resolved[0].createdDateTime | Should -BeOfType [datetime]
        $resolved[0].createdDateTime.Kind | Should -Be 'Local'
    }
}

Describe 'tenant and directory functions (live)' -Tag 'Integration' -Skip:(-not $connected) {
    It 'Get-GtTenantInfo describes the signed-in tenant' {
        $info = Get-GtTenantInfo
        $info.tenantId | Should -Be $context.TenantId
        $info.displayName | Should -Not -BeNullOrEmpty
        $info.defaultDomain | Should -Not -BeNullOrEmpty
        $info.verifiedDomainCount | Should -BeGreaterThan 0
    }

    It 'Get-GtDomains returns domains with an authentication type, including the default domain' {
        $domains = @(Get-GtDomains)
        $domains | Should -Not -BeNullOrEmpty
        $domains.authenticationType | Should -Not -Contain $null
        $domains.id | Should -Contain (Get-GtTenantInfo).defaultDomain
    }

    It 'Find-GtUser finds a user by exact UPN' {
        if ( $users.Count -eq 0 ) { Set-ItResult -Inconclusive -Because 'the tenant needs at least one user'; return }
        $upn = $users[0].userPrincipalName
        (Find-GtUser -SearchString $upn).userPrincipalName | Should -Be $upn
    }

    It 'Find-GtUser finds a user by display name search' {
        $sample = $users | Where-Object { $_.displayName.Length -ge 3 -and $_.displayName -notmatch '"' } | Select-Object -First 1
        if ( -not $sample ) { Set-ItResult -Inconclusive -Because 'no user with a usable displayName'; return }
        @(Find-GtUser -SearchString $sample.displayName).id | Should -Contain $sample.id
    }

    It 'Find-GtUser and Find-GtGroup reject search strings shorter than 3 characters' {
        { Find-GtUser -SearchString 'ab' } | Should -Throw
        { Find-GtGroup -SearchString 'ab' } | Should -Throw
    }

    It 'Find-GtGroup finds a group by display name' {
        $sample = $groups | Where-Object { $_.displayName.Length -ge 3 -and $_.displayName -notmatch '"' } | Select-Object -First 1
        if ( -not $sample ) { Set-ItResult -Inconclusive -Because 'no group with a usable displayName'; return }
        @(Find-GtGroup -SearchString $sample.displayName).id | Should -Contain $sample.id
    }

    It 'Get-GtUserGroupMemberships returns groups with a known groupType' {
        if ( $users.Count -eq 0 ) { Set-ItResult -Inconclusive -Because 'the tenant needs at least one user'; return }
        $memberships = @(Get-GtUserGroupMemberships -InputObject $users[0].id)
        if ( $memberships.Count -eq 0 ) { Set-ItResult -Inconclusive -Because 'the sampled user is in no group'; return }
        foreach ( $group in $memberships ) {
            $group.id | Should -Not -BeNullOrEmpty
            $group.displayName | Should -Not -BeNullOrEmpty
            $group.groupType | Should -BeIn @('Microsoft 365', 'Security', 'Mail-enabled security', 'Distribution')
        }
    }

    It 'Get-GtUserOwnedObjects returns objects with a known type' {
        if ( $users.Count -eq 0 ) { Set-ItResult -Inconclusive -Because 'the tenant needs at least one user'; return }
        $owned = @(Get-GtUserOwnedObjects -InputObject $users[0].id)
        if ( $owned.Count -eq 0 ) { Set-ItResult -Inconclusive -Because 'the sampled user owns no objects'; return }
        foreach ( $object in $owned ) {
            $object.id | Should -Not -BeNullOrEmpty
            $object.type | Should -BeIn @('application', 'servicePrincipal', 'group')
        }
    }
}
