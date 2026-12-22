#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.5.0' }
<#
.SYNOPSIS
    Unit tests for Invoke-GtGraphBatchRequest (and, through it, Invoke-GtGraphSingleBatchRequest).
.DESCRIPTION
    Invoke-MgGraphRequest is faked at the module boundary. The fake parses the posted $batch body, so tests can assert
    exactly which requests were sent in which call (chunking, retries, headers). Start-Sleep is faked and the requested
    seconds are summed, so the tests do not depend on how the wait is sliced.
#>

BeforeDiscovery {
    $retryableStatuses = @(
        @{ Status = 429 }, @{ Status = 502 }, @{ Status = 503 }, @{ Status = 504 }
    )
    $terminalStatuses = @(
        @{ Status = 400 }, @{ Status = 401 }, @{ Status = 403 }, @{ Status = 409 }, @{ Status = 500 }
    )
}

BeforeAll {
    . (Join-Path $PSScriptRoot '..\TestSupport.ps1')
    Import-GtTestModule
    $script:utc = Get-GtTestUtcInstant
    $script:retryFlagBefore = Get-GtRetryFlagState

    function Get-PostCalls { return , @($script:Calls | Where-Object { $_.Method -eq 'POST' }) }
    function Get-SentIds { param($Call) return @(ConvertFrom-GtBatchBody $Call.Body | ForEach-Object { $_.id }) }
    function Get-TotalSleep { return [double](($script:Sleeps | Measure-Object -Sum).Sum) }
    function New-Requests { param([int]$Count) return @(1..$Count | ForEach-Object { @{ id = "r$_"; method = 'GET'; url = "users/$_" } }) }
}

AfterAll {
    Restore-GtRetryFlagState $script:retryFlagBefore
    Remove-GtTestModule
}

Describe 'Invoke-GtGraphBatchRequest' -Tag 'Unit' {
    BeforeEach {
        $script:Calls = New-Object System.Collections.ArrayList
        $script:Sleeps = New-Object System.Collections.ArrayList
        $script:Connected = $true

        # per-request answer inside a $batch call; $n is the number of $batch calls so far
        $script:Handler = { param($req, $n) New-GtBatchResponse -Id $req.id -Body ([pscustomobject]@{ id = $req.id }) }
        # answer to a follow-up request for an @odata.nextLink
        $script:PageHandler = { param($call) throw "Unexpected page request '$($call.Uri)'" }
        $script:Responder = {
            param($call, $n)
            if ( $call.Method -eq 'POST' -and $call.Uri -like '*$batch' ) {
                $batchNumber = @($script:Calls | Where-Object { $_.Method -eq 'POST' }).Count
                New-GtBatchEnvelope -Responses @(foreach ( $req in (ConvertFrom-GtBatchBody $call.Body) ) { & $script:Handler $req $batchNumber })
            }
            else { & $script:PageHandler $call }
        }

        Mock Get-MgContext { if ( $script:Connected ) { @{ TenantId = 'test-tenant' } } } -ModuleName PsGraphToolbox
        Mock Connect-MgGraph { } -ModuleName PsGraphToolbox
        Mock Set-MgRequestContext { } -ModuleName PsGraphToolbox
        Mock Write-Progress { } -ModuleName PsGraphToolbox
        Mock Start-Sleep {
            if ( $PesterBoundParameters.ContainsKey('Milliseconds') ) { [void]$script:Sleeps.Add($Milliseconds / 1000) }
            else { [void]$script:Sleeps.Add($Seconds) }
        } -ModuleName PsGraphToolbox
        Mock Invoke-MgGraphRequest {
            $call = @{ Method = $Method; Uri = $Uri; Body = $Body; Headers = $Headers }
            [void]$script:Calls.Add($call)
            & $script:Responder $call $script:Calls.Count
        } -ModuleName PsGraphToolbox
    }

    Context 'result shape' {
        It 'returns a hashtable keyed by request id holding the response body' {
            $script:Handler = { param($req, $n) New-GtBatchResponse -Id $req.id -Body ([pscustomobject]@{ id = '1'; displayName = 'User 1' }) }
            $results = Invoke-GtGraphBatchRequest -Requests @( @{ id = 'single'; method = 'GET'; url = 'users/1' } )
            $results -is [hashtable] | Should -BeTrue
            $results.Keys | Should -Be @('single')
            $results['single'].displayName | Should -Be 'User 1'
        }

        It 'returns the items of a collection response (value) as an array' {
            $script:Handler = { param($req, $n) New-GtBatchResponse -Id $req.id -Body ([pscustomobject]@{ value = @([pscustomobject]@{ id = 'a' }, [pscustomobject]@{ id = 'b' }) }) }
            $results = Invoke-GtGraphBatchRequest -Requests @( @{ id = 'many'; method = 'GET'; url = 'users' } )
            @($results['many']).id | Should -Be @('a', 'b')
        }

        It 'converts dateTime values to local time for single and collection responses' {
            $script:Handler = {
                param($req, $n)
                if ( $req.id -eq 'single' ) { New-GtBatchResponse -Id 'single' -Body ([pscustomobject]@{ createdDateTime = $script:utc }) }
                else { New-GtBatchResponse -Id 'many' -Body ([pscustomobject]@{ value = @([pscustomobject]@{ createdDateTime = $script:utc }) }) }
            }
            $results = Invoke-GtGraphBatchRequest -Requests @( @{ id = 'single'; method = 'GET'; url = 'a' }, @{ id = 'many'; method = 'GET'; url = 'b' } )
            $results['single'].createdDateTime.Kind | Should -Be 'Local'
            $results['single'].createdDateTime.ToUniversalTime() | Should -Be $utc
            @($results['many'])[0].createdDateTime.Kind | Should -Be 'Local'
        }

        It 'returns an empty hashtable and makes no call for empty, $null and all-$null requests' {
            foreach ( $requests in @(@(), $null, @($null, $null)) ) {
                $results = Invoke-GtGraphBatchRequest -Requests $requests
                $results -is [hashtable] | Should -BeTrue
                $results.Count | Should -Be 0
            }
            $script:Calls.Count | Should -Be 0
        }
    }

    Context 'batching' {
        It 'sends 45 requests as three $batch calls of 20, 20 and 5' {
            $results = Invoke-GtGraphBatchRequest -Requests (New-Requests 45)
            $posts = Get-PostCalls
            $posts.Count | Should -Be 3
            (Get-SentIds $posts[0]).Count | Should -Be 20
            (Get-SentIds $posts[1]).Count | Should -Be 20
            (Get-SentIds $posts[2]).Count | Should -Be 5
            $results.Count | Should -Be 45
            ($results.Keys | Sort-Object) | Should -Be ((1..45 | ForEach-Object { "r$_" }) | Sort-Object)
        }

        It 'sends a trailing single request correctly (20 + 1)' {
            $results = Invoke-GtGraphBatchRequest -Requests (New-Requests 21)
            $posts = Get-PostCalls
            $posts.Count | Should -Be 2
            (Get-SentIds $posts[1]) | Should -Be @('r21')
            $results.ContainsKey('r21') | Should -BeTrue
        }

        It 'honors -BatchSize' {
            $null = Invoke-GtGraphBatchRequest -Requests (New-Requests 12) -BatchSize 5
            (Get-PostCalls).Count | Should -Be 3
            (Get-SentIds (Get-PostCalls)[2]).Count | Should -Be 2
        }

        It 'posts id, method and url of every request unchanged' {
            $null = Invoke-GtGraphBatchRequest -Requests @( @{ id = 'x'; method = 'GET'; url = 'users/1?$select=id' } )
            $sent = ConvertFrom-GtBatchBody (Get-PostCalls)[0].Body
            $sent[0].id | Should -Be 'x'
            $sent[0].method | Should -Be 'GET'
            $sent[0].url | Should -BeExactly 'users/1?$select=id'
        }

        It 'posts request headers inside the batch body' {
            $null = Invoke-GtGraphBatchRequest -Requests @( @{ id = 'x'; method = 'GET'; url = 'users'; headers = @{ ConsistencyLevel = 'eventual' } } )
            (ConvertFrom-GtBatchBody (Get-PostCalls)[0].Body)[0].headers.ConsistencyLevel | Should -Be 'eventual'
        }

        It 'posts to v1.0/$batch by default and to the requested API version' {
            $null = Invoke-GtGraphBatchRequest -Requests (New-Requests 1)
            $null = Invoke-GtGraphBatchRequest -Requests (New-Requests 1) -ApiVersion beta
            (Get-PostCalls)[0].Uri | Should -BeExactly 'v1.0/$batch'
            (Get-PostCalls)[1].Uri | Should -BeExactly 'beta/$batch'
        }

        It 'throws when the $batch call itself fails' {
            $script:Responder = { param($call, $n) throw 'boom' }
            { Invoke-GtGraphBatchRequest -Requests (New-Requests 1) -ErrorAction SilentlyContinue } | Should -Throw '*boom*'
        }
    }

    Context 'paging (@odata.nextLink)' {
        BeforeEach {
            $script:Handler = {
                param($req, $n)
                New-GtBatchResponse -Id $req.id -Body ([pscustomobject]@{ value = @([pscustomobject]@{ id = '1' }); '@odata.nextLink' = 'https://graph.microsoft.com/v1.0/users?$skiptoken=p2' })
            }
            $script:PageHandler = {
                param($call)
                switch ( $call.Uri ) {
                    'https://graph.microsoft.com/v1.0/users?$skiptoken=p2' { [pscustomobject]@{ value = @([pscustomobject]@{ id = '2' }); '@odata.nextLink' = 'https://graph.microsoft.com/v1.0/users?$skiptoken=p3' } }
                    'https://graph.microsoft.com/v1.0/users?$skiptoken=p3' { [pscustomobject]@{ value = @([pscustomobject]@{ id = '3' }) } }
                    default { throw "Unexpected page request '$($call.Uri)'" }
                }
            }
            $requests = @( @{ id = 'paged'; method = 'GET'; url = 'users?$top=1' } )
        }

        It 'follows each nextLink exactly as returned and combines the pages in order' {
            $results = Invoke-GtGraphBatchRequest -Requests $requests
            @($results['paged']).id | Should -Be @('1', '2', '3')
            $script:Calls.Count | Should -Be 3
            $script:Calls[1].Uri | Should -BeExactly 'https://graph.microsoft.com/v1.0/users?$skiptoken=p2'
            $script:Calls[2].Uri | Should -BeExactly 'https://graph.microsoft.com/v1.0/users?$skiptoken=p3'
        }

        It 'returns only the first page and warns when -PageLimit is 1' {
            $results = Invoke-GtGraphBatchRequest -Requests $requests -PageLimit 1 -WarningVariable warnings -WarningAction SilentlyContinue
            @($results['paged']).id | Should -Be @('1')
            $script:Calls.Count | Should -Be 1
            ($warnings -join "`n") | Should -Match 'Request paged: .*Result truncated'
        }

        It 'returns two pages and warns when -PageLimit is 2 and more pages exist' {
            $results = Invoke-GtGraphBatchRequest -Requests $requests -PageLimit 2 -WarningVariable warnings -WarningAction SilentlyContinue
            @($results['paged']).id | Should -Be @('1', '2')
            @($warnings).Count | Should -Be 1
        }

        It 'does not warn when the last page is exactly the page limit' {
            $results = Invoke-GtGraphBatchRequest -Requests $requests -PageLimit 3 -WarningVariable warnings -WarningAction SilentlyContinue
            @($results['paged']).id | Should -Be @('1', '2', '3')
            $warnings | Should -BeNullOrEmpty
        }

        It 'forwards the request headers when fetching the next pages' {
            $requests[0].headers = @{ ConsistencyLevel = 'eventual' }
            $null = Invoke-GtGraphBatchRequest -Requests $requests
            $script:Calls[1].Headers['ConsistencyLevel'] | Should -Be 'eventual'
            $script:Calls[2].Headers['ConsistencyLevel'] | Should -Be 'eventual'
        }

        It 'reports a failing next page as PageRetrievalFailed, drops its partial data and keeps the other requests' {
            $script:PageHandler = { param($call) throw 'page failed' }
            $mixed = @( @{ id = 'ok'; method = 'GET'; url = 'users/1' }, $requests[0] )
            $script:Handler = {
                param($req, $n)
                if ( $req.id -eq 'ok' ) { New-GtBatchResponse -Id 'ok' -Body ([pscustomobject]@{ id = '1' }) }
                else { New-GtBatchResponse -Id 'paged' -Body ([pscustomobject]@{ value = @([pscustomobject]@{ id = '1' }); '@odata.nextLink' = 'https://graph.microsoft.com/v1.0/users?$skiptoken=p2' }) }
            }
            $results = Invoke-GtGraphBatchRequest -Requests $mixed -ErrorAction SilentlyContinue -ErrorVariable allErrors
            # -ErrorVariable also holds errors caught inside the nested paging call
            $batchErrors = @($allErrors | Where-Object { $_.FullyQualifiedErrorId -like 'GraphBatch.*' })
            $results['ok'].id | Should -Be '1'
            $results.ContainsKey('paged') | Should -BeFalse
            $batchErrors | Should -HaveCount 1
            $batchErrors[0].TargetObject.id | Should -Be 'paged'
            $batchErrors[0].FullyQualifiedErrorId | Should -Match 'PageRetrievalFailed'
        }
    }

    Context 'failed requests' {
        BeforeEach {
            $script:BadStatus = 403
            $script:Handler = {
                param($req, $n)
                if ( $req.id -eq 'ok' ) { New-GtBatchResponse -Id 'ok' -Body ([pscustomobject]@{ id = '1' }) }
                else { New-GtBatchResponse -Id 'bad' -Status $script:BadStatus -Body ([pscustomobject]@{ error = [pscustomobject]@{ code = 'Test_Code'; message = 'test message' } }) }
            }
            $requests = @( @{ id = 'ok'; method = 'GET'; url = 'users/1' }, @{ id = 'bad'; method = 'GET'; url = 'users/2' } )
        }

        It 'keeps successful responses and writes one non-terminating error for status <Status>' -ForEach $terminalStatuses {
            $script:BadStatus = $Status
            $results = Invoke-GtGraphBatchRequest -Requests $requests -ErrorAction SilentlyContinue -ErrorVariable batchErrors
            $results['ok'].id | Should -Be '1'
            $results.ContainsKey('bad') | Should -BeFalse
            @($batchErrors) | Should -HaveCount 1
            $batchErrors[0].TargetObject.id | Should -Be 'bad'
            $batchErrors[0].FullyQualifiedErrorId | Should -BeLike "GraphBatch.$Status.Test_Code*"
            $batchErrors[0].Exception.Message | Should -Match 'test message'
            (Get-PostCalls).Count | Should -Be 1 -Because "status $Status is not retried"
            $script:Sleeps.Count | Should -Be 0
        }

        It 'throws when -ErrorAction Stop is used and names the failed request' {
            { Invoke-GtGraphBatchRequest -Requests $requests -ErrorAction Stop } | Should -Throw "*'bad' failed with status 403*"
        }

        It 'still reports a failure that has no error body' {
            $script:Handler = { param($req, $n) New-GtBatchResponse -Id $req.id -Status 500 -Body $null }
            $null = Invoke-GtGraphBatchRequest -Requests @( @{ id = 'bad'; method = 'GET'; url = 'x' } ) -ErrorAction SilentlyContinue -ErrorVariable batchErrors
            @($batchErrors) | Should -HaveCount 1
            $batchErrors[0].FullyQualifiedErrorId | Should -Match '^GraphBatch\.500'
        }

        It 'warns for a 404 and leaves the request out without writing an error' {
            $script:BadStatus = 404
            $results = Invoke-GtGraphBatchRequest -Requests $requests -ErrorAction SilentlyContinue -ErrorVariable batchErrors -WarningVariable warnings -WarningAction SilentlyContinue
            $results.ContainsKey('bad') | Should -BeFalse
            $results['ok'].id | Should -Be '1'
            $batchErrors | Should -BeNullOrEmpty
            @($warnings) | Should -HaveCount 1
            ($warnings -join '') | Should -Match 'Request bad returned 404'
        }
    }

    Context 'throttling and retries' {
        BeforeEach {
            # 'bad' answers $script:BadStatus for the first $script:FailBatches $batch calls (all calls when 0), then succeeds
            $script:BadStatus = 503
            $script:FailBatches = 0
            $script:RetryAfter = $null
            $script:Handler = {
                param($req, $n)
                if ( $req.id -ne 'bad' ) { return (New-GtBatchResponse -Id $req.id -Body ([pscustomobject]@{ id = $req.id })) }
                if ( $script:FailBatches -gt 0 -and $n -gt $script:FailBatches ) { return (New-GtBatchResponse -Id 'bad' -Body ([pscustomobject]@{ id = 'recovered' })) }
                $headers = if ( $script:RetryAfter ) { @{ 'retry-after' = $script:RetryAfter } } else { @{} }
                New-GtBatchResponse -Id 'bad' -Status $script:BadStatus -Headers $headers -Body ([pscustomobject]@{ error = [pscustomobject]@{ code = 'Throttled'; message = 'slow down' } })
            }
            $requests = @( @{ id = 'ok'; method = 'GET'; url = 'users/1' }, @{ id = 'bad'; method = 'GET'; url = 'users/2' } )
        }

        It 'retries only the failed request after status <Status> and returns everything without errors' -ForEach $retryableStatuses {
            $script:BadStatus = $Status
            $script:FailBatches = 1
            $results = Invoke-GtGraphBatchRequest -Requests $requests -ErrorAction SilentlyContinue -ErrorVariable batchErrors
            $results['ok'].id | Should -Be 'ok'
            $results['bad'].id | Should -Be 'recovered'
            $batchErrors | Should -BeNullOrEmpty
            $posts = Get-PostCalls
            $posts.Count | Should -Be 2
            (Get-SentIds $posts[0]) | Should -Be @('ok', 'bad')
            (Get-SentIds $posts[1]) | Should -Be @('bad') -Because 'successful requests must not be sent again'
        }

        It 'waits for the retry-after value' {
            $script:BadStatus = 429
            $script:RetryAfter = '3'
            $script:FailBatches = 1
            $null = Invoke-GtGraphBatchRequest -Requests $requests
            Get-TotalSleep | Should -Be 3
        }

        It 'backs off 2s, 4s when retry-after is missing and reports ThrottledRetriesExhausted after -MaxRetries' {
            $script:BadStatus = 429
            $results = Invoke-GtGraphBatchRequest -Requests $requests -MaxRetries 2 -ErrorAction SilentlyContinue -ErrorVariable batchErrors
            $results.ContainsKey('bad') | Should -BeFalse
            $results['ok'].id | Should -Be 'ok'
            @($batchErrors) | Should -HaveCount 1
            $batchErrors[0].TargetObject.id | Should -Be 'bad'
            $batchErrors[0].FullyQualifiedErrorId | Should -Match 'ThrottledRetriesExhausted'
            (Get-PostCalls).Count | Should -Be 3
            Get-TotalSleep | Should -Be 6
        }

        It 'caps the backoff at 60 seconds' {
            $script:BadStatus = 429
            $null = Invoke-GtGraphBatchRequest -Requests $requests -MaxRetries 8 -ErrorAction SilentlyContinue
            Get-TotalSleep | Should -Be 242 -Because '2+4+8+16+32 and then 60 for each of the last three waits'
        }

        It 'does not retry or wait when -MaxRetries is 0' {
            $script:BadStatus = 429
            $null = Invoke-GtGraphBatchRequest -Requests $requests -MaxRetries 0 -ErrorAction SilentlyContinue -ErrorVariable batchErrors
            (Get-PostCalls).Count | Should -Be 1
            $script:Sleeps.Count | Should -Be 0
            $batchErrors[0].FullyQualifiedErrorId | Should -Match 'ThrottledRetriesExhausted'
        }

        It 'uses the longest retry-after of all batches in a round and resends the throttled requests together' {
            $script:Handler = {
                param($req, $n)
                if ( $req.id -notin 'r1', 'r21' -or $n -gt 2 ) { return (New-GtBatchResponse -Id $req.id -Body ([pscustomobject]@{ id = $req.id })) }
                $after = if ( $req.id -eq 'r1' ) { '1' } else { '5' }
                New-GtBatchResponse -Id $req.id -Status 429 -Headers @{ 'retry-after' = $after } -Body $null
            }
            $results = Invoke-GtGraphBatchRequest -Requests (New-Requests 25)
            $results.Count | Should -Be 25
            Get-TotalSleep | Should -Be 5
            $posts = Get-PostCalls
            $posts.Count | Should -Be 3
            (Get-SentIds $posts[2]) | Should -Be @('r1', 'r21')
        }

        It 'falls back to the backoff when retry-after is not a number' {
            $script:BadStatus = 429
            $script:RetryAfter = 'soon'
            $script:FailBatches = 1
            $null = Invoke-GtGraphBatchRequest -Requests $requests
            Get-TotalSleep | Should -Be 2
        }
    }
}
