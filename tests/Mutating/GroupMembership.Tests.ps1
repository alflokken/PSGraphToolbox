#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.5.0' }
<#
.SYNOPSIS
    Safety tests for Add-GtMembersToGroup and Remove-GtMembersFromGroup.
.DESCRIPTION
    Graph is faked at Invoke-GtGraphRequest (reads) and Invoke-MgGraphRequest (writes). -StatusCodeVariable is emulated with
    Set-GtMockStatusCode, so the status check of the functions (204 expected) is exercised.
#>

BeforeAll {
    . (Join-Path $PSScriptRoot '..\TestSupport.ps1')
    Import-GtTestModule
    $script:gid = '11111111-1111-1111-1111-111111111111'

    function New-MemberIds { param([int]$Count, [int]$Offset = 0) return , @(1..$Count | ForEach-Object { '{0:x8}-0000-0000-0000-000000000000' -f ($_ + $Offset) }) }
}

AfterAll { Clear-GtMockStatusCode; Remove-GtTestModule }

Describe 'group membership changes' -Tag 'Unit', 'Safety' {
    BeforeEach {
        $script:Reads = New-Object System.Collections.ArrayList
        $script:Calls = New-Object System.Collections.ArrayList
        $script:Prompts = New-Object System.Collections.ArrayList
        $script:Answers = New-Object System.Collections.Queue
        $script:Existing = @()
        $script:Status = 204
        $script:ReadFailure = $null
        Clear-GtMockStatusCode

        Mock Read-Host { [void]$script:Prompts.Add($Prompt); if ( $script:Answers.Count ) { $script:Answers.Dequeue() } else { '' } } -ModuleName PsGraphToolbox
        Mock Invoke-GtGraphRequest {
            [void]$script:Reads.Add(@{ ResourcePath = $ResourcePath; Select = $Select })
            if ( $script:ReadFailure ) { throw $script:ReadFailure }
            if ( $ResourcePath -like 'groups/*/members' ) { @($script:Existing | ForEach-Object { [pscustomobject]@{ id = $_ } }) }
            else { [pscustomobject]@{ id = $script:gid; displayName = 'Team' } }
        } -ModuleName PsGraphToolbox
        Mock Invoke-MgGraphRequest {
            [void]$script:Calls.Add(@{ Method = $Method; Uri = $Uri; Body = $Body })
            if ( $StatusCodeVariable ) { Set-GtMockStatusCode -Status $script:Status }
        } -ModuleName PsGraphToolbox
    }

    AfterEach { Clear-GtMockStatusCode }

    Context 'Add-GtMembersToGroup' {
        It 'adds 45 members in PATCH calls of 20, 20 and 5 with directoryObject references, in order' {
            $members = New-MemberIds 45
            $o = Split-GtStreams (Add-GtMembersToGroup -Group $gid -Members $members 6>&1)
            $script:Calls.Count | Should -Be 3
            $script:Calls | ForEach-Object { $_.Method | Should -Be 'PATCH'; $_.Uri | Should -BeExactly "/v1.0/groups/$gid" }
            @($script:Calls[0].Body['members@odata.bind']).Count | Should -Be 20
            @($script:Calls[1].Body['members@odata.bind']).Count | Should -Be 20
            @($script:Calls[2].Body['members@odata.bind']).Count | Should -Be 5
            @($script:Calls[0].Body['members@odata.bind'])[0] | Should -BeExactly "https://graph.microsoft.com/v1.0/directoryObjects/$($members[0])"
            @($script:Calls[2].Body['members@odata.bind'])[4] | Should -BeExactly "https://graph.microsoft.com/v1.0/directoryObjects/$($members[44])"
            $o.Host | Should -Match 'Successfully added 45 member\(s\) to group ''Team'''
        }

        It 'looks up the group name for a guid but not for an object that already has a displayName' {
            $null = Add-GtMembersToGroup -Group $gid -Members (New-MemberIds 1) 6>$null
            @($script:Reads | Where-Object ResourcePath -eq "groups/$gid").Count | Should -Be 1
            $script:Reads.Clear()
            $null = Add-GtMembersToGroup -Group ([pscustomobject]@{ id = $gid; displayName = 'Named' }) -Members (New-MemberIds 1) 6>$null
            @($script:Reads | Where-Object ResourcePath -eq "groups/$gid").Count | Should -Be 0
        }

        It 'skips members that are already in the group and warns' {
            $members = New-MemberIds 3
            $script:Existing = @($members[0], $members[2])
            $null = Add-GtMembersToGroup -Group $gid -Members $members -WarningVariable warnings -WarningAction SilentlyContinue 6>$null
            ($warnings -join '') | Should -Match '2 members are already in the group'
            $script:Calls.Count | Should -Be 1
            @($script:Calls[0].Body['members@odata.bind']) | Should -Be @("https://graph.microsoft.com/v1.0/directoryObjects/$($members[1])")
        }

        It 'does not call Graph for writing when everyone is already a member' {
            $members = New-MemberIds 2
            $script:Existing = $members
            $o = Split-GtStreams (Add-GtMembersToGroup -Group $gid -Members $members -WarningAction SilentlyContinue 6>&1)
            $script:Calls.Count | Should -Be 0
            $o.Host | Should -Match 'No new members to add'
        }

        It 'removes duplicate member ids and warns' {
            $m = New-MemberIds 2
            $null = Add-GtMembersToGroup -Group $gid -Members @($m[0], $m[1], $m[0]) -WarningVariable warnings -WarningAction SilentlyContinue 6>$null
            ($warnings -join '') | Should -Match 'Removed 1 duplicates'
            @($script:Calls[0].Body['members@odata.bind']).Count | Should -Be 2
        }

        It 'does not read the current members with -skipMembershipCheck' {
            $null = Add-GtMembersToGroup -Group $gid -Members (New-MemberIds 2) -skipMembershipCheck 6>$null
            @($script:Reads | Where-Object ResourcePath -like 'groups/*/members').Count | Should -Be 0
            $script:Calls.Count | Should -Be 1
        }

        It 'accepts member objects with an id' {
            $null = Add-GtMembersToGroup -Group $gid -Members @([pscustomobject]@{ id = (New-MemberIds 1)[0] }) 6>$null
            $script:Calls.Count | Should -Be 1
        }

        It 'changes nothing with -WhatIf and reports what it would add' {
            $o = Split-GtStreams (Add-GtMembersToGroup -Group $gid -Members (New-MemberIds 3) -WhatIf 6>&1)
            $script:Calls.Count | Should -Be 0
            $o.Host | Should -Match 'WhatIf: Would have added 3 member\(s\)'
        }

        It 'throws when Graph answers with a status other than 204' {
            $script:Status = 500
            { Add-GtMembersToGroup -Group $gid -Members (New-MemberIds 1) 6>$null } | Should -Throw '*Status code: 500*'
        }

        It 'validates every member before the first change' {
            $members = @((New-MemberIds 1)[0], 'user@contoso.com')
            { Add-GtMembersToGroup -Group $gid -Members $members } | Should -Throw '*not a valid objectId*'
            $script:Calls.Count | Should -Be 0
        }

        It 'requires a group object id (a UPN or name is rejected before any call)' {
            { Add-GtMembersToGroup -Group 'Sales Team' -Members (New-MemberIds 1) } | Should -Throw '*not a valid objectId*'
            $script:Reads.Count | Should -Be 0
            $script:Calls.Count | Should -Be 0
        }

        It 'does not write anything when the current members cannot be read' {
            $script:ReadFailure = 'Forbidden'
            { Add-GtMembersToGroup -Group ([pscustomobject]@{ id = $gid; displayName = 'Named' }) -Members (New-MemberIds 1) } | Should -Throw '*Failed to retrieve existing group members*'
            $script:Calls.Count | Should -Be 0
        }
    }

    Context 'Remove-GtMembersFromGroup' {
        It 'removes each member with its own DELETE on the $ref endpoint' {
            $members = New-MemberIds 2
            $script:Existing = $members
            $o = Split-GtStreams (Remove-GtMembersFromGroup -Group $gid -Members $members -Confirm $false 6>&1)
            $script:Calls.Count | Should -Be 2
            $script:Calls[0].Method | Should -Be 'DELETE'
            $script:Calls[0].Uri | Should -BeExactly "/v1.0/groups/$gid/members/$($members[0])/`$ref"
            $script:Calls[1].Uri | Should -BeExactly "/v1.0/groups/$gid/members/$($members[1])/`$ref"
            $o.Host | Should -Match 'Successfully removed 2 member\(s\)'
        }

        It 'asks for confirmation naming the number of members, and removes nothing when declined' {
            $members = New-MemberIds 3
            $script:Existing = $members
            $script:Answers.Enqueue('n')
            $o = Split-GtStreams (Remove-GtMembersFromGroup -Group $gid -Members $members 6>&1)
            $script:Prompts.Count | Should -Be 1
            $script:Prompts[0] | Should -Match 'remove 3 members'
            $script:Calls.Count | Should -Be 0
            $o.Host | Should -Match 'cancelled'
        }

        It 'removes after the answer y' {
            $members = New-MemberIds 1
            $script:Existing = $members
            $script:Answers.Enqueue('y')
            $null = Remove-GtMembersFromGroup -Group $gid -Members $members 6>$null
            $script:Calls.Count | Should -Be 1
        }

        It 'changes nothing and does not prompt with -WhatIf' {
            $members = New-MemberIds 2
            $script:Existing = $members
            $o = Split-GtStreams (Remove-GtMembersFromGroup -Group $gid -Members $members -WhatIf 6>&1)
            $script:Calls.Count | Should -Be 0
            $script:Prompts.Count | Should -Be 0
            $o.Host | Should -Match 'WhatIf: Would remove memberId'
            $o.Host | Should -Match 'Would have removed 2 member\(s\)'
        }

        It 'skips ids that are not members, warns, and removes only the members' {
            $members = New-MemberIds 3
            $script:Existing = @($members[1])
            $null = Remove-GtMembersFromGroup -Group $gid -Members $members -Confirm $false -WarningVariable warnings -WarningAction SilentlyContinue 6>$null
            ($warnings -join '') | Should -Match '2 member\(s\) are not in the group'
            $script:Calls.Count | Should -Be 1
            $script:Calls[0].Uri | Should -Match $members[1]
        }

        It 'neither prompts nor deletes when none of the ids is a member' {
            $script:Existing = @()
            $o = Split-GtStreams (Remove-GtMembersFromGroup -Group $gid -Members (New-MemberIds 2) -WarningAction SilentlyContinue 6>&1)
            $script:Calls.Count | Should -Be 0
            $script:Prompts.Count | Should -Be 0
            $o.Host | Should -Match 'No members to remove'
        }

        It 'throws naming the member when Graph answers with a status other than 204' {
            $members = New-MemberIds 1
            $script:Existing = $members
            $script:Status = 403
            { Remove-GtMembersFromGroup -Group $gid -Members $members -Confirm $false 6>$null } | Should -Throw "*memberId '$($members[0])'*Status code: 403*"
        }

        It 'rejects a member that is not an object id before any change' {
            { Remove-GtMembersFromGroup -Group $gid -Members @('user@contoso.com') -Confirm $false } | Should -Throw '*not a valid objectId*'
            $script:Calls.Count | Should -Be 0
        }
    }
}
