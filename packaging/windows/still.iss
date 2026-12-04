; Inno Setup commercial installer script for Still Desktop (Windows x64)
; Build via:
;   ISCC.exe /DStillVersion=0.1.1 /DStillSourceDir="path\to\staged\bundle" /DStillOutputDir="path\to\out" packaging\windows\still.iss

#ifndef StillVersion
  #define StillVersion "0.1.1"
#endif
#ifndef StillSourceDir
  #define StillSourceDir "..\..\apps\wallpaper-flutter\build\windows\x64\runner\Release"
#endif
#ifndef StillOutputDir
  #define StillOutputDir "..\..\dist"
#endif
#ifndef StillOutputBaseFilename
  #define StillOutputBaseFilename "Still-" + StillVersion + "-windows-x64-setup"
#endif

[Setup]
AppId={{8C7C4E6F-9B61-4E53-A19E-7C1D4B3B91A2}
AppName=Still
AppVersion={#StillVersion}
AppVerName=Still {#StillVersion}
AppPublisher=Numolen
AppPublisherURL=https://still.numolen.com/
AppSupportURL=https://still.numolen.com/docs
AppUpdatesURL=https://still.numolen.com/download
DefaultDirName={autopf}\Still
DefaultGroupName=Still
AllowNoIcons=yes
LicenseFile=..\..\LICENSE
OutputDir={#StillOutputDir}
OutputBaseFilename={#StillOutputBaseFilename}
SetupIconFile=..\..\apps\wallpaper-flutter\windows\runner\resources\app_icon.ico
UninstallDisplayIcon={app}\still_desktop.exe
Compression=lzma2/ultra64
SolidCompression=yes
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
PrivilegesRequired=lowest
PrivilegesRequiredOverridesAllowed=dialog
WizardStyle=modern
CloseApplications=yes
RestartApplications=yes
MinVersion=10.0.17763

[Languages]
Name: "english"; MessagesFile: "compiler:Default.isl"

[Tasks]
Name: "desktopicon"; Description: "{cm:CreateDesktopIcon}"; GroupDescription: "{cm:AdditionalIcons}"; Flags: unchecked

[Files]
; Stage from a clean prepared bundle directory (never contains StillData/ user profile).
Source: "{#StillSourceDir}\still_desktop.exe"; DestDir: "{app}"; Flags: ignoreversion
Source: "{#StillSourceDir}\still_daemon.exe"; DestDir: "{app}"; Flags: ignoreversion skipifsourcedoesntexist
Source: ".still-installed"; DestDir: "{app}"; Flags: ignoreversion
Source: "{#StillSourceDir}\*.dll"; DestDir: "{app}"; Flags: ignoreversion
Source: "{#StillSourceDir}\data\*"; DestDir: "{app}\data"; Flags: ignoreversion recursesubdirs createallsubdirs
Source: "{#StillSourceDir}\LICENSE"; DestDir: "{app}"; Flags: ignoreversion
Source: "{#StillSourceDir}\THIRD_PARTY_NOTICES.txt"; DestDir: "{app}"; Flags: ignoreversion
Source: "{#StillSourceDir}\plugin-packages\*"; DestDir: "{app}\plugin-packages"; Flags: ignoreversion recursesubdirs createallsubdirs skipifsourcedoesntexist

[Icons]
Name: "{autoprograms}\Still"; Filename: "{app}\still_desktop.exe"; Parameters: "--storage-mode=installed"
Name: "{autodesktop}\Still"; Filename: "{app}\still_desktop.exe"; Parameters: "--storage-mode=installed"; Tasks: desktopicon

[Run]
Filename: "{app}\still_desktop.exe"; Parameters: "--storage-mode=installed"; Description: "{cm:LaunchProgram,Still}"; Flags: nowait postinstall skipifsilent

[UninstallDelete]
; Never delete user data in %LOCALAPPDATA%\Still or portable StillData folders.
Type: dirifempty; Name: "{app}\data"
Type: dirifempty; Name: "{app}\plugin-packages"
Type: dirifempty; Name: "{app}"
