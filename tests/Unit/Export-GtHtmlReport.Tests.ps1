#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.5.0' }
<#
.SYNOPSIS
    Tests for Export-GtHtmlReport: HTML encoding of tenant-controlled text.
.DESCRIPTION
    The report renders text an admin can choose (display names, descriptions, ...) into HTML. An object named '<script>...'
    must not get script execution in the viewer's browser, so every place that renders data is tested with hostile input:
    report title, table headers and cells, card titles, badges, nested tables and filter controls.
    Layout and options (paging, title fallback, date format) are deliberately not tested: they are cosmetic.
#>

BeforeAll {
    . (Join-Path $PSScriptRoot '..\TestSupport.ps1')
    Import-GtTestModule

    $script:scriptTag = '<script>alert(1)</script>'
    $script:imgTag = '"><img src=x onerror=alert(1)>'

    function Export-Test {
        param([object[]]$InputObject, [hashtable]$Parameters = @{})
        $path = Join-Path $TestDrive ("report-{0}.html" -f (New-Guid))
        $p = @{ Path = $path; NoOpen = $true }
        foreach ( $key in $Parameters.Keys ) { $p[$key] = $Parameters[$key] }
        $null = Export-GtHtmlReport -InputObject $InputObject @p 6>$null
        return (Get-Content -Path $path -Raw -Encoding UTF8)
    }
}

AfterAll { Remove-GtTestModule }

Describe 'Export-GtHtmlReport' -Tag 'Unit' {
    BeforeEach { Mock Invoke-Item { } -ModuleName PsGraphToolbox }

    It 'writes an HTML document with one table row per flat object' {
        $html = Export-Test -InputObject @([pscustomobject]@{ displayName = 'Alice' }, [pscustomobject]@{ displayName = 'Bob' })
        $html | Should -Match '^<!DOCTYPE html>'
        $html | Should -Match '<td>Alice</td>'
        $html | Should -Match '<td>Bob</td>'
    }

    It 'warns and creates no file when there are no objects' {
        $path = Join-Path $TestDrive 'empty.html'
        @() | Export-GtHtmlReport -Path $path -NoOpen -WarningVariable warnings -WarningAction SilentlyContinue 6>$null
        ($warnings -join '') | Should -Match 'No objects to export'
        Test-Path $path | Should -BeFalse
    }

    Context 'HTML encoding, table view (flat objects)' {
        It 'encodes hostile values in cells' {
            $html = Export-Test -InputObject @([pscustomobject]@{ displayName = $scriptTag; note = $imgTag; quote = "it's" })
            $html.Contains($scriptTag) | Should -BeFalse -Because 'raw markup must be encoded'
            $html.Contains('<img src=x') | Should -BeFalse -Because 'raw markup must be encoded'
            $html | Should -Match '<td>&lt;script&gt;alert\(1\)&lt;/script&gt;</td>'
            $html | Should -Match '<td>&quot;&gt;&lt;img src=x onerror=alert\(1\)&gt;</td>'
            $html | Should -Match '<td>it&#39;s</td>'
        }

        It 'encodes hostile property names in the header' {
            $o = New-Object psobject
            $o | Add-Member -NotePropertyName '<i>hostile</i>' -NotePropertyValue 'v'
            $html = Export-Test -InputObject @($o)
            $html.Contains('<i>hostile</i>') | Should -BeFalse -Because 'raw markup must be encoded'
            $html | Should -Match '&lt;i&gt;hostile&lt;/i&gt;'
        }
    }

    Context 'HTML encoding, card view (objects with nested properties)' {
        It 'encodes hostile values in titles, badges, nested tables and the filter attributes' {
            $evil = [pscustomobject]@{
                displayName = $scriptTag
                status      = "x'onmouseover='alert(1)"
                notes       = $imgTag
                roles       = @([pscustomobject]@{ name = $scriptTag; scope = $imgTag })
            }
            $other = [pscustomobject]@{ displayName = 'ok'; status = 'fine'; notes = 'n'; roles = @([pscustomobject]@{ name = 'r'; scope = 's' }) }
            $html = Export-Test -InputObject @($evil, $other)
            $html.Contains('id="dataTable"') | Should -BeFalse -Because 'objects with nested properties are rendered as cards, not as a table'
            $html.Contains($scriptTag) | Should -BeFalse -Because 'raw markup must be encoded'
            $html.Contains('<img src=x') | Should -BeFalse -Because 'raw markup must be encoded'
            $html.Contains("x'onmouseover='alert(1)") | Should -BeFalse -Because 'a quote in a filter value must not break out of the attribute'
            $html | Should -Match '&lt;script&gt;alert\(1\)&lt;/script&gt;'
            $html | Should -Match 'x&#39;onmouseover=&#39;alert\(1\)'
        }

        It 'encodes the report title in <title> and the heading' {
            $nested = [pscustomobject]@{ displayName = 'Alice'; roles = @([pscustomobject]@{ name = 'Reader' }) }
            $html = Export-Test -InputObject @($nested) -Parameters @{ ReportTitle = '<b>T&C</b>' }
            $html.Contains('<b>T&C</b>') | Should -BeFalse -Because 'raw markup must be encoded'
            ([regex]::Matches($html, [regex]::Escape('&lt;b&gt;T&amp;C&lt;/b&gt;'))).Count | Should -Be 2
        }

        It 'encodes hostile property names of nested sections and filters' -Tag 'KnownBug' {
            # property names are written into <h6>, data-prop and the filter label without Encode-Html
            $objects = @(New-Object psobject; New-Object psobject)
            $values = @('x', 'y')
            for ( $i = 0; $i -lt 2; $i++ ) {
                $objects[$i] | Add-Member -NotePropertyName displayName -NotePropertyValue 'n'
                $objects[$i] | Add-Member -NotePropertyName '<u>simple</u>' -NotePropertyValue $values[$i]
                $objects[$i] | Add-Member -NotePropertyName '<u>nested</u>' -NotePropertyValue @([pscustomobject]@{ k = 1 })
            }
            $html = Export-Test -InputObject $objects
            $html.Contains('<u>simple</u>') | Should -BeFalse -Because 'raw markup must be encoded'
            $html.Contains('<u>nested</u>') | Should -BeFalse -Because 'raw markup must be encoded'
        }
    }
}
