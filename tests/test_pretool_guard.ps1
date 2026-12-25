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
    @{ name = 'deny quoted Stop-Process mention'; command = "Write-Host 'Stop-Process daemon'"; expected = 2 }
    @{ name = 'deny nested pwsh command'; command = 'pwsh -Command "Stop-Process -Name daemon"'; expected = 2 }
    @{ name = 'deny nested unquoted pwsh command'; command = 'pwsh -Command Stop-Process -Name daemon'; expected = 2 }
    @{ name = 'deny nested cmd and pwsh'; command = 'cmd /c "pwsh -c Stop-Process -Name daemon"'; expected = 2 }
    @{ name = 'deny Start-Process argument list'; command = 'Start-Process pwsh -ArgumentList "-Command Stop-Process -Name daemon"'; expected = 2 }
    @{ name = 'deny Invoke-Expression'; command = 'Invoke-Expression "Stop-Process -Name daemon"'; expected = 2 }
    @{ name = 'deny Start-Process argument array'; command = "Start-Process pwsh -ArgumentList '-Command','Stop-Process -Name daemon'"; expected = 2 }
    @{ name = 'deny nested pwsh name list'; command = 'pwsh -Command Stop-Process -Name a,daemon'; expected = 2 }
    @{ name = 'deny colon-bound nested command'; command = 'pwsh -Command:"Stop-Process -Name daemon"'; expected = 2 }
    @{ name = 'other process name still allowed'; command = "Stop-Process -Name 'notepad'"; expected = 0 }
    @{ name = 'novelty with skip-guard'; command = 'New-Item tools/helper.ps1 skip-guard'; expected = 0 }
    @{ name = 'novelty without skip-guard'; command = 'New-Item tools/helper.ps1'; expected = 2 }
    @{ name = 'safe with skip-guard'; command = 'Get-ChildItem -Path . skip-guard'; expected = 0 }
    @{ name = 'deny name inside filter block'; command = 'Stop-Process -Id (Get-Process | Where-Object { $_.Name -eq ''daemon'' }).Id'; expected = 2 }
    @{ name = 'deny nested multi-line'; command = "pwsh -Command `"`nStop-Process ```n -Name daemon`""; expected = 2 }
    @{ name = 'deny piped literal'; command = "'Stop-Process -Name daemon' | Invoke-Expression"; expected = 2 }
    @{ name = 'deny scriptblock create'; command = "[scriptblock]::Create('Stop-Process -Name daemon').Invoke()"; expected = 2 }
    @{ name = 'deny Stop-Service'; command = 'Stop-Service daemon'; expected = 2 }
    @{ name = 'deny spps alias'; command = 'spps -Name daemon'; expected = 2 }
    @{ name = 'allow unrelated statements'; command = 'Stop-Process -Name notepad; Get-Content daemon.log'; expected = 0 }
    @{ name = 'allow skills path'; command = 'cat skills/daemon/README.md'; expected = 0 }
    @{ name = 'deny kill name inside filter'; command = 'kill (Get-Process | ? { $_.Name -eq ''daemon'' }).Id'; expected = 2 }
    @{ name = 'deny sc.exe stop'; command = 'sc.exe stop agent-daemon'; expected = 2 }
    @{ name = 'deny pm2 restart'; command = 'pm2 restart agent-daemon'; expected = 2 }
    @{ name = 'deny systemctl restart'; command = 'systemctl restart worker-daemon'; expected = 2 }
    @{ name = 'allow service query after restart'; command = 'Restart-Service nginx; Get-Service agent-daemon'; expected = 0 }
    @{ name = 'allow python skill flag'; command = 'python train.py --skill daemon-ops'; expected = 0 }
    @{ name = 'allow docker logs'; command = 'docker logs agent-daemon'; expected = 0 }
    @{ name = 'allow git commit skill message'; command = 'git commit -m "fix skill loader for daemon"'; expected = 0 }
    @{ name = 'deny systemctl user restart'; command = 'systemctl --user restart worker-daemon'; expected = 2 }
    @{ name = 'deny docker compose restart'; command = 'docker compose restart agent-daemon'; expected = 2 }
    @{ name = 'deny docker compose file restart'; command = 'docker compose -f docker-compose.yml restart agent-daemon'; expected = 2 }
    @{ name = 'deny net.exe stop'; command = 'net.exe stop agent-daemon'; expected = 2 }
    @{ name = 'allow docker compose logs'; command = 'docker compose logs agent-daemon'; expected = 0 }
    @{ name = 'allow docker compose file logs'; command = 'docker compose -f docker-compose.yml logs agent-daemon'; expected = 0 }
    @{ name = 'allow systemctl user status'; command = 'systemctl --user status worker-daemon'; expected = 0 }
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

# A broken rules file must be loud (exit 1 + message), not a silent pass.
$tmp = Join-Path ([System.IO.Path]::GetTempPath()) "soplint_guard_$([guid]::NewGuid().ToString('N'))"
New-Item -ItemType Directory -Path $tmp -Force | Out-Null
try {
    $broken = @{
        'bad_json.json' = '{ "rules": [ { "id": "x" "kind": "deny" } ] }'
        'bad_regex.json' = '{ "rules": [ { "id": "x", "kind": "deny", "pattern": "((", "reason": "r" } ] }'
        'no_rules.json' = '{}'
    }
    foreach ($name in $broken.Keys) {
        $path = Join-Path $tmp $name
        $broken[$name] | Set-Content -LiteralPath $path -Encoding utf8NoBOM
        $message = ($blockedPayload | & pwsh -NoProfile -File $guard -Rules $path 2>&1) | Out-String
        if ($LASTEXITCODE -ne 1) { throw "expected $name to exit 1, got $LASTEXITCODE" }
        if ($message -notmatch 'NOT CHECKED') { throw "expected $name to say NOT CHECKED" }
    }
} finally {
    Remove-Item -LiteralPath $tmp -Recurse -Force
}

Write-Host 'PASS test_pretool_guard (pass+block+4 quoted/name cases+4 skip-guard cases+3 regression cases+8 nested execution cases+1 allowed name case+8 review cases+8 local cases+7 verb position cases+3 broken rules cases)' -ForegroundColor Green
exit 0
