#define ApplicationName "Jawafa ERP"
[Setup]
AppId={{E70B41D0-E775-4C33-8CFF-5B0F84193D53}
AppName={#ApplicationName}
AppVersion={#AppVersion}
DefaultDirName={localappdata}\Jawafa ERP
DisableDirPage=yes
DisableProgramGroupPage=yes
DisableWelcomePage=yes
DisableReadyPage=yes
DisableFinishedPage=yes
PrivilegesRequired=lowest
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
OutputBaseFilename=Jawafa-Setup
OutputDir={#ReleaseDir}
Compression=lzma2
SolidCompression=yes
WizardStyle=modern
CloseApplications=yes

[Files]
Source: "{#LauncherDir}\JawafaLauncher.exe"; DestDir: "{app}"; Flags: ignoreversion
Source: "{#AppDir}\*"; DestDir: "{app}\versions\{#AppVersion}"; Flags: ignoreversion recursesubdirs createallsubdirs

[Icons]
Name: "{autoprograms}\Jawafa ERP"; Filename: "{app}\JawafaLauncher.exe"
Name: "{userdesktop}\Jawafa ERP"; Filename: "{app}\JawafaLauncher.exe"

[Run]
Filename: "{app}\JawafaLauncher.exe"; Flags: nowait
