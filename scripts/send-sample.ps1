# Sends sample leads to the local n8n webhooks, one by one.
# Usage (from the project folder):
#   .\scripts\send-sample.ps1                 # all channels: web, meta, tiktok
#   .\scripts\send-sample.ps1 -Channel meta   # a single channel
#   -Test  uses the editor's test URL (/webhook-test/...) instead of the live one.
# Webhooks require the secret from .env (WEBHOOK_SECRET) in the X-Api-Key header.
param(
  [ValidateSet('all', 'web', 'meta', 'tiktok')] [string]$Channel = 'all',
  [switch]$Test
)

$envFile = Join-Path $PSScriptRoot '..\.env'
$secret = (Get-Content $envFile | Where-Object { $_ -like 'WEBHOOK_SECRET=*' }) -replace '^WEBHOOK_SECRET=', ''
if (-not $secret) { throw 'WEBHOOK_SECRET is missing in .env' }

$files = [ordered]@{ web = 'web-form.json'; meta = 'meta-lead-ads.json'; tiktok = 'tiktok-lead-gen.json' }
$base = if ($Test) { 'http://localhost:5678/webhook-test' } else { 'http://localhost:5678/webhook' }
$channels = if ($Channel -eq 'all') { $files.Keys } else { @($Channel) }

foreach ($ch in $channels) {
  $leads = Get-Content -Raw -Encoding UTF8 "$PSScriptRoot\..\samples\$($files[$ch])" | ConvertFrom-Json
  foreach ($lead in $leads) {
    $bytes = [System.Text.Encoding]::UTF8.GetBytes(($lead | ConvertTo-Json -Compress -Depth 10))
    $response = Invoke-RestMethod -Method Post -Uri "$base/lead/$ch" -ContentType 'application/json; charset=utf-8' `
      -Headers @{ 'X-Api-Key' = $secret } -Body $bytes
    Write-Host ("[{0}] -> {1}" -f $ch, ($response | ConvertTo-Json -Compress))
  }
}
