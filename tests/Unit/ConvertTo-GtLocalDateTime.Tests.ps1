#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.5.0' }
<#
.SYNOPSIS
    Unit tests for ConvertTo-GtLocalDateTime.
.DESCRIPTION
    Every expectation is anchored to a fixed UTC instant. Results are checked three ways: the instant is unchanged
    (ToUniversalTime), Kind is Local, and the value equals the .NET conversion. On a machine whose local zone is UTC the
    shift itself cannot be observed; the first test reports that as Inconclusive so a UTC CI agent is not mistaken for coverage.
#>

BeforeAll {
    . (Join-Path $PSScriptRoot '..\TestSupport.ps1')
    Import-GtTestModule
    $script:utc = Get-GtTestUtcInstant
    $script:expectedLocal = $script:utc.ToLocalTime()
}

AfterAll { Remove-GtTestModule }

Describe 'ConvertTo-GtLocalDateTime' -Tag 'Unit' {
    It 'runs in a time zone where the conversion is observable' {
        if ( [TimeZoneInfo]::Local.GetUtcOffset($utc) -eq [TimeSpan]::Zero ) {
            Set-ItResult -Inconclusive -Because 'local zone is UTC: a missing time shift cannot be detected. Run with a non-UTC zone (CI sets one).'
        }
        $expectedLocal.Hour | Should -Not -Be $utc.Hour
    }

    Context 'single values' {
        It 'converts a scalar dateTime to local time without changing the instant' {
            $result = ConvertTo-GtLocalDateTime -InputObject $utc
            $result.Kind | Should -Be 'Local'
            $result.ToUniversalTime() | Should -Be $utc
            $result | Should -Be $expectedLocal
        }

        It 'treats a dateTime without a time zone (Unspecified) as UTC' {
            $unspecified = [datetime]::SpecifyKind($utc, [DateTimeKind]::Unspecified)
            $result = ConvertTo-GtLocalDateTime -InputObject $unspecified
            $result.Kind | Should -Be 'Local'
            $result | Should -Be $expectedLocal
        }

        It 'keeps the instant of a dateTime that is already local' {
            $result = ConvertTo-GtLocalDateTime -InputObject $expectedLocal
            $result.Kind | Should -Be 'Local'
            $result.ToUniversalTime() | Should -Be $utc
        }

        It 'returns $null for $null' {
            ConvertTo-GtLocalDateTime -InputObject $null | Should -BeNullOrEmpty
        }

        It 'returns strings unchanged, even when they look like dates' {
            ConvertTo-GtLocalDateTime -InputObject '2024-01-15T12:00:00Z' | Should -BeExactly '2024-01-15T12:00:00Z'
        }

        It 'returns other value types unchanged' {
            ConvertTo-GtLocalDateTime -InputObject 42 | Should -Be 42
            ConvertTo-GtLocalDateTime -InputObject $true | Should -BeTrue
        }
    }

    Context 'objects' {
        It 'converts a top-level dateTime property in place and leaves the rest untouched' {
            $obj = [pscustomobject]@{ id = 'abc'; count = 5; enabled = $true; createdDateTime = $utc }
            $result = ConvertTo-GtLocalDateTime -InputObject $obj
            $result.createdDateTime.Kind | Should -Be 'Local'
            $result.createdDateTime.ToUniversalTime() | Should -Be $utc
            $result.id | Should -Be 'abc'
            $result.count | Should -Be 5
            $result.enabled | Should -BeTrue
            $result | Should -BeExactly $obj -Because 'the conversion is in place'
        }

        It 'keeps the property set unchanged' {
            $result = ConvertTo-GtLocalDateTime -InputObject ([pscustomobject]@{ id = '1'; displayName = 'T'; createdDateTime = $utc })
            ($result.PSObject.Properties.Name | Sort-Object) | Should -Be @('createdDateTime', 'displayName', 'id')
        }

        It 'converts nested objects at any depth' {
            $obj = [pscustomobject]@{ l1 = [pscustomobject]@{ l2 = [pscustomobject]@{ lastSignIn = $utc } } }
            $result = ConvertTo-GtLocalDateTime -InputObject $obj
            $result.l1.l2.lastSignIn.Kind | Should -Be 'Local'
            $result.l1.l2.lastSignIn.ToUniversalTime() | Should -Be $utc
        }

        It 'leaves null properties alone' {
            $result = ConvertTo-GtLocalDateTime -InputObject ([pscustomobject]@{ lastSignIn = $null; id = '1' })
            $result.lastSignIn | Should -BeNullOrEmpty
            $result.id | Should -Be '1'
        }

        It 'is idempotent' {
            $obj = [pscustomobject]@{ createdDateTime = $utc }
            $null = ConvertTo-GtLocalDateTime -InputObject $obj
            $twice = ConvertTo-GtLocalDateTime -InputObject $obj
            $twice.createdDateTime.Kind | Should -Be 'Local'
            $twice.createdDateTime.ToUniversalTime() | Should -Be $utc
        }
    }

    Context 'arrays' {
        It 'converts each object in an array' {
            $result = ConvertTo-GtLocalDateTime -InputObject @([pscustomobject]@{ d = $utc }, [pscustomobject]@{ d = $utc })
            $result | Should -HaveCount 2
            $result[0].d.ToUniversalTime() | Should -Be $utc
            $result[1].d.Kind | Should -Be 'Local'
        }

        It 'converts dateTime elements held directly in an array property' {
            $result = ConvertTo-GtLocalDateTime -InputObject ([pscustomobject]@{ dates = @($utc, $utc) })
            $result.dates[0].Kind | Should -Be 'Local'
            $result.dates[1].ToUniversalTime() | Should -Be $utc
        }

        It 'converts objects nested inside array elements' {
            $result = ConvertTo-GtLocalDateTime -InputObject @([pscustomobject]@{ methods = @([pscustomobject]@{ createdDateTime = $utc }) })
            $result[0].methods[0].createdDateTime.Kind | Should -Be 'Local'
        }
    }

    Context 'hashtables' {
        It 'converts a flat hashtable in place' {
            $ht = @{ id = '1'; createdDateTime = $utc }
            $result = ConvertTo-GtLocalDateTime -InputObject $ht
            $result | Should -BeOfType [hashtable]
            $ht.createdDateTime.Kind | Should -Be 'Local'
            $ht.createdDateTime.ToUniversalTime() | Should -Be $utc
            $ht.id | Should -Be '1'
        }

        It 'converts nested hashtables and arrays of mixed objects' {
            $ht = @{
                scheduleInfo = @{ startDateTime = $utc; expiration = @{ endDateTime = $utc } }
                items        = @([pscustomobject]@{ createdDateTime = $utc }, @{ createdDateTime = $utc })
            }
            $null = ConvertTo-GtLocalDateTime -InputObject $ht
            $ht.scheduleInfo.startDateTime.Kind | Should -Be 'Local'
            $ht.scheduleInfo.expiration.endDateTime.ToUniversalTime() | Should -Be $utc
            $ht.items[0].createdDateTime.Kind | Should -Be 'Local'
            $ht.items[1].createdDateTime.Kind | Should -Be 'Local'
        }

        It 'converts a batch-shaped hashtable (request id -> object or array)' {
            $batch = @{ one = [pscustomobject]@{ createdDateTime = $utc }; many = @([pscustomobject]@{ createdDateTime = $utc }) }
            $null = ConvertTo-GtLocalDateTime -InputObject $batch
            $batch['one'].createdDateTime.Kind | Should -Be 'Local'
            $batch['many'][0].createdDateTime.ToUniversalTime() | Should -Be $utc
        }
    }

    Context 'pipeline' {
        It 'converts each piped object' {
            $results = @([pscustomobject]@{ d = $utc }, [pscustomobject]@{ d = $utc }) | ConvertTo-GtLocalDateTime
            $results | Should -HaveCount 2
            $results[0].d.Kind | Should -Be 'Local'
            $results[1].d.ToUniversalTime() | Should -Be $utc
        }
    }
}
