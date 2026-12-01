param([Parameter(Mandatory=$true)][ValidateSet('share','inspect','junction','hardlink')][string]$Mode,
      [Parameter(Mandatory=$true)][string]$Path, [string]$Target)
$ErrorActionPreference='Stop'
# A test launched from PowerShell 7 can inherit incompatible module paths into
# Windows PowerShell 5. Use only the modules shipped with this child process.
$env:PSModulePath=Join-Path $PSHOME 'Modules'
if($Mode -eq 'share') {
  $acl=[Security.AccessControl.DirectorySecurity]::new()
  $acl.SetAccessRuleProtection($true,$false)
  $owner=[Security.Principal.WindowsIdentity]::GetCurrent().User
  $inherit=[Security.AccessControl.InheritanceFlags]::ContainerInherit -bor [Security.AccessControl.InheritanceFlags]::ObjectInherit
  foreach($entry in @(@($owner,[Security.AccessControl.FileSystemRights]::FullControl),@([Security.Principal.SecurityIdentifier]::new('S-1-1-0'),[Security.AccessControl.FileSystemRights]::ReadAndExecute))) {
    $acl.AddAccessRule([Security.AccessControl.FileSystemAccessRule]::new($entry[0],$entry[1],$inherit,[Security.AccessControl.PropagationFlags]::None,[Security.AccessControl.AccessControlType]::Allow))
  }
  Set-Acl -LiteralPath $Path -AclObject $acl
} elseif($Mode -eq 'hardlink') {
  New-Item -ItemType HardLink -Path $Path -Target $Target | Out-Null
  return
} elseif($Mode -eq 'junction') {
  New-Item -ItemType Junction -Path $Path -Target $Target | Out-Null
  return
}
Add-Type -Path (Join-Path $PSScriptRoot 'windows_acl.cs')
$acl=Get-Acl -LiteralPath $Path
[ordered]@{sddl=$acl.Sddl;owner=$acl.Owner;protected=$acl.AreAccessRulesProtected;outsider=[WindowsAclAudit]::ReadCheck($acl.GetSecurityDescriptorBinaryForm())} | ConvertTo-Json -Compress
