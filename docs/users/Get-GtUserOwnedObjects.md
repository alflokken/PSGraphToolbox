---
external help file: PsGraphToolbox-help.xml
Module Name: PsGraphToolbox
online version: https://github.com/alflokken/PSGraphToolbox/blob/main/docs/users/Get-GtUserOwnedObjects.md
schema: 2.0.0
---

# Get-GtUserOwnedObjects

## SYNOPSIS
Get applications, service principals and groups owned by a user.

## SYNTAX

```
Get-GtUserOwnedObjects [-InputObject] <Object> [<CommonParameters>]
```

## DESCRIPTION
Retrieves the directory objects a user owns in Entra ID (applications, service principals and groups) and returns them
in one unified shape.
Properties that do not apply to an object type are empty (e.g.
appId for groups).
Every object includes its owner (ownerId, ownerUserPrincipalName) so output for multiple piped users stays distinguishable.
The owner is taken from the input when possible; otherwise one extra call resolves it.
Results are sorted by type and displayName.
Devices are not included (use Get-GtUserOwnedDevices).

Requires scopes: Application.Read.All, Group.Read.All (or Directory.Read.All).

## EXAMPLES

### EXAMPLE 1
```
Get-GtUserOwnedObjects "user@zavainc.com"
```

Returns the applications, service principals and groups the user owns.

### EXAMPLE 2
```
"user@zavainc.com" | Get-GtUserOwnedObjects | Where-Object type -eq "application"
```

Uses pipeline input and shows only owned applications.

### EXAMPLE 3
```
Find-GtUser "alf" | Get-GtUserOwnedObjects | Group-Object ownerUserPrincipalName
```

Gets the owned objects of every matching user and groups them by owner.

## PARAMETERS

### -InputObject
User object (id/userPrincipalName), UPN, or object ID.
Accepts pipeline input.

```yaml
Type: Object
Parameter Sets: (All)
Aliases:

Required: True
Position: 1
Default value: None
Accept pipeline input: True (ByValue)
Accept wildcard characters: False
```

### CommonParameters
This cmdlet supports the common parameters: -Debug, -ErrorAction, -ErrorVariable, -InformationAction, -InformationVariable, -OutVariable, -OutBuffer, -PipelineVariable, -Verbose, -WarningAction, and -WarningVariable. For more information, see [about_CommonParameters](http://go.microsoft.com/fwlink/?LinkID=113216).

## INPUTS

## OUTPUTS

### Array of objects with ownerId, ownerUserPrincipalName, type (application, servicePrincipal, group), displayName, id, appId,
### createdDateTime, description.
## NOTES

## RELATED LINKS

[https://github.com/alflokken/PSGraphToolbox/blob/main/docs/users/Get-GtUserOwnedObjects.md](https://github.com/alflokken/PSGraphToolbox/blob/main/docs/users/Get-GtUserOwnedObjects.md)

