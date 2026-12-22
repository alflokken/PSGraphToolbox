#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.5.0' }
<#
.SYNOPSIS
    Safety tests for Revoke-GtUserSession and New-GtUserTemporaryAccessPass.
.DESCRIPTION
    These functions change tenant state or issue credentials, so the tests assert the effect on Graph (which calls were
    made, with which URI and body) for every combination of -WhatIf, -Confirm and the answer to the prompt.
#>

BeforeDiscovery {
    $declineAnswers = @(
        @{ Answer = 'n' }, @{ Answer = 'N' }, @{ Answer = '' }, @{ Answer = 'no' }, @{ Answer = 'yes' }, @{ Answer = ' ' }
    )
    $acceptAnswers = @( @{ Answer = 'y' }, @{ Answer = 'Y' } )
    $lifetimeBoundaries = @(
        @{ Minutes = 9;     Accepted = $false }
        @{ Minutes = 10;    Accepted = $true }
        @{ Minutes = 43200; Accepted = $true }
        @{ Minutes = 43201; Accepted = $false }
    )
}

BeforeAll {
    . (Join-Path $PSScriptRoot '..\TestSupport.ps1')
    Import-GtTestModule
    $script:utc = Get-GtTestUtcInstant
    $script:guid = '11111111-1111-1111-1111-111111111111'
}

AfterAll { Remove-GtTestModule }

Describe 'Revoke-GtUserSession' -Tag 'Unit', 'Safety' {
    BeforeEach {
        $script:Calls = New-Object System.Collections.ArrayList
        $script:Prompts = New-Object System.Collections.ArrayList
        $script:Answers = New-Object System.Collections.Queue
        $script:Responder = { param($call) [pscustomobject]@{ value = $true } }
        Mock Read-Host { [void]$script:Prompts.Add($Prompt); if ( $script:Answers.Count ) { $script:Answers.Dequeue() } else { '' } } -ModuleName PsGraphToolbox
        Mock Invoke-MgGraphRequest {
            $call = @{ Method = $Method; Uri = $Uri; Body = $Body }
            [void]$script:Calls.Add($call)
            & $script:Responder $call
        } -ModuleName PsGraphToolbox
    }

    It 'makes no Graph call and asks nothing with -WhatIf, and says what it would do' {
        $o = Split-GtStreams (Revoke-GtUserSession 'user@contoso.com' -WhatIf 6>&1)
        $script:Calls.Count | Should -Be 0
        $script:Prompts.Count | Should -Be 0
        $o.Host | Should -Match "WhatIf: Would revoke all sessions for user 'user@contoso.com'"
        $o.Result | Should -HaveCount 0
    }

    It 'does not revoke when the answer to the prompt is "<Answer>"' -ForEach $declineAnswers {
        $script:Answers.Enqueue($Answer)
        $o = Split-GtStreams (Revoke-GtUserSession 'user@contoso.com' 6>&1)
        $script:Prompts.Count | Should -Be 1
        $script:Calls.Count | Should -Be 0
        $o.Host | Should -Match 'Operation cancelled'
        $o.Result | Should -HaveCount 0
    }

    It 'revokes when the answer to the prompt is "<Answer>" and names the user in the prompt' -ForEach $acceptAnswers {
        $script:Answers.Enqueue($Answer)
        $null = Revoke-GtUserSession 'user@contoso.com' 6>$null
        $script:Prompts[0] | Should -Match "user@contoso.com"
        $script:Calls.Count | Should -Be 1
    }

    It 'posts to revokeSignInSessions once and returns userId, success and timestamp with -Confirm $false' {
        $result = Revoke-GtUserSession 'user@contoso.com' -Confirm $false 6>$null
        $script:Prompts.Count | Should -Be 0
        $script:Calls.Count | Should -Be 1
        $script:Calls[0].Method | Should -Be 'POST'
        $script:Calls[0].Uri | Should -BeExactly 'v1.0/users/user@contoso.com/revokeSignInSessions'
        $result.userId | Should -Be 'user@contoso.com'
        $result.success | Should -BeTrue
        $result.timestamp | Should -BeOfType [datetime]
    }

    It 'reports success false when Graph says the revocation did not happen' {
        $script:Responder = { param($call) [pscustomobject]@{ value = $false } }
        (Revoke-GtUserSession 'user@contoso.com' -Confirm $false 6>$null).success | Should -BeFalse
    }

    It 'accepts a guid and an object with an id' {
        $null = Revoke-GtUserSession $guid -Confirm $false 6>$null
        $null = Revoke-GtUserSession ([pscustomobject]@{ id = $guid }) -Confirm $false 6>$null
        $script:Calls[0].Uri | Should -BeExactly "v1.0/users/$guid/revokeSignInSessions"
        $script:Calls[1].Uri | Should -BeExactly "v1.0/users/$guid/revokeSignInSessions"
    }

    It 'rejects an identifier that is neither guid nor UPN before prompting or calling Graph' {
        { Revoke-GtUserSession 'not a user' -Confirm $false } | Should -Throw '*not a valid GUID or UserPrincipalName*'
        $script:Calls.Count | Should -Be 0
        $script:Prompts.Count | Should -Be 0
    }

    It 'asks separately for every piped user and only revokes the confirmed one' {
        $script:Answers.Enqueue('y'); $script:Answers.Enqueue('n')
        $results = @('a@contoso.com', 'b@contoso.com') | Revoke-GtUserSession 6>$null
        $script:Prompts.Count | Should -Be 2
        $script:Calls.Count | Should -Be 1
        $script:Calls[0].Uri | Should -Match 'a@contoso.com'
        $results | Should -HaveCount 1
    }

    It 'revokes every piped user with -Confirm $false, in order' {
        $results = @('a@contoso.com', 'b@contoso.com') | Revoke-GtUserSession -Confirm $false 6>$null
        $results.userId | Should -Be @('a@contoso.com', 'b@contoso.com')
        $script:Calls.Count | Should -Be 2
    }

    It 'throws and returns no result when Graph fails' {
        $script:Responder = { param($call) throw 'Forbidden' }
        { Revoke-GtUserSession 'user@contoso.com' -Confirm $false } | Should -Throw '*Forbidden*'
    }
}

Describe 'New-GtUserTemporaryAccessPass' -Tag 'Unit', 'Safety' {
    BeforeEach {
        $script:Calls = New-Object System.Collections.ArrayList
        $script:Prompts = New-Object System.Collections.ArrayList
        $script:Answers = New-Object System.Collections.Queue
        $script:Responder = {
            param($call)
            [pscustomobject]@{ temporaryAccessPass = 'Zq8-SECRET-tap'; lifetimeInMinutes = 60; isUsableOnce = $false; startDateTime = $script:utc; methodUsabilityReason = 'EnabledByPolicy' }
        }
        Mock Read-Host { [void]$script:Prompts.Add($Prompt); if ( $script:Answers.Count ) { $script:Answers.Dequeue() } else { '' } } -ModuleName PsGraphToolbox
        Mock Invoke-MgGraphRequest {
            $call = @{ Method = $Method; Uri = $Uri; Body = $Body; ContentType = $ContentType }
            [void]$script:Calls.Add($call)
            & $script:Responder $call
        } -ModuleName PsGraphToolbox
    }

    It 'issues nothing with -WhatIf and reports lifetime and single-use' {
        $o = Split-GtStreams (New-GtUserTemporaryAccessPass 'user@contoso.com' -LifetimeInMinutes 30 -IsUsableOnce -WhatIf 6>&1)
        $script:Calls.Count | Should -Be 0
        $script:Prompts.Count | Should -Be 0
        $o.Host | Should -Match "Would issue TAP for user 'user@contoso.com' \(lifetime: 30 min, usableOnce: True\)"
        $o.Result | Should -HaveCount 0
    }

    It 'issues nothing when the answer to the prompt is "<Answer>"' -ForEach $declineAnswers {
        $script:Answers.Enqueue($Answer)
        $o = Split-GtStreams (New-GtUserTemporaryAccessPass 'user@contoso.com' 6>&1)
        $script:Calls.Count | Should -Be 0
        $o.Result | Should -HaveCount 0
    }

    It 'issues a pass when the answer to the prompt is "<Answer>"' -ForEach $acceptAnswers {
        $script:Answers.Enqueue($Answer)
        $null = New-GtUserTemporaryAccessPass 'user@contoso.com' 6>$null
        $script:Prompts[0] | Should -Match 'user@contoso.com'
        $script:Calls.Count | Should -Be 1
    }

    It 'posts a 60 minute, reusable pass by default' {
        $null = New-GtUserTemporaryAccessPass 'user@contoso.com' -Confirm $false 6>$null
        $script:Calls[0].Method | Should -Be 'POST'
        $script:Calls[0].Uri | Should -BeExactly 'v1.0/users/user@contoso.com/authentication/temporaryAccessPassMethods'
        $script:Calls[0].ContentType | Should -Be 'application/json'
        $body = $script:Calls[0].Body | ConvertFrom-Json
        $body.lifetimeInMinutes | Should -Be 60
        $body.isUsableOnce | Should -BeFalse
    }

    It 'posts the requested lifetime and single-use flag' {
        $null = New-GtUserTemporaryAccessPass 'user@contoso.com' -LifetimeInMinutes 15 -IsUsableOnce -Confirm $false 6>$null
        $body = $script:Calls[0].Body | ConvertFrom-Json
        $body.lifetimeInMinutes | Should -Be 15
        $body.isUsableOnce | Should -BeTrue
    }

    It 'accepts a lifetime of <Minutes> minutes: <Accepted>' -ForEach $lifetimeBoundaries {
        if ( $Accepted ) { { New-GtUserTemporaryAccessPass 'user@contoso.com' -LifetimeInMinutes $Minutes -Confirm $false 6>$null } | Should -Not -Throw }
        else {
            { New-GtUserTemporaryAccessPass 'user@contoso.com' -LifetimeInMinutes $Minutes -Confirm $false } | Should -Throw
            $script:Calls.Count | Should -Be 0
        }
    }

    It 'returns the pass details with the start time in local time' {
        $result = New-GtUserTemporaryAccessPass 'user@contoso.com' -Confirm $false 6>$null
        $result.userId | Should -Be 'user@contoso.com'
        $result.temporaryAccessPass | Should -Be 'Zq8-SECRET-tap'
        $result.lifetimeInMinutes | Should -Be 60
        $result.isUsableOnce | Should -BeFalse
        $result.methodUsabilityReason | Should -Be 'EnabledByPolicy'
        $result.startDateTime.Kind | Should -Be 'Local'
        $result.startDateTime.ToUniversalTime() | Should -Be $utc
    }

    It 'never writes the pass itself to the host stream' {
        $o = Split-GtStreams (New-GtUserTemporaryAccessPass 'user@contoso.com' -Confirm $false 6>&1)
        $o.Host | Should -Not -Match 'SECRET'
        $o.Result[0].temporaryAccessPass | Should -Be 'Zq8-SECRET-tap'
    }

    It 'rejects an invalid user before prompting or calling Graph' {
        { New-GtUserTemporaryAccessPass 'nobody' } | Should -Throw '*not a valid GUID or UserPrincipalName*'
        $script:Calls.Count | Should -Be 0
        $script:Prompts.Count | Should -Be 0
    }

    It 'throws when Graph refuses to issue the pass' {
        $script:Responder = { param($call) throw 'Temporary Access Pass is disabled by policy' }
        { New-GtUserTemporaryAccessPass 'user@contoso.com' -Confirm $false } | Should -Throw '*disabled by policy*'
    }
}
