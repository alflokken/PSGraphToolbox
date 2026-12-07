function Get-GtUserGroupMemberships {
    <#
    .SYNOPSIS
    Get groups a user is a direct member of.

    .DESCRIPTION
    Retrieves the groups a user is a direct member of in Entra ID (directory roles and administrative units not included).
    Returns the most relevant group attributes, plus a readable groupType (Microsoft 365, Security, Mail-enabled security,
    Distribution) and membershipType (Assigned, Dynamic). Results are sorted by displayName.

    Requires scopes: User.Read.All, GroupMember.Read.All.

    .PARAMETER inputObject
    User object (id/userPrincipalName), UPN, or object ID. Accepts pipeline input.

    .OUTPUTS
    Array of group objects with displayName, id, groupType, membershipType, securityEnabled, mailEnabled,
    isAssignableToRole, onPremisesSyncEnabled, description, createdDateTime.

    .EXAMPLE
    Get-GtUserGroupMemberships "user@zavainc.com"
    Returns the groups the user is a direct member of.

    .EXAMPLE
    "user@zavainc.com" | Get-GtUserGroupMemberships | Where-Object membershipType -eq "Dynamic"
    Uses the alias with pipeline input and shows only dynamic group memberships.

    .LINK
    https://github.com/alflokken/PSGraphToolbox/blob/main/docs/users/Get-GtUserGroupMemberships.md
    #>
    [CmdletBinding()]
    param (
        [Parameter(Mandatory, ValueFromPipeline = $true, Position = 0)]
        [Object]$InputObject
    )
    process {
        $id = Get-IdFromInputObject -inputObject $InputObject | Select-Object -ExpandProperty id

        $queryParams = @{
            resourcePath      = "users/$id/memberOf/microsoft.graph.group"
            select            = "id,displayName,description,securityEnabled,mailEnabled,groupTypes,isAssignableToRole,onPremisesSyncEnabled,createdDateTime"
        }
        try { $response = Invoke-GtGraphRequest @queryParams -Verbose:$false }
        catch { throw $_ }

        return $response | Select-Object displayName, id,
            @{ Name = "groupType"; Expression = {
                if ( $_.groupTypes -contains "Unified" ) { "Microsoft 365" }
                elseif ( $_.securityEnabled -and $_.mailEnabled ) { "Mail-enabled security" }
                elseif ( $_.securityEnabled ) { "Security" }
                else { "Distribution" }
            } },
            @{ Name = "membershipType"; Expression = { 
                if ( $_.groupTypes -contains "DynamicMembership" ) { "Dynamic" } else { "Assigned" } 
            } }, 
            securityEnabled, mailEnabled, isAssignableToRole, onPremisesSyncEnabled, description, createdDateTime | Sort-Object displayName
    }
}
