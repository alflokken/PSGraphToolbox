#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.5.0' }
<#
.SYNOPSIS
    Unit tests for Get-GtAppPermissionsReport.
.DESCRIPTION
    Small tenants must not hit "Cannot index into a null array". The real batch and getByIds functions run with their
    (empty) input; Invoke-MgGraphRequest is faked so that any unexpected Graph call is visible. Ported from tests\Core.Tests.ps1.
#>

BeforeAll {
    . (Join-Path $PSScriptRoot '..\TestSupport.ps1')
    Import-GtTestModule
}

AfterAll { Remove-GtTestModule }

Describe 'Get-GtAppPermissionsReport' -Tag 'Unit' {
    BeforeEach {
        Mock Invoke-MgGraphRequest { } -ModuleName PsGraphToolbox
        Mock Export-GtHtmlReport { } -ModuleName PsGraphToolbox
    }

    Context 'Small tenant with only an AllPrincipals consent grant' {
        BeforeEach {
            # fresh objects per call: the report mutates them
            Mock Invoke-GtGraphRequest {
                switch ( $resourcePath ) {
                    'servicePrincipals' {
                        [PSCustomObject]@{ id = 'r-1'; appId = 'a-r'; displayName = 'Resource API'; appOwnerOrganizationId = $null
                            appRoles = @(
                                [PSCustomObject]@{ id = 'role-mail'; value = 'Mail.ReadWrite' },
                                [PSCustomObject]@{ id = 'role-user'; value = 'User.Read.All' } )
                            appRoleAssignments = @() }
                        [PSCustomObject]@{ id = 'c-1'; appId = 'a-c'; displayName = 'Client App'; appOwnerOrganizationId = 'org-1'
                            appRoles = @()
                            appRoleAssignments = @( [PSCustomObject]@{ appRoleId = 'role-mail'; resourceId = 'r-1'; resourceDisplayName = 'Resource API'; principalType = 'ServicePrincipal' } ) }
                    }
                    'oauth2PermissionGrants' {
                        [PSCustomObject]@{ clientId = 'c-1'; consentType = 'AllPrincipals'; principalId = $null; resourceId = 'r-1'; scope = 'Mail.Read User.Read' }
                    }
                }
            } -ModuleName PsGraphToolbox
        }

        It 'classifies permissions without errors or warnings' {
            $result = @(Get-GtAppPermissionsReport -Raw -ErrorVariable e -ErrorAction SilentlyContinue -WarningVariable w -WarningAction SilentlyContinue)
            $e | Should -BeNullOrEmpty
            $w | Should -BeNullOrEmpty
            $result | Should -HaveCount 1
            $client = $result[0]
            $client.displayName | Should -Be 'Client App'
            $client.appRoleAssignments[0].permissionName | Should -Be 'Mail.ReadWrite'
            $client.hasPrivilegedApplicationPermissions | Should -BeTrue
            ($client.oauth2PermissionGrants | Where-Object scope -eq 'Mail.Read').isPrivileged | Should -BeTrue
            ($client.oauth2PermissionGrants | Where-Object scope -eq 'User.Read').isPrivileged | Should -BeFalse
            $client.hasPrivilegedDelegatedPermissions | Should -BeTrue
            Should -Invoke Invoke-MgGraphRequest -Times 0 -Exactly -ModuleName PsGraphToolbox
        }

        It 'resolves the app owner organization when -IncludeAppOwnerOrganization is set' {
            Mock Invoke-MgGraphRequest {
                [PSCustomObject]@{ responses = @( [PSCustomObject]@{ id = 'org-1'; status = 200; body = [PSCustomObject]@{ displayName = 'Contoso'; defaultDomainName = 'contoso.com' } } ) }
            } -ModuleName PsGraphToolbox -ParameterFilter { $Method -eq 'POST' }
            $result = @(Get-GtAppPermissionsReport -Raw -IncludeAppOwnerOrganization -ErrorVariable e -ErrorAction SilentlyContinue -WarningVariable w -WarningAction SilentlyContinue)
            $e | Should -BeNullOrEmpty
            $w | Should -BeNullOrEmpty
            $result | Should -HaveCount 1
            $result[0].appOwnerOrganization | Should -Be 'Contoso [contoso.com]'
        }
    }

    Context 'Service principal with 20 or more app role assignments' {
        BeforeEach {
            Mock Invoke-GtGraphRequest {
                switch ( $resourcePath ) {
                    'servicePrincipals' {
                        [PSCustomObject]@{ id = 'r-1'; appId = 'a-r'; displayName = 'Resource API'; appOwnerOrganizationId = $null
                            appRoles = @( [PSCustomObject]@{ id = 'role-mail'; value = 'Mail.ReadWrite' } ); appRoleAssignments = @() }
                        [PSCustomObject]@{ id = 'c-1'; appId = 'a-c'; displayName = 'Client App'; appOwnerOrganizationId = $null
                            appRoles = @()
                            appRoleAssignments = @( 1..20 | ForEach-Object { [PSCustomObject]@{ appRoleId = 'role-mail'; resourceId = 'r-1'; resourceDisplayName = 'Resource API'; principalType = 'ServicePrincipal' } } ) }
                    }
                }
            } -ModuleName PsGraphToolbox
        }

        It 'replaces the truncated list with the batch result' {
            Mock Invoke-MgGraphRequest {
                [PSCustomObject]@{ responses = @( [PSCustomObject]@{ id = 'c-1'; status = 200; body = [PSCustomObject]@{
                    value = @( 1..21 | ForEach-Object { [PSCustomObject]@{ appRoleId = 'role-mail'; resourceId = 'r-1'; resourceDisplayName = 'Resource API'; principalType = 'ServicePrincipal' } } ) } } ) }
            } -ModuleName PsGraphToolbox -ParameterFilter { $Method -eq 'POST' }
            $result = @(Get-GtAppPermissionsReport -Raw -ErrorVariable e -ErrorAction SilentlyContinue -WarningVariable w -WarningAction SilentlyContinue)
            $e | Should -BeNullOrEmpty
            $w | Should -BeNullOrEmpty
            $result | Should -HaveCount 1
            @($result[0].appRoleAssignments) | Should -HaveCount 21
        }

        It 'warns when the assignments could not be retrieved' {
            Mock Invoke-MgGraphRequest {
                [PSCustomObject]@{ responses = @( [PSCustomObject]@{ id = 'c-1'; status = 404; body = [PSCustomObject]@{ error = [PSCustomObject]@{ code = 'NotFound'; message = 'gone' } } } ) }
            } -ModuleName PsGraphToolbox -ParameterFilter { $Method -eq 'POST' }
            $result = @(Get-GtAppPermissionsReport -Raw -ErrorVariable e -ErrorAction SilentlyContinue -WarningVariable w -WarningAction SilentlyContinue)
            $e | Should -BeNullOrEmpty
            ($w -join "`n") | Should -Match 'could not be retrieved for 1 service principal'
            @($result[0].appRoleAssignments) | Should -HaveCount 20
        }
    }

    Context 'Single service principal without grants or assignments' {
        It 'warns and returns an empty result' {
            Mock Invoke-GtGraphRequest {
                switch ( $resourcePath ) {
                    'servicePrincipals' { [PSCustomObject]@{ id = 'x-1'; appId = 'a-x'; displayName = 'Idle App'; appOwnerOrganizationId = $null; appRoles = @(); appRoleAssignments = @() } }
                }
            } -ModuleName PsGraphToolbox
            $result = @(Get-GtAppPermissionsReport -Raw -ErrorVariable e -ErrorAction SilentlyContinue -WarningVariable w -WarningAction SilentlyContinue)
            $e | Should -BeNullOrEmpty
            $result | Should -HaveCount 0
            ($w -join "`n") | Should -Match 'Get-GtAppPermissionsReport: no service principals'
            Should -Invoke Invoke-MgGraphRequest -Times 0 -Exactly -ModuleName PsGraphToolbox
        }
    }

    Context 'Empty tenant' {
        It 'returns nothing and skips the HTML export' {
            Mock Invoke-GtGraphRequest { } -ModuleName PsGraphToolbox
            $result = @(Get-GtAppPermissionsReport -ErrorVariable e -ErrorAction SilentlyContinue -WarningVariable w -WarningAction SilentlyContinue)
            $e | Should -BeNullOrEmpty
            $result | Should -HaveCount 0
            $w | Should -Not -BeNullOrEmpty
            Should -Invoke Export-GtHtmlReport -Times 0 -Exactly -ModuleName PsGraphToolbox
        }
    }
}
