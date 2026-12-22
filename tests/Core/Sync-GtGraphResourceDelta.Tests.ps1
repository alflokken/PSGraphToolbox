#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.5.0' }
<#
.SYNOPSIS
    Unit tests for Sync-GtGraphResourceDelta.
.DESCRIPTION
    Invoke-GtGraphRequest is faked (the Graph boundary); the storage provider is the real JSON-file provider writing to $TestDrive,
    so persisted state is asserted by reading the file back. Every branch that decides what the stored baseline becomes is covered:
    full sync, incremental ADD/UPDATE/REMOVE with change log, relationship (members@delta) merging, no changes, query change
    (including another tenant), missing deltaLink, expired tokens (410 and 400 "older than") and -NoWrite.
#>

BeforeAll {
    . (Join-Path $PSScriptRoot '..\TestSupport.ps1')
    Import-GtTestModule

    function New-DeltaResponse {
        param([object[]]$Value = @(), [string]$Link = 'https://graph.microsoft.com/v1.0/users/delta?$deltatoken=t1', [string]$Date = '2026-01-01T00:00:00Z')
        return [pscustomobject]@{ dateRetrieved = $Date; deltaLink = $Link; value = @($Value) }
    }

    function New-User {
        param([string]$Id, [string]$Name, [string]$Upn)
        return [pscustomobject]@{ id = $Id; displayName = $Name; userPrincipalName = $Upn }
    }

    function New-Tombstone { param([string]$Id) return [pscustomobject]@{ id = $Id; '@removed' = [pscustomobject]@{ reason = 'deleted' } } }

    # runs the sync with defaults for a users query; $script:Warnings holds the warnings of the run
    function Invoke-Sync {
        param([hashtable]$Parameters = @{})
        $p = @{ ResourcePath = 'users/delta'; SelectProperties = 'id,displayName,userPrincipalName'; StoragePath = $script:StoragePath }
        foreach ( $key in $Parameters.Keys ) { $p[$key] = $Parameters[$key] }
        $result = Sync-GtGraphResourceDelta @p -WarningVariable syncWarnings -WarningAction SilentlyContinue
        $script:Warnings = @($syncWarnings)
        return $result
    }

    function Read-StateFile { return (Get-Content $script:StoragePath -Raw | ConvertFrom-Json) }

    # first sync that creates the stored baseline: alice (u1) and bob (u2)
    function Initialize-State {
        $script:Responder = { param($call) New-DeltaResponse -Value @((New-User 'u1' 'Alice' 'alice@contoso.com'), (New-User 'u2' 'Bob' 'bob@contoso.com')) -Link 'https://graph.microsoft.com/v1.0/users/delta?$deltatoken=t1' }
        $null = Invoke-Sync
        $script:Calls.Clear()
    }
}

AfterAll { Remove-GtTestModule }

Describe 'Sync-GtGraphResourceDelta' -Tag 'Unit' {
    BeforeEach {
        $script:StoragePath = Join-Path $TestDrive ("state-{0}.json" -f (New-Guid))
        $script:Calls = New-Object System.Collections.ArrayList
        $script:Tenant = 'test-tenant'
        $script:Responder = { param($call) throw "Unexpected request for '$($call.ResourcePath)'" }

        Mock Get-MgContext { if ( $script:Tenant ) { @{ TenantId = $script:Tenant } } } -ModuleName PsGraphToolbox
        Mock Invoke-GtGraphRequest {
            $call = @{ ResourcePath = $ResourcePath; PageLimit = $PageLimit; Top = $Top; Select = $Select; Filter = $Filter }
            [void]$script:Calls.Add($call)
            & $script:Responder $call
        } -ModuleName PsGraphToolbox
    }

    Context 'full sync (no stored state)' {
        It 'stores and returns the entities with deltaLink, queryId and an empty change log' {
            $script:Responder = { param($call) New-DeltaResponse -Value @((New-User 'u1' 'Alice' 'alice@contoso.com'), (New-User 'u2' 'Bob' 'bob@contoso.com')) -Link 'https://graph.microsoft.com/v1.0/users/delta?$deltatoken=t1' }
            $result = Invoke-Sync
            $result.ItemCount | Should -Be 2
            ($result.CurrentState.value.id | Sort-Object) | Should -Be @('u1', 'u2')
            $result.CurrentState.deltaLink | Should -BeExactly 'https://graph.microsoft.com/v1.0/users/delta?$deltatoken=t1'
            $result.CurrentState.dateRetrieved | Should -Be '2026-01-01T00:00:00Z'
            $result.CurrentState.queryId | Should -BeExactly 'test-tenant|users/delta|displayName-id-userPrincipalName'
            $result.ChangeLog | Should -BeNullOrEmpty
        }

        It 'persists the same state to the storage file' {
            $script:Responder = { param($call) New-DeltaResponse -Value @((New-User 'u1' 'Alice' 'alice@contoso.com')) }
            $null = Invoke-Sync
            Test-Path $script:StoragePath | Should -BeTrue
            $stored = Read-StateFile
            @($stored.value).Count | Should -Be 1
            $stored.value[0].userPrincipalName | Should -Be 'alice@contoso.com'
            $stored.deltaLink | Should -Match 'deltatoken=t1'
            $stored.queryId | Should -Be 'test-tenant|users/delta|displayName-id-userPrincipalName'
        }

        It 'asks Graph for all pages, 999 per page, with the selected properties (id added) and the filter' {
            $script:Responder = { param($call) New-DeltaResponse }
            $null = Invoke-Sync -Parameters @{ SelectProperties = 'displayName'; Filter = "accountEnabled eq true" }
            $call = $script:Calls[0]
            $call.ResourcePath | Should -Be 'users/delta'
            $call.PageLimit | Should -Be 9999
            $call.Top | Should -Be 999
            $call.Select | Should -Be 'displayName,id'
            $call.Filter | Should -Be 'accountEnabled eq true'
        }

        It 'leaves tombstones out of the initial state' {
            $script:Responder = { param($call) New-DeltaResponse -Value @((New-User 'u1' 'Alice' 'alice@contoso.com'), (New-Tombstone 'u9')) }
            $result = Invoke-Sync
            $result.CurrentState.value.id | Should -Be @('u1')
            $result.ItemCount | Should -Be 1
        }

        It 'handles an empty result' {
            $script:Responder = { param($call) New-DeltaResponse }
            $result = Invoke-Sync
            $result.ItemCount | Should -Be 0
            @($result.CurrentState.value) | Should -HaveCount 0
            Test-Path $script:StoragePath | Should -BeTrue
        }

        It 'does not write the storage file with -NoWrite but still returns the state' {
            $script:Responder = { param($call) New-DeltaResponse -Value @((New-User 'u1' 'Alice' 'alice@contoso.com')) }
            $result = Invoke-Sync -Parameters @{ NoWrite = $true }
            Test-Path $script:StoragePath | Should -BeFalse
            $result.ItemCount | Should -Be 1
        }

        It 'merges members@delta of an entity repeated across pages and drops removed members' {
            $script:Responder = {
                param($call)
                New-DeltaResponse -Value @(
                    [pscustomobject]@{ id = 'g1'; displayName = 'G'; 'members@delta' = @([pscustomobject]@{ id = 'u1' }, [pscustomobject]@{ id = 'u2' }, (New-Tombstone 'u3')) }
                    [pscustomobject]@{ id = 'g1'; displayName = 'G'; 'members@delta' = @([pscustomobject]@{ id = 'u4' }, (New-Tombstone 'u5')) }
                )
            }
            $result = Invoke-Sync -Parameters @{ ResourcePath = 'beta/groups/delta'; SelectProperties = 'id,displayName,members' }
            $result.CurrentState.value | Should -HaveCount 1
            ($result.CurrentState.value[0].members.id | Sort-Object) | Should -Be @('u1', 'u2', 'u4')
            $result.CurrentState.value[0].PSObject.Properties.Name | Should -Not -Contain 'members@delta'
        }
    }

    Context 'incremental sync' {
        BeforeEach { Initialize-State }

        It 'follows the stored deltaLink with all pages and returns ADD, UPDATE and REMOVE entries' {
            $script:Responder = {
                param($call)
                New-DeltaResponse -Link 'https://graph.microsoft.com/v1.0/users/delta?$deltatoken=t2' -Date '2026-01-02T00:00:00Z' -Value @(
                    [pscustomobject]@{ id = 'u1'; displayName = 'Alice A' }
                    (New-Tombstone 'u2')
                    (New-User 'u3' 'Carol' 'carol@contoso.com')
                )
            }
            $result = Invoke-Sync

            $script:Calls.Count | Should -Be 1
            $script:Calls[0].ResourcePath | Should -BeExactly 'https://graph.microsoft.com/v1.0/users/delta?$deltatoken=t1'
            $script:Calls[0].PageLimit | Should -Be 9999

            $log = @($result.ChangeLog)
            $log | Should -HaveCount 3
            $update = $log | Where-Object entityId -eq 'u1'
            $update.change | Should -Be 'UPDATE'
            $update.description | Should -Be "displayName changed from 'Alice' to 'Alice A'; "
            $update.entityName | Should -Be 'alice@contoso.com'
            $remove = $log | Where-Object entityId -eq 'u2'
            $remove.change | Should -Be 'REMOVE'
            $remove.entityName | Should -Be 'bob@contoso.com'
            $add = $log | Where-Object entityId -eq 'u3'
            $add.change | Should -Be 'ADD'
            $add.entityName | Should -Be 'carol@contoso.com'

            $result.ItemCount | Should -Be 2
            ($result.CurrentState.value.id | Sort-Object) | Should -Be @('u1', 'u3')
            ($result.CurrentState.value | Where-Object id -eq 'u1').displayName | Should -Be 'Alice A'
            ($result.CurrentState.value | Where-Object id -eq 'u1').userPrincipalName | Should -Be 'alice@contoso.com' -Because 'a sparse update must keep the unchanged properties'
            $result.CurrentState.deltaLink | Should -Match 'deltatoken=t2'
            $result.CurrentState.dateRetrieved | Should -Be '2026-01-02T00:00:00Z'
        }

        It 'persists the merged state' {
            $script:Responder = { param($call) New-DeltaResponse -Link 'https://graph.microsoft.com/v1.0/users/delta?$deltatoken=t2' -Value @((New-Tombstone 'u2'), (New-User 'u3' 'Carol' 'carol@contoso.com')) }
            $null = Invoke-Sync
            $stored = Read-StateFile
            (@($stored.value).id | Sort-Object) | Should -Be @('u1', 'u3')
            $stored.deltaLink | Should -Match 'deltatoken=t2'
        }

        It 'reports an update without tracked changes' {
            $script:Responder = { param($call) New-DeltaResponse -Value @([pscustomobject]@{ id = 'u1'; displayName = 'Alice' }) }
            $result = Invoke-Sync
            @($result.ChangeLog)[0].change | Should -Be 'UPDATE'
            @($result.ChangeLog)[0].description | Should -Be 'Entity updated (no tracked property changes detected)'
        }

        It 'logs a REMOVE for an entity that is not in the state without changing the state (delta replay)' {
            $script:Responder = { param($call) New-DeltaResponse -Value @((New-Tombstone 'u99')) }
            $result = Invoke-Sync
            @($result.ChangeLog) | Should -HaveCount 1
            @($result.ChangeLog)[0].change | Should -Be 'REMOVE'
            $result.ItemCount | Should -Be 2
        }

        It 'only advances deltaLink and dateRetrieved when nothing changed' {
            $script:Responder = { param($call) New-DeltaResponse -Link 'https://graph.microsoft.com/v1.0/users/delta?$deltatoken=t2' -Date '2026-01-03T00:00:00Z' }
            $result = Invoke-Sync
            $result.ChangeLog | Should -BeNullOrEmpty
            $result.ItemCount | Should -Be 2
            ($result.CurrentState.value.id | Sort-Object) | Should -Be @('u1', 'u2')
            $result.CurrentState.deltaLink | Should -Match 'deltatoken=t2'
            # PowerShell 7 turns ISO date strings in JSON into [datetime]; Windows PowerShell 5.1 keeps the string
            ([datetime](Read-StateFile).dateRetrieved).ToUniversalTime() | Should -Be ([datetime]'2026-01-03T00:00:00Z').ToUniversalTime()
        }

        It 'does not touch the storage file with -NoWrite' {
            $before = Get-Content $script:StoragePath -Raw
            $script:Responder = { param($call) New-DeltaResponse -Link 'https://graph.microsoft.com/v1.0/users/delta?$deltatoken=t2' -Value @((New-Tombstone 'u2')) }
            $result = Invoke-Sync -Parameters @{ NoWrite = $true }
            $result.ItemCount | Should -Be 1
            (Get-Content $script:StoragePath -Raw) | Should -BeExactly $before
        }
    }

    Context 'incremental sync of relationships (members@delta)' {
        BeforeEach {
            $script:groupParams = @{ ResourcePath = 'beta/groups/delta'; SelectProperties = 'id,displayName,members' }
            $script:Responder = {
                param($call)
                New-DeltaResponse -Link 'https://graph.microsoft.com/beta/groups/delta?$deltatoken=t1' -Value @(
                    [pscustomobject]@{ id = 'g1'; displayName = 'Team'; 'members@delta' = @([pscustomobject]@{ id = 'u1' }, [pscustomobject]@{ id = 'u2' }) }
                )
            }
            $null = Invoke-Sync -Parameters $script:groupParams
            $script:Calls.Clear()
        }

        It 'adds and removes members and describes the change' {
            $script:Responder = {
                param($call)
                New-DeltaResponse -Link 'https://graph.microsoft.com/beta/groups/delta?$deltatoken=t2' -Value @(
                    [pscustomobject]@{ id = 'g1'; 'members@delta' = @((New-Tombstone 'u1'), [pscustomobject]@{ id = 'u3' }) }
                )
            }
            $result = Invoke-Sync -Parameters $script:groupParams
            $entry = @($result.ChangeLog)[0]
            $entry.change | Should -Be 'UPDATE'
            $entry.description | Should -Be 'members_removed: u1; members_added: u3; '
            $group = $result.CurrentState.value | Where-Object id -eq 'g1'
            ($group.members.id | Sort-Object) | Should -Be @('u2', 'u3')
            $group.displayName | Should -Be 'Team' -Because 'a sparse update must keep unchanged properties'
            $group.PSObject.Properties.Name | Should -Not -Contain 'members@delta'
        }

        It 'resolves members@delta of a newly added entity' {
            $script:Responder = {
                param($call)
                New-DeltaResponse -Link 'https://graph.microsoft.com/beta/groups/delta?$deltatoken=t2' -Value @(
                    [pscustomobject]@{ id = 'g2'; displayName = 'New'; 'members@delta' = @([pscustomobject]@{ id = 'u1' }, (New-Tombstone 'u2')) }
                )
            }
            $result = Invoke-Sync -Parameters $script:groupParams
            $newGroup = $result.CurrentState.value | Where-Object id -eq 'g2'
            $newGroup.members.id | Should -Be @('u1')
            $newGroup.PSObject.Properties.Name | Should -Not -Contain 'members@delta'
            $entry = @($result.ChangeLog)[0]
            $entry.change | Should -Be 'ADD'
            $entry.entityName | Should -Be 'New'
        }
    }

    Context 'stored state that cannot be reused' {
        BeforeEach { Initialize-State }

        It 'does a full sync and warns when the filter changed' {
            $script:Responder = { param($call) New-DeltaResponse -Link 'https://graph.microsoft.com/v1.0/users/delta?$deltatoken=full' -Value @((New-User 'u7' 'Gina' 'gina@contoso.com')) }
            $result = Invoke-Sync -Parameters @{ Filter = "accountEnabled eq true" }
            $script:Calls[0].ResourcePath | Should -Be 'users/delta' -Because 'the stored deltaLink belongs to another query'
            ($script:Warnings -join "`n") | Should -Match 'query parameters have changed'
            $result.CurrentState.value.id | Should -Be @('u7')
            $result.CurrentState.deltaLink | Should -Match 'deltatoken=full'
            (Read-StateFile).value[0].id | Should -Be 'u7'
        }

        It 'does a full sync and warns when the selected properties changed' {
            $script:Responder = { param($call) New-DeltaResponse }
            $null = Invoke-Sync -Parameters @{ SelectProperties = 'id,displayName' }
            $script:Calls[0].ResourcePath | Should -Be 'users/delta'
            ($script:Warnings -join "`n") | Should -Match 'query parameters have changed'
        }

        It 'never reuses state that was stored for another tenant' {
            $script:Tenant = 'other-tenant'
            $script:Responder = { param($call) New-DeltaResponse -Link 'https://graph.microsoft.com/v1.0/users/delta?$deltatoken=other' -Value @((New-User 'x1' 'Xena' 'xena@fabrikam.com')) }
            $result = Invoke-Sync
            $script:Calls[0].ResourcePath | Should -Be 'users/delta'
            $result.CurrentState.value.id | Should -Be @('x1')
            $result.CurrentState.queryId | Should -Match '^other-tenant\|'
        }

        It 'does a full sync and warns when the stored state has no deltaLink' {
            Set-Content -Path $script:StoragePath -Value '{"queryId":"test-tenant|users/delta|displayName-id-userPrincipalName","value":[]}'
            $script:Responder = { param($call) New-DeltaResponse -Value @((New-User 'u1' 'Alice' 'alice@contoso.com')) }
            $result = Invoke-Sync
            $script:Calls[0].ResourcePath | Should -Be 'users/delta'
            ($script:Warnings -join "`n") | Should -Match 'Stored state is invalid'
            $result.ItemCount | Should -Be 1
        }
    }

    Context 'expired delta tokens' {
        BeforeEach { Initialize-State }

        It 'falls back to a full sync with a warning on HTTP <Status>' -ForEach @(
            @{ Status = 410; Details = $null }
            @{ Status = 400; Details = '{"error":{"message":"DeltaLink older than the allowed window"}}' }
        ) {
            $script:Failure = New-GtHttpError -StatusCode $Status -Details $Details
            $script:Responder = {
                param($call)
                if ( $call.ResourcePath -like 'https://*' ) { throw $script:Failure }
                New-DeltaResponse -Link 'https://graph.microsoft.com/v1.0/users/delta?$deltatoken=fresh' -Value @((New-User 'u5' 'Eve' 'eve@contoso.com'))
            }
            $result = Invoke-Sync
            $script:Calls.Count | Should -Be 2
            $script:Calls[0].ResourcePath | Should -Match '^https://' -Because 'the incremental attempt uses the stored deltaLink'
            $script:Calls[1].ResourcePath | Should -Be 'users/delta'
            ($script:Warnings -join "`n") | Should -Match 'Delta token expired'
            $result.CurrentState.value.id | Should -Be @('u5')
            (Read-StateFile).deltaLink | Should -Match 'deltatoken=fresh'
        }

        It 'rethrows HTTP <Status> errors that are not token expiry and keeps the stored state' -ForEach @(
            @{ Status = 500; Details = $null }
            @{ Status = 400; Details = '{"error":{"message":"Bad filter"}}' }
        ) {
            $before = Get-Content $script:StoragePath -Raw
            $script:Failure = New-GtHttpError -StatusCode $Status -Message "graph error $Status" -Details $Details
            $script:Responder = { param($call) throw $script:Failure }
            { Invoke-Sync } | Should -Throw "*graph error $Status*"
            (Get-Content $script:StoragePath -Raw) | Should -BeExactly $before
        }
    }

    Context 'parameter and environment checks' {
        It 'throws when there is no Graph connection' {
            $script:Tenant = $null
            { Invoke-Sync } | Should -Throw '*No Microsoft Graph context*'
        }

        It 'rejects a resource path that is not a delta endpoint' {
            { Invoke-Sync -Parameters @{ ResourcePath = 'users' } } | Should -Throw
            $script:Calls.Count | Should -Be 0
        }

        It 'rejects a resource path with a query string' {
            { Invoke-Sync -Parameters @{ ResourcePath = 'users/delta?$select=id' } } | Should -Throw
        }

        It 'throws when the storage directory does not exist and does not call Graph' {
            { Invoke-Sync -Parameters @{ StoragePath = (Join-Path $TestDrive 'no-such-dir\state.json') } } | Should -Throw '*does not exist*'
            $script:Calls.Count | Should -Be 0
        }
    }
}
