; Inno Setup script for the Windows installer (PlasmaCutCam-Setup-<version>.exe).
; Built by scripts\build_windows.ps1 -Installer, which passes the defines below; to run it by hand:
;   ISCC.exe /DAppVersion=1.0 /DSourceDir=build\PlasmaCutCam-win /DIconFile=PlasmaCutCam.ico scripts\PlasmaCutCam.iss
; Plain ASCII on purpose (Inno Setup reads files without a BOM as ANSI).

#ifndef AppVersion
  #define AppVersion "1.0"
#endif
#ifndef SourceDir
  #define SourceDir "..\build\PlasmaCutCam-win"
#endif
#ifndef OutputDir
  #define OutputDir "..\build"
#endif

[Setup]
; The AppId identifies the app to Windows for upgrades and uninstall: never change it.
AppId={{22098D62-F2D1-465B-B32B-22CCF1CE61F9}
AppName=PlasmaCutCam
AppVersion={#AppVersion}
AppVerName=PlasmaCutCam {#AppVersion}
VersionInfoVersion={#AppVersion}
VersionInfoDescription=PlasmaCutCam Setup
; "Just for me" by default (no admin needed, installs to %LOCALAPPDATA%\Programs); the first page
; offers "for all users" (Program Files, needs admin).
PrivilegesRequired=lowest
PrivilegesRequiredOverridesAllowed=dialog commandline
DefaultDirName={autopf}\PlasmaCutCam
DisableProgramGroupPage=yes
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
MinVersion=10.0
OutputDir={#OutputDir}
OutputBaseFilename=PlasmaCutCam-Setup-{#AppVersion}
#ifdef IconFile
SetupIconFile={#IconFile}
#endif
UninstallDisplayIcon={app}\PlasmaCutCam.exe
UninstallDisplayName=PlasmaCutCam
WizardStyle=modern
Compression=lzma2/max
SolidCompression=yes
ChangesAssociations=yes

[Languages]
Name: "english"; MessagesFile: "compiler:Default.isl"

[Tasks]
Name: "desktopicon"; Description: "{cm:CreateDesktopIcon}"; GroupDescription: "{cm:AdditionalIcons}"; Flags: unchecked
Name: "assocjob"; Description: "Open PlasmaCutCam jobs (.pcc) with PlasmaCutCam"; GroupDescription: "Files:"
Name: "assocdrawings"; Description: "Add PlasmaCutCam to ""Open with"" for DXF and SVG drawings"; GroupDescription: "Files:"

[Files]
Source: "{#SourceDir}\*"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs createallsubdirs

[Icons]
Name: "{autoprograms}\PlasmaCutCam"; Filename: "{app}\PlasmaCutCam.exe"; Comment: "CAM for CNC plasma tables"
Name: "{autodesktop}\PlasmaCutCam"; Filename: "{app}\PlasmaCutCam.exe"; Comment: "CAM for CNC plasma tables"; Tasks: desktopicon

[Registry]
; How the app is named and what it opens, for "Open with" (the exe's own description is long).
Root: HKA; Subkey: "Software\Classes\Applications\PlasmaCutCam.exe"; ValueType: string; ValueName: "FriendlyAppName"; ValueData: "PlasmaCutCam"; Flags: uninsdeletekey
Root: HKA; Subkey: "Software\Classes\Applications\PlasmaCutCam.exe\shell\open\command"; ValueType: string; ValueName: ""; ValueData: """{app}\PlasmaCutCam.exe"" ""%1"""
Root: HKA; Subkey: "Software\Classes\Applications\PlasmaCutCam.exe\SupportedTypes"; ValueType: string; ValueName: ".pcc"; ValueData: ""
Root: HKA; Subkey: "Software\Classes\Applications\PlasmaCutCam.exe\SupportedTypes"; ValueType: string; ValueName: ".dxf"; ValueData: ""
Root: HKA; Subkey: "Software\Classes\Applications\PlasmaCutCam.exe\SupportedTypes"; ValueType: string; ValueName: ".svg"; ValueData: ""

; .pcc jobs are PlasmaCutCam's own files: open them with it, with its icon.
Root: HKA; Subkey: "Software\Classes\PlasmaCutCam.Job"; ValueType: string; ValueName: ""; ValueData: "PlasmaCutCam Job"; Flags: uninsdeletekey; Tasks: assocjob
Root: HKA; Subkey: "Software\Classes\PlasmaCutCam.Job\DefaultIcon"; ValueType: string; ValueName: ""; ValueData: "{app}\PlasmaCutCam.exe,0"; Tasks: assocjob
Root: HKA; Subkey: "Software\Classes\PlasmaCutCam.Job\shell\open\command"; ValueType: string; ValueName: ""; ValueData: """{app}\PlasmaCutCam.exe"" ""%1"""; Tasks: assocjob
Root: HKA; Subkey: "Software\Classes\.pcc"; ValueType: string; ValueName: ""; ValueData: "PlasmaCutCam.Job"; Flags: uninsdeletevalue uninsdeletekeyifempty; Tasks: assocjob
Root: HKA; Subkey: "Software\Classes\.pcc\OpenWithProgids"; ValueType: string; ValueName: "PlasmaCutCam.Job"; ValueData: ""; Flags: uninsdeletevalue uninsdeletekeyifempty; Tasks: assocjob

; DXF and SVG: only listed under "Open with"; whatever opens them now stays the default.
Root: HKA; Subkey: "Software\Classes\PlasmaCutCam.Drawing"; ValueType: string; ValueName: ""; ValueData: "Drawing"; Flags: uninsdeletekey; Tasks: assocdrawings
Root: HKA; Subkey: "Software\Classes\PlasmaCutCam.Drawing\shell\open\command"; ValueType: string; ValueName: ""; ValueData: """{app}\PlasmaCutCam.exe"" ""%1"""; Tasks: assocdrawings
Root: HKA; Subkey: "Software\Classes\.dxf\OpenWithProgids"; ValueType: string; ValueName: "PlasmaCutCam.Drawing"; ValueData: ""; Flags: uninsdeletevalue uninsdeletekeyifempty; Tasks: assocdrawings
Root: HKA; Subkey: "Software\Classes\.svg\OpenWithProgids"; ValueType: string; ValueName: "PlasmaCutCam.Drawing"; ValueData: ""; Flags: uninsdeletevalue uninsdeletekeyifempty; Tasks: assocdrawings

[Run]
Filename: "{app}\PlasmaCutCam.exe"; Description: "{cm:LaunchProgram,PlasmaCutCam}"; Flags: nowait postinstall skipifsilent

; Settings, recent files and custom posts in %LOCALAPPDATA%\PlasmaCutCam are the user's: uninstall leaves them.
