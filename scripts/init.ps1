<#
Set up the user's real Edge/Chrome for automation and attach playwright-cli to it.

  init.ps1 [-Browser <channel>] [-Profile <name|folder|email>] [-Mail outlook|gmail] [-GmailSlot N]
           [-Relaunch] [-AttachOnly] [-ListProfiles] [-NoSave] [-Session job]

  -Browser   edge | edge-beta | edge-dev | edge-canary | chrome | chrome-beta | chrome-dev | chrome-canary
  -Profile   which browser profile to work in: its display name ("Work"), folder ("Profile 2") or signed-in email.
             -ListProfiles prints the choices. The profile is opened with --profile-directory on relaunch, and every
             page the skill opens (inspect, mail) is opened in it.

1. Checks prerequisites (node, playwright-cli, python, pypdf/openpyxl) and installs the missing npm/pip bits.
2. Finds DevToolsActivePort in the channel's user-data dir. If absent: opens <browser>://inspect/#remote-debugging
   so the user can switch on "Allow remote debugging for this browser instance", then waits for it.
3. -Relaunch: closes THIS channel only (other channels keep running) and starts it again in the chosen profile with
   flags that keep covered/off-screen windows and background tabs rendering. Without -Relaunch it warns when the
   running browser lacks those flags.
4. Attaches: playwright-cli -s=<session> attach --cdp=ws://localhost:<port><path>  (user clicks "Allow").
5. -Mail: opens that web mail in the profile so the user can sign in (verification codes).
6. Saves the choices to config.json (browser.name/profile_directory/user_data_dir/exe, and mail_url when -Mail is
   given), so -AttachOnly, run.ps1 and later runs reuse them. -NoSave skips this.
#>
param(
  [ValidateSet('edge', 'edge-beta', 'edge-dev', 'edge-canary', 'chrome', 'chrome-beta', 'chrome-dev', 'chrome-canary')][string]$Browser,
  [string]$Profile,
  [ValidateSet('outlook', 'gmail')][string]$Mail,
  [int]$GmailSlot = -1,
  [switch]$Relaunch, [switch]$AttachOnly, [switch]$ListProfiles, [switch]$NoSave,
  [string]$Session
)
$ErrorActionPreference = 'Stop'
$cfgDir = if ($env:JOB_APPLY_HOME) { $env:JOB_APPLY_HOME } else { Join-Path $HOME '.job-apply' }
$cfgPath = Join-Path $cfgDir 'config.json'
$cfg = if (Test-Path $cfgPath) { Get-Content $cfgPath -Raw | ConvertFrom-Json } else { $null }
if (-not $Browser) { $Browser = if ($cfg -and $cfg.browser.name) { $cfg.browser.name } else { 'edge' } }
if (-not $Profile -and $cfg -and $cfg.browser.profile_directory -and $cfg.browser.name -eq $Browser) { $Profile = $cfg.browser.profile_directory }
if (-not $Session) { $Session = if ($cfg -and $cfg.browser.session) { $cfg.browser.session } else { 'job' } }
$win = $IsWindows -or $PSVersionTable.PSEdition -eq 'Desktop'
$family, $chan = $Browser -split '-', 2      # edge|chrome, $null|beta|dev|canary
$scheme = $family                             # edge://  or  chrome://

# ---- where this channel lives -------------------------------------------------------------------------------
if ($win) {
  $sub = @{
    'edge' = 'Microsoft\Edge'; 'edge-beta' = 'Microsoft\Edge Beta'; 'edge-dev' = 'Microsoft\Edge Dev'; 'edge-canary' = 'Microsoft\Edge SxS'
    'chrome' = 'Google\Chrome'; 'chrome-beta' = 'Google\Chrome Beta'; 'chrome-dev' = 'Google\Chrome Dev'; 'chrome-canary' = 'Google\Chrome SxS'
  }[$Browser]
  $exeName = if ($family -eq 'edge') { 'msedge.exe' } else { 'chrome.exe' }
  $udd = "$env:LOCALAPPDATA\$sub\User Data"
  $appDir = @("${env:ProgramFiles(x86)}\$sub\Application", "$env:ProgramFiles\$sub\Application", "$env:LOCALAPPDATA\$sub\Application") |
            Where-Object { Test-Path (Join-Path $_ $exeName) } | Select-Object -First 1
  $exe = if ($appDir) { Join-Path $appDir $exeName } else { $null }
} elseif ($IsMacOS) {
  $app = @{
    'edge' = 'Microsoft Edge'; 'edge-beta' = 'Microsoft Edge Beta'; 'edge-dev' = 'Microsoft Edge Dev'; 'edge-canary' = 'Microsoft Edge Canary'
    'chrome' = 'Google Chrome'; 'chrome-beta' = 'Google Chrome Beta'; 'chrome-dev' = 'Google Chrome Dev'; 'chrome-canary' = 'Google Chrome Canary'
  }[$Browser]
  $udd = @{
    'edge' = 'Microsoft Edge'; 'edge-beta' = 'Microsoft Edge Beta'; 'edge-dev' = 'Microsoft Edge Dev'; 'edge-canary' = 'Microsoft Edge Canary'
    'chrome' = 'Google/Chrome'; 'chrome-beta' = 'Google/Chrome Beta'; 'chrome-dev' = 'Google/Chrome Dev'; 'chrome-canary' = 'Google/Chrome Canary'
  }[$Browser]
  $udd = "$HOME/Library/Application Support/$udd"
  $exe = "/Applications/$app.app/Contents/MacOS/$app"; $proc = $app
} else {
  $bin = @{
    'edge' = 'microsoft-edge'; 'edge-beta' = 'microsoft-edge-beta'; 'edge-dev' = 'microsoft-edge-dev'; 'edge-canary' = 'microsoft-edge-canary'
    'chrome' = 'google-chrome'; 'chrome-beta' = 'google-chrome-beta'; 'chrome-dev' = 'google-chrome-unstable'; 'chrome-canary' = 'google-chrome-canary'
  }[$Browser]
  $udd = "$HOME/.config/$bin"; $exe = $bin; $proc = $bin
}
$portFile = Join-Path $udd 'DevToolsActivePort'
if ($win -and -not $exe) { "WARN $Browser is not installed in the usual places (looked for $exeName under $sub)" }

# ---- profiles ------------------------------------------------------------------------------------------------
function Get-Profiles {
  $ls = Join-Path $udd 'Local State'
  if (-not (Test-Path $ls)) { return @() }
  $info = (Get-Content $ls -Raw | ConvertFrom-Json).profile.info_cache
  foreach ($p in $info.PSObject.Properties) {
    [pscustomobject]@{ Folder = $p.Name; Name = $p.Value.name; Email = $p.Value.user_name }
  }
}
$profiles = @(Get-Profiles)
if ($ListProfiles) {
  "== $Browser profiles ($udd)"
  $profiles | Sort-Object Folder | Format-Table -AutoSize | Out-String -Stream | Where-Object { $_ }
  exit 0
}
$profDir = $null; $profName = $null
if ($Profile) {
  # Folder names win over display names ("Profile 2" may be one profile's folder and another's display name).
  $hit = @($profiles | Where-Object { $_.Folder -ieq $Profile })
  if (-not $hit) { $hit = @($profiles | Where-Object { $_.Name -ieq $Profile }) }
  if (-not $hit) { $hit = @($profiles | Where-Object { $_.Email -and $_.Email -ieq $Profile }) }
  if ($hit.Count -eq 1) { $profDir = $hit[0].Folder; $profName = $hit[0].Name }
  elseif ($hit.Count -gt 1) { "FAILED: profile '$Profile' matches more than one: $($hit.Folder -join ', '). Pass the folder name."; exit 1 }
  elseif ($profiles.Count -eq 0) { $profDir = $Profile; "WARN no 'Local State' in $udd; using profile folder '$Profile' as given" }
  else { "FAILED: no $Browser profile called '$Profile'. Choices:"; $profiles | Sort-Object Folder | Format-Table -AutoSize | Out-String -Stream | Where-Object { $_ }; exit 1 }
  "== profile: $profName ($profDir)"
}
# Quoted: Start-Process joins arguments with spaces unquoted, so "Profile 2" would split into folder "Profile" + URL "2".
$profArg = if ($profDir) { @("--profile-directory=`"$profDir`"") } else { @() }
function Open-InBrowser([string]$url) { if ($exe) { Start-Process $exe -ArgumentList (@($profArg) + $url) } }

$flags = '--disable-features=CalculateNativeWinOcclusion', '--disable-backgrounding-occluded-windows',
         '--disable-renderer-backgrounding', '--disable-background-timer-throttling'

# ---- prerequisites -------------------------------------------------------------------------------------------
if (-not $AttachOnly) {
  '== prerequisites'
  foreach ($c in 'node', 'npm', 'python', 'git') { if (Get-Command $c -ErrorAction SilentlyContinue) { "ok   $c" } else { "MISSING $c  (install it, then re-run init)" } }
  if (-not (Get-Command playwright-cli -ErrorAction SilentlyContinue)) { 'installing @playwright/cli ...'; npm install -g '@playwright/cli@latest' | Out-Null }
  if (Get-Command playwright-cli -ErrorAction SilentlyContinue) { 'ok   playwright-cli' } else { 'MISSING playwright-cli' }
  if (Get-Command python -ErrorAction SilentlyContinue) {
    & python -c "import pypdf, openpyxl" 2>$null
    if ($LASTEXITCODE -ne 0) { 'installing pypdf openpyxl ...'; & python -m pip install --quiet --user pypdf openpyxl }
    'ok   pypdf, openpyxl'
  }
  if ($PSVersionTable.PSVersion.Major -lt 7) { 'WARN run scripts with pwsh (PowerShell 7); Windows PowerShell 5 lacks APIs the password store uses' }
}

function Test-Port($pf) {
  if (-not (Test-Path $pf)) { return $null }
  $l = Get-Content $pf; $port = [int]$l[0]
  try { $c = [System.Net.Sockets.TcpClient]::new(); $c.Connect('127.0.0.1', $port); $c.Close(); return @{ port = $port; path = $l[1] } } catch { return $null }
}

# Processes of THIS channel only (Edge Beta and Edge share the process name msedge).
function Get-ChannelProcs {
  if ($win) { if ($appDir) { Get-Process ($exeName -replace '\.exe$') -ErrorAction SilentlyContinue | Where-Object { $_.Path -and $_.Path.StartsWith($appDir, 'OrdinalIgnoreCase') } } }
  else { Get-Process -Name $proc -ErrorAction SilentlyContinue }
}

if ($Relaunch -and $exe) {
  "== relaunching $Browser$(if ($profDir) { " in profile $profDir" }) with background-rendering flags (tabs restore)"
  Get-ChannelProcs | ForEach-Object { $_.CloseMainWindow() | Out-Null }
  Start-Sleep 4; Get-ChannelProcs | Stop-Process -Force -ErrorAction SilentlyContinue
  Start-Sleep 2
  Start-Process $exe -ArgumentList (@($profArg) + $flags + '--restore-last-session')
  Start-Sleep 6
} elseif ($win -and $appDir) {
  # Warn when the running browser was started without the rendering flags (work windows would hang).
  $main = Get-CimInstance Win32_Process -Filter "Name='$exeName'" -ErrorAction SilentlyContinue |
          Where-Object { $_.ExecutablePath -and $_.ExecutablePath.StartsWith($appDir, 'OrdinalIgnoreCase') -and $_.CommandLine -notmatch '--type=|--app-id=' } |
          Select-Object -First 1
  if ($main -and $main.CommandLine -notmatch 'disable-backgrounding-occluded-windows') {
    "WARN $Browser is running WITHOUT the background-rendering flags: off-screen work windows and background tabs will"
    "     freeze and scripts will hang. Re-run with -Relaunch (closes and reopens $Browser only; tabs come back)."
  }
}

$dt = Test-Port $portFile
if (-not $dt) {
  "== remote debugging is OFF. Opening ${scheme}://inspect/#remote-debugging"
  "   -> switch ON 'Allow remote debugging for this browser instance'. Waiting up to 3 min..."
  Open-InBrowser "${scheme}://inspect/#remote-debugging"
  $t0 = Get-Date
  while (-not ($dt = Test-Port $portFile) -and ((Get-Date) - $t0).TotalSeconds -lt 180) { Start-Sleep 3 }
  if (-not $dt) { 'FAILED: DevToolsActivePort never appeared. Turn the toggle on, then run: init.ps1 -AttachOnly'; exit 1 }
}
"== debugging on port $($dt.port). Attaching session '$Session' -> click ALLOW in the browser prompt"
$ws = "ws://localhost:$($dt.port)$($dt.path)"
New-Item -ItemType Directory -Force $cfgDir | Out-Null; Set-Location $cfgDir
& playwright-cli "-s=$Session" attach "--cdp=$ws" 2>&1 | Where-Object { $_ -notmatch '[═║╔╚]' } | Select-Object -First 6
& playwright-cli "-s=$Session" tab-list 2>&1 | Where-Object { $_ -notmatch '[═║╔╚]' } | Select-Object -First 8

$mailUrl = $null
if ($Mail) {
  $slot = if ($GmailSlot -ge 0) { $GmailSlot } else { 0 }
  $mailUrl = if ($Mail -eq 'gmail') { "https://mail.google.com/mail/u/$slot/" } else { 'https://outlook.cloud.microsoft/mail/' }
  "== mail: opening $Mail. Sign in with the account that receives verification codes."
  if ($Mail -eq 'gmail' -and $GmailSlot -lt 0) { '   Gmail numbers signed-in accounts /u/0/, /u/1/, ...: if it is not /u/0/, re-run with -GmailSlot N (or edit mail_url).' }
  Open-InBrowser $mailUrl
}

# ---- remember the choices --------------------------------------------------------------------------------
if (-not $NoSave) {
  $c = if (Test-Path $cfgPath) { Get-Content $cfgPath -Raw | ConvertFrom-Json -AsHashtable } else { [ordered]@{} }
  $b = if ($c['browser']) { $c['browser'] } else { [ordered]@{} }
  $b['name'] = $Browser; $b['session'] = $Session; $b['user_data_dir'] = $udd
  if ($exe) { $b['exe'] = $exe }
  if ($profDir) { $b['profile_directory'] = $profDir; $b['profile_name'] = $profName }
  $c['browser'] = $b
  if ($mailUrl -and ($GmailSlot -ge 0 -or -not $c['mail_url'] -or $Mail -eq 'outlook')) { $c['mail_url'] = $mailUrl }
  $c | ConvertTo-Json -Depth 20 | Set-Content $cfgPath -Encoding utf8
  "== saved browser$(if ($mailUrl) { ' + mail_url' }) to $cfgPath"
}
'== next: install the Simplify Copilot extension in this profile, sign in to Simplify + your mail + job hubs, then /job-apply config'
