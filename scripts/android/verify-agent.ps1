param(
    [Parameter(Mandatory)][string]$Adb,
    [Parameter(Mandatory)][string]$Serial,
    [string]$Model = 'qwen3.5-2b-mnn',
    [string]$Prompt = 'Use write_file to create pi-proof.txt containing exactly OFFLINE_P50_2B. Then use read_file to read it and report the exact text. Wait for tool results before claiming success.',
    [string]$ExpectedFile = 'pi-proof.txt',
    [string]$ExpectedContent = 'OFFLINE_P50_2B',
    [string]$OutputDirectory = (Join-Path $PSScriptRoot '../../artifacts/android-agent-validation'),
    [switch]$DisableNetwork,
    [int]$TimeoutSeconds = 300
)
$ErrorActionPreference = 'Stop'
if ($ExpectedFile -notmatch '^[A-Za-z0-9._-]+$') { throw 'ExpectedFile must be a plain workspace filename' }
New-Item -ItemType Directory -Path $OutputDirectory -Force | Out-Null
$app = 'cn.pocketai.offline'
$external = '/sdcard/Android/data/cn.pocketai.offline/files'
function Device([string[]]$Arguments) {
    $result = & $Adb -s $Serial @Arguments 2>&1
    if ($LASTEXITCODE -ne 0) { throw ($result -join "`n") }
    return $result
}
function Quote-Remote([string]$Text) {
    $single = [string][char]39
    $escapedSingle = $single + [char]34 + $single + [char]34 + $single
    return $single + $Text.Replace($single, $escapedSingle) + $single
}
$wifi = ((Device @('shell','settings','get','global','wifi_on')) -join '').Trim()
$data = ((Device @('shell','settings','get','global','mobile_data')) -join '').Trim()
$stayAwake = ((Device @('shell','settings','get','global','stay_on_while_plugged_in')) -join '').Trim()
if ($stayAwake -notmatch '^\d+$' -and $stayAwake -ne 'null') { throw 'Cannot preserve the original screen-awake setting' }
try {
    Device @('shell','svc','power','stayon','usb') | Out-Null
    if ($DisableNetwork) {
        Device @('shell','svc','wifi','disable') | Out-Null
        Device @('shell','svc','data','disable') | Out-Null
        Start-Sleep -Seconds 2
    }
    $wifiDuring = ((Device @('shell','settings','get','global','wifi_on')) -join '').Trim()
    $dataDuring = ((Device @('shell','settings','get','global','mobile_data')) -join '').Trim()
    if ($DisableNetwork -and ($wifiDuring -ne '0' -or $dataDuring -ne '0')) { throw 'Offline state not confirmed' }
    Device @('shell','am','force-stop',$app) | Out-Null
    Device @('shell','rm','-f',"$external/agent-test-result.json", "$external/agent-host-trace.json") | Out-Null
    Device @('shell','am','start','-W','-n',"$app/.AgentActivity",'--es','model_id',$Model,'--es','agent_test_prompt',(Quote-Remote $Prompt)) | Out-Null
    $deadline=(Get-Date).AddSeconds($TimeoutSeconds)
    $report=$null
    while ((Get-Date) -lt $deadline) {
        Start-Sleep -Milliseconds 750
        $raw=& $Adb -s $Serial shell "cat $external/agent-test-result.json 2>/dev/null"
        if (!$raw) { continue }
        try { $report=($raw -join "`n") | ConvertFrom-Json -Depth 100 } catch { continue }
        break
    }
    Device @('pull',"$external/agent-host-trace.json",(Join-Path $OutputDirectory 'host-trace.json')) | Out-Null
    if (!$report) { throw 'Pi Agent test timed out; inspect app logcat and host-trace.json' }
    Device @('pull',"$external/agent-test-result.json",(Join-Path $OutputDirectory 'pi-result.json')) | Out-Null
    $calls=@($report.events | Where-Object { $_.type -eq 'tool_execution_start' })
    $ends=@($report.events | Where-Object { $_.type -eq 'tool_execution_end' })
    $actual=(Device @('shell','run-as',$app,'cat',"files/agent-workspace/$ExpectedFile")) -join "`n"
    $summary=[ordered]@{
        tested_at=[DateTimeOffset]::Now.ToString('o'); model=$Model; pi_version=$report.piVersion
        status=$report.status; prompt=$Prompt; wifi_during=$wifiDuring; mobile_data_during=$dataDuring
        network_disabled_confirmed=($wifiDuring -eq '0' -and $dataDuring -eq '0')
        tool_calls=@($calls | ForEach-Object {$_.toolName}); tool_errors=@($ends | Where-Object {$_.isError}).Count
        model_responses=@($report.messages | Where-Object {$_.role -eq 'assistant'}).Count
        expected_file=$ExpectedFile; actual_file_content=$actual; file_content_matches=($actual -eq $ExpectedContent)
        passed=($report.status -eq 'ok' -and $calls.toolName -contains 'write_file' -and $calls.toolName -contains 'read_file' -and $actual -eq $ExpectedContent -and @($ends | Where-Object {$_.isError}).Count -eq 0)
    }
    $summary | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath (Join-Path $OutputDirectory 'summary.json') -Encoding utf8
    $summary | ConvertTo-Json -Depth 8
    if (!$summary.passed) { throw 'Real-model Pi filesystem round trip did not pass; see saved evidence' }
} finally {
    if ($DisableNetwork) {
        Device @('shell','svc','wifi',$(if($wifi -eq '1'){'enable'}else{'disable'})) | Out-Null
        Device @('shell','svc','data',$(if($data -eq '1'){'enable'}else{'disable'})) | Out-Null
        Write-Output 'Restored original network state.'
    }
    if ($stayAwake -eq 'null') {
        Device @('shell','settings','delete','global','stay_on_while_plugged_in') | Out-Null
    } else {
        Device @('shell','settings','put','global','stay_on_while_plugged_in',$stayAwake) | Out-Null
    }
    Write-Output 'Restored original screen-awake setting.'
}
