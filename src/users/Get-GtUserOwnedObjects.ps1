function Get-GtUserOwnedObjects {
    <#
    .SYNOPSIS
    Get applications, service principals and groups owned by a user.

    .DESCRIPTION
    Retrieves the directory objects a user owns in Entra ID (applications, service principals and groups) and returns them
    in one unified shape. Properties that do not apply to an object type are empty (e.g. appId for groups).
    Every object includes its owner (ownerId, ownerUserPrincipalName) so output for multiple piped users stays distinguishable.
    The owner is taken from the input when possible; otherwise one extra call resolves it.
    Results are sorted by type and displayName. Devices are not included (use Get-GtUserOwnedDevices).

    Requires scopes: Application.Read.All, Group.Read.All (or Directory.Read.All).

    .PARAMETER inputObject
    User object (id/userPrincipalName), UPN, or object ID. Accepts pipeline input.

    .OUTPUTS
    Array of objects with ownerId, ownerUserPrincipalName, type (application, servicePrincipal, group), displayName, id, appId,
    createdDateTime, description.

    .EXAMPLE
    Get-GtUserOwnedObjects "user@zavainc.com"
    Returns the applications, service principals and groups the user owns.

    .EXAMPLE
    "user@zavainc.com" | Get-GtUserOwnedObjects | Where-Object type -eq "application"
    Uses pipeline input and shows only owned applications.

    .EXAMPLE
    Find-GtUser "alf" | Get-GtUserOwnedObjects | Group-Object ownerUserPrincipalName
    Gets the owned objects of every matching user and groups them by owner.

    .LINK
    https://github.com/alflokken/PSGraphToolbox/blob/main/docs/users/Get-GtUserOwnedObjects.md
    #>
    [CmdletBinding()]
    param (
        [Parameter(Mandatory, ValueFromPipeline = $true, Position = 0)]
        [Object]$InputObject
    )
    process {
        $id = Get-IdFromInputObject -inputObject $InputObject | Select-Object -ExpandProperty id

        # use owner details from the input object when present, otherwise look them up
        $ownerId = $null
        $ownerUpn = $null
        if ( $InputObject.PSObject.Properties['id'] ) { $ownerId = $InputObject.id }
        if ( $InputObject.PSObject.Properties['userPrincipalName'] ) { $ownerUpn = $InputObject.userPrincipalName }

        try {
            if ( -not ( $ownerId -and $ownerUpn ) ) {
                $owner = Invoke-GtGraphRequest -resourcePath "users/$id" -select "id,userPrincipalName" -Verbose:$false
                $ownerId = $owner.id
                $ownerUpn = $owner.userPrincipalName
            }
            $response = Invoke-GtGraphRequest -resourcePath "users/$id/ownedObjects" -additionalHeaders @{ ConsistencyLevel = "eventual" } -Verbose:$false
        }
        catch { throw $_ }

        return $response | Select-Object @{ Name = "ownerId"; Expression = { $ownerId } }, @{ Name = "ownerUserPrincipalName"; Expression = { $ownerUpn } },
            @{ Name = "type"; Expression = { $_.'@odata.type' -replace "^#microsoft\.graph\.", "" } }, displayName, id, appId, createdDateTime, description |
            Sort-Object type, displayName
    }
}
