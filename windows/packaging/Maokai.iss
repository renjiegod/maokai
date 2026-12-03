#ifndef AppVersion
  #define AppVersion "0.10.0"
#endif

[Setup]
AppId={{49E83649-7FB8-44C7-B7C7-4BDB8DA26B91}
AppName=Maokai
AppVersion={#AppVersion}
DefaultDirName={localappdata}\Programs\Maokai
DefaultGroupName=Maokai
PrivilegesRequired=lowest
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
CloseApplications=yes
Uninstallable=not IsPortableUpdate
CreateUninstallRegKey=not IsPortableUpdate
OutputDir=..\..\build\windows\installer
OutputBaseFilename=Maokai-Windows-x64-Setup
SetupIconFile=..\runner\resources\app_icon.ico
Compression=lzma2
SolidCompression=yes

[Files]
Source: "..\..\build\windows\x64\runner\Release\*"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs createallsubdirs

[Icons]
Name: "{group}\Maokai"; Filename: "{app}\maokai.exe"; Check: not IsPortableUpdate

[Run]
Filename: "{app}\maokai.exe"; Description: "Launch Maokai"; Flags: nowait postinstall skipifsilent

[Code]
function IsPortableUpdate: Boolean;
begin
  Result := ExpandConstant('{param:PORTABLEUPDATE|0}') = '1';
end;
