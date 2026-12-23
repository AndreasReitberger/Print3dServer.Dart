$env:REPETIER_LIVE_ALLOW_HTTP = "1"
$env:REPETIER_LIVE_URL = Read-Host "Repetier URL (https://server:3344)"
$secret = Read-Host "Repetier API key" -AsSecureString
$secretPtr = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($secret)
try {
  $env:REPETIER_LIVE_API_KEY = [Runtime.InteropServices.Marshal]::PtrToStringBSTR($secretPtr)
} finally {
  [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($secretPtr)
  $secret.Dispose()
}
try {
  Push-Location src\packages\print3d_server_repetier
  dart test test\live_server_test.dart
} finally {
  Pop-Location
  [Environment]::SetEnvironmentVariable("REPETIER_LIVE_URL", $null, "Process")
  [Environment]::SetEnvironmentVariable("REPETIER_LIVE_API_KEY", $null, "Process")
  [Environment]::SetEnvironmentVariable("REPETIER_LIVE_ALLOW_HTTP", $null, "Process")
}