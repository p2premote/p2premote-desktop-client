Unicode true
!include MUI2.nsh
!include LogicLib.nsh
!include x64.nsh
Name "p2pRemote"
OutFile "${OUTPUT}"
InstallDir "$PROGRAMFILES64\p2pRemote"
RequestExecutionLevel admin
SetCompressor /SOLID lzma
!define MUI_ABORTWARNING
!insertmacro MUI_PAGE_WELCOME
!insertmacro MUI_PAGE_DIRECTORY
!insertmacro MUI_PAGE_INSTFILES
!insertmacro MUI_PAGE_FINISH
!insertmacro MUI_UNPAGE_CONFIRM
!insertmacro MUI_UNPAGE_INSTFILES
!insertmacro MUI_LANGUAGE "SimpChinese"
!insertmacro MUI_LANGUAGE "English"
Var PreviousServiceStart

Section "p2pRemote"
  SetRegView 64
  SetShellVarContext all
  ReadRegDWORD $PreviousServiceStart HKLM "SYSTEM\CurrentControlSet\Services\p2premote-service" "Start"
  IfFileExists "$INSTDIR\p2premote_client.exe" 0 +3
    ExecWait '"$INSTDIR\p2premote_client.exe" --quit'
    nsExec::ExecToLog 'taskkill /IM p2premote_client.exe /F'
  IfFileExists "$INSTDIR\p2premote.exe" 0 +2
    nsExec::ExecToLog 'taskkill /IM p2premote.exe /F'
  IfFileExists "$INSTDIR\resources\p2premote-service.exe" 0 +2
    ExecWait '"$INSTDIR\resources\p2premote-service.exe" --scm stop'
  IfFileExists "$INSTDIR\p2premote-service.exe" 0 +2
    ExecWait '"$INSTDIR\p2premote-service.exe" --scm stop'
  SetOutPath "$INSTDIR"
  File /r "${BUNDLE}\*"
  Delete "$INSTDIR\p2premote_client.exe"
  Delete "$INSTDIR\p2premote-service.exe"
  SetOutPath "$INSTDIR\resources"
  File /oname=RustDeskTiny-install.exe "${ENGINE_INSTALLER}"
  ExecWait '"$INSTDIR\resources\p2premote-service.exe" --scm setup "$INSTDIR\resources\p2premote-service.exe"' $0
  ${If} $0 != 0
    Abort "p2pRemote service setup failed ($0)"
  ${EndIf}
  ${If} $PreviousServiceStart == 4
    ExecWait '"$INSTDIR\resources\p2premote-service.exe" --scm disable' $0
  ${EndIf}
  nsExec::ExecToLog 'netsh advfirewall firewall delete rule name="p2pRemote WGVPN Health"'
  nsExec::ExecToLog 'netsh advfirewall firewall add rule name="p2pRemote WGVPN Health" dir=in action=allow protocol=TCP localport=41119,48082 remoteip=100.64.0.0/10 program="$INSTDIR\resources\p2premote-service.exe" profile=any'
  nsExec::ExecToLog 'netsh advfirewall firewall delete rule name="p2pRemote WGVPN Speed Test"'
  nsExec::ExecToLog 'netsh advfirewall firewall add rule name="p2pRemote WGVPN Speed Test" dir=in action=allow protocol=TCP localport=48084 remoteip=100.64.0.0/10 program="$INSTDIR\resources\p2premote-service.exe" profile=any'
  nsExec::ExecToLog 'sc.exe stop "${REPLACED_ENGINE}"'
  nsExec::ExecToLog 'sc.exe delete "${REPLACED_ENGINE}"'
  nsExec::ExecToLog 'taskkill /IM ${REPLACED_ENGINE}.exe /F'
  Delete "$INSTDIR\RustDeskTiny\${REPLACED_ENGINE}.exe"
  ExecWait '"$INSTDIR\resources\RustDeskTiny-install.exe" --silent-install --install-dir "$INSTDIR\RustDeskTiny"' $0
  ${If} $0 != 0
    Abort "RustDeskTiny installation failed ($0)"
  ${EndIf}
  SetOutPath "$INSTDIR"
  CreateShortcut "$SMPROGRAMS\p2pRemote.lnk" "$INSTDIR\p2premote.exe"
  CreateShortcut "$DESKTOP\p2pRemote.lnk" "$INSTDIR\p2premote.exe"
  ReadRegStr $0 HKCU "Software\Microsoft\Windows\CurrentVersion\Run" "p2premote"
  ${If} $0 != ""
    WriteRegStr HKCU "Software\Microsoft\Windows\CurrentVersion\Run" "p2premote" '"$INSTDIR\p2premote.exe"'
  ${EndIf}
  DeleteRegValue HKCU "Software\Microsoft\Windows\CurrentVersion\Run" "p2premote-notifier"
  WriteUninstaller "$INSTDIR\uninstall-flutter.exe"
  WriteRegStr HKLM "Software\Microsoft\Windows\CurrentVersion\Uninstall\p2pRemote" "DisplayName" "p2pRemote"
  WriteRegStr HKLM "Software\Microsoft\Windows\CurrentVersion\Uninstall\p2pRemote" "DisplayVersion" "${VERSION}"
  WriteRegStr HKLM "Software\Microsoft\Windows\CurrentVersion\Uninstall\p2pRemote" "UninstallString" '"$INSTDIR\uninstall-flutter.exe"'
  WriteRegStr HKLM "Software\Microsoft\Windows\CurrentVersion\Uninstall\p2pRemote" "InstallLocation" "$INSTDIR"
SectionEnd

Section "Uninstall"
  SetRegView 64
  SetShellVarContext all
  ExecWait '"$INSTDIR\p2premote.exe" --quit'
  nsExec::ExecToLog 'taskkill /IM p2premote.exe /F'
  ExecWait '"$INSTDIR\resources\p2premote-service.exe" --scm stop'
  ExecWait '"$INSTDIR\resources\p2premote-service.exe" --scm uninstall'
  nsExec::ExecToLog 'netsh advfirewall firewall delete rule name="p2pRemote WGVPN Health"'
  nsExec::ExecToLog 'netsh advfirewall firewall delete rule name="p2pRemote WGVPN Speed Test"'
  Delete "$SMPROGRAMS\p2pRemote.lnk"
  Delete "$DESKTOP\p2pRemote.lnk"
  DeleteRegValue HKCU "Software\Microsoft\Windows\CurrentVersion\Run" "p2premote"
  DeleteRegValue HKCU "Software\Microsoft\Windows\CurrentVersion\Run" "p2premote-notifier"
  DeleteRegKey HKLM "Software\Microsoft\Windows\CurrentVersion\Uninstall\p2pRemote"
  Delete "$INSTDIR\p2premote.exe"
  Delete "$INSTDIR\resources\p2premote-service.exe"
  Delete "$INSTDIR\resources\p2premote-cli.exe"
  Delete "$INSTDIR\resources\p2premote-wg.dll"
  Delete "$INSTDIR\resources\wintun.dll"
  Delete "$INSTDIR\resources\.p2premote_default.json"
  RMDir /r "$INSTDIR\resources\web"
  Delete "$INSTDIR\p2premote_flutter.dll"
  Delete "$INSTDIR\p2premote-wg.dll"
  Delete "$INSTDIR\wintun.dll"
  Delete "$INSTDIR\msvcp140*.dll"
  Delete "$INSTDIR\vcruntime140*.dll"
  Delete "$INSTDIR\concrt140.dll"
  Delete "$INSTDIR\ucrtbase.dll"
  Delete "$INSTDIR\api-ms-win-crt-*.dll"
  Delete "$INSTDIR\flutter_windows.dll"
  Delete "$INSTDIR\data\icudtl.dat"
  RMDir /r "$INSTDIR\data\flutter_assets"
  Delete "$INSTDIR\resources\RustDeskTiny-install.exe"
  Delete "$INSTDIR\uninstall-flutter.exe"
SectionEnd
