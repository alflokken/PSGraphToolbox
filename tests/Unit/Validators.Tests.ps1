#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.5.0' }
<#
.SYNOPSIS
    Unit tests for isValidGuid, isValidUserPrincipalName and Get-IdFromInputObject.
.DESCRIPTION
    Table-driven so a failure names the offending input. Tests tagged 'KnownBug' describe desired behavior that the
    module does not have yet; they are excluded by default (Invoke-Tests.ps1 -IncludeKnownBugs runs them).
#>

BeforeDiscovery {
    $validGuids = @(
        @{ Value = 'a1b2c3d4-e5f6-7890-abcd-ef1234567890'; Why = 'lowercase' }
        @{ Value = 'A1B2C3D4-E5F6-7890-ABCD-EF1234567890'; Why = 'uppercase' }
        @{ Value = 'A1b2C3d4-E5f6-7890-aBcD-eF1234567890'; Why = 'mixed case' }
        @{ Value = '00000000-0000-0000-0000-000000000000'; Why = 'empty guid' }
        @{ Value = 'ffffffff-ffff-ffff-ffff-ffffffffffff'; Why = 'all f' }
    )
    $invalidGuids = @(
        @{ Value = '';                                              Why = 'empty string' }
        @{ Value = 'not-a-guid';                                    Why = 'free text' }
        @{ Value = '0000000-0000-0000-0000-000000000000';           Why = 'first segment too short' }
        @{ Value = '000000000-0000-0000-0000-000000000000';         Why = 'first segment too long' }
        @{ Value = 'GGGGGGGG-GGGG-GGGG-GGGG-GGGGGGGGGGGG';          Why = 'non-hex characters' }
        @{ Value = 'user@contoso.com';                              Why = 'a UPN' }
        @{ Value = '00000000-0000-0000';                            Why = 'partial guid' }
        @{ Value = '{00000000-0000-0000-0000-000000000000}';        Why = 'braces' }
        @{ Value = '00000000000000000000000000000000';              Why = 'no dashes' }
        @{ Value = ' 00000000-0000-0000-0000-000000000000';         Why = 'leading space' }
        @{ Value = '00000000-0000-0000-0000-000000000000 ';         Why = 'trailing space' }
        @{ Value = 'x00000000-0000-0000-0000-000000000000';         Why = 'leading garbage (start anchor)' }
        @{ Value = '00000000-0000-0000-0000-000000000000x';         Why = 'trailing garbage (end anchor)' }
    )
    $validUpns = @(
        @{ Value = 'user@contoso.com';                               Why = 'standard' }
        @{ Value = 'user@mail.contoso.com';                          Why = 'subdomain' }
        @{ Value = 'user123@contoso.com';                            Why = 'digits' }
        @{ Value = 'first.last@contoso.com';                         Why = 'dot in local part' }
        @{ Value = 'user_name@contoso.com';                          Why = 'underscore' }
        @{ Value = 'user@my-company.com';                            Why = 'hyphen in domain' }
        @{ Value = 'user-name@my-company.co.uk';                     Why = 'multi-label tld' }
        @{ Value = 'john_fabrikam.no#EXT#@contoso.onmicrosoft.com'; Why = 'guest #EXT#' }
    )
    $invalidUpns = @(
        @{ Value = '';                    Why = 'empty string' }
        @{ Value = 'user';                Why = 'no @' }
        @{ Value = 'usercontoso.com';     Why = 'no @ with domain' }
        @{ Value = 'user@@contoso.com';   Why = 'double @' }
        @{ Value = '@contoso.com';        Why = 'missing local part' }
        @{ Value = 'user@';               Why = 'missing domain' }
        @{ Value = 'user@contoso';        Why = 'domain without tld' }
        @{ Value = 'user@contoso.c';      Why = 'one-letter tld' }
        @{ Value = 'john#EXT#';           Why = '#EXT# without domain' }
        @{ Value = 'user name@contoso.com'; Why = 'space in local part' }
        @{ Value = ' user@contoso.com';   Why = 'leading space' }
        @{ Value = 'user@contoso.com ';   Why = 'trailing space' }
        @{ Value = '00000000-0000-0000-0000-000000000000'; Why = 'a guid' }
    )
}

BeforeAll {
    . (Join-Path $PSScriptRoot '..\TestSupport.ps1')
    Import-GtTestModule
}

AfterAll { Remove-GtTestModule }

Describe 'isValidGuid' -Tag 'Unit' {
    It 'accepts <Why>: <Value>' -ForEach $validGuids {
        $Value | isValidGuid | Should -BeTrue
    }

    It 'rejects <Why>: "<Value>"' -ForEach $invalidGuids {
        $Value | isValidGuid | Should -BeFalse
    }

    It 'returns one boolean per piped value, in order' {
        $results = @('00000000-0000-0000-0000-000000000000', 'nope', '11111111-1111-1111-1111-111111111111') | isValidGuid
        $results | Should -HaveCount 3
        $results[0] | Should -BeTrue
        $results[1] | Should -BeFalse
        $results[2] | Should -BeTrue
    }

    It 'accepts the value as a positional parameter' {
        isValidGuid '00000000-0000-0000-0000-000000000000' | Should -BeTrue
    }

    It 'rejects a guid with a trailing newline' -Tag 'KnownBug' {
        # the regex ends in $, which also matches before a final \n; the value is later interpolated into URLs and OData filters
        "00000000-0000-0000-0000-000000000000`n" | isValidGuid | Should -BeFalse
    }
}

Describe 'isValidUserPrincipalName' -Tag 'Unit' {
    It 'accepts <Why>: <Value>' -ForEach $validUpns {
        $Value | isValidUserPrincipalName | Should -BeTrue
    }

    It 'rejects <Why>: "<Value>"' -ForEach $invalidUpns {
        $Value | isValidUserPrincipalName | Should -BeFalse
    }

    It 'returns one boolean per piped value, in order' {
        $results = @('user1@contoso.com', 'nope', 'user2@contoso.com') | isValidUserPrincipalName
        $results | Should -HaveCount 3
        $results[0] | Should -BeTrue
        $results[1] | Should -BeFalse
        $results[2] | Should -BeTrue
    }

    It "accepts an apostrophe in the local part (o'brien@contoso.com)" -Tag 'KnownBug' {
        # ' is a legal Entra UPN character; the regex rejects it, so Get-IdFromInputObject throws for such users
        "o'brien@contoso.com" | isValidUserPrincipalName | Should -BeTrue
    }

    It 'rejects a UPN with a trailing newline' -Tag 'KnownBug' {
        "user@contoso.com`n" | isValidUserPrincipalName | Should -BeFalse
    }
}

Describe 'Get-IdFromInputObject' -Tag 'Unit' {
    BeforeAll {
        $script:guid1 = '00000000-0000-0000-0000-000000000000'
        $script:guid2 = '11111111-1111-1111-1111-111111111111'
    }

    Context 'string input' {
        It 'returns a guid as type guid' {
            $r = Get-IdFromInputObject -InputObject $guid1
            $r.id | Should -Be $guid1
            $r.type | Should -Be 'guid'
        }

        It 'returns a UPN as type upn' {
            $r = Get-IdFromInputObject -InputObject 'user@contoso.com'
            $r.id | Should -Be 'user@contoso.com'
            $r.type | Should -Be 'upn'
        }

        It 'returns the input unchanged (no case or whitespace normalization)' {
            (Get-IdFromInputObject -InputObject 'A1B2C3D4-E5F6-7890-ABCD-EF1234567890').id | Should -BeExactly 'A1B2C3D4-E5F6-7890-ABCD-EF1234567890'
        }
    }

    Context 'object input' {
        It 'uses the id property' {
            $r = Get-IdFromInputObject -InputObject ([pscustomobject]@{ id = $guid1; displayName = 'Test' })
            $r.id | Should -Be $guid1
            $r.type | Should -Be 'guid'
        }

        It 'uses userPrincipalName when there is no id property' {
            $r = Get-IdFromInputObject -InputObject ([pscustomobject]@{ userPrincipalName = 'user@contoso.com' })
            $r.id | Should -Be 'user@contoso.com'
            $r.type | Should -Be 'upn'
        }

        It 'prefers id over userPrincipalName when both are present' {
            $r = Get-IdFromInputObject -InputObject ([pscustomobject]@{ id = $guid1; userPrincipalName = 'user@contoso.com' })
            $r.id | Should -Be $guid1
            $r.type | Should -Be 'guid'
        }

        It 'throws "Unsupported input" for an object without id or userPrincipalName' {
            { Get-IdFromInputObject -InputObject ([pscustomobject]@{ displayName = 'Test'; mail = 'test@contoso.com' }) } | Should -Throw '*Unsupported input*'
        }

        It 'accepts a hashtable with an id key' -Tag 'KnownBug' {
            # Invoke-MgGraphRequest returns hashtables unless -OutputType PSObject is used
            (Get-IdFromInputObject -InputObject @{ id = $guid1 }).id | Should -Be $guid1
        }
    }

    Context '-objectIdOnly' {
        It 'accepts a guid' {
            (Get-IdFromInputObject -InputObject $guid1 -objectIdOnly).type | Should -Be 'guid'
        }

        It 'rejects a UPN' {
            { Get-IdFromInputObject -InputObject 'user@contoso.com' -objectIdOnly } | Should -Throw "*'user@contoso.com' is not a valid objectId*"
        }

        It 'rejects a raw string even with -AllowRawString' {
            { Get-IdFromInputObject -InputObject 'Sales Team' -objectIdOnly -AllowRawString } | Should -Throw '*not a valid objectId*'
        }
    }

    Context '-AllowRawString' {
        It 'returns a display name as type string' {
            $r = Get-IdFromInputObject -InputObject 'Sales Team' -AllowRawString
            $r.id | Should -Be 'Sales Team'
            $r.type | Should -Be 'string'
        }

        It 'still classifies a guid as guid and a UPN as upn' {
            (Get-IdFromInputObject -InputObject $guid1 -AllowRawString).type | Should -Be 'guid'
            (Get-IdFromInputObject -InputObject 'user@contoso.com' -AllowRawString).type | Should -Be 'upn'
        }
    }

    Context 'invalid input' {
        It 'throws for $null' {
            { Get-IdFromInputObject -InputObject $null } | Should -Throw
        }

        It 'throws "null or empty" for an empty string' {
            { Get-IdFromInputObject -InputObject '' } | Should -Throw
        }

        It 'throws a descriptive error for a string that is neither guid nor UPN' {
            { Get-IdFromInputObject -InputObject 'invalid-string' } | Should -Throw "*'invalid-string' is not a valid GUID or UserPrincipalName*"
        }
    }

    Context 'pipeline' {
        It 'processes every piped object, in order' {
            $results = @([pscustomobject]@{ id = $guid1 }, [pscustomobject]@{ id = $guid2 }) | Get-IdFromInputObject
            $results | Should -HaveCount 2
            $results[0].id | Should -Be $guid1
            $results[1].id | Should -Be $guid2
        }
    }
}
