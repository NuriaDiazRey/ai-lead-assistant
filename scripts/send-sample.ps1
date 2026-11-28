# Sends the sample web-form leads to the local n8n webhook, one by one.
# Usage (from the project folder):  .\scripts\send-sample.ps1
#   -Test  uses the editor's test URL (/webhook-test/...) instead of the live one.
param([switch]$Test)

$base = if ($Test) { 'http://localhost:5678/webhook-test' } else { 'http://localhost:5678/webhook' }
$leads = Get-Content -Raw -Encoding UTF8 "$PSScriptRoot\..\samples\web-form.json" | ConvertFrom-Json

foreach ($lead in $leads) {
  $body = $lead | ConvertTo-Json -Compress
  $bytes = [System.Text.Encoding]::UTF8.GetBytes($body)
  $response = Invoke-RestMethod -Method Post -Uri "$base/lead/web" -ContentType 'application/json; charset=utf-8' -Body $bytes
  Write-Host ("{0} -> {1}" -f $lead.email, ($response | ConvertTo-Json -Compress))
}
