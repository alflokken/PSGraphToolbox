#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.5.0' }
<#
.SYNOPSIS
    Safety tests for Disable-GtApplication.
#>

BeforeDiscovery {
    $declineAnswers = @( @{ Answer = 'n' }, @{ Answer = '' }, @{ Answer = 'no' } )
}

BeforeAll {
    . (Join-Path $PSScriptRoot '..\TestSupport.ps1')
    Import-GtTestModule
    $script:appId = '22222222-2222-2222-2222-222222222222'
}

AfterAll { Remove-GtTestModule }

Describe 'Disable-GtApplication' -Tag 'Unit', 'Safety' {
    BeforeEach {
        $script:Reads = New-Object System.Collections.ArrayList
        $script:Calls = New-Object System.Collections.ArrayList
        $script:Prompts = New-Object System.Collections.ArrayList
        $script:Answers = New-Object System.Collections.Queue
        $script:Registration = [pscustomobject]@{ id = 'reg-object-id'; displayName = 'Contoso App' }
        $script:Spn = [pscustomobject]@{ id = 'spn-object-id'; displayName = 'Contoso App' }
        $script:PatchFailure = $null

        Mock Read-Host { [void]$script:Prompts.Add($Prompt); if ( $script:Answers.Count ) { $script:Answers.Dequeue() } else { '' } } -ModuleName PsGraphToolbox
        Mock Invoke-GtGraphRequest {
            [void]$script:Reads.Add(@{ ResourcePath = $ResourcePath; Filter = $Filter })
            switch ( $ResourcePath ) {
                'applications' { $script:Registration }
                'servicePrincipals' { $script:Spn }
            }
        } -ModuleName PsGraphToolbox
        Mock Invoke-MgGraphRequest {
            [void]$script:Calls.Add(@{ Method = $Method; Uri = $Uri; Body = $Body; ContentType = $ContentType })
            if ( $script:PatchFailure -and $Uri -like $script:PatchFailure ) { throw 'Forbidden' }
        } -ModuleName PsGraphToolbox
    }

    It 'changes nothing with -WhatIf and shows the app and scope' {
        $o = Split-GtStreams (Disable-GtApplication $appId -WhatIf 6>&1)
        $script:Calls.Count | Should -Be 0
        $script:Prompts.Count | Should -Be 0
        $o.Host | Should -Match "WhatIf: Would disable app 'Contoso App' \[$appId\] \(GLOBAL \+ tenant-local\)"
    }

    It 'disables nothing when the answer to the prompt is "<Answer>"' -ForEach $declineAnswers {
        $script:Answers.Enqueue($Answer)
        $o = Split-GtStreams (Disable-GtApplication $appId 6>&1)
        $script:Prompts.Count | Should -Be 1
        $script:Prompts[0] | Should -Match "Contoso App.*$appId.*GLOBAL \+ tenant-local"
        $script:Calls.Count | Should -Be 0
        $o.Host | Should -Match 'cancelled'
    }

    It 'disables the app registration and then the service principal after confirmation' {
        $script:Answers.Enqueue('y')
        $null = Disable-GtApplication $appId 6>$null
        $script:Calls.Count | Should -Be 2
        $script:Calls[0].Method | Should -Be 'PATCH'
        $script:Calls[0].Uri | Should -BeExactly '/beta/applications/reg-object-id'
        ($script:Calls[0].Body | ConvertFrom-Json).isDisabled | Should -BeTrue
        $script:Calls[1].Method | Should -Be 'PATCH'
        $script:Calls[1].Uri | Should -BeExactly '/beta/servicePrincipals/spn-object-id'
        ($script:Calls[1].Body | ConvertFrom-Json).accountEnabled | Should -BeFalse
    }

    It 'looks the app up by appId in both applications and servicePrincipals' {
        $null = Disable-GtApplication $appId -WhatIf 6>$null
        ($script:Reads | Where-Object ResourcePath -eq 'applications').Filter | Should -Be "appId eq '$appId'"
        ($script:Reads | Where-Object ResourcePath -eq 'servicePrincipals').Filter | Should -Be "appId eq '$appId'"
    }

    It 'disables only the service principal for an app from another tenant (no registration)' {
        $script:Registration = $null
        $o = Split-GtStreams (Disable-GtApplication $appId -Confirm $false 6>&1)
        $script:Calls.Count | Should -Be 1
        $script:Calls[0].Uri | Should -BeExactly '/beta/servicePrincipals/spn-object-id'
        $o.Host | Should -Not -Match 'Disabled application'
    }

    It 'warns and does nothing when neither an application nor a service principal exists' {
        $script:Registration = $null; $script:Spn = $null
        $null = Disable-GtApplication $appId -Confirm $false -WarningVariable warnings -WarningAction SilentlyContinue 6>$null
        ($warnings -join '') | Should -Match 'No application or service principal found'
        $script:Calls.Count | Should -Be 0
        $script:Prompts.Count | Should -Be 0
    }

    It 'does not prompt with -Confirm $false' {
        $null = Disable-GtApplication $appId -Confirm $false 6>$null
        $script:Prompts.Count | Should -Be 0
        $script:Calls.Count | Should -Be 2
    }

    It 'uses the appId property of a piped object, not its id' {
        $null = [pscustomobject]@{ id = '99999999-9999-9999-9999-999999999999'; appId = $appId } | Disable-GtApplication -WhatIf 6>$null
        ($script:Reads | Where-Object ResourcePath -eq 'applications').Filter | Should -Be "appId eq '$appId'"
    }

    It 'rejects a UPN or free text before querying Graph' {
        { Disable-GtApplication 'user@contoso.com' -Confirm $false } | Should -Throw '*not a valid objectId*'
        { Disable-GtApplication 'Contoso App' -Confirm $false } | Should -Throw '*not a valid objectId*'
        $script:Reads.Count | Should -Be 0
        $script:Calls.Count | Should -Be 0
    }

    It 'stops before touching the service principal when disabling the registration fails' {
        $script:PatchFailure = '/beta/applications/*'
        { Disable-GtApplication $appId -Confirm $false 6>$null } | Should -Throw '*Forbidden*'
        $script:Calls.Count | Should -Be 1
    }

    It 'handles every piped app separately' {
        $second = '33333333-3333-3333-3333-333333333333'
        $script:Answers.Enqueue('y'); $script:Answers.Enqueue('n')
        $null = @($appId, $second) | Disable-GtApplication 6>$null
        $script:Prompts.Count | Should -Be 2
        $script:Calls.Count | Should -Be 2 -Because 'only the first app was confirmed (registration + service principal)'
    }
}
