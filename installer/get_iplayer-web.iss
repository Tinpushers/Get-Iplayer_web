; Inno Setup script for get_iplayer Web
; Build:  iscc /DAppVersion=1.0.0 installer\get_iplayer-web.iss

#ifndef AppVersion
  #define AppVersion "0.0.0-dev"
#endif
#define AppName "get_iplayer Web"
#define AppPublisher "get_iplayer Web contributors"
#ifndef RepoURL
  #define RepoURL "https://github.com/get_iplayer-web/get_iplayer-web"
#endif
#define AppURL RepoURL
#define GetIplayerURL "https://github.com/get-iplayer/get_iplayer/releases/latest"

[Setup]
AppId={{6B4E1F7A-3C1D-4E8B-9A57-2F9C0D7E5B31}
AppName={#AppName}
AppVersion={#AppVersion}
AppVerName={#AppName} {#AppVersion}
AppPublisher={#AppPublisher}
AppPublisherURL={#AppURL}
AppSupportURL={#AppURL}/issues
DefaultDirName={autopf}\get_iplayer Web
DefaultGroupName={#AppName}
DisableProgramGroupPage=yes
PrivilegesRequired=admin
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
MinVersion=10.0
OutputDir=..\dist
OutputBaseFilename=get_iplayer-web-setup-{#AppVersion}
SetupIconFile=..\assets\icon.ico
UninstallDisplayIcon={app}\icon.ico
LicenseFile=..\LICENSE
WizardStyle=modern
Compression=lzma2
SolidCompression=yes
CloseApplications=no

[Types]
Name: "server"; Description: "Full install - this PC does the recording (needs get_iplayer)"
Name: "app"; Description: "App only - connect to get_iplayer Web on another PC"

[Components]
Name: "server"; Description: "Recording service (runs in the background, starts with Windows)"; Types: server
Name: "app"; Description: "get_iplayer Web app window and shortcuts"; Types: server app; Flags: fixed

[Tasks]
Name: "desktopicon"; Description: "Create a desktop shortcut"; GroupDescription: "Shortcuts:"

[Files]
Source: "..\src\server.ps1"; DestDir: "{app}"; Components: server; Flags: ignoreversion
Source: "..\src\www\*"; DestDir: "{app}\www"; Components: server; Flags: ignoreversion recursesubdirs
Source: "..\src\service\*"; DestDir: "{app}\service"; Components: server; Flags: ignoreversion
Source: "..\assets\icon.ico"; DestDir: "{app}"; Flags: ignoreversion
Source: "..\LICENSE"; DestDir: "{app}"; Flags: ignoreversion
Source: "..\README.md"; DestDir: "{app}"; Flags: ignoreversion

[Icons]
Name: "{group}\{#AppName}"; Filename: "{code:BrowserPath}"; Parameters: "{code:BrowserArgs}"; IconFilename: "{app}\icon.ico"; Comment: "Search, download and follow iPlayer programmes"
Name: "{autodesktop}\{#AppName}"; Filename: "{code:BrowserPath}"; Parameters: "{code:BrowserArgs}"; IconFilename: "{app}\icon.ico"; Tasks: desktopicon
Name: "{group}\Uninstall {#AppName}"; Filename: "{uninstallexe}"

[Run]
Filename: "powershell.exe"; Parameters: "-NoProfile -ExecutionPolicy Bypass -File ""{app}\service\install-service.ps1"" -AppDir ""{app}"" -OutputDir ""{code:OutputDirArg}"" -Port {code:PortArg} -GetIplayerDir ""{code:GetIplayerDir}"""; StatusMsg: "Starting the get_iplayer Web service..."; Components: server; Flags: runhidden waituntilterminated
Filename: "{code:BrowserPath}"; Parameters: "{code:BrowserArgs}"; Description: "Open get_iplayer Web now"; Flags: postinstall nowait skipifsilent runasoriginaluser

[UninstallRun]
Filename: "powershell.exe"; Parameters: "-NoProfile -ExecutionPolicy Bypass -File ""{app}\service\remove-service.ps1"""; RunOnceId: "RemoveService"; Components: server; Flags: runhidden waituntilterminated

[Code]
var
  OutDirPage: TInputDirWizardPage;
  ServerPage: TInputQueryWizardPage;
  IsUpgrade: Boolean;

function GetIplayerDir(Param: String): String;
begin
  Result := ExpandConstant('{commonpf64}\get_iplayer');
  if not FileExists(Result + '\get_iplayer.pl') then
    if FileExists(ExpandConstant('{commonpf32}\get_iplayer\get_iplayer.pl')) then
      Result := ExpandConstant('{commonpf32}\get_iplayer');
end;

function GetIplayerInstalled(): Boolean;
begin
  Result := FileExists(GetIplayerDir('') + '\get_iplayer.pl') and FileExists(GetIplayerDir('') + '\perl\bin\perl.exe');
end;

function ServerChosen(): Boolean;
begin
  Result := WizardIsComponentSelected('server');
end;

procedure InitializeWizard;
begin
  IsUpgrade := GetPreviousData('Port', '') <> '';

  OutDirPage := CreateInputDirPage(wpSelectComponents,
    'Where should recordings be saved?',
    'Each programme gets its own folder inside the folder you choose.',
    'Pick the folder your media server (e.g. Jellyfin or Plex) reads TV shows from. You can change this later in the app''s settings.',
    False, '');
  OutDirPage.Add('');
  OutDirPage.Values[0] := GetPreviousData('OutputDir', ExpandConstant('{%USERPROFILE}\Videos\iPlayer'));

  ServerPage := CreateInputQueryPage(OutDirPage.ID,
    'Connection',
    'How the app reaches the recording service.',
    'For an app-only install, enter the name or IP address of the PC running the recording service. The port is normally 8190.');
  ServerPage.Add('Server name or IP address:', False);
  ServerPage.Add('Port:', False);
  ServerPage.Values[0] := GetPreviousData('Server', 'localhost');
  ServerPage.Values[1] := GetPreviousData('Port', '8190');
end;

procedure RegisterPreviousData(PreviousDataKey: Integer);
begin
  SetPreviousData(PreviousDataKey, 'OutputDir', OutDirPage.Values[0]);
  SetPreviousData(PreviousDataKey, 'Server', ServerPage.Values[0]);
  SetPreviousData(PreviousDataKey, 'Port', ServerPage.Values[1]);
end;

function ShouldSkipPage(PageID: Integer): Boolean;
begin
  Result := False;
  { on upgrade keep the existing folder (it may have been changed in the app's settings) }
  if (PageID = OutDirPage.ID) then
    Result := (not ServerChosen()) or IsUpgrade;
end;

procedure CurPageChanged(CurPageID: Integer);
begin
  if CurPageID = ServerPage.ID then
  begin
    if ServerChosen() then
    begin
      ServerPage.Values[0] := 'localhost';
      ServerPage.Edits[0].Enabled := False;
      ServerPage.PromptLabels[0].Enabled := False;
    end else begin
      ServerPage.Edits[0].Enabled := True;
      ServerPage.PromptLabels[0].Enabled := True;
      if ServerPage.Values[0] = 'localhost' then ServerPage.Values[0] := '';
    end;
  end;
end;

function NextButtonClick(CurPageID: Integer): Boolean;
var
  ErrorCode, P: Integer;
begin
  Result := True;
  if (CurPageID = wpSelectComponents) and ServerChosen() and (not GetIplayerInstalled()) then
  begin
    if MsgBox('get_iplayer is not installed on this PC.' + #13#10#13#10 +
              'get_iplayer Web uses get_iplayer to do the downloading. Install get_iplayer first (the Windows x64 setup), then run this installer again.' + #13#10#13#10 +
              'Open the get_iplayer download page now?', mbConfirmation, MB_YESNO) = IDYES then
      ShellExec('open', '{#GetIplayerURL}', '', '', SW_SHOWNORMAL, ewNoWait, ErrorCode);
    Result := False;
  end;
  if CurPageID = ServerPage.ID then
  begin
    P := StrToIntDef(Trim(ServerPage.Values[1]), 0);
    if (P < 1024) or (P > 65535) then
    begin
      MsgBox('Please enter a port number between 1024 and 65535 (normally 8190).', mbError, MB_OK);
      Result := False;
    end
    else if Trim(ServerPage.Values[0]) = '' then
    begin
      MsgBox('Please enter the name or IP address of the PC running get_iplayer Web.', mbError, MB_OK);
      Result := False;
    end;
  end;
end;

function OutputDirArg(Param: String): String;
begin
  { no trailing backslash: it would escape the closing quote on the command line }
  Result := RemoveBackslash(OutDirPage.Values[0]);
end;

function PortArg(Param: String): String;
begin
  Result := IntToStr(StrToIntDef(Trim(ServerPage.Values[1]), 8190));
end;

function AppUrl(): String;
begin
  Result := 'http://' + Trim(ServerPage.Values[0]) + ':' + PortArg('') + '/';
end;

function BrowserPath(Param: String): String;
begin
  Result := ExpandConstant('{commonpf32}\Microsoft\Edge\Application\msedge.exe');
  if not FileExists(Result) then
    Result := ExpandConstant('{commonpf64}\Microsoft\Edge\Application\msedge.exe');
  if not FileExists(Result) then
    Result := ExpandConstant('{win}\explorer.exe');
end;

function BrowserArgs(Param: String): String;
begin
  if Pos('msedge.exe', Lowercase(BrowserPath(''))) > 0 then
    Result := '--app=' + AppUrl() + ' --window-size=1240,880'
  else
    Result := AppUrl();
end;

procedure CurUninstallStepChanged(CurUninstallStep: TUninstallStep);
begin
  if (CurUninstallStep = usPostUninstall) and DirExists(ExpandConstant('{commonappdata}\get_iplayer-web')) then
    if MsgBox('Also delete get_iplayer Web''s settings, followed series and download history?' + #13#10 +
              '(Your recordings are not affected either way.)', mbConfirmation, MB_YESNO or MB_DEFBUTTON2) = IDYES then
      DelTree(ExpandConstant('{commonappdata}\get_iplayer-web'), True, True, True);
end;
