#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.5.0' }
<#
.SYNOPSIS
    Unit tests for Get-GtGraphDirectoryObjectsByIds (Invoke-MgGraphRequest is faked and echoes the ids it receives).
#>

BeforeAll {
    . (Join-Path $PSScriptRoot '..\TestSupport.ps1')
    Import-GtTestModule
    $script:utc = Get-GtTestUtcInstant

    function Get-SentBody { param($Call) return ($Call.Body | ConvertFrom-Json) }
}

AfterAll { Remove-GtTestModule }

Describe 'Get-GtGraphDirectoryObjectsByIds' -Tag 'Unit' {
    BeforeEach {
        $script:Calls = New-Object System.Collections.ArrayList
        $script:Responder = {
            param($call)
            $ids = @(($call.Body | ConvertFrom-Json).ids)
            [pscustomobject]@{ value = @($ids | ForEach-Object { [pscustomobject]@{ id = $_; displayName = "name-$_"; createdDateTime = $script:utc } }) }
        }
        Mock Invoke-MgGraphRequest {
            $call = @{ Method = $Method; Uri = $Uri; Body = $Body }
            [void]$script:Calls.Add($call)
            & $script:Responder $call
        } -ModuleName PsGraphToolbox
    }

    Context 'chunking (Graph accepts at most 1000 ids per getByIds call)' {
        It 'resolves 2,500 ids with three calls of 1000, 1000 and 500 and returns every object in order' {
            $ids = 1..2500 | ForEach-Object { "id$_" }
            $result = Get-GtGraphDirectoryObjectsByIds -Type user -Ids $ids
            $script:Calls.Count | Should -Be 3
            @((Get-SentBody $script:Calls[0]).ids).Count | Should -Be 1000
            @((Get-SentBody $script:Calls[1]).ids).Count | Should -Be 1000
            @((Get-SentBody $script:Calls[2]).ids).Count | Should -Be 500
            $result | Should -HaveCount 2500
            $result[0].id | Should -Be 'id1'
            $result[2499].id | Should -Be 'id2500'
        }

        It 'uses one call for exactly 1000 ids and two for 1001' {
            $null = Get-GtGraphDirectoryObjectsByIds -Type user -Ids (1..1000 | ForEach-Object { "id$_" })
            $script:Calls.Count | Should -Be 1
            $script:Calls.Clear()
            $null = Get-GtGraphDirectoryObjectsByIds -Type user -Ids (1..1001 | ForEach-Object { "id$_" })
            $script:Calls.Count | Should -Be 2
            @((Get-SentBody $script:Calls[1]).ids) | Should -Be @('id1001')
        }

        It 'posts to v1.0/directoryObjects/getByIds' {
            $null = Get-GtGraphDirectoryObjectsByIds -Type user -Ids 'a'
            $script:Calls[0].Method | Should -Be 'POST'
            $script:Calls[0].Uri | Should -BeExactly 'v1.0/directoryObjects/getByIds'
        }
    }

    Context 'types' {
        It 'sends the requested type' {
            $null = Get-GtGraphDirectoryObjectsByIds -Type user -Ids 'a'
            @((Get-SentBody $script:Calls[0]).types) | Should -Be @('user')
        }

        It 'sends several types' {
            $null = Get-GtGraphDirectoryObjectsByIds -Type user, group -Ids 'a'
            @((Get-SentBody $script:Calls[0]).types) | Should -Be @('user', 'group')
        }

        It 'sends no type filter for directoryObject' {
            $null = Get-GtGraphDirectoryObjectsByIds -Type directoryObject -Ids 'a'
            (Get-SentBody $script:Calls[0]).PSObject.Properties.Name | Should -Not -Contain 'types'
        }

        It 'rejects an unknown type before calling Graph' {
            { Get-GtGraphDirectoryObjectsByIds -Type 'nonsense' -Ids 'a' } | Should -Throw
            $script:Calls.Count | Should -Be 0
        }
    }

    Context 'input handling' {
        It 'returns nothing and makes no call for empty and $null ids' {
            @(Get-GtGraphDirectoryObjectsByIds -Type user -Ids @()) | Should -HaveCount 0
            @(Get-GtGraphDirectoryObjectsByIds -Type user -Ids $null) | Should -HaveCount 0
            $script:Calls.Count | Should -Be 0
        }

        It 'feeds ConvertTo-HashTable with an empty result' {
            $lookup = Get-GtGraphDirectoryObjectsByIds -Type user -Ids @() | ConvertTo-HashTable
            $lookup -is [hashtable] | Should -BeTrue
            $lookup.Count | Should -Be 0
        }

        It 'drops empty and $null ids instead of sending them' {
            $null = Get-GtGraphDirectoryObjectsByIds -Type user -Ids @('a', $null, '', 'b')
            @((Get-SentBody $script:Calls[0]).ids) | Should -Be @('a', 'b')
        }

        It 'returns objects that ConvertTo-HashTable can index by id' {
            $lookup = Get-GtGraphDirectoryObjectsByIds -Type user -Ids @('a', 'b') | ConvertTo-HashTable
            $lookup['b'].displayName | Should -Be 'name-b'
        }
    }

    Context 'results and errors' {
        It 'converts dateTime values to local time' {
            $result = Get-GtGraphDirectoryObjectsByIds -Type group -Ids 'a'
            $result[0].createdDateTime.Kind | Should -Be 'Local'
            $result[0].createdDateTime.ToUniversalTime() | Should -Be $utc
        }

        It 'returns nothing when Graph resolves none of the ids' {
            $script:Responder = { param($call) [pscustomobject]@{ value = @() } }
            @(Get-GtGraphDirectoryObjectsByIds -Type user -Ids 'unknown') | Should -HaveCount 0
        }

        It 'throws when Graph fails and does not return partial results' {
            $script:Responder = { param($call) throw 'boom' }
            { Get-GtGraphDirectoryObjectsByIds -Type user -Ids 'a' } | Should -Throw '*boom*'
        }

        It 'throws when a later chunk fails' {
            $script:Responder = {
                param($call)
                if ( $script:Calls.Count -ge 2 ) { throw 'second chunk failed' }
                [pscustomobject]@{ value = @() }
            }
            { Get-GtGraphDirectoryObjectsByIds -Type user -Ids (1..1500 | ForEach-Object { "id$_" }) } | Should -Throw '*second chunk failed*'
        }
    }
}
