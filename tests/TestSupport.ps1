# Shared helpers for the tests. Dot-source from BeforeAll:  . (Join-Path $PSScriptRoot '..\TestSupport.ps1')
# Test code only - not part of the module, so CLM restrictions do not apply here.

function Get-GtTestModulePath {
    # PSGT_MODULE_PATH lets CI test a module built from src/ without running utils\build.ps1 (which needs a Graph connection)
    if ( $env:PSGT_MODULE_PATH ) { return $env:PSGT_MODULE_PATH }
    return (Join-Path (Split-Path $PSScriptRoot -Parent) 'PsGraphToolbox.psd1')
}

function Get-GtTestRepoRoot { return (Split-Path $PSScriptRoot -Parent) }

function Import-GtTestModule {
    $path = Get-GtTestModulePath
    if ( -not (Test-Path $path) ) { throw "Module not found at '$path'. Run utils\build.ps1, or tests\Invoke-Tests.ps1 -BuildFromSource." }
    Import-Module $path -Force -ErrorAction Stop
}

function Remove-GtTestModule { Remove-Module PsGraphToolbox -Force -ErrorAction SilentlyContinue }

# Invoke-GtGraphRequest sets this global once per session after calling the SDK's Set-MgRequestContext. Tests that remove it to start from a
# known state must put it back afterwards: deleting it makes the next real call (e.g. the live tests in the same session, or the build) call
# Set-MgRequestContext a second time on the same connection, which production code never does and which breaks the SDK session.
function Get-GtRetryFlagState {
    $variable = Get-Variable -Name _GtGraphRetryConfigured -Scope Global -ErrorAction SilentlyContinue
    return @{ Exists = [bool]$variable; Value = $(if ( $variable ) { $variable.Value } else { $null }) }
}

function Restore-GtRetryFlagState {
    param($State)
    if ( $State -and $State.Exists ) { Set-Variable -Name _GtGraphRetryConfigured -Value $State.Value -Scope Global }
    else { Remove-Variable -Name _GtGraphRetryConfigured -Scope Global -ErrorAction SilentlyContinue }
}

# deterministic instant used by all dateTime tests (Kind = Utc)
function Get-GtTestUtcInstant { return [datetime]::SpecifyKind([datetime]'2024-01-15T12:00:00', [DateTimeKind]::Utc) }

# One response of a Graph $batch call
function New-GtBatchResponse {
    param(
        [Parameter(Mandatory)][string]$Id,
        [int]$Status = 200,
        $Body = $null,
        [hashtable]$Headers
    )
    $response = [pscustomobject]@{ id = $Id; status = $Status; body = $Body }
    if ( $Headers ) { $response | Add-Member -NotePropertyName headers -NotePropertyValue ([pscustomobject]$Headers) }
    return $response
}

function New-GtBatchEnvelope { param([object[]]$Responses) return [pscustomobject]@{ responses = @($Responses) } }

# Parses the JSON body the module posted to $batch
function ConvertFrom-GtBatchBody { param([string]$Body) return @((($Body | ConvertFrom-Json).requests)) }

# Makes -StatusCodeVariable work with a mocked Invoke-MgGraphRequest.
# The module function reads $statusCode through scope inheritance, so a global variable stands in for the cmdlet's output variable.
function Set-GtMockStatusCode { param([int]$Status = 204) Set-Variable -Name statusCode -Value $Status -Scope Global }
function Clear-GtMockStatusCode { Remove-Variable -Name statusCode -Scope Global -ErrorAction SilentlyContinue }

# Splits the output of a command run with 6>&1 into what it wrote to the host (Write-Host) and what it returned
function Split-GtStreams {
    param([object[]]$Output)
    $records = @($Output | Where-Object { $_ -is [System.Management.Automation.InformationRecord] })
    $results = @($Output | Where-Object { $_ -isnot [System.Management.Automation.InformationRecord] })
    return [pscustomobject]@{ Host = (($records | ForEach-Object { "$($_.MessageData)" }) -join "`n"); Result = $results }
}

# Error shaped like the one Invoke-MgGraphRequest throws for an HTTP error
function New-GtHttpError {
    param([int]$StatusCode, [string]$Message = 'http error', [string]$Details)
    $exception = New-Object System.Exception $Message
    $response = [pscustomobject]@{ StatusCode = [pscustomobject]@{ value__ = $StatusCode } }
    $exception | Add-Member -NotePropertyName Response -NotePropertyValue $response
    $record = New-Object System.Management.Automation.ErrorRecord $exception, "Http$StatusCode", ([System.Management.Automation.ErrorCategory]::NotSpecified), $null
    if ( $Details ) { $record.ErrorDetails = New-Object System.Management.Automation.ErrorDetails $Details }
    return $record
}

# --- static analysis of src/ (used by the module contract tests) ---

function Get-GtSourceFiles { return @(Get-ChildItem -Path (Join-Path (Get-GtTestRepoRoot) 'src') -Recurse -Filter '*.ps1' | Sort-Object FullName) }

# One record per top-level function in src/: the same notion of "exported" that utils\build.ps1 uses, derived from the AST instead of a regex
function Get-GtSourceFunctions {
    foreach ( $file in (Get-GtSourceFiles) ) {
        $tokens = $null; $parseErrors = $null
        $ast = [System.Management.Automation.Language.Parser]::ParseFile($file.FullName, [ref]$tokens, [ref]$parseErrors)
        $functions = @($ast.EndBlock.Statements | Where-Object { $_ -is [System.Management.Automation.Language.FunctionDefinitionAst] })
        foreach ( $fn in $functions ) {
            $paramBlock = $fn.Body.ParamBlock
            $aliases = @()
            if ( $paramBlock ) { $aliases = @($paramBlock.Attributes | Where-Object { $_.TypeName.Name -eq 'Alias' } | ForEach-Object { $_.PositionalArguments.Value }) }
            $methods = @()
            $calls = $fn.Body.FindAll({ param($n) $n -is [System.Management.Automation.Language.CommandAst] -and $n.GetCommandName() -eq 'Invoke-MgGraphRequest' }, $true)
            foreach ( $call in $calls ) {
                $elements = @($call.CommandElements)
                for ( $i = 0; $i -lt $elements.Count - 1; $i++ ) {
                    if ( $elements[$i] -is [System.Management.Automation.Language.CommandParameterAst] -and $elements[$i].ParameterName -eq 'Method' ) { $methods += $elements[$i + 1].Extent.Text.Trim('"', "'").ToUpper() }
                }
            }
            $parameters = @()
            if ( $paramBlock ) { $parameters = @($paramBlock.Parameters) }
            [pscustomobject]@{
                Name         = $fn.Name
                File         = $file.Name
                Aliases      = $aliases
                WriteMethods = @($methods | Where-Object { $_ -in 'POST', 'PATCH', 'PUT', 'DELETE' } | Select-Object -Unique)
                Parameters   = @($parameters | ForEach-Object { $_.Name.VariablePath.UserPath })
                ConfirmDefault = @($parameters | Where-Object { $_.Name.VariablePath.UserPath -eq 'Confirm' } | ForEach-Object { if ( $_.DefaultValue ) { $_.DefaultValue.Extent.Text } else { '' } })
                Ast          = $ast
            }
        }
    }
}
