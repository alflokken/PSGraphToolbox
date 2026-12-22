#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.5.0' }
<#
.SYNOPSIS
    Tests for the JSON file storage provider used by Sync-GtGraphResourceDelta.
.DESCRIPTION
    Uses the real file system through $TestDrive (isolated and removed by Pester).
#>

BeforeAll {
    . (Join-Path $PSScriptRoot '..\TestSupport.ps1')
    Import-GtTestModule
}

AfterAll { Remove-GtTestModule }

Describe 'JSON file storage provider' -Tag 'Unit' {
    BeforeEach { $script:path = Join-Path $TestDrive ("state-{0}.json" -f (New-Guid)) }

    Context 'Test-GtDeltaStateJsonFile' {
        It 'returns $false when the file does not exist' {
            Test-GtDeltaStateJsonFile -Path $path | Should -BeFalse
        }

        It 'returns $true when the file exists' {
            Set-Content -Path $path -Value '{}'
            Test-GtDeltaStateJsonFile -Path $path | Should -BeTrue
        }

        It 'throws when the parent directory does not exist' {
            { Test-GtDeltaStateJsonFile -Path (Join-Path $TestDrive 'missing-dir\state.json') } | Should -Throw '*does not exist*'
        }
    }

    Context 'Get-GtDeltaStateFromJsonFile' {
        It 'returns $null when the file does not exist' {
            Get-GtDeltaStateFromJsonFile -Path $path | Should -BeNullOrEmpty
        }

        It 'throws on a file that is not valid JSON instead of returning partial state' {
            Set-Content -Path $path -Value '{ not json'
            { Get-GtDeltaStateFromJsonFile -Path $path } | Should -Throw
        }
    }

    Context 'Set-GtDeltaStateToJsonFile' {
        It 'round-trips nested state, including non-ASCII text' {
            $name = "$([char]0x00C5)se $([char]0x00D8)rsted"
            $state = [pscustomobject]@{
                value     = @([pscustomobject]@{ id = 'g1'; displayName = $name; members = @([pscustomobject]@{ id = 'u1' }) })
                deltaLink = 'https://graph.microsoft.com/v1.0/groups/delta?$deltatoken=abc'
                queryId   = 'tenant|groups/delta|'
            }
            Set-GtDeltaStateToJsonFile -Path $path -State $state
            $read = Get-GtDeltaStateFromJsonFile -Path $path
            $read.deltaLink | Should -BeExactly $state.deltaLink
            $read.queryId | Should -BeExactly 'tenant|groups/delta|'
            $read.value[0].displayName | Should -BeExactly $name
            $read.value[0].members[0].id | Should -Be 'u1'
        }

        It 'overwrites an existing file completely' {
            Set-GtDeltaStateToJsonFile -Path $path -State ([pscustomobject]@{ a = 'x' * 500 })
            Set-GtDeltaStateToJsonFile -Path $path -State ([pscustomobject]@{ b = 1 })
            $read = Get-GtDeltaStateFromJsonFile -Path $path
            $read.PSObject.Properties.Name | Should -Be @('b')
        }
    }
}
