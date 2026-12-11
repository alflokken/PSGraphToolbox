<#
.SYNOPSIS
Conditional Access diff: compares the current policies with the previous snapshot and adds who/when from the audit log.

.DESCRIPTION
[AI-GENERATED] This script was generated using Claude Opus.

Each run
1. Fetches all CA policies with Get-GtConditionalAccessPolicyReport (names resolved, so the diff is readable),
2. Compares them with the newest earlier snapshot in -SnapshotFolder (default: CA-Snapshots next to this script, regardless of
the current directory; policies matched on id),
3. Fetches the CA policy audit events since that snapshot from Entra ID audit logs,
4. Prints and saves a text report: NEW / DELETED / CHANGED policies with only the properties that changed, each with a
"Log:" block of audit events, plus LOG ONLY policies (audit events but no net change, e.g. edited and reverted),
5. Saves the current policies as a new snapshot (CA_<tenantId>_yyyy-MM-dd_HHmmss.json, never overwritten).

Snapshots are per tenant (tenant id of the current Graph connection), so one folder can hold several tenants and a run only
compares against snapshots of the same tenant. The first run per tenant only creates the baseline snapshot.

Null, missing and empty values are treated as equal, list order is ignored, and *DateTime / @odata properties are ignored (noise).

Limitation: Graph directoryAudits only retains about 30 days. If the previous snapshot is older, Log entries are incomplete
and the report says so. For longer retention, query the Log Analytics AuditLogs table instead.
If the audit log cannot be read (e.g. missing scope), the report is still produced without Log entries.

Requires the PSGraphToolbox module to be imported (scopes: Policy.Read.All, Directory.Read.All, AuditLog.Read.All).

.EXAMPLE
.\"CA - Policy diff.ps1" -SnapshotFolder D:\Reports\CA
#>
[CmdletBinding()]
param( [string]$SnapshotFolder = (Join-Path $PSScriptRoot "CA-Snapshots") )

# flatten a policy into a map: property path -> list of string values (scalars and arrays are treated alike)
function ConvertTo-FlatMap {
    param($Node, [string]$Path, [hashtable]$Map)
    if ($null -eq $Node) { return }
    if ($Node -is [System.Management.Automation.PSCustomObject]) {
        foreach ($p in $Node.PSObject.Properties) {
            if ($p.Name -match 'DateTime$|@odata\.') { continue }
            $child = if ($Path) { "$Path.$($p.Name)" } else { $p.Name }
            ConvertTo-FlatMap -Node $p.Value -Path $child -Map $Map
        }
    }
    elseif ($Node -is [array]) {
        $i = 0
        foreach ($item in $Node) {
            if ($item -is [System.Management.Automation.PSCustomObject]) { ConvertTo-FlatMap -Node $item -Path "$Path[$i]" -Map $Map }
            else { ConvertTo-FlatMap -Node $item -Path $Path -Map $Map }
            $i++
        }
    }
    elseif ("$Node" -ne "") {
        if ($Map.ContainsKey($Path)) { $Map[$Path] = @($Map[$Path]) + "$Node" } else { $Map[$Path] = @("$Node") }
    }
}

function Get-FlatPolicyMap {
    param($Policy)
    $map = @{}
    ConvertTo-FlatMap -Node $Policy -Path "" -Map $map
    $map.Remove('id')
    return $map
}

# returns the report lines describing what changed between two policies (empty if nothing changed)
function Compare-PolicyMaps {
    param([hashtable]$Old, [hashtable]$New)
    $lines = @()
    foreach ($key in (@($Old.Keys) + @($New.Keys) | Sort-Object -Unique)) {
        $o = @($Old[$key] | Where-Object { $null -ne $_ } | Sort-Object -Unique)
        $n = @($New[$key] | Where-Object { $null -ne $_ } | Sort-Object -Unique)
        $removed = @($o | Where-Object { $_ -notin $n })
        $added = @($n | Where-Object { $_ -notin $o })
        if (-not $removed -and -not $added) { continue }

        if ($o.Count -le 1 -and $n.Count -le 1) {
            $from = if ($o) { $o[0] } else { "(not set)" }
            $to = if ($n) { $n[0] } else { "(not set)" }
            $lines += "    ${key}: $from -> $to"
        }
        else {
            $lines += "    $key"
            $lines += $added | ForEach-Object { "        + $_" }
            $lines += $removed | ForEach-Object { "        - $_" }
        }
    }
    return $lines
}

# returns "Log:" lines for one policy from the audit events grouped by policy id (empty if none)
function Get-AuditLogLines {
    param($PolicyId)
    if (-not $auditByPolicy -or -not $auditByPolicy.ContainsKey($PolicyId)) { return @() }
    $first = $true
    foreach ($e in ($auditByPolicy[$PolicyId] | Sort-Object Time)) {
        $prefix = if ($first) { "    Log: " } else { "         " }
        $first = $false
        $suffix = if ($e.Result -and $e.Result -ne 'success') { "  ($($e.Result))" } else { "" }
        "$prefix$($e.Time.ToString('yyyy-MM-dd HH:mm'))  $($e.Operation)  $($e.Actor)$suffix"
    }
}

# 1. current state (JSON round trip gives the same object shape as a loaded snapshot)
$rawCa = Get-GtConditionalAccessPolicyReport -outputType PSObject
$currentJson = ConvertTo-Json -InputObject @($rawCa) -Depth 10
$current = @((ConvertFrom-Json -InputObject $currentJson) | ForEach-Object { $_ }) # PS 5.1 does not unroll JSON arrays

# 2. previous snapshot = newest snapshot file
if (-not (Test-Path $SnapshotFolder)) { New-Item -ItemType Directory -Path $SnapshotFolder | Out-Null }
$tenantId = (Get-MgContext).TenantId # connected by now; snapshots are kept per tenant
if (-not $tenantId) { throw "Could not determine the tenant id from the Microsoft Graph context." }
$stamp = Get-Date -Format 'yyyy-MM-dd_HHmmss'
$todayFile = "CA_${tenantId}_$stamp.json"
$previousFile = Get-ChildItem -Path $SnapshotFolder -Filter "CA_${tenantId}_*.json" | Sort-Object Name | Select-Object -Last 1

if (-not $previousFile) {
    $currentJson | Set-Content -Path (Join-Path $SnapshotFolder $todayFile) -Encoding UTF8
    Write-Host "No earlier snapshot found for tenant $tenantId. Baseline saved: $todayFile ($($current.Count) policies). Run again later for a diff." -ForegroundColor Yellow
    return
}

$previous = @((Get-Content -Path $previousFile.FullName -Raw | ConvertFrom-Json) | ForEach-Object { $_ })

# time of the previous snapshot (from the file name, else file time); 2 min margin because the file is written just after the fetch
$sinceLocal = $previousFile.LastWriteTime
if ($previousFile.Name -match '_(\d{4}-\d{2}-\d{2})_(\d{2})(\d{2})(\d{2})\.json$') { $sinceLocal = [datetime]"$($Matches[1]) $($Matches[2]):$($Matches[3]):$($Matches[4])" }
$sinceLocal = $sinceLocal.AddMinutes(-2)
$sinceUtc = $sinceLocal.ToUniversalTime().ToString("yyyy-MM-ddTHH:mm:ssZ")

# 3. audit events since the previous snapshot, grouped by policy id (stays $null if the audit log cannot be read)
$auditByPolicy = $null
$notes = @()
try {
    $operations = "activityDisplayName eq 'Add conditional access policy' or activityDisplayName eq 'Update conditional access policy' or activityDisplayName eq 'Delete conditional access policy'"
    $events = @(Invoke-GtGraphRequest -apiVersion v1.0 -resourcePath "auditLogs/directoryAudits" -filter "loggedByService eq 'Conditional Access' and activityDateTime ge $sinceUtc and ($operations)")
    $auditByPolicy = @{}
    foreach ($e in $events) {
        $target = $e.targetResources | Select-Object -First 1
        $actor = if ($e.initiatedBy.user.userPrincipalName) { $e.initiatedBy.user.userPrincipalName }
                 elseif ($e.initiatedBy.app.displayName) { "$($e.initiatedBy.app.displayName) (app)" }
                 else { "unknown" }
        $item = New-Object -TypeName PSObject -Property @{
            Time      = Get-Date $e.activityDateTime
            Operation = $e.activityDisplayName -replace ' conditional access policy', ''
            Result    = $e.result
            Actor     = $actor
            PolicyId  = $target.id
            PolicyName = $target.displayName
        }
        if (-not $auditByPolicy.ContainsKey($item.PolicyId)) { $auditByPolicy[$item.PolicyId] = @() }
        $auditByPolicy[$item.PolicyId] += $item
    }
    if (((Get-Date) - $sinceLocal).TotalDays -gt 30) {
        $notes += "WARNING: previous snapshot is $([int]((Get-Date) - $sinceLocal).TotalDays) days old; the audit log only covers ~30 days, so Log entries may be incomplete."
    }
}
catch { $notes += "WARNING: audit log not available, report has no Log entries ($($_.Exception.Message))" }

# 4. diff
$prevById = @{}; foreach ($p in $previous) { $prevById[$p.id] = $p }
$currById = @{}; foreach ($p in $current) { $currById[$p.id] = $p }

$report = @()
$counts = @{ New = 0; Deleted = 0; Changed = 0; Unchanged = 0; LogOnly = 0 }
$reportedIds = @{}

foreach ($p in ($current | Sort-Object displayName)) {
    if (-not $prevById.ContainsKey($p.id)) {
        $counts.New++; $reportedIds[$p.id] = $true
        $report += "[NEW] $($p.displayName)  (state: $($p.state))"
        $report += Get-AuditLogLines $p.id
        $report += ""
        continue
    }
    $changes = Compare-PolicyMaps -Old (Get-FlatPolicyMap $prevById[$p.id]) -New (Get-FlatPolicyMap $p)
    if ($changes) {
        $counts.Changed++; $reportedIds[$p.id] = $true
        $report += "[CHANGED] $($p.displayName)  (modified: $($p.modifiedDateTime))"
        $report += $changes
        $report += Get-AuditLogLines $p.id
        $report += ""
    }
    else { $counts.Unchanged++ }
}
foreach ($p in ($previous | Sort-Object displayName)) {
    if (-not $currById.ContainsKey($p.id)) {
        $counts.Deleted++; $reportedIds[$p.id] = $true
        $report += "[DELETED] $($p.displayName)  (last state: $($p.state))"
        $report += Get-AuditLogLines $p.id
        $report += ""
    }
}

# policies with audit events but no net change (edited and reverted, or created and deleted in the period)
if ($auditByPolicy) {
    foreach ($id in $auditByPolicy.Keys) {
        if ($reportedIds.ContainsKey($id)) { continue }
        $counts.LogOnly++
        $name = if ($currById.ContainsKey($id)) { $currById[$id].displayName } else { $auditByPolicy[$id][0].PolicyName }
        $report += "[LOG ONLY] $name  (no net change since previous snapshot)"
        $report += Get-AuditLogLines $id
        $report += ""
    }
}

$header = @(
    "Conditional Access diff, tenant $tenantId : $($previousFile.BaseName -replace "^CA_${tenantId}_",'') -> $stamp",
    "New: $($counts.New)   Deleted: $($counts.Deleted)   Changed: $($counts.Changed)   Log only: $($counts.LogOnly)   Unchanged: $($counts.Unchanged)"
) + $notes + ""
$output = $header + $report
if (-not $report) { $output += "No changes." }

# 5. show, save report and save new snapshot
foreach ($line in $output) {
    $color = switch -Regex ($line) { '^\[NEW\]' { 'Green' } '^\[DELETED\]' { 'Red' } '^\[CHANGED\]' { 'Yellow' } '^\[LOG ONLY\]' { 'Cyan' } '^WARNING' { 'Yellow' } default { $null } }
    if ($color) { Write-Host $line -ForegroundColor $color } else { Write-Host $line }
}
$output | Set-Content -Path (Join-Path $SnapshotFolder "CA_Diff_${tenantId}_$stamp.txt") -Encoding UTF8
$currentJson | Set-Content -Path (Join-Path $SnapshotFolder $todayFile) -Encoding UTF8
