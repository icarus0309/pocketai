param(
    [Parameter(Mandatory)][string]$Adb,
    [Parameter(Mandatory)][string]$Serial,
    [string]$Model = 'qwen3.5-0.8b-mnn',
    [string]$OutputDirectory = (Join-Path $PSScriptRoot '../../artifacts/android-validation'),
    [switch]$DisableNetwork,
    [int]$TimeoutSeconds = 180
)
$ErrorActionPreference = 'Stop'
New-Item -ItemType Directory -Path $OutputDirectory -Force | Out-Null
$packageName = 'cn.pocketai.offline'
$phoneFiles = '/sdcard/Android/data/cn.pocketai.offline/files'
function Phone([string[]]$Arguments) {
    $result = & $Adb -s $Serial @Arguments 2>&1
    if ($LASTEXITCODE -ne 0) { throw ($result -join "`n") }
    return $result
}
function Quote-Remote([string]$Text) {
    $single = [string][char]39
    $escapedSingle = $single + [char]34 + $single + [char]34 + $single
    return $single + $Text.Replace($single, $escapedSingle) + $single
}
$wifiBefore = ((Phone @('shell','settings','get','global','wifi_on')) -join '').Trim()
$dataBefore = ((Phone @('shell','settings','get','global','mobile_data')) -join '').Trim()
function Test-Generation([string]$Name,[string]$Prompt,[string]$MediaKey='',[string]$MediaPath='') {
    Phone @('shell','rm','-f',"$phoneFiles/last_test.json") | Out-Null
    Phone @('shell','am','force-stop',$packageName) | Out-Null
    $launch = @('shell','am','start','-W','-n',"$packageName/.MainActivity",'--es','test_model',$Model,
        '--es','test_backend','cpu','--es','test_prompt',(Quote-Remote $Prompt))
    if ($MediaKey) { $launch += @('--es',$MediaKey,$MediaPath) }
    Phone $launch | Out-Null
    $deadline = (Get-Date).AddSeconds($TimeoutSeconds)
    while ((Get-Date) -lt $deadline) {
        Start-Sleep -Milliseconds 500
        $raw = & $Adb -s $Serial shell "cat $phoneFiles/last_test.json 2>/dev/null"
        if (!$raw) { continue }
        try { $report = ($raw -join "`n") | ConvertFrom-Json } catch { continue }
        Phone @('pull',"$phoneFiles/last_test.json",(Join-Path $OutputDirectory "$Name.json")) | Out-Null
        if ($report.status -ne 'ok') { throw "$Name failed: $($report.answer)" }
        return $report
    }
    throw "$Name timed out after $TimeoutSeconds seconds"
}
try {
    if ($DisableNetwork) {
        Phone @('shell','svc','wifi','disable') | Out-Null
        Phone @('shell','svc','data','disable') | Out-Null
        Start-Sleep -Seconds 2
    }
    $wifiDuring = ((Phone @('shell','settings','get','global','wifi_on')) -join '').Trim()
    $dataDuring = ((Phone @('shell','settings','get','global','mobile_data')) -join '').Trim()
    if ($DisableNetwork -and ($wifiDuring -ne '0' -or $dataDuring -ne '0')) {
        throw 'Wi-Fi and mobile-data disablement was not confirmed'
    }
    $text = Test-Generation 'text' '2+3=?'
    $image = Test-Generation 'image' 'Color?' 'test_image' "$phoneFiles/red.png"
    $video = Test-Generation 'video' 'Color?' 'test_video' "$phoneFiles/red-video.mp4"
    $summary = [ordered]@{
        model=$Model; backend='cpu'; tested_at=[DateTimeOffset]::Now.ToString('o')
        wifi_during=$wifiDuring; mobile_data_during=$dataDuring
        network_disabled_confirmed=($wifiDuring -eq '0' -and $dataDuring -eq '0')
        text=$text; text_semantic_pass=($text.answer -match '5|five|五')
        image=$image; image_semantic_pass=($image.answer -match '(?i)red|红')
        video=$video; video_semantic_pass=($video.answer -match '(?i)red|红')
    }
    $summary | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath (Join-Path $OutputDirectory 'summary.json') -Encoding utf8
    $summary | ConvertTo-Json -Depth 10
} finally {
    if ($DisableNetwork) {
        Phone @('shell','svc','wifi',$(if($wifiBefore -eq '1'){'enable'}else{'disable'})) | Out-Null
        Phone @('shell','svc','data',$(if($dataBefore -eq '1'){'enable'}else{'disable'})) | Out-Null
        Write-Output 'Restored the original Wi-Fi and mobile-data states.'
    }
}
