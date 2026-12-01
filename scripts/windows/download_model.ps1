[CmdletBinding()]
param([ValidateSet('auto','huggingface','modelscope')][string]$Source = 'auto')
. (Join-Path $PSScriptRoot 'common.ps1')
$model = (Get-PocketManifest).model
$destination = Join-Path (Get-PocketRoot) ('platforms\windows\models\' + $model.filename)
Write-Host 'Model: community bartowski GGUF quantization of Qwen3.5-2B; not an official Qwen GGUF release.'
if ($Source -eq 'modelscope') {
    Receive-PocketFile $model.modelscopeUrl $model.sha256 $destination -Direct
} elseif ($Source -eq 'huggingface') {
    Receive-PocketFile $model.url $model.sha256 $destination
} else {
    try { Receive-PocketFile $model.url $model.sha256 $destination }
    catch {
        Write-Host 'Hugging Face download failed; trying the pinned ModelScope mirror of the same SHA256.'
        Receive-PocketFile $model.modelscopeUrl $model.sha256 $destination -Direct
    }
}
if ((Get-Item -LiteralPath $destination).Length -ne $model.bytes) { throw 'Model size does not match the pinned manifest.' }
Write-Host 'Text model verified. No vision projector is included.'
