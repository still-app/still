param(
  [ValidateSet('share','inspect','junction','hardlink')][string]$Mode,
  [string]$Path,
  [string]$Target,
  [switch]$Batch,
  [int]$BatchPort = 0
)
$ErrorActionPreference='Stop'
# A test launched from PowerShell 7 can inherit incompatible module paths into
# Windows PowerShell 5. Use only the modules shipped with this child process.
$env:PSModulePath=Join-Path $PSHOME 'Modules'
[Console]::InputEncoding = [Text.UTF8Encoding]::new($false)
[Console]::OutputEncoding = [Text.UTF8Encoding]::new($false)

function Initialize-WindowsAclType {
  if ([System.Management.Automation.PSTypeName]'WindowsAclAudit'.Type) { return }
  $csPath = Join-Path $PSScriptRoot 'windows_acl.cs'
  $sha = [System.Security.Cryptography.SHA256]::Create()
  try {
    $bytes = [System.IO.File]::ReadAllBytes($csPath)
    $hashBytes = $sha.ComputeHash($bytes)
    $hashHex = ([System.BitConverter]::ToString($hashBytes)).Replace('-', '').ToLowerInvariant()
  } finally {
    $sha.Dispose()
  }
  $cacheDir = if ($env:TEMP) { $env:TEMP } else { [System.IO.Path]::GetTempPath() }
  $cacheDll = Join-Path $cacheDir ("still-windows-acl-" + $hashHex.Substring(0, 16) + ".dll")
  if (-not (Test-Path -LiteralPath $cacheDll)) {
    $tempDll = Join-Path $cacheDir ("still-windows-acl-" + [Guid]::NewGuid().ToString('N') + ".dll")
    try {
      Add-Type -Path $csPath -OutputAssembly $tempDll
      try {
        Move-Item -LiteralPath $tempDll -Destination $cacheDll -ErrorAction Stop
      } catch {
        if (-not (Test-Path -LiteralPath $cacheDll)) { throw }
      }
    } finally {
      if (Test-Path -LiteralPath $tempDll) {
        Remove-Item -LiteralPath $tempDll -Force -ErrorAction SilentlyContinue
      }
    }
  }
  try {
    [void][System.Reflection.Assembly]::LoadFrom($cacheDll)
  } catch {
    Add-Type -Path $csPath
  }
}

function Invoke-AclOp([string]$OpMode, [string]$OpPath, [string]$OpTarget) {
  if ($OpMode -eq 'share') {
    $acl=[Security.AccessControl.DirectorySecurity]::new()
    $acl.SetAccessRuleProtection($true,$false)
    $owner=[Security.Principal.WindowsIdentity]::GetCurrent().User
    $inherit=[Security.AccessControl.InheritanceFlags]::ContainerInherit -bor [Security.AccessControl.InheritanceFlags]::ObjectInherit
    foreach($entry in @(@($owner,[Security.AccessControl.FileSystemRights]::FullControl),@([Security.Principal.SecurityIdentifier]::new('S-1-1-0'),[Security.AccessControl.FileSystemRights]::ReadAndExecute))) {
      $acl.AddAccessRule([Security.AccessControl.FileSystemAccessRule]::new($entry[0],$entry[1],$inherit,[Security.AccessControl.PropagationFlags]::None,[Security.AccessControl.AccessControlType]::Allow))
    }
    [System.IO.Directory]::SetAccessControl($OpPath, $acl)
  } elseif ($OpMode -eq 'hardlink') {
    New-Item -ItemType HardLink -Path $OpPath -Target $OpTarget | Out-Null
    return $null
  } elseif ($OpMode -eq 'junction') {
    New-Item -ItemType Junction -Path $OpPath -Target $OpTarget | Out-Null
    return $null
  }
  Initialize-WindowsAclType
  $acl=Get-Acl -LiteralPath $OpPath
  return ([ordered]@{sddl=$acl.Sddl;owner=$acl.Owner;protected=$acl.AreAccessRulesProtected;outsider=[WindowsAclAudit]::ReadCheck($acl.GetSecurityDescriptorBinaryForm())} | ConvertTo-Json -Compress)
}

if ($BatchPort -gt 0) {
  Initialize-WindowsAclType
  $client = [System.Net.Sockets.TcpClient]::new('127.0.0.1', $BatchPort)
  try {
    $stream = $client.GetStream()
    $utf8 = [Text.UTF8Encoding]::new($false)
    $reader = [System.IO.StreamReader]::new($stream, $utf8)
    $writer = [System.IO.StreamWriter]::new($stream, $utf8)
    $writer.AutoFlush = $true
    while ($null -ne ($line = $reader.ReadLine())) {
      if ([string]::IsNullOrWhiteSpace($line)) { continue }
      $req = $line | ConvertFrom-Json
      $opTarget = if ($req.PSObject.Properties['target'] -and $null -ne $req.target) { [string]$req.target } else { '' }
      $res = Invoke-AclOp -OpMode ([string]$req.mode) -OpPath ([string]$req.path) -OpTarget $opTarget
      if ($null -eq $res) { $res = '{}' }
      $writer.WriteLine($res)
    }
  } finally {
    $client.Dispose()
  }
} elseif ($Batch) {
  Initialize-WindowsAclType
  while ($null -ne ($line = [Console]::In.ReadLine())) {
    if ([string]::IsNullOrWhiteSpace($line)) { continue }
    $req = $line | ConvertFrom-Json
    $opTarget = if ($req.PSObject.Properties['target'] -and $null -ne $req.target) { [string]$req.target } else { '' }
    $res = Invoke-AclOp -OpMode ([string]$req.mode) -OpPath ([string]$req.path) -OpTarget $opTarget
    if ($null -eq $res) { $res = '{}' }
    [Console]::Out.WriteLine($res)
    [Console]::Out.Flush()
  }
} else {
  if (-not $Mode -or -not $Path) {
    throw 'Both -Mode and -Path are required when -Batch is not specified.'
  }
  $res = Invoke-AclOp -OpMode $Mode -OpPath $Path -OpTarget $Target
  if ($null -ne $res) {
    Write-Output $res
  }
}
