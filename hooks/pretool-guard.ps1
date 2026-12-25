#requires -Version 7.0
[CmdletBinding()]
param(
    [string]$Rules = (Join-Path (Split-Path -Parent $PSScriptRoot) 'rules/guard-rules.json')
)

$ErrorActionPreference = 'Stop'

function Get-AstCommandSignatures {
    param([string]$ScriptText, [switch]$NormalizeStopProcessNames)
    if ([string]::IsNullOrWhiteSpace($ScriptText)) { return @() }

    $tokens = $null
    $errors = $null
    $ast = $null
    try {
        $ast = [System.Management.Automation.Language.Parser]::ParseInput($ScriptText, [ref]$tokens, [ref]$errors)
    } catch {
        return $null
    }
    if ($null -eq $ast) { return $null }

    $commandAsts = $ast.FindAll({
        param($node) $node -is [System.Management.Automation.Language.CommandAst]
    }, $true)

    $signatures = @()
    foreach ($command in $commandAsts) {
        $parts = @()
        foreach ($element in $command.CommandElements) {
            if ($NormalizeStopProcessNames) {
                # Read colon-bound values and argument lists of every command, including
                # string constants nested inside a script block on that command.
                if ($element -is [System.Management.Automation.Language.CommandParameterAst]) {
                    $parts += '-' + $element.ParameterName
                }
                $nameAsts = $element.FindAll({
                    param($node)
                    $node -is [System.Management.Automation.Language.StringConstantExpressionAst] -or
                    $node -is [System.Management.Automation.Language.ExpandableStringExpressionAst]
                }, $true)
                foreach ($nameAst in $nameAsts) { $parts += ($nameAst.Value -replace '[\r\n]+', ' ') }
                continue
            }
            if ($element -is [System.Management.Automation.Language.CommandParameterAst]) {
                $parts += '-' + $element.ParameterName
            } elseif ($element -is [System.Management.Automation.Language.StringConstantExpressionAst] -or
                      $element -is [System.Management.Automation.Language.ExpandableStringExpressionAst]) {
                $parts += $element.Value
            }
        }
        if ($parts.Count -gt 0) { $signatures += ($parts -join ' ') }
    }
    if ($NormalizeStopProcessNames) {
        $stringAsts = $ast.FindAll({
            param($node)
            $node -is [System.Management.Automation.Language.StringConstantExpressionAst] -or
            $node -is [System.Management.Automation.Language.ExpandableStringExpressionAst]
        }, $true)
        foreach ($stringAst in $stringAsts) {
            $parentNode = $stringAst.Parent
            $underCommand = $false
            while ($null -ne $parentNode) {
                if ($parentNode -is [System.Management.Automation.Language.CommandAst]) {
                    $underCommand = $true
                    break
                }
                $parentNode = $parentNode.Parent
            }
            if ($underCommand) { continue }
            $flatValue = $stringAst.Value -replace '[\r\n]+', ' '
            if (-not [string]::IsNullOrWhiteSpace($flatValue)) { $signatures += $flatValue }
        }
    }
    return ,$signatures
}

function Get-GuardRules {
    param([string]$RulesPath)
    $repoRoot = Split-Path -Parent $PSScriptRoot
    $examplePath = Join-Path $repoRoot 'rules/guard-rules.example.json'
    $path = if (Test-Path -LiteralPath $RulesPath) { $RulesPath } else { $examplePath }
    if (-not (Test-Path -LiteralPath $path)) { return @() }
    $parsed = Get-Content -Raw -LiteralPath $path -Encoding utf8 | ConvertFrom-Json
    if ($null -eq $parsed.rules) { throw "no 'rules' list in $path" }
    return @($parsed.rules)
}

function Find-RuleHit {
    param([string]$Text, [object[]]$RuleSet, [string]$DaemonText = $null)
    $daemonWasPassed = $PSBoundParameters.ContainsKey('DaemonText')
    $daemonIsBlank = (-not $daemonWasPassed) -or [string]::IsNullOrWhiteSpace($DaemonText)
    if ([string]::IsNullOrWhiteSpace($Text) -and $daemonIsBlank) { return $null }

    foreach ($rule in $RuleSet) {
        $denyText = $Text
        if ($rule.id -eq 'deny-daemon-self-restart' -and $PSBoundParameters.ContainsKey('DaemonText')) {
            $denyText = $DaemonText
        }
        if ($rule.kind -eq 'deny' -and $denyText -match $rule.pattern) { return $rule }
    }
    if ($Text -match '(?i)\bskip-guard\b') { return $null }

    foreach ($rule in $RuleSet) {
        if ($rule.kind -eq 'novelty_gate' -and $Text -match $rule.pattern) {
            $ack = if ($rule.ack_pattern) { [string]$rule.ack_pattern } else { 'novelty-checked' }
            if ($Text -notmatch $ack) { return $rule }
        }
    }
    return $null
}

$raw = ''
try {
    $raw = [Console]::In.ReadToEnd()
    $ruleSet = Get-GuardRules -RulesPath $Rules
    $payload = $null
    try { $payload = $raw | ConvertFrom-Json } catch { $payload = $null }

    if ($null -eq $payload) {
        $hit = Find-RuleHit -Text $raw -RuleSet $ruleSet
        if ($hit) {
            [Console]::Error.WriteLine("[pretool-guard] BLOCKED (raw scan) by $($hit.id): $($hit.reason)")
            exit 2
        }
        exit 0
    }

    $inputObject = $payload.tool_input
    $parts = @()
    $daemonParts = @()

    if ($inputObject.command) {
        $signatures = Get-AstCommandSignatures -ScriptText ([string]$inputObject.command)
        if ($null -eq $signatures) {
            $stripped = [string]$inputObject.command
            $stripped = $stripped -replace '"[^"]*"', '' -replace "'[^']*'", '' -replace '`[^`]*`', ''
            $parts += $stripped
            $daemonParts += $stripped
        } else {
            $parts += $signatures
            # Keep the existing signature input for every other rule.
            $daemonParts += Get-AstCommandSignatures -ScriptText ([string]$inputObject.command) -NormalizeStopProcessNames
        }
    }

    foreach ($field in @('file_path', 'content', 'new_string')) {
        if ($inputObject.$field) {
            $text = [string]$inputObject.$field
            if ($text.Length -gt 4000) { $text = $text.Substring(0, 4000) }
            $text = $text -replace '"[^"]*"', '' -replace "'[^']*'", '' -replace '`[^`]*`', ''
            $parts += $text
            $daemonParts += $text
        }
    }

    $haystack = ($parts -join ' ')
    $hit = Find-RuleHit -Text $haystack -RuleSet $ruleSet -DaemonText ($daemonParts -join "`n")
    if ($hit) {
        [Console]::Error.WriteLine("[pretool-guard] BLOCKED by $($hit.id): $($hit.reason)")
        exit 2
    }
    exit 0
} catch {
    try {
        $ruleSet = Get-GuardRules -RulesPath $Rules
        $hit = Find-RuleHit -Text $raw -RuleSet $ruleSet
        if ($hit) {
            [Console]::Error.WriteLine("[pretool-guard] BLOCKED (error-path raw scan) by $($hit.id)")
            exit 2
        }
    } catch {
        # A broken rules file must not look like a clean pass.
        [Console]::Error.WriteLine("[pretool-guard] NOT CHECKED, rules could not be used: $($_.Exception.Message)")
        exit 1
    }
    exit 0
}
