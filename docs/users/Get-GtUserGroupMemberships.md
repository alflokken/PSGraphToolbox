---
external help file: PsGraphToolbox-help.xml
Module Name: PsGraphToolbox
online version: https://github.com/alflokken/PSGraphToolbox/blob/main/docs/users/Get-GtUserGroupMemberships.md
schema: 2.0.0
---

# Get-GtUserGroupMemberships

## SYNOPSIS
Get groups a user is a direct member of.

## SYNTAX

```
Get-GtUserGroupMemberships [-InputObject] <Object> [<CommonParameters>]
```

## DESCRIPTION
Retrieves the groups a user is a direct member of in Entra ID (directory roles and administrative units not included).
Returns the most relevant group attributes, plus a readable groupType (Microsoft 365, Security, Mail-enabled security,
Distribution) and membershipType (Assigned, Dynamic).
Results are sorted by displayName.

Requires scopes: User.Read.All, GroupMember.Read.All.

## EXAMPLES

### EXAMPLE 1
```
Get-GtUserGroupMemberships "user@zavainc.com"
```

Returns the groups the user is a direct member of.

### EXAMPLE 2
```
"user@zavainc.com" | Get-GtUserGroupMemberships | Where-Object membershipType -eq "Dynamic"
```

Uses the alias with pipeline input and shows only dynamic group memberships.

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

### Array of group objects with displayName, id, groupType, membershipType, securityEnabled, mailEnabled,
### isAssignableToRole, onPremisesSyncEnabled, description, createdDateTime.
## NOTES

## RELATED LINKS

[https://github.com/alflokken/PSGraphToolbox/blob/main/docs/users/Get-GtUserGroupMemberships.md](https://github.com/alflokken/PSGraphToolbox/blob/main/docs/users/Get-GtUserGroupMemberships.md)

