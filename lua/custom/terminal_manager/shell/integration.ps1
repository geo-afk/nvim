# Shell integration for PowerShell, loaded by custom.terminal_manager.
#
# Tells Neovim where each prompt, command and output starts (OSC 133), how the
# command ended, and which folder the shell is in (OSC 7). It wraps the prompt
# the profile set (starship, oh-my-posh, …) and leaves the prompt as it was.

if ($Global:__NvimTerm) { return }
if ($ExecutionContext.SessionState.LanguageMode -ne "FullLanguage") { return }

$Global:__NvimTerm = @{
  Prompt    = $function:prompt
  ReadLine  = $function:PSConsoleHostReadLine
  Ran       = $false
  LastError = $null
}

function Global:prompt {
  $failed = -not $global:?
  $exit = $global:LASTEXITCODE
  $s = $Global:__NvimTerm
  $esc = [char]27
  $bel = [char]7

  $lead = "$esc]133;D$bel"
  if ($s.Ran) {
    # A program answers with $LASTEXITCODE; a cmdlet that fails leaves the
    # number of some earlier program there and adds an error of its own.
    $newest = if ($Global:Error.Count) { $Global:Error[0] } else { $null }
    $code = 0
    if ($failed) {
      $own = $null -ne $newest -and -not [object]::ReferenceEquals($newest, $s.LastError)
      $code = if ($exit -and -not $own) { $exit } else { 1 }
    }
    $lead = "$esc]133;D;$code$bel"
  }
  $s.Ran = $false
  $lead += "$esc]133;A$bel"
  $here = $ExecutionContext.SessionState.Path.CurrentLocation
  if ($here.Provider.Name -eq "FileSystem") {
    $path = [Uri]::EscapeDataString($here.ProviderPath.Replace("\", "/")).Replace("%2F", "/").Replace("%3A", ":")
    $lead += "$esc]7;file:///$($path.TrimStart('/'))$bel"
  }

  # The prompt may show whether the last command failed: put $? back first.
  $global:LASTEXITCODE = $exit
  if ($failed) { Write-Error "failed" -ErrorAction Ignore }
  $text = ($s.Prompt.Invoke() | ForEach-Object { "$_" }) -join "`n"
  $s.LastError = if ($Global:Error.Count) { $Global:Error[0] } else { $null }
  $global:LASTEXITCODE = $exit
  "$lead$text$esc]133;B$bel"
}

if ($Global:__NvimTerm.ReadLine) {
  function Global:PSConsoleHostReadLine {
    $line = $Global:__NvimTerm.ReadLine.Invoke()
    $text = "$line"
    if ($text.Trim()) {
      $Global:__NvimTerm.Ran = $true
      [Console]::Write("$([char]27)]133;C;cmdline_url=$([Uri]::EscapeDataString($text))$([char]7)")
    }
    $text
  }
}
