#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.5.0' }
<#
.SYNOPSIS
    Unit tests for Invoke-GtGraphRequest (Invoke-MgGraphRequest is faked at the module boundary).
.DESCRIPTION
    The fake answers by URI, so a test fails if the function requests the wrong URL (for example the first page twice
    instead of @odata.nextLink). Every call is recorded in $script:Calls for assertions on URI and headers.
#>

BeforeAll {
    . (Join-Path $PSScriptRoot '..\TestSupport.ps1')
    Import-GtTestModule
    $script:utc = Get-GtTestUtcInstant
    $script:retryFlagBefore = Get-GtRetryFlagState
}

AfterAll {
    Restore-GtRetryFlagState $script:retryFlagBefore
    Remove-GtTestModule
}

Describe 'Invoke-GtGraphRequest' -Tag 'Unit' {
    BeforeEach {
        $script:Calls = New-Object System.Collections.ArrayList
        $script:Connected = $true
        $script:Responder = { param($call, $n) throw "Unexpected request to '$($call.Uri)'" }

        Mock Get-MgContext { if ( $script:Connected ) { @{ TenantId = 'test-tenant' } } } -ModuleName PsGraphToolbox
        Mock Connect-MgGraph { } -ModuleName PsGraphToolbox
        Mock Set-MgRequestContext { } -ModuleName PsGraphToolbox
        Mock Invoke-MgGraphRequest {
            $call = @{ Method = $Method; Uri = $Uri; Headers = $Headers }
            [void]$script:Calls.Add($call)
            & $script:Responder $call $script:Calls.Count
        } -ModuleName PsGraphToolbox
    }

    Context 'response shapes' {
        It 'returns a single resource without its @odata.* properties' {
            $script:Responder = { param($call, $n) [pscustomobject]@{ '@odata.context' = 'https://graph.microsoft.com/v1.0/$metadata#users/$entity'; id = '1'; displayName = 'User 1' } }
            $result = Invoke-GtGraphRequest -ResourcePath 'users/1'
            ($result.PSObject.Properties.Name | Sort-Object) | Should -Be @('displayName', 'id')
            $result.displayName | Should -Be 'User 1'
        }

        It 'returns the items of a collection in order' {
            $script:Responder = { param($call, $n) [pscustomobject]@{ value = @([pscustomobject]@{ id = '1' }, [pscustomobject]@{ id = '2' }, [pscustomobject]@{ id = '3' }) } }
            $result = Invoke-GtGraphRequest -ResourcePath 'users'
            $result.id | Should -Be @('1', '2', '3')
        }

        It 'returns nothing for an empty collection' {
            $script:Responder = { param($call, $n) [pscustomobject]@{ value = @() } }
            @(Invoke-GtGraphRequest -ResourcePath 'users') | Should -HaveCount 0
        }

        It 'throws the underlying error when the request fails' {
            $script:Responder = { param($call, $n) throw 'Forbidden: insufficient privileges' }
            { Invoke-GtGraphRequest -ResourcePath 'users' } | Should -Throw '*Forbidden*'
        }
    }

    Context 'pagination' {
        BeforeEach {
            $script:Responder = {
                param($call, $n)
                switch ( $call.Uri ) {
                    'v1.0/users' { [pscustomobject]@{ value = @([pscustomobject]@{ id = '1' }); '@odata.nextLink' = 'https://graph.microsoft.com/v1.0/users?$skiptoken=p2' } }
                    'https://graph.microsoft.com/v1.0/users?$skiptoken=p2' { [pscustomobject]@{ value = @([pscustomobject]@{ id = '2' }); '@odata.nextLink' = 'https://graph.microsoft.com/v1.0/users?$skiptoken=p3' } }
                    'https://graph.microsoft.com/v1.0/users?$skiptoken=p3' { [pscustomobject]@{ value = @([pscustomobject]@{ id = '3' }) } }
                    default { throw "Unexpected request to '$($call.Uri)'" }
                }
            }
        }

        It 'requests each @odata.nextLink exactly as returned and combines the pages in order' {
            $result = Invoke-GtGraphRequest -ResourcePath 'users'
            $result.id | Should -Be @('1', '2', '3')
            $script:Calls.Count | Should -Be 3
            $script:Calls[1].Uri | Should -BeExactly 'https://graph.microsoft.com/v1.0/users?$skiptoken=p2'
            $script:Calls[2].Uri | Should -BeExactly 'https://graph.microsoft.com/v1.0/users?$skiptoken=p3'
        }

        It 'stops at -PageLimit and warns that the result is truncated' {
            $result = Invoke-GtGraphRequest -ResourcePath 'users' -PageLimit 2 -WarningVariable warnings -WarningAction SilentlyContinue
            $result.id | Should -Be @('1', '2')
            $script:Calls.Count | Should -Be 2
            ($warnings -join "`n") | Should -Match 'pageLimit 2 reached'
        }

        It 'does not warn when the last page is the page limit' {
            $result = Invoke-GtGraphRequest -ResourcePath 'users' -PageLimit 3 -WarningVariable warnings -WarningAction SilentlyContinue
            $result | Should -HaveCount 3
            $warnings | Should -BeNullOrEmpty
        }

        It 'sends the headers with every page' {
            $null = Invoke-GtGraphRequest -ResourcePath 'users' -AdditionalHeaders @{ 'X-Test' = '1' }
            $script:Calls.Count | Should -Be 3
            $script:Calls | ForEach-Object { $_.Headers['X-Test'] | Should -Be '1' }
        }

        It 'throws instead of returning partial data when a later page fails' {
            $original = $script:Responder
            $script:Responder = { param($call, $n) if ( $n -ge 2 ) { throw 'page 2 failed' } else { & $original $call $n } }
            { Invoke-GtGraphRequest -ResourcePath 'users' } | Should -Throw '*page 2 failed*'
        }
    }

    Context 'delta queries' {
        It 'wraps the result with value, deltaLink and a UTC dateRetrieved timestamp' {
            $script:Responder = { param($call, $n) [pscustomobject]@{ value = @([pscustomobject]@{ id = '1' }); '@odata.deltaLink' = 'https://graph.microsoft.com/v1.0/users/delta?$deltatoken=xyz' } }
            $result = Invoke-GtGraphRequest -ResourcePath 'users/delta'
            @($result.value) | Should -HaveCount 1
            $result.value[0].id | Should -Be '1'
            $result.deltaLink | Should -BeExactly 'https://graph.microsoft.com/v1.0/users/delta?$deltatoken=xyz'
            $result.dateRetrieved | Should -Match '^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}Z$'
        }

        It 'combines the pages of a delta query' {
            $script:Responder = {
                param($call, $n)
                if ( $n -eq 1 ) { [pscustomobject]@{ value = @([pscustomobject]@{ id = '1' }); '@odata.nextLink' = 'https://graph.microsoft.com/v1.0/users/delta?$skiptoken=s' } }
                else { [pscustomobject]@{ value = @([pscustomobject]@{ id = '2' }); '@odata.deltaLink' = 'https://graph.microsoft.com/v1.0/users/delta?$deltatoken=d' } }
            }
            $result = Invoke-GtGraphRequest -ResourcePath 'users/delta'
            $result.value.id | Should -Be @('1', '2')
            $result.deltaLink | Should -Match 'deltatoken=d'
        }

        It 'rewrites a v1.0 deltaLink to beta when beta was requested' {
            $script:Responder = { param($call, $n) [pscustomobject]@{ value = @(); '@odata.deltaLink' = 'https://graph.microsoft.com/v1.0/groups/delta?$deltatoken=x' } }
            (Invoke-GtGraphRequest -ResourcePath 'groups/delta' -ApiVersion beta).deltaLink | Should -BeExactly 'https://graph.microsoft.com/beta/groups/delta?$deltatoken=x'
        }

        It 'leaves a v1.0 deltaLink alone for a v1.0 request' {
            $script:Responder = { param($call, $n) [pscustomobject]@{ value = @(); '@odata.deltaLink' = 'https://graph.microsoft.com/v1.0/groups/delta?$deltatoken=x' } }
            (Invoke-GtGraphRequest -ResourcePath 'groups/delta').deltaLink | Should -BeExactly 'https://graph.microsoft.com/v1.0/groups/delta?$deltatoken=x'
        }
    }

    Context 'request construction' {
        BeforeEach { $script:Responder = { param($call, $n) [pscustomobject]@{ value = @() } } }

        It 'uses v1.0 by default and beta when asked' {
            $null = Invoke-GtGraphRequest -ResourcePath 'users'
            $null = Invoke-GtGraphRequest -ResourcePath 'users' -ApiVersion beta
            $script:Calls[0].Uri | Should -BeExactly 'v1.0/users'
            $script:Calls[1].Uri | Should -BeExactly 'beta/users'
        }

        It 'switches to beta for a beta/ prefix on the resource path' {
            $null = Invoke-GtGraphRequest -ResourcePath 'beta/users'
            $script:Calls[0].Uri | Should -BeExactly 'beta/users'
        }

        It 'passes the OData parameters on the URI' {
            $null = Invoke-GtGraphRequest -ResourcePath 'users' -Select 'id,displayName' -Filter 'accountEnabled eq true' -Top 5
            $uri = [uri]::UnescapeDataString($script:Calls[0].Uri)
            $uri | Should -Be 'v1.0/users?$filter=accountEnabled eq true&$select=id,displayName&$top=5'
        }

        It 'uses a full https URL as-is and ignores the OData parameters' {
            $null = Invoke-GtGraphRequest -ResourcePath 'https://graph.microsoft.com/v1.0/users/delta?$deltatoken=abc' -Select 'id' -Filter 'x eq 1'
            $script:Calls[0].Uri | Should -BeExactly 'https://graph.microsoft.com/v1.0/users/delta?$deltatoken=abc'
        }

        It 'rejects an unknown -ApiVersion' {
            { Invoke-GtGraphRequest -ResourcePath 'users' -ApiVersion 'v2' } | Should -Throw
        }
    }

    Context 'headers' {
        BeforeEach { $script:Responder = { param($call, $n) [pscustomobject]@{ value = @() } } }

        It 'sends no headers for a plain request' {
            $null = Invoke-GtGraphRequest -ResourcePath 'users'
            $script:Calls[0].Headers | Should -BeNullOrEmpty
        }

        It 'adds ConsistencyLevel: eventual for -Count' {
            $null = Invoke-GtGraphRequest -ResourcePath 'users' -Count
            $script:Calls[0].Headers['ConsistencyLevel'] | Should -Be 'eventual'
        }

        It 'adds ConsistencyLevel: eventual for -Search' {
            $null = Invoke-GtGraphRequest -ResourcePath 'users' -Search '"displayName:test"'
            $script:Calls[0].Headers['ConsistencyLevel'] | Should -Be 'eventual'
        }

        It 'sends -AdditionalHeaders without adding ConsistencyLevel' {
            $null = Invoke-GtGraphRequest -ResourcePath 'users' -AdditionalHeaders @{ 'X-Test' = '1' }
            $script:Calls[0].Headers['X-Test'] | Should -Be '1'
            $script:Calls[0].Headers.ContainsKey('ConsistencyLevel') | Should -BeFalse
        }

        It 'merges -AdditionalHeaders with ConsistencyLevel without modifying the caller''s hashtable' {
            $mine = @{ 'X-Test' = '1' }
            $null = Invoke-GtGraphRequest -ResourcePath 'users' -Search '"displayName:a"' -AdditionalHeaders $mine
            $script:Calls[0].Headers['X-Test'] | Should -Be '1'
            $script:Calls[0].Headers['ConsistencyLevel'] | Should -Be 'eventual'
            $mine.ContainsKey('ConsistencyLevel') | Should -BeFalse
        }
    }

    Context 'connection and throttling policy' {
        BeforeEach { $script:Responder = { param($call, $n) [pscustomobject]@{ value = @() } } }

        It 'does not connect when a Graph context exists' {
            $null = Invoke-GtGraphRequest -ResourcePath 'users'
            Should -Invoke Connect-MgGraph -Times 0 -Exactly -ModuleName PsGraphToolbox
        }

        It 'connects interactively (without the welcome banner) when there is no context' {
            $script:Connected = $false
            $null = Invoke-GtGraphRequest -ResourcePath 'users'
            Should -Invoke Connect-MgGraph -Times 1 -Exactly -ModuleName PsGraphToolbox -ParameterFilter { $NoWelcome -and -not $AccessToken }
        }

        It 'connects with -AccessToken on every call, even when already connected' {
            $token = ConvertTo-SecureString 'not-a-real-token' -AsPlainText -Force
            $null = Invoke-GtGraphRequest -ResourcePath 'users' -AccessToken $token
            $null = Invoke-GtGraphRequest -ResourcePath 'users' -AccessToken $token
            Should -Invoke Connect-MgGraph -Times 2 -Exactly -ModuleName PsGraphToolbox -ParameterFilter { $AccessToken -is [securestring] }
        }

        It 'configures the retry policy once per session' {
            # the only test that depends on the flag: start without it (AfterAll puts the session's original state back)
            Remove-Variable -Name _GtGraphRetryConfigured -Scope Global -ErrorAction SilentlyContinue
            $null = Invoke-GtGraphRequest -ResourcePath 'users'
            $null = Invoke-GtGraphRequest -ResourcePath 'users'
            Should -Invoke Set-MgRequestContext -Times 1 -Exactly -ModuleName PsGraphToolbox -ParameterFilter { $RetryDelay -eq 10 -and $MaxRetry -eq 5 }
        }
    }

    Context 'dateTime conversion (UTC to local)' {
        It 'converts a dateTime on a single resource' {
            $script:Responder = { param($call, $n) [pscustomobject]@{ id = '1'; createdDateTime = $script:utc } }
            $result = Invoke-GtGraphRequest -ResourcePath 'users/1'
            $result.createdDateTime.Kind | Should -Be 'Local'
            $result.createdDateTime.ToUniversalTime() | Should -Be $utc
        }

        It 'converts dateTimes in every item of a collection' {
            $script:Responder = { param($call, $n) [pscustomobject]@{ value = @([pscustomobject]@{ id = '1'; d = $script:utc }, [pscustomobject]@{ id = '2'; d = $script:utc }) } }
            $result = Invoke-GtGraphRequest -ResourcePath 'users'
            $result[0].d.Kind | Should -Be 'Local'
            $result[1].d.ToUniversalTime() | Should -Be $utc
        }

        It 'converts nested dateTimes' {
            $script:Responder = { param($call, $n) [pscustomobject]@{ value = @([pscustomobject]@{ id = '1'; signInActivity = [pscustomobject]@{ lastSignInDateTime = $script:utc } }) } }
            $result = Invoke-GtGraphRequest -ResourcePath 'users'
            $result[0].signInActivity.lastSignInDateTime.Kind | Should -Be 'Local'
            $result[0].signInActivity.lastSignInDateTime.ToUniversalTime() | Should -Be $utc
        }

        It 'converts dateTimes inside a delta response' {
            $script:Responder = { param($call, $n) [pscustomobject]@{ value = @([pscustomobject]@{ id = '1'; d = $script:utc }); '@odata.deltaLink' = 'https://graph.microsoft.com/v1.0/users/delta?$deltatoken=x' } }
            $result = Invoke-GtGraphRequest -ResourcePath 'users/delta'
            $result.value[0].d.Kind | Should -Be 'Local'
            $result.value[0].d.ToUniversalTime() | Should -Be $utc
        }
    }
}
