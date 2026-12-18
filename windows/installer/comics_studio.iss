; COMICS STUDIO — Windows installer (Inno Setup 6).
; Built by GitHub Actions (.github/workflows/build-android.yml, job "windows"):
;   iscc /DAppVersion=7.1.0 /DSourceDir=<release bundle> /DOutputDir=<dir> comics_studio.iss
; Produces "COMICS STUDIO Setup.exe": installs to Program Files, adds Start
; Menu and desktop shortcuts and an uninstaller (Settings > Apps). Projects
; are stored in Documents\comics_studio and are kept on uninstall.

#ifndef AppVersion
  #define AppVersion "1.0.0"
#endif
#ifndef SourceDir
  #define SourceDir "..\..\build\windows\x64\runner\Release"
#endif
#ifndef OutputDir
  #define OutputDir "..\..\build\installer"
#endif

#define AppName "COMICS STUDIO"
#define AppExe "comics_studio.exe"

[Setup]
AppId={{8F3C6A52-2D1E-4C1B-9B9E-3C5A7E0C1D24}
AppName={#AppName}
AppVersion={#AppVersion}
AppVerName={#AppName} {#AppVersion}
AppPublisher=COMICS STUDIO
VersionInfoVersion={#AppVersion}
VersionInfoProductName={#AppName}
VersionInfoDescription={#AppName} Setup
DefaultDirName={autopf}\{#AppName}
DefaultGroupName={#AppName}
DisableProgramGroupPage=yes
UninstallDisplayIcon={app}\{#AppExe}
UninstallDisplayName={#AppName}
SetupIconFile=..\runner\resources\app_icon.ico
OutputDir={#OutputDir}
OutputBaseFilename=COMICS STUDIO Setup
Compression=lzma2/max
SolidCompression=yes
WizardStyle=modern
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
MinVersion=10.0.17763
PrivilegesRequired=admin
CloseApplications=yes
RestartApplications=no

[Languages]
Name: "english"; MessagesFile: "compiler:Default.isl"

[Tasks]
Name: "desktopicon"; Description: "{cm:CreateDesktopIcon}"; GroupDescription: "{cm:AdditionalIcons}"
Name: "ocr"; Description: "Install the English text recognition of Windows if it is missing (needed to read English comics; downloads a few MB)"; GroupDescription: "Windows components:"

[Files]
Source: "{#SourceDir}\*"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs createallsubdirs

[Icons]
Name: "{autoprograms}\{#AppName}"; Filename: "{app}\{#AppExe}"; WorkingDir: "{app}"
Name: "{autodesktop}\{#AppName}"; Filename: "{app}\{#AppExe}"; WorkingDir: "{app}"; Tasks: desktopicon

[Run]
; Windows OCR needs the English recognizer. English Windows has it; other
; languages (e.g. Arabic Windows) may not. Adds it only when missing.
Filename: "powershell.exe"; \
  Parameters: "-NoProfile -ExecutionPolicy Bypass -Command ""$c = Get-WindowsCapability -Online | Where-Object {{ $_.Name -like 'Language.OCR~~~en-US*' }; if ($c -and $c.State -ne 'Installed') {{ Add-WindowsCapability -Online -Name $c.Name | Out-Null }"""; \
  StatusMsg: "Adding English text recognition (Windows OCR)..."; \
  Flags: runhidden waituntilterminated; Tasks: ocr
Filename: "{app}\{#AppExe}"; Description: "{cm:LaunchProgram,{#AppName}}"; Flags: nowait postinstall skipifsilent
