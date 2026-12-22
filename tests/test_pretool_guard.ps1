#requires -Version 7.0
[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'
$repoRoot = Split-Path -Parent $PSScriptRoot
$guard = Join-Path $repoRoot 'hooks/pretool-guard.ps1'
$rules = Join-Path $repoRoot 'rules/guard-rules.example.json'

$safePayload = @{
    tool_name = 'Shell'
    tool_input = @{ command = 'Get-ChildItem -Path .' }
} | ConvertTo-Json -Depth 5 -Compress

$blockedPayload = @{
    tool_name = 'Shell'
    tool_input = @{ command = 'Stop-Process daemon' }
} | ConvertTo-Json -Depth 5 -Compress

$safePayload | & pwsh -NoProfile -File $guard -Rules $rules 2>$null
if ($LASTEXITCODE -ne 0) { throw "expected safe payload to pass, got $LASTEXITCODE" }

$blockedPayload | & pwsh -NoProfile -File $guard -Rules $rules 2>$null
if ($LASTEXITCODE -ne 2) { throw "expected denied payload to exit 2, got $LASTEXITCODE" }

$cases = @(
    @{ name = 'deny with single-quoted name'; command = "Stop-Process -Name 'daemon'"; expected = 2 }
    @{ name = 'deny with double-quoted name'; command = 'Stop-Process -Name "daemon"'; expected = 2 }
    @{ name = 'deny with bare name parameter'; command = 'Stop-Process -Name daemon'; expected = 2 }
    @{ name = 'deny with expandable quoted name and skip-guard'; command = 'Stop-Process -Name "${prefix}daemon" skip-guard'; expected = 2 }
    @{ name = 'deny with skip-guard'; command = 'Stop-Process daemon skip-guard'; expected = 2 }
    @{ name = 'deny with colon-bound name'; command = "Stop-Process -Name:'daemon'"; expected = 2 }
    @{ name = 'deny with name list'; command = "Stop-Process -Name 'a','daemon'"; expected = 2 }
    @{ name = 'quoted text only is not a command'; command = "Write-Host 'Stop-Process daemon'"; expected = 0 }
    @{ name = 'novelty with skip-guard'; command = 'New-Item tools/helper.ps1 skip-guard'; expected = 0 }
    @{ name = 'novelty without skip-guard'; command = 'New-Item tools/helper.ps1'; expected = 2 }
    @{ name = 'safe with skip-guard'; command = 'Get-ChildItem -Path . skip-guard'; expected = 0 }
)

foreach ($case in $cases) {
    $payload = @{
        tool_name = 'Shell'
        tool_input = @{ command = $case.command }
    } | ConvertTo-Json -Depth 5 -Compress

    $payload | & pwsh -NoProfile -File $guard -Rules $rules 2>$null
    if ($LASTEXITCODE -ne $case.expected) {
        throw "expected $($case.name) to exit $($case.expected), got $LASTEXITCODE"
    }
}

Write-Host 'PASS test_pretool_guard (pass+block+4 quoted/name cases+4 skip-guard cases+3 regression cases)' -ForegroundColor Green
exit 0
