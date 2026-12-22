#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.5.0' }
<#
.SYNOPSIS
    Safety tests for Invoke-GtPimRoleSelfActivation.
.DESCRIPTION
    The role name -> role template ID map is checked against the table in BeforeDiscovery below, a separately maintained copy
    of Microsoft's published IDs (https://learn.microsoft.com/entra/identity/role-based-access-control/permissions-reference):
    a wrong ID in the function would silently activate a different (possibly more privileged) role.
    Keys are the values of the function's -Role parameter.
#>

BeforeDiscovery {
    $pimRoles = @{
        GlobalReader                  = @{ DisplayName = 'Global Reader';                            Id = 'f2ef992c-3afb-46b9-b7cf-a126ee74c451' }
        GlobalAdmin                   = @{ DisplayName = 'Global Administrator';                     Id = '62e90394-69f5-4237-9190-012177145e10' }
        PrivilegedRoleAdmin           = @{ DisplayName = 'Privileged Role Administrator';            Id = 'e8611ab8-c189-46e8-94e1-60213ab1f814' }
        PrivilegedAuthenticationAdmin = @{ DisplayName = 'Privileged Authentication Administrator';  Id = '7be44c8a-adaf-4e2a-84d6-ab2649e08a13' }
        AuthenticationAdmin           = @{ DisplayName = 'Authentication Administrator';             Id = 'c4e39bd9-1100-46d3-8c65-fb160da0071f' }
        AuthenticationPolicyAdmin     = @{ DisplayName = 'Authentication Policy Administrator';      Id = '0526716b-113d-4c15-b2c8-68e3c22b9f80' }
        ConditionalAccessAdmin        = @{ DisplayName = 'Conditional Access Administrator';         Id = 'b1be1c3e-b65d-4f19-8427-f6fa0d97feb9' }
        SecurityAdmin                 = @{ DisplayName = 'Security Administrator';                   Id = '194ae4cb-b126-40b2-bd5b-6091b380977d' }
        SecurityOperator              = @{ DisplayName = 'Security Operator';                        Id = '5f2222b1-57c3-48ba-8ad5-d4759f1fde6f' }
        SecurityReader                = @{ DisplayName = 'Security Reader';                          Id = '5d6b6bb7-de71-4623-b4af-96380a352509' }
        UserAdmin                     = @{ DisplayName = 'User Administrator';                       Id = 'fe930be7-5e62-47db-91af-98c3a49a38b1' }
        HelpdeskAdmin                 = @{ DisplayName = 'Helpdesk Administrator';                   Id = '729827e3-9c14-49f7-bb1b-9608f156bbb8' }
        GroupsAdmin                   = @{ DisplayName = 'Groups Administrator';                     Id = 'fdd7a751-b60b-444a-984c-02652fe8fa1c' }
        ApplicationAdmin              = @{ DisplayName = 'Application Administrator';                Id = '9b895d92-2cd3-44c7-9d02-a6ac2d5ea5c3' }
        CloudAppAdmin                 = @{ DisplayName = 'Cloud Application Administrator';          Id = '158c047a-c907-4556-b7ef-446551a6b5f7' }
        HybridIdentityAdmin           = @{ DisplayName = 'Hybrid Identity Administrator';            Id = '8ac3fc64-6eca-42ea-9e69-59f4c7b60eb2' }
        IdentityGovernanceAdmin       = @{ DisplayName = 'Identity Governance Administrator';        Id = '45d8d3c5-c802-45c6-b32a-1d70b5e1e86e' }
        IntuneAdmin                   = @{ DisplayName = 'Intune Administrator';                     Id = '3a2c62db-5318-420d-8d74-23affee5d9d5' }
        ExchangeAdmin                 = @{ DisplayName = 'Exchange Administrator';                   Id = '29232cdf-9323-42fd-ade2-1d097af3e4de' }
        SharePointAdmin               = @{ DisplayName = 'SharePoint Administrator';                 Id = 'f28a1f50-f6e7-4571-818b-6a12f2af6b6c' }
        TeamsAdmin                    = @{ DisplayName = 'Teams Administrator';                      Id = '69091246-20e8-4a56-aa4d-066075b2a7a8' }
        ComplianceAdmin               = @{ DisplayName = 'Compliance Administrator';                 Id = '17315797-102d-40b4-93e0-432062caca18' }
    }
    $roleCases = @($pimRoles.Keys | Sort-Object | ForEach-Object { @{ Role = $_; Id = $pimRoles[$_].Id; DisplayName = $pimRoles[$_].DisplayName } })
    $roleNameCases = @( @{ Names = @($pimRoles.Keys) } )
    $roleIdCases = @( @{ Ids = @($pimRoles.Values | ForEach-Object { $_.Id }) } )
}

BeforeAll {
    . (Join-Path $PSScriptRoot '..\TestSupport.ps1')
    Import-GtTestModule
    $script:utc = Get-GtTestUtcInstant
    $script:globalReaderId = 'f2ef992c-3afb-46b9-b7cf-a126ee74c451'
}

AfterAll { Remove-GtTestModule }

Describe 'Invoke-GtPimRoleSelfActivation' -Tag 'Unit', 'Safety' {
    BeforeEach {
        $script:Calls = New-Object System.Collections.ArrayList
        $script:GraphReads = New-Object System.Collections.ArrayList
        $script:Responder = { param($call) [pscustomobject]@{ id = 'request-1'; status = 'Provisioned'; createdDateTime = $script:utc; scheduleInfo = [pscustomobject]@{ startDateTime = $script:utc } } }
        Mock Invoke-GtGraphRequest { [void]$script:GraphReads.Add(@{ ResourcePath = $ResourcePath; Select = $Select }); [pscustomobject]@{ id = 'me-object-id' } } -ModuleName PsGraphToolbox
        Mock Invoke-MgGraphRequest {
            $call = @{ Method = $Method; Uri = $Uri; Body = $Body; ContentType = $ContentType }
            [void]$script:Calls.Add($call)
            & $script:Responder $call
        } -ModuleName PsGraphToolbox
    }

    Context 'role template IDs' {
        It 'requests <DisplayName> (<Id>) for -Role <Role>' -ForEach $roleCases {
            $null = Invoke-GtPimRoleSelfActivation -Role $Role -WarningAction SilentlyContinue
            $script:Calls.Count | Should -Be 1
            ($script:Calls[0].Body | ConvertFrom-Json).RoleDefinitionId | Should -BeExactly $Id
        }

        It 'offers exactly the roles of the pinned list in -Role' -ForEach $roleNameCases {
            $validValues = (Get-Command Invoke-GtPimRoleSelfActivation).Parameters['Role'].Attributes | Where-Object { $_ -is [System.Management.Automation.ValidateSetAttribute] } | ForEach-Object { $_.ValidValues }
            ($validValues | Sort-Object) | Should -Be ($Names | Sort-Object)
        }

        It 'pins a unique template ID per role' -ForEach $roleIdCases {
            ($Ids | Select-Object -Unique).Count | Should -Be $Ids.Count
        }

        It 'rejects a role that is not in the list before calling Graph' {
            { Invoke-GtPimRoleSelfActivation -Role 'SuperAdmin' } | Should -Throw
            $script:Calls.Count | Should -Be 0
        }
    }

    Context 'activation request' {
        It 'activates Global Reader for 8 hours for the signed-in user by default' {
            $null = Invoke-GtPimRoleSelfActivation -WarningAction SilentlyContinue
            $script:GraphReads[0].ResourcePath | Should -Be 'me'
            $script:Calls[0].Method | Should -Be 'POST'
            $script:Calls[0].Uri | Should -BeExactly 'v1.0/roleManagement/directory/roleAssignmentScheduleRequests'
            $script:Calls[0].ContentType | Should -Be 'application/json'
            $body = $script:Calls[0].Body | ConvertFrom-Json
            $body.PrincipalId | Should -Be 'me-object-id'
            $body.RoleDefinitionId | Should -Be $globalReaderId
            $body.Justification | Should -Be 'PIM Self Activation'
            $body.DirectoryScopeId | Should -Be '/'
            $body.Action | Should -Be 'SelfActivate'
            $body.ScheduleInfo.Expiration.Type | Should -Be 'AfterDuration'
            $body.ScheduleInfo.Expiration.Duration | Should -Be 'PT8H'
        }

        It 'starts the activation now (UTC)' {
            $before = (Get-Date).ToUniversalTime().AddSeconds(-5)
            $null = Invoke-GtPimRoleSelfActivation -WarningAction SilentlyContinue
            $after = (Get-Date).ToUniversalTime().AddSeconds(5)
            # read the raw JSON: PowerShell 7 would turn the date string into a [datetime] while parsing
            $m = [regex]::Match($script:Calls[0].Body, '"StartDateTime":\s*"(\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}Z)"')
            $m.Success | Should -BeTrue
            $start = ([datetime]$m.Groups[1].Value).ToUniversalTime()
            $start | Should -BeGreaterOrEqual $before.AddSeconds(-1)
            $start | Should -BeLessOrEqual $after
        }

        It 'sends the justification and duration' {
            $null = Invoke-GtPimRoleSelfActivation -Role SecurityReader -Justification 'incident 4711' -DurationInHours 2 -WarningAction SilentlyContinue
            $body = $script:Calls[0].Body | ConvertFrom-Json
            $body.Justification | Should -Be 'incident 4711'
            $body.ScheduleInfo.Expiration.Duration | Should -Be 'PT2H'
        }

        It 'accepts a duration of <Hours> hour(s)' -ForEach @(@{ Hours = 1 }, @{ Hours = 24 }) {
            $null = Invoke-GtPimRoleSelfActivation -DurationInHours $Hours -WarningAction SilentlyContinue
            ($script:Calls[0].Body | ConvertFrom-Json).ScheduleInfo.Expiration.Duration | Should -Be "PT${Hours}H"
        }

        It 'rejects a duration of <Hours> hour(s) before calling Graph' -ForEach @(@{ Hours = 0 }, @{ Hours = 25 }, @{ Hours = -1 }) {
            { Invoke-GtPimRoleSelfActivation -DurationInHours $Hours } | Should -Throw
            $script:Calls.Count | Should -Be 0
        }

        It 'activates a role by -RoleDefinitionId, normalized to lowercase, without using the name map' {
            $null = Invoke-GtPimRoleSelfActivation -RoleDefinitionId 'ABCDEF12-0000-0000-0000-000000000001' -WarningAction SilentlyContinue
            ($script:Calls[0].Body | ConvertFrom-Json).RoleDefinitionId | Should -BeExactly 'abcdef12-0000-0000-0000-000000000001'
        }

        It 'rejects a -RoleDefinitionId that is not a guid' {
            { Invoke-GtPimRoleSelfActivation -RoleDefinitionId 'not-a-guid' } | Should -Throw
        }

        It 'does not allow -Role and -RoleDefinitionId together' {
            { Invoke-GtPimRoleSelfActivation -Role GlobalAdmin -RoleDefinitionId $globalReaderId } | Should -Throw
            $script:Calls.Count | Should -Be 0
        }
    }

    Context 'result and errors' {
        It 'returns the Graph response with dateTimes in local time and warns about the token' {
            $result = Invoke-GtPimRoleSelfActivation -WarningVariable warnings -WarningAction SilentlyContinue
            $result.id | Should -Be 'request-1'
            $result.createdDateTime.Kind | Should -Be 'Local'
            $result.scheduleInfo.startDateTime.ToUniversalTime() | Should -Be $utc
            ($warnings -join '') | Should -Match 'access token may not include the new role claims'
        }

        It 'throws when Graph rejects the activation and does not warn about the token' {
            $script:Responder = { param($call) throw 'RoleAssignmentRequestPolicyValidationFailed' }
            { Invoke-GtPimRoleSelfActivation -WarningVariable warnings -WarningAction SilentlyContinue } | Should -Throw '*RoleAssignmentRequestPolicyValidationFailed*'
        }

        It 'does not post anything when the signed-in user cannot be determined' {
            Mock Invoke-GtGraphRequest { throw 'not signed in' } -ModuleName PsGraphToolbox
            { Invoke-GtPimRoleSelfActivation } | Should -Throw '*not signed in*'
            $script:Calls.Count | Should -Be 0
        }
    }
}
