#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.5.0' }
<#
.SYNOPSIS
    Unit tests for Split-ArrayIntoChunks, ConvertTo-HashTable and New-GtRequestUri.
#>

BeforeDiscovery {
    $chunkCases = @(
        @{ Count = 0;  Size = 5;  Expected = @() }
        @{ Count = 1;  Size = 5;  Expected = @(1) }
        @{ Count = 5;  Size = 5;  Expected = @(5) }
        @{ Count = 6;  Size = 5;  Expected = @(5, 1) }
        @{ Count = 10; Size = 3;  Expected = @(3, 3, 3, 1) }
        @{ Count = 3;  Size = 1;  Expected = @(1, 1, 1) }
        @{ Count = 40; Size = 20; Expected = @(20, 20) }
        @{ Count = 45; Size = 20; Expected = @(20, 20, 5) }
        @{ Count = 21; Size = 20; Expected = @(20, 1) }
    )
}

BeforeAll {
    . (Join-Path $PSScriptRoot '..\TestSupport.ps1')
    Import-GtTestModule
}

AfterAll { Remove-GtTestModule }

Describe 'Split-ArrayIntoChunks' -Tag 'Unit' {
    It 'splits <Count> items with chunk size <Size> into chunks of <Expected>' -ForEach $chunkCases {
        $items = if ( $Count -gt 0 ) { 1..$Count } else { @() }
        $chunks = Split-ArrayIntoChunks -Enumerable $items -ChunkSize $Size
        $chunks.Count | Should -Be $Expected.Count
        for ( $i = 0; $i -lt $Expected.Count; $i++ ) { @($chunks[$i]).Count | Should -Be $Expected[$i] }
    }

    It 'keeps every item exactly once and in order' {
        $chunks = Split-ArrayIntoChunks -Enumerable (1..45) -ChunkSize 20
        $flattened = foreach ( $chunk in $chunks ) { foreach ( $item in @($chunk) ) { $item } }
        $flattened | Should -Be (1..45)
    }

    It 'returns an array of chunks even when there is only one chunk' {
        $chunks = Split-ArrayIntoChunks -Enumerable (1..3) -ChunkSize 20
        $chunks -is [array] | Should -BeTrue
        $chunks.Count | Should -Be 1
    }

    It 'defaults to chunks of 20' {
        $chunks = Split-ArrayIntoChunks -Enumerable (1..45)
        $chunks.Count | Should -Be 3
        @($chunks[0]).Count | Should -Be 20
    }

    It 'does not loop forever for -ChunkSize 0' -Tag 'KnownBug' {
        # the loop advances by ChunkSize, so 0 never terminates; Invoke-GtGraphBatchRequest -BatchSize 0 inherits this
        $modulePath = Get-GtTestModulePath
        $job = Start-Job -ScriptBlock { param($path) Import-Module $path -Force; Split-ArrayIntoChunks -Enumerable (1..3) -ChunkSize 0 } -ArgumentList $modulePath
        $finished = Wait-Job $job -Timeout 10
        if ( -not $finished ) { Stop-Job $job }
        Remove-Job $job -Force
        $finished | Should -Not -BeNullOrEmpty -Because 'a zero chunk size must be rejected or handled, not hang'
    }
}

Describe 'ConvertTo-HashTable' -Tag 'Unit' {
    It 'keys objects by id by default and keeps the original object' {
        $objects = @(
            [pscustomobject]@{ id = 'a'; name = 'First' }
            [pscustomobject]@{ id = 'b'; name = 'Second' }
        )
        $ht = $objects | ConvertTo-HashTable
        $ht.Count | Should -Be 2
        $ht['a'].name | Should -Be 'First'
        $ht['b'] | Should -BeExactly $objects[1]
    }

    It 'uses -keyProperty' {
        $ht = @([pscustomobject]@{ userId = 'u1'; n = 1 }, [pscustomobject]@{ userId = 'u2'; n = 2 }) | ConvertTo-HashTable -keyProperty 'userId'
        $ht['u2'].n | Should -Be 2
    }

    It 'accepts a single object' {
        $ht = [pscustomobject]@{ id = 'single'; value = 42 } | ConvertTo-HashTable
        $ht.Count | Should -Be 1
        $ht['single'].value | Should -Be 42
    }

    It 'accepts -InputObject as a parameter' {
        (ConvertTo-HashTable -InputObject @([pscustomobject]@{ id = 'x' })).ContainsKey('x') | Should -BeTrue
    }

    It 'returns an empty hashtable for $null and empty input' {
        $fromNull = ConvertTo-HashTable -InputObject $null
        $fromEmpty = ConvertTo-HashTable -InputObject @()
        $fromNull -is [hashtable] | Should -BeTrue
        $fromEmpty -is [hashtable] | Should -BeTrue
        $fromNull.Count | Should -Be 0
        $fromEmpty.Count | Should -Be 0
    }

    It 'skips $null items' {
        $ht = ConvertTo-HashTable -InputObject @($null, [pscustomobject]@{ id = 'a' })
        $ht.Count | Should -Be 1
    }

    It 'throws when the key property is missing' {
        { @([pscustomobject]@{ name = 'Test' }) | ConvertTo-HashTable -keyProperty 'id' } | Should -Throw "*Key property 'id' is missing or null*"
    }

    It 'throws when the key property is $null' {
        { @([pscustomobject]@{ id = $null }) | ConvertTo-HashTable } | Should -Throw '*missing or null*'
    }

    It 'keeps the last object when keys are duplicated (documented behavior, silently overwrites)' {
        $ht = @([pscustomobject]@{ id = 'a'; n = 1 }, [pscustomobject]@{ id = 'a'; n = 2 }) | ConvertTo-HashTable
        $ht.Count | Should -Be 1
        $ht['a'].n | Should -Be 2
    }
}

Describe 'New-GtRequestUri' -Tag 'Unit' {
    BeforeAll {
        # EscapeDataString differs between Windows PowerShell 5.1 and PowerShell 7 (e.g. for '), so query values are compared unescaped
        function Get-UnescapedQuery { param([string]$Uri) return [uri]::UnescapeDataString($Uri) }
    }

    Context 'path and version' {
        It 'builds a v1.0 URI by default' {
            New-GtRequestUri -resourcePath 'users' | Should -BeExactly 'v1.0/users'
        }

        It 'builds a beta URI' {
            New-GtRequestUri -resourcePath 'users' -apiVersion 'beta' | Should -BeExactly 'beta/users'
        }

        It 'keeps nested paths' {
            New-GtRequestUri -resourcePath 'users/00000000-0000-0000-0000-000000000000/memberOf' | Should -BeExactly 'v1.0/users/00000000-0000-0000-0000-000000000000/memberOf'
        }

        It 'strips a leading slash' {
            New-GtRequestUri -resourcePath '/users' | Should -BeExactly 'v1.0/users'
        }

        It 'strips a v1.0 prefix' {
            New-GtRequestUri -resourcePath 'v1.0/users' | Should -BeExactly 'v1.0/users'
        }

        It 'strips a leading slash and a beta prefix, and switches to beta' {
            New-GtRequestUri -resourcePath '/beta/users' | Should -BeExactly 'beta/users'
        }

        It 'lets a beta prefix win over -apiVersion v1.0' {
            New-GtRequestUri -resourcePath 'beta/users' -apiVersion 'v1.0' | Should -BeExactly 'beta/users'
        }

        It 'strips a v1.0 prefix without leaving beta' {
            New-GtRequestUri -resourcePath 'v1.0/users' -apiVersion 'beta' | Should -BeExactly 'beta/users'
        }

        It 'strips the https://graph.microsoft.com host and version' {
            New-GtRequestUri -resourcePath 'https://graph.microsoft.com/v1.0/users' | Should -BeExactly 'v1.0/users'
        }

        It 'escapes # so guest UPNs (#EXT#) are not treated as a fragment' {
            New-GtRequestUri -resourcePath 'users/john_fabrikam.no#EXT#@contoso.onmicrosoft.com' | Should -BeExactly 'v1.0/users/john_fabrikam.no%23EXT%23@contoso.onmicrosoft.com'
        }

        It 'rejects an unknown api version' {
            { New-GtRequestUri -resourcePath 'users' -apiVersion 'v2' } | Should -Throw
        }
    }

    Context 'query parameters' {
        It 'adds $select without spaces and without duplicates' {
            New-GtRequestUri -resourcePath 'users' -select ' id , displayName ,id' | Should -BeExactly 'v1.0/users?$select=id,displayName'
        }

        It 'adds $top' {
            New-GtRequestUri -resourcePath 'users' -top 10 | Should -BeExactly 'v1.0/users?$top=10'
        }

        It 'omits $top when it is 0' {
            New-GtRequestUri -resourcePath 'users' -top 0 | Should -BeExactly 'v1.0/users'
        }

        It 'adds $count=true' {
            New-GtRequestUri -resourcePath 'users' -count | Should -BeExactly 'v1.0/users?$count=true'
        }

        It 'url-encodes $filter and keeps its content' {
            $uri = New-GtRequestUri -resourcePath 'users' -filter "displayName eq 'John Doe' and accountEnabled eq true"
            $uri | Should -Not -Match ' '
            Get-UnescapedQuery $uri | Should -BeExactly "v1.0/users?`$filter=displayName eq 'John Doe' and accountEnabled eq true"
        }

        It 'url-encodes a & inside $filter so it cannot start a new parameter' {
            $uri = New-GtRequestUri -resourcePath 'users' -filter "displayName eq 'A&B'"
            $uri | Should -Match '%26'
            $uri | Should -Not -Match 'A&B'
        }

        It 'url-encodes $search and keeps the quotes' {
            $uri = New-GtRequestUri -resourcePath 'users' -search '"displayName:John"'
            $uri | Should -Match '^v1\.0/users\?\$search=%22displayName'
            Get-UnescapedQuery $uri | Should -BeExactly 'v1.0/users?$search="displayName:John"'
        }

        It 'url-encodes $orderby' {
            Get-UnescapedQuery (New-GtRequestUri -resourcePath 'users' -orderBy 'displayName desc') | Should -BeExactly 'v1.0/users?$orderby=displayName desc'
        }

        It 'url-encodes $expand' {
            Get-UnescapedQuery (New-GtRequestUri -resourcePath 'users' -expand 'manager($select=displayName)') | Should -BeExactly 'v1.0/users?$expand=manager($select=displayName)'
        }

        It 'joins all parameters with & in a fixed order' {
            $uri = New-GtRequestUri -resourcePath 'users' -filter 'a eq 1' -select 'id' -search '"x"' -orderBy 'id' -top 5 -count -expand 'manager'
            Get-UnescapedQuery $uri | Should -BeExactly 'v1.0/users?$filter=a eq 1&$select=id&$search="x"&$orderby=id&$top=5&$count=true&$expand=manager'
        }

        It 'appends with & when the resource path already has a query string' {
            Get-UnescapedQuery (New-GtRequestUri -resourcePath 'users?$expand=manager' -select 'id') | Should -BeExactly 'v1.0/users?$expand=manager&$select=id'
        }
    }

    Context 'known defects' {
        It 'does not treat "beta/" inside a query value as a version prefix' -Tag 'KnownBug' {
            # the prefix regex ^(.*v1\.0|.*beta)/ is greedy and also matches inside the query string
            $uri = New-GtRequestUri -resourcePath "applications?`$filter=displayName eq 'beta/x'"
            $uri | Should -Match '^v1\.0/applications\?'
        }
    }
}
