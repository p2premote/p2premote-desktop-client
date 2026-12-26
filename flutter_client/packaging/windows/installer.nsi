Unicode true
SetCompressor /SOLID lzma

; Standalone NSIS installer for p2pRemote.
;
; flutter_client/build-installer.ps1 compiles this script and passes the
; per-build values (version, output, compiled bundle, generated file lists).
; The per-machine layout, maintenance page and uninstaller structure follow
; the NSIS installer template published by Tauri (MIT OR Apache-2.0).

; Values supplied by the build script.
!macro RequireDefine name
  !ifdef ${name}
  !else
    !error "${name} must be defined; build with flutter_client/build-installer.ps1"
  !endif
!macroend
!insertmacro RequireDefine VERSION
!insertmacro RequireDefine VERSIONWITHBUILD
!insertmacro RequireDefine MAINBINARYSRCPATH
!insertmacro RequireDefine OUTFILE
!insertmacro RequireDefine INSTALLERICON
!insertmacro RequireDefine ESTIMATEDSIZE
!insertmacro RequireDefine GENERATED

; Product identity. The uninstall registry key and the default install
; directory are shared with every earlier release, so upgrades from the
; WebView-based GUI land on the existing installation.
!define MANUFACTURER "p2premote"
!define PRODUCTNAME "p2pRemote"
!define MAINBINARYNAME "p2premote"
!define BUNDLEID "top.p2premote.client"
!define UNINSTKEY "Software\Microsoft\Windows\CurrentVersion\Uninstall\${PRODUCTNAME}"
!define MANUPRODUCTKEY "Software\${MANUFACTURER}\${PRODUCTNAME}"

!include MUI2.nsh
!include FileFunc.nsh
!include x64.nsh
!include "Win\COM.nsh"
!include "Win\Propkey.nsh"
!include "UserSession.nsh"

Name "${PRODUCTNAME}"
BrandingText ""
OutFile "${OUTFILE}"

VIProductVersion "${VERSIONWITHBUILD}"
VIAddVersionKey "ProductName" "${PRODUCTNAME}"
VIAddVersionKey "FileDescription" "${PRODUCTNAME} Setup"
VIAddVersionKey "CompanyName" "${MANUFACTURER}"
VIAddVersionKey "LegalCopyright" ""
VIAddVersionKey "FileVersion" "${VERSION}"
VIAddVersionKey "ProductVersion" "${VERSION}"

RequestExecutionLevel highest

!define MUI_ICON "${INSTALLERICON}"
!define MUI_ABORTWARNING

Var PassiveMode
Var ExistingInstallDir
Var ServiceWasRunning
Var UpgradeBackupDir
Var UpgradeInProgress

; ---- p2pRemote service hooks ----
; perMachine install mode runs as admin, no UAC needed.
; A manually launched upgrade uses the same visible wizard and component
; progress as a fresh install. Service- or app-triggered upgrades can continue
; to pass /S or /P and remain fully unattended.

!macro NSIS_HOOK_PREINSTALL
  nsExec::ExecToLog 'cmd /c echo PREINSTALL >> C:\Windows\Temp\p2premote-installer-trace.log'
  StrCpy $ServiceWasRunning "0"
  StrCpy $UpgradeBackupDir ""
  StrCpy $UpgradeInProgress "0"

  ; Record whether the existing service is running before stopping it so a
  ; failed in-place upgrade can restore its previous running state.
  nsExec::ExecToStack '"$SYSDIR\sc.exe" query p2premote-service'
  Pop $0
  Pop $1
  ${If} $0 = 0
    ${StrStr} $2 $1 "RUNNING"
    ${If} $2 != ""
      StrCpy $ServiceWasRunning "1"
    ${EndIf}
  ${EndIf}
  DetailPrint "Pre-install p2premote-service running state: $ServiceWasRunning"

  ; Stop existing processes before backing up and overwriting installed files.
  DetailPrint "Stopping existing p2pRemote processes..."

  ${If} ${FileExists} "$INSTDIR\resources\p2premote-service.exe"
    ExecWait '"$INSTDIR\resources\p2premote-service.exe" --scm stop' $0
    DetailPrint "p2premote-service stop exit code: $0"
  ${EndIf}

  ; Fallback cleanup. Missing processes are expected during first install.
  ; The image name also matches p2pRemote.exe, the WebView-based GUI released
  ; up to 1.14: Windows ignores letter case in file names.
  nsExec::ExecToLog 'taskkill /F /IM ${MAINBINARYNAME}.exe'
  nsExec::ExecToLog 'taskkill /F /IM p2premote-service.exe'
  nsExec::ExecToLog 'taskkill /F /IM p2premote-notifier.exe /T'

  ; Back up existing binaries and web assets in the same directory so copy or
  ; service setup failures can restore the previous installation cleanly.
  ${If} ${FileExists} "$INSTDIR\resources\p2premote-service.exe"
  ${OrIf} ${FileExists} "$INSTDIR\${MAINBINARYNAME}.exe"
    StrCpy $UpgradeBackupDir "$INSTDIR\.upgrade-backup"
    RMDir /r "$UpgradeBackupDir"
    CreateDirectory "$UpgradeBackupDir"
    CreateDirectory "$UpgradeBackupDir\resources"
    CopyFiles /SILENT /FILESONLY "$INSTDIR\*.*" "$UpgradeBackupDir"
    CopyFiles /SILENT /FILESONLY "$INSTDIR\resources\*.*" "$UpgradeBackupDir\resources"
    ${If} ${FileExists} "$INSTDIR\resources\web\*.*"
      ClearErrors
      Rename "$INSTDIR\resources\web" "$UpgradeBackupDir\resources\web"
      ${If} ${Errors}
        CreateDirectory "$UpgradeBackupDir\resources\web"
        CopyFiles /SILENT "$INSTDIR\resources\web\*.*" "$UpgradeBackupDir\resources\web"
        RMDir /r "$INSTDIR\resources\web"
      ${EndIf}
    ${EndIf}
    StrCpy $UpgradeInProgress "1"
  ${EndIf}
!macroend

!macro NSIS_HOOK_POSTINSTALL
  nsExec::ExecToLog 'cmd /c echo POSTINSTALL_BEGIN >> C:\Windows\Temp\p2premote-installer-trace.log'
  ; Allow authenticated WGVPN peers to reach the persistent TCP health endpoint.
  ; Restrict the rule to the RFC 6598 virtual network instead of exposing the port globally.
  nsExec::ExecToLog 'netsh advfirewall firewall delete rule name="p2pRemote WGVPN Health"'
  nsExec::ExecToLog 'netsh advfirewall firewall add rule name="p2pRemote WGVPN Health" dir=in action=allow protocol=TCP localport=48082 remoteip=100.64.0.0/10 program="$INSTDIR\resources\p2premote-service.exe" profile=any enable=yes'
  nsExec::ExecToLog 'netsh advfirewall firewall delete rule name="p2pRemote WGVPN Speed Test"'
  nsExec::ExecToLog 'netsh advfirewall firewall add rule name="p2pRemote WGVPN Speed Test" dir=in action=allow protocol=UDP localport=48082 remoteip=100.64.0.0/10 program="$INSTDIR\resources\p2premote-service.exe" profile=any enable=yes'
  ; Probe the persisted auto_start flag before touching the service.
  ; The uninstall phase of a reinstall deletes the HKCU Run autostart entries
  ; and the service itself, while data\config.json survives by default and only
  ; stores non-default values (the key is present only when the user enabled it).
  StrCpy $1 "unknown"
  IfFileExists "$INSTDIR\data\config.json" 0 autorun_probed
  ; Note: the trailing space is required - NSIS does not expand a $\" escape
  ; that directly precedes the closing quote of the string.
  nsExec::ExecToLog 'findstr /C:$\"\$\"auto_start\$\": true$\" $\"$INSTDIR\data\config.json$\" '
  Pop $0
  ${If} $0 = 0
    StrCpy $1 "on"
  ${Else}
    StrCpy $1 "off"
  ${EndIf}
  autorun_probed:

  ; Install + enable(AutoStart) + start + IPC Ping readiness check.
  ; Retry to survive the SCM marked-for-delete window that an uninstall phase
  ; can leave behind; pass --was-running so setup rollback restores prior state.
  StrCpy $5 ""
  ${If} $ServiceWasRunning == "1"
    StrCpy $5 " --was-running"
  ${EndIf}
  StrCpy $2 0
  scm_setup_retry:
  ExecWait '"$INSTDIR\resources\p2premote-service.exe" --scm setup "$INSTDIR\resources\p2premote-service.exe"$5' $0
    nsExec::ExecToLog 'cmd /c echo SETUP_RC_$0 >> C:\Windows\Temp\p2premote-installer-trace.log'
    ${If} $0 = 0
      Goto scm_setup_done
    ${EndIf}
    IntOp $2 $2 + 1
    ${If} $2 < 3
      Sleep 2000
      Goto scm_setup_retry
    ${EndIf}
  scm_setup_done:
  DetailPrint "p2premote-service setup exit code: $0 (attempts: $2)"
  ${If} $0 != 0
    Call RestoreUpgradeBackup
    Abort "p2pRemote services could not be installed"
  ${EndIf}

  ; Confirm the service is running and answers IPC Ping before committing the
  ; installation. Non-zero exit code aborts and restores the previous install.
  ExecWait '"$INSTDIR\resources\p2premote-service.exe" --scm start' $4
  nsExec::ExecToLog 'cmd /c echo FINAL_START_RC_$4 >> C:\Windows\Temp\p2premote-installer-trace.log'
  DetailPrint "p2premote-service final start exit code: $4"
  ${If} $4 != 0
    Call RestoreUpgradeBackup
    Abort "p2pRemote service failed to start (exit code: $4)"
  ${EndIf}

  ; Service setup and readiness succeeded: commit version metadata and discard
  ; the upgrade backup so failed upgrades never leave a mismatched DisplayVersion.
  WriteUninstaller "$INSTDIR\uninstall.exe"
  WriteRegStr SHCTX "${MANUPRODUCTKEY}" "" $INSTDIR
  WriteRegStr SHCTX "${UNINSTKEY}" "DisplayName" "${PRODUCTNAME}"
  WriteRegStr SHCTX "${UNINSTKEY}" "DisplayIcon" "$\"$INSTDIR\${MAINBINARYNAME}.exe$\""
  WriteRegStr SHCTX "${UNINSTKEY}" "DisplayVersion" "${VERSION}"
  WriteRegStr SHCTX "${UNINSTKEY}" "Publisher" "${MANUFACTURER}"
  WriteRegStr SHCTX "${UNINSTKEY}" "InstallLocation" "$\"$INSTDIR$\""
  WriteRegStr SHCTX "${UNINSTKEY}" "UninstallString" "$\"$INSTDIR\uninstall.exe$\""
  WriteRegDWORD SHCTX "${UNINSTKEY}" "NoModify" "1"
  WriteRegDWORD SHCTX "${UNINSTKEY}" "NoRepair" "1"
  WriteRegDWORD SHCTX "${UNINSTKEY}" "EstimatedSize" "${ESTIMATEDSIZE}"

  ${If} $UpgradeBackupDir != ""
    RMDir /r "$UpgradeBackupDir"
  ${EndIf}
  StrCpy $UpgradeInProgress "0"

  ; Restore the HKCU Run autostart entries removed by the uninstall phase
  ; (the uninstaller deletes the app entry, PREUNINSTALL the notifier's).
  ${If} $1 == "on"
    WriteRegStr HKCU "Software\Microsoft\Windows\CurrentVersion\Run" "p2premote" '"$INSTDIR\${MAINBINARYNAME}.exe"'
    DetailPrint "Restored autostart registry entries (auto_start enabled)"
  ${EndIf}

  WriteRegStr HKCU "Software\Microsoft\Windows\CurrentVersion\Run" "p2premote-notifier" '"$INSTDIR\resources\p2premote-notifier.exe" --agent'
  StrCpy $RunAsUserExe "$INSTDIR\resources\p2premote-notifier.exe"
  StrCpy $RunAsUserArgs "--agent"
  StrCpy $RunAsUserDir "$INSTDIR\resources"
  Call RunAsUser

  ; Respect a persisted auto_start=off: setup force-enables AutoStart, so drop
  ; the boot autostart again - a reinstall must not silently revert the choice.
  ${If} $1 == "off"
    ExecWait '"$INSTDIR\resources\p2premote-service.exe" --scm disable' $0
    DetailPrint "p2premote-service disable exit code: $0"
  ${EndIf}

  ; Component updates are independent of client updates.
  ${If} ${FileExists} "$INSTDIR\resources\RustDeskTiny\rustdesk.exe"
  ${OrIf} ${FileExists} "$INSTDIR\resources\RustDeskTiny\RustDeskTiny.exe"
  ${OrIf} ${FileExists} "$INSTDIR\resources\RustDeskTiny\RustDeskTinyLegacy.exe"
    DetailPrint "Keeping the installed RustDeskTiny component."
  ${ElseIf} ${FileExists} "$INSTDIR\resources\RustDeskTiny-install.exe"
    DetailPrint "Installing RustDeskTiny..."
    ExecWait '"$INSTDIR\resources\RustDeskTiny-install.exe" --silent-install --install-dir "$INSTDIR\resources\RustDeskTiny"' $3
    DetailPrint "RustDeskTiny installer exit code: $3"
    ${If} $3 != 0
      ; RustDeskTiny is optional. On Win7 its installer may return a non-zero
      ; compatibility code; keep the primary p2pRemote service running.
      DetailPrint "Warning: RustDeskTiny installation failed; p2pRemote remains available"
      nsExec::ExecToLog 'cmd /c echo RUSTDESKTINY_RC_$3 >> C:\Windows\Temp\p2premote-installer-trace.log'
    ${Else}
      !ifdef RUSTDESK_TINY_VERSION
        CreateDirectory "$INSTDIR\data"
        ClearErrors
        FileOpen $R9 "$INSTDIR\data\desktop-component.json" w
        ${IfNot} ${Errors}
          !ifdef RUSTDESK_TINY_TARGET
            FileWrite $R9 '{"installed_version":"${RUSTDESK_TINY_VERSION}","target":"${RUSTDESK_TINY_TARGET}"}'
          !else
            FileWrite $R9 '{"installed_version":"${RUSTDESK_TINY_VERSION}","target":"windows-x64"}'
          !endif
          FileClose $R9
        ${EndIf}
      !endif
    ${EndIf}
  ${Else}
    DetailPrint "RustDeskTiny is not bundled; skipping optional desktop engine install."
  ${EndIf}
!macroend

!macro NSIS_HOOK_PREUNINSTALL
  nsExec::ExecToLog 'netsh advfirewall firewall delete rule name="p2pRemote WGVPN Health"'
  nsExec::ExecToLog 'netsh advfirewall firewall delete rule name="p2pRemote WGVPN Speed Test"'

  ; Stop and uninstall the service before removing files
  ExecWait '"$INSTDIR\resources\p2premote-service.exe" --scm stop' $0
  ExecWait '"$INSTDIR\resources\p2premote-service.exe" --scm uninstall' $0

  ; Make sure no process keeps installed files locked.
  nsExec::ExecToLog 'taskkill /F /IM ${MAINBINARYNAME}.exe'
  nsExec::ExecToLog 'taskkill /F /IM p2premote-service.exe'
  nsExec::ExecToLog 'taskkill /F /IM p2premote-cli.exe /T'
  nsExec::ExecToLog 'taskkill /F /IM p2premote-notifier.exe /T'

  ; Explicit cleanup for bundled helper binaries.
  Delete "$INSTDIR\${MAINBINARYNAME}.exe"
  Delete "$INSTDIR\resources\p2premote-service.exe"
  Delete "$INSTDIR\resources\p2premote-cli.exe"
  Delete "$INSTDIR\resources\p2premote-notifier.exe"
  Delete "$INSTDIR\resources\p2premote-desktop-engine.exe"
  Delete "$INSTDIR\resources\RustDeskTiny-install.exe"
  Delete "$INSTDIR\resources\wintun.dll"
  ; Intentionally non-recursive: RustDeskTiny owns its service and installed files.
  ; Keeping resources\RustDeskTiny prevents leaving a service with a missing binary.
  RMDir "$INSTDIR\resources"
  DeleteRegValue HKCU "Software\Microsoft\Windows\CurrentVersion\Run" "p2premote"
  DeleteRegValue HKCU "Software\Microsoft\Windows\CurrentVersion\Run" "p2premote-notifier"
!macroend

!macro NSIS_HOOK_POSTUNINSTALL
  ; p2pRemote stores machine-wide runtime data under the per-machine install root.
  ; Respect the uninstaller checkbox and never delete data during an in-place update.
  ${If} $DeleteAppDataCheckboxState = 1
    DetailPrint "Removing p2pRemote application data..."
    RMDir /r /REBOOTOK "$INSTDIR\data"
    RMDir /REBOOTOK "$INSTDIR"
  ${EndIf}
!macroend

; ---- installer pages ----
; 1. Welcome Page
!define MUI_PAGE_CUSTOMFUNCTION_PRE SkipIfPassive
!insertmacro MUI_PAGE_WELCOME

; 2. Custom page to ask the user whether to reinstall or uninstall,
;    shown only when a previous installation was detected.
Var ReinstallPageCheck
Page custom PageReinstall PageLeaveReinstall
Function PageReinstall
  ; Check if there is an existing installation, if not, abort the reinstall page
  ReadRegStr $R0 SHCTX "${UNINSTKEY}" ""
  ReadRegStr $R1 SHCTX "${UNINSTKEY}" "UninstallString"
  ${IfThen} "$R0$R1" == "" ${|} Abort ${|}

  ; Compare this installer's version with the existing installation
  ; and adjust the messages shown to the user accordingly.
  ReadRegStr $R0 SHCTX "${UNINSTKEY}" "DisplayVersion"
  ${IfThen} $R0 == "" ${|} Abort ${|}
  !insertmacro CompareVersions "${VERSION}" "$R0"

  StrCpy $R4 $CompareResult
  ; Reinstalling the same version
  ${If} $R4 == 0
    StrCpy $R1 "$(alreadyInstalledLong)"
    StrCpy $R2 "$(addOrReinstall)"
    StrCpy $R3 "$(uninstallApp)"
    !insertmacro MUI_HEADER_TEXT "$(alreadyInstalled)" "$(chooseMaintenanceOption)"
    StrCpy $R5 "2"
  ; Upgrading
  ${ElseIf} $R4 == 1
    StrCpy $R1 "$(olderOrUnknownVersionInstalled)"
    StrCpy $R2 "$(uninstallBeforeInstalling)"
    StrCpy $R3 "$(dontUninstall)"
    !insertmacro MUI_HEADER_TEXT "$(alreadyInstalled)" "$(chooseHowToInstall)"
    StrCpy $R5 "1"
  ; Downgrading
  ${ElseIf} $R4 == -1
    StrCpy $R1 "$(newerVersionInstalled)"
    StrCpy $R2 "$(uninstallBeforeInstalling)"
    StrCpy $R3 "$(dontUninstall)"
    !insertmacro MUI_HEADER_TEXT "$(alreadyInstalled)" "$(chooseHowToInstall)"
    StrCpy $R5 "1"
  ${Else}
    Abort
  ${EndIf}

  Call SkipIfPassive

  nsDialogs::Create 1018
  Pop $R4
  ${IfThen} $(^RTL) == 1 ${|} nsDialogs::SetRTL $(^RTL) ${|}

  ${NSD_CreateLabel} 0 0 100% 24u $R1
  Pop $R1

  ${NSD_CreateRadioButton} 30u 50u -30u 8u $R2
  Pop $R2
  ${NSD_OnClick} $R2 PageReinstallUpdateSelection

  ${NSD_CreateRadioButton} 30u 70u -30u 8u $R3
  Pop $R3
  ${NSD_OnClick} $R3 PageReinstallUpdateSelection

  ; A version upgrade must be in-place. Running the old uninstaller here would
  ; stop and remove the service before the directory/start-menu pages, allowing
  ; an unattended remote machine to remain offline while the wizard waits for
  ; input. The Install section performs the required process stop immediately
  ; before copying files and restores the service before slow optional work.
  ${If} $R5 == "1"
    EnableWindow $R2 0
    SendMessage $R3 ${BM_SETCHECK} ${BST_CHECKED} 0
    StrCpy $ReinstallPageCheck 2
  ${EndIf}

  ; Check the first radio button if this is the first time
  ; we enter this page or if the second button wasn't
  ; selected the last time we were on this page
  ${If} $R5 == "1"
    SendMessage $R3 ${BM_SETCHECK} ${BST_CHECKED} 0
  ${ElseIf} $ReinstallPageCheck != 2
    SendMessage $R2 ${BM_SETCHECK} ${BST_CHECKED} 0
  ${Else}
    SendMessage $R3 ${BM_SETCHECK} ${BST_CHECKED} 0
  ${EndIf}

  ${NSD_SetFocus} $R2
  nsDialogs::Show
FunctionEnd
Function PageReinstallUpdateSelection
  ${NSD_GetState} $R2 $R1
  ${If} $R1 == ${BST_CHECKED}
    StrCpy $ReinstallPageCheck 1
  ${Else}
    StrCpy $ReinstallPageCheck 2
  ${EndIf}
FunctionEnd
Function PageLeaveReinstall
  ${NSD_GetState} $R2 $R1

  ; $R5 holds whether we are reinstalling the same version or not
  ; $R5 == "1" -> different versions
  ; $R5 == "2" -> same version
  ;
  ; $R1 holds the radio buttons state. its meaning is dependant on the context
  StrCmp $R5 "1" 0 +2 ; Existing install is not the same version?
    StrCmp $R1 "1" reinst_uninstall reinst_done ; $R1 == "1", then user chose to uninstall existing version, otherwise skip uninstalling
  StrCmp $R1 "1" reinst_done ; Same version? skip uninstalling

  reinst_uninstall:
    HideWindow
    ClearErrors

    ReadRegStr $4 SHCTX "${MANUPRODUCTKEY}" ""
    ReadRegStr $R1 SHCTX "${UNINSTKEY}" "UninstallString"
    ExecWait '$R1 /P _?=$4' $0

    BringToFront

    ${IfThen} ${Errors} ${|} StrCpy $0 2 ${|} ; ExecWait failed, set fake exit code

    ${If} $0 <> 0
      ${OrIf} ${FileExists} "$INSTDIR\${MAINBINARYNAME}.exe"
        ${If} $0 = 1 ; User aborted uninstaller?
          StrCmp $R5 "2" 0 +2 ; Is the existing install the same version?
            Quit ; ...yes, already installed, we are done
            Abort
        ${EndIf}
        MessageBox MB_ICONEXCLAMATION "$(unableToUninstall)"
        Abort
    ${Else}
      StrCpy $0 $R1 1
      ${IfThen} $0 == '"' ${|} StrCpy $R1 $R1 -1 1 ${|} ; Strip quotes from UninstallString
      Delete $R1
      RMDir $INSTDIR
    ${EndIf}
  reinst_done:
FunctionEnd

; 3. Choose install directory page
!define MUI_PAGE_CUSTOMFUNCTION_PRE DirectoryPagePre
!insertmacro MUI_PAGE_DIRECTORY

; 4. Start menu shortcut page
!define MUI_PAGE_CUSTOMFUNCTION_PRE SkipIfPassive
Var AppStartMenuFolder
!insertmacro MUI_PAGE_STARTMENU Application $AppStartMenuFolder

; 5. Installation page
!insertmacro MUI_PAGE_INSTFILES

; 6. Finish page
;
; Don't auto jump to finish page after installation page,
; because the installation page has useful info that can be used debug any issues with the installer.
!define MUI_FINISHPAGE_NOAUTOCLOSE
; Use show readme button in the finish page as a button create a desktop shortcut
!define MUI_FINISHPAGE_SHOWREADME
!define MUI_FINISHPAGE_SHOWREADME_TEXT "$(createDesktop)"
!define MUI_FINISHPAGE_SHOWREADME_FUNCTION CreateDesktopShortcut
; Show run app after installation.
!define MUI_FINISHPAGE_RUN
!define MUI_FINISHPAGE_RUN_FUNCTION RunMainBinary
!define MUI_PAGE_CUSTOMFUNCTION_PRE SkipIfPassive
!insertmacro MUI_PAGE_FINISH

Function RunMainBinary
  StrCpy $RunAsUserExe "$INSTDIR\${MAINBINARYNAME}.exe"
  StrCpy $RunAsUserArgs ""
  StrCpy $RunAsUserDir "$INSTDIR"
  Call RunAsUser
FunctionEnd

; ---- uninstaller pages ----
; 1. Confirm uninstall page
Var DeleteAppDataCheckbox
Var DeleteAppDataCheckboxState
!define /ifndef WS_EX_LAYOUTRTL         0x00400000
!define MUI_PAGE_CUSTOMFUNCTION_SHOW un.ConfirmShow
Function un.ConfirmShow
    FindWindow $1 "#32770" "" $HWNDPARENT ; Find inner dialog
    ${If} $(^RTL) == 1
      System::Call 'USER32::CreateWindowEx(i${__NSD_CheckBox_EXSTYLE}|${WS_EX_LAYOUTRTL},t"${__NSD_CheckBox_CLASS}",t "$(deleteAppData)",i${__NSD_CheckBox_STYLE},i 50,i 100,i 400, i 25,i$1,i0,i0,i0)i.s'
    ${Else}
      System::Call 'USER32::CreateWindowEx(i${__NSD_CheckBox_EXSTYLE},t"${__NSD_CheckBox_CLASS}",t "$(deleteAppData)",i${__NSD_CheckBox_STYLE},i 0,i 100,i 400, i 25,i$1,i0,i0,i0)i.s'
    ${EndIf}
    Pop $DeleteAppDataCheckbox
    SendMessage $HWNDPARENT ${WM_GETFONT} 0 0 $1
    SendMessage $DeleteAppDataCheckbox ${WM_SETFONT} $1 1
FunctionEnd
!define MUI_PAGE_CUSTOMFUNCTION_LEAVE un.ConfirmLeave
Function un.ConfirmLeave
    SendMessage $DeleteAppDataCheckbox ${BM_GETCHECK} 0 0 $DeleteAppDataCheckboxState
FunctionEnd
!insertmacro MUI_UNPAGE_CONFIRM

; 2. Uninstalling Page
!insertmacro MUI_UNPAGE_INSTFILES

;Languages
!insertmacro MUI_LANGUAGE "English"

LangString alreadyInstalled ${LANG_ENGLISH} "Already Installed"
LangString alreadyInstalledLong ${LANG_ENGLISH} "${PRODUCTNAME} ${VERSION} is already installed. Uninstall the previous version before installing ${PRODUCTNAME} ${VERSION}?"
LangString addOrReinstall ${LANG_ENGLISH} "Add/Reinstall components"
LangString uninstallApp ${LANG_ENGLISH} "Uninstall ${PRODUCTNAME}"
LangString chooseMaintenanceOption ${LANG_ENGLISH} "Choose a maintenance option:"
LangString chooseHowToInstall ${LANG_ENGLISH} "Choose how you want to install ${PRODUCTNAME}:"
LangString olderOrUnknownVersionInstalled ${LANG_ENGLISH} "An older or unknown version was detected. Uninstall the previous version before installing ${PRODUCTNAME} ${VERSION}?"
LangString uninstallBeforeInstalling ${LANG_ENGLISH} "Uninstall before installing"
LangString dontUninstall ${LANG_ENGLISH} "Do not uninstall"
LangString newerVersionInstalled ${LANG_ENGLISH} "A newer version of ${PRODUCTNAME} is already installed on your computer. Installing ${PRODUCTNAME} ${VERSION} may downgrade or corrupt the newer version. It is recommended that you uninstall the current version first."
LangString unableToUninstall ${LANG_ENGLISH} "Unable to uninstall!"
LangString createDesktop ${LANG_ENGLISH} "Create a desktop shortcut"
LangString deleteAppData ${LANG_ENGLISH} "Delete the application data"
LangString appRunningOkKill ${LANG_ENGLISH} "${PRODUCTNAME} is running! Click OK to kill it and continue with the installation."
LangString appRunning ${LANG_ENGLISH} "${PRODUCTNAME} is running! Abort the installation."
LangString failedToKillApp ${LANG_ENGLISH} "Failed to kill ${PRODUCTNAME}. Abort the installation."

!macro SetContext
  SetShellVarContext all
  ${If} ${RunningX64}
    SetRegView 64
  ${EndIf}
!macroend

Function .onInit
  ${GetOptions} $CMDLINE "/P" $PassiveMode
  IfErrors +2 0
    StrCpy $PassiveMode 1

  !insertmacro SetContext

  Call DetectExistingInstall

  ${If} $ExistingInstallDir != ""
    ; Existing installation detected: enforce in-place upgrade into the
    ; original directory (overriding any /D=... argument) so the single service
    ; and existing data\ directory never detach.
    StrCpy $INSTDIR $ExistingInstallDir
  ${ElseIf} $INSTDIR == ""
    ; Set default install location for fresh installation
    ${If} ${RunningX64}
      StrCpy $INSTDIR "$PROGRAMFILES64\${PRODUCTNAME}"
    ${Else}
      StrCpy $INSTDIR "$PROGRAMFILES\${PRODUCTNAME}"
    ${EndIf}

    Call RestorePreviousInstallLocation
  ${EndIf}
FunctionEnd

!macro CheckIfAppIsRunning un
  StrCpy $ProcessName "${MAINBINARYNAME}.exe"
  Call ${un}FindProcess
  ${If} $ProcessFound = 1
      IfSilent kill 0
      ${IfThen} $PassiveMode != 1 ${|} MessageBox MB_OKCANCEL "$(appRunningOkKill)" IDOK kill IDCANCEL cancel ${|}
      kill:
        Call ${un}KillProcess
        ${If} $ProcessFound = 0
          Goto app_check_done
        ${Else}
          IfSilent silent ui
          silent:
            System::Call 'kernel32::AttachConsole(i -1)i.r0'
            ${If} $0 != 0
              System::Call 'kernel32::GetStdHandle(i -11)i.r0'
              System::Call 'kernel32::SetConsoleTextAttribute(i r0, i 0x0004)' ; set red color
              FileWrite $0 "$(appRunning)$\n"
            ${EndIf}
            Abort
          ui:
            Abort "$(failedToKillApp)"
        ${EndIf}
      cancel:
        Abort "$(appRunning)"
  ${EndIf}
  app_check_done:
!macroend

Section Install
  SetOutPath $INSTDIR

  !insertmacro CheckIfAppIsRunning ""
  !insertmacro NSIS_HOOK_PREINSTALL

  ; Web management assets carry generated file names. Drop the assets of the
  ; installed release first so an upgrade leaves none of them behind.
  RMDir /r "$INSTDIR\resources\web"

  ; Copy main executable. The WebView-based GUI released up to 1.14 differs
  ; from it only in letter case, so the delete replaces that one as well.
  Delete "$INSTDIR\${MAINBINARYNAME}.exe"
  File "${MAINBINARYSRCPATH}"

  ; Copy resources
  !include "${GENERATED}\install-files.nsh"

  ; NSIS skips a file it cannot write and still exits with code 0, so make
  ; sure the parts the product cannot run without were written.
  ${IfNot} ${FileExists} "$INSTDIR\${MAINBINARYNAME}.exe"
  ${OrIfNot} ${FileExists} "$INSTDIR\resources\web\index.html"
  ${OrIfNot} ${FileExists} "$INSTDIR\resources\p2premote-service.exe"
    Call RestoreUpgradeBackup
    Abort "${PRODUCTNAME}: installed files are incomplete"
  ${EndIf}

  !insertmacro NSIS_HOOK_POSTINSTALL

  ; Create start menu shortcut (GUI)
  !insertmacro MUI_STARTMENU_WRITE_BEGIN Application
    Call CreateStartMenuShortcut
  !insertmacro MUI_STARTMENU_WRITE_END

  ; Create shortcuts for silent and passive installers, which
  ; can be disabled by passing `/NS` flag
  ; GUI installer has buttons for users to control creating them
  IfSilent check_ns_flag 0
  ${IfThen} $PassiveMode == 1 ${|} Goto check_ns_flag ${|}
  Goto shortcuts_done
  check_ns_flag:
    ${GetOptions} $CMDLINE "/NS" $R0
    IfErrors 0 shortcuts_done
      Call CreateDesktopShortcut
      Call CreateStartMenuShortcut
  shortcuts_done:

  ; Auto close this page for passive mode
  ${IfThen} $PassiveMode == 1 ${|} SetAutoClose true ${|}
SectionEnd

Function .onInstFailed
  Call RestoreUpgradeBackup
FunctionEnd

Function .onInstSuccess
  ; Check for `/R` flag only in silent and passive installers because
  ; GUI installer has a toggle for the user to (re)start the app
  IfSilent ensure_service_running 0
  ${IfThen} $PassiveMode == 1 ${|} Goto check_r_flag ${|}
  Goto run_done
  ensure_service_running:
    ExecWait '"$INSTDIR\resources\p2premote-service.exe" --scm start' $R8
    DetailPrint "p2premote-service success-hook start exit code: $R8"
    ${If} $R8 != 0
      SetErrorLevel 1
    ${EndIf}
  check_r_flag:
    ${GetOptions} $CMDLINE "/R" $R0
    IfErrors run_done 0
      ${GetOptions} $CMDLINE "/ARGS" $R0
      StrCpy $RunAsUserExe "$INSTDIR\${MAINBINARYNAME}.exe"
      StrCpy $RunAsUserArgs "$R0"
      StrCpy $RunAsUserDir "$INSTDIR"
      Call RunAsUser
  run_done:
FunctionEnd

Function un.onInit
  !insertmacro SetContext
  !insertmacro MUI_UNGETLANGUAGE
FunctionEnd

!macro DeleteAppUserModelId
  !insertmacro ComHlpr_CreateInProcInstance ${CLSID_DestinationList} ${IID_ICustomDestinationList} r1 ""
  ${If} $1 P<> 0
    ${ICustomDestinationList::DeleteList} $1 '("${BUNDLEID}")'
    ${IUnknown::Release} $1 ""
  ${EndIf}
  !insertmacro ComHlpr_CreateInProcInstance ${CLSID_ApplicationDestinations} ${IID_IApplicationDestinations} r1 ""
  ${If} $1 P<> 0
    ${IApplicationDestinations::SetAppID} $1 '("${BUNDLEID}")i.r0'
    ${If} $0 >= 0
      ${IApplicationDestinations::RemoveAllDestinations} $1 ''
    ${EndIf}
    ${IUnknown::Release} $1 ""
  ${EndIf}
!macroend

; From https://stackoverflow.com/a/42816728/16993372
!macro UnpinShortcut shortcut
  !insertmacro ComHlpr_CreateInProcInstance ${CLSID_StartMenuPin} ${IID_IStartMenuPinnedList} r0 ""
  ${If} $0 P<> 0
      System::Call 'SHELL32::SHCreateItemFromParsingName(ws, p0, g "${IID_IShellItem}", *p0r1)' "${shortcut}"
      ${If} $1 P<> 0
          ${IStartMenuPinnedList::RemoveFromList} $0 '(r1)'
          ${IUnknown::Release} $1 ""
      ${EndIf}
      ${IUnknown::Release} $0 ""
  ${EndIf}
!macroend

Section Uninstall
  !insertmacro CheckIfAppIsRunning "un."
  !insertmacro NSIS_HOOK_PREUNINSTALL

  ; Delete the app directory and its content from disk
  Delete "$INSTDIR\${MAINBINARYNAME}.exe"

  ; Delete resources
  !include "${GENERATED}\uninstall-files.nsh"

  ; Delete uninstaller
  Delete "$INSTDIR\uninstall.exe"

  RMDir /r "$INSTDIR\resources\web"
  RMDir "$INSTDIR\resources"
  RMDir "$INSTDIR"

  !insertmacro DeleteAppUserModelId
  !insertmacro UnpinShortcut "$SMPROGRAMS\$AppStartMenuFolder\${MAINBINARYNAME}.lnk"
  !insertmacro UnpinShortcut "$DESKTOP\${MAINBINARYNAME}.lnk"

  ; Remove start menu shortcut
  !insertmacro MUI_STARTMENU_GETFOLDER Application $AppStartMenuFolder
  Delete "$SMPROGRAMS\$AppStartMenuFolder\${MAINBINARYNAME}.lnk"
  RMDir "$SMPROGRAMS\$AppStartMenuFolder"

  ; Remove desktop shortcut
  Delete "$DESKTOP\${MAINBINARYNAME}.lnk"

  ; Remove registry information for add/remove programs
  DeleteRegKey HKLM "${UNINSTKEY}"

  ; Delete app data
  ${If} $DeleteAppDataCheckboxState == 1
    SetShellVarContext current
    RmDir /r "$APPDATA\${BUNDLEID}"
    RmDir /r "$LOCALAPPDATA\${BUNDLEID}"
  ${EndIf}

  ${GetOptions} $CMDLINE "/P" $R0
  IfErrors +2 0
    SetAutoClose true
  !insertmacro NSIS_HOOK_POSTUNINSTALL
SectionEnd

Function DetectExistingInstall
  Push $0
  Push $1
  Push $4
  StrCpy $ExistingInstallDir ""
  ReadRegStr $4 SHCTX "${MANUPRODUCTKEY}" ""
  ${If} $4 == ""
    ReadRegStr $4 SHCTX "${UNINSTKEY}" "InstallLocation"
    ${If} $4 != ""
      StrCpy $0 $4 1
      ${If} $0 == '"'
        StrCpy $4 $4 -1 1
      ${EndIf}
    ${EndIf}
  ${EndIf}
  ${If} $4 != ""
    ReadRegStr $1 SHCTX "${UNINSTKEY}" "UninstallString"
    ${If} $1 != ""
    ${OrIf} ${FileExists} "$4\resources\p2premote-service.exe"
    ${OrIf} ${FileExists} "$4\${MAINBINARYNAME}.exe"
      StrCpy $ExistingInstallDir $4
    ${EndIf}
  ${EndIf}
  Pop $4
  Pop $1
  Pop $0
FunctionEnd

Function DirectoryPagePre
  Call SkipIfPassive
  ${If} $ExistingInstallDir != ""
    StrCpy $INSTDIR $ExistingInstallDir
    Abort
  ${EndIf}
FunctionEnd

Function RestoreUpgradeBackup
  ${If} $UpgradeInProgress != "1"
    Return
  ${EndIf}
  StrCpy $UpgradeInProgress "0"
  Push $0
  Push $1
  DetailPrint "Upgrade failed; restoring previous p2pRemote installation..."

  ${If} ${FileExists} "$INSTDIR\resources\p2premote-service.exe"
    ExecWait '"$INSTDIR\resources\p2premote-service.exe" --scm stop' $0
  ${EndIf}
  nsExec::ExecToLog 'taskkill /F /IM ${MAINBINARYNAME}.exe'
  nsExec::ExecToLog 'taskkill /F /IM p2premote-service.exe'
  nsExec::ExecToLog 'taskkill /F /IM p2premote-notifier.exe /T'

  ${If} $UpgradeBackupDir != ""
  ${AndIf} ${FileExists} "$UpgradeBackupDir\*.*"
    CopyFiles /SILENT /FILESONLY "$UpgradeBackupDir\*.*" "$INSTDIR"
    ${If} ${FileExists} "$UpgradeBackupDir\resources\*.*"
      CreateDirectory "$INSTDIR\resources"
      CopyFiles /SILENT /FILESONLY "$UpgradeBackupDir\resources\*.*" "$INSTDIR\resources"
    ${EndIf}
    ${If} ${FileExists} "$UpgradeBackupDir\resources\web\*.*"
      RMDir /r "$INSTDIR\resources\web"
      ClearErrors
      Rename "$UpgradeBackupDir\resources\web" "$INSTDIR\resources\web"
      ${If} ${Errors}
        CreateDirectory "$INSTDIR\resources\web"
        CopyFiles /SILENT "$UpgradeBackupDir\resources\web\*.*" "$INSTDIR\resources\web"
      ${EndIf}
    ${EndIf}
    RMDir /r "$UpgradeBackupDir"
  ${EndIf}

  ${If} $ServiceWasRunning == "1"
  ${AndIf} ${FileExists} "$INSTDIR\resources\p2premote-service.exe"
    DetailPrint "Restoring previously running p2pRemote service..."
    nsExec::ExecToStack '"$SYSDIR\sc.exe" query p2premote-service'
    Pop $0
    Pop $1
    ${If} $0 != 0
      ExecWait '"$INSTDIR\resources\p2premote-service.exe" --scm install "$INSTDIR\resources\p2premote-service.exe"' $0
    ${EndIf}
    ExecWait '"$INSTDIR\resources\p2premote-service.exe" --scm start' $0
    DetailPrint "Restored service start exit code: $0"
  ${EndIf}
  Pop $1
  Pop $0
FunctionEnd

Function RestorePreviousInstallLocation
  ReadRegStr $4 SHCTX "${MANUPRODUCTKEY}" ""
  StrCmp $4 "" +2 0
    StrCpy $INSTDIR $4
FunctionEnd

Function SkipIfPassive
  ${IfThen} $PassiveMode == 1  ${|} Abort ${|}
FunctionEnd

!macro SetLnkAppUserModelId shortcut
  !insertmacro ComHlpr_CreateInProcInstance ${CLSID_ShellLink} ${IID_IShellLink} r0 ""
  ${If} $0 P<> 0
    ${IUnknown::QueryInterface} $0 '("${IID_IPersistFile}",.r1)'
    ${If} $1 P<> 0
      ${IPersistFile::Load} $1 '("${shortcut}", ${STGM_READWRITE})'
      ${IUnknown::QueryInterface} $0 '("${IID_IPropertyStore}",.r2)'
      ${If} $2 P<> 0
        System::Call 'Oleaut32::SysAllocString(w "${BUNDLEID}") i.r3'
        System::Call '*${SYSSTRUCT_PROPERTYKEY}(${PKEY_AppUserModel_ID})p.r4'
        System::Call '*${SYSSTRUCT_PROPVARIANT}(${VT_BSTR},,&i4 $3)p.r5'
        ${IPropertyStore::SetValue} $2 '($4,$5)'

        System::Call 'Oleaut32::SysFreeString($3)'
        System::Free $4
        System::Free $5
        ${IPropertyStore::Commit} $2 ""
        ${IUnknown::Release} $2 ""
        ${IPersistFile::Save} $1 '("${shortcut}",1)'
      ${EndIf}
      ${IUnknown::Release} $1 ""
    ${EndIf}
    ${IUnknown::Release} $0 ""
  ${EndIf}
!macroend

Function CreateDesktopShortcut
  CreateShortcut "$DESKTOP\${MAINBINARYNAME}.lnk" "$INSTDIR\${MAINBINARYNAME}.exe"
  !insertmacro SetLnkAppUserModelId "$DESKTOP\${MAINBINARYNAME}.lnk"
FunctionEnd

Function CreateStartMenuShortcut
  CreateDirectory "$SMPROGRAMS\$AppStartMenuFolder"
  CreateShortcut "$SMPROGRAMS\$AppStartMenuFolder\${MAINBINARYNAME}.lnk" "$INSTDIR\${MAINBINARYNAME}.exe"
  !insertmacro SetLnkAppUserModelId "$SMPROGRAMS\$AppStartMenuFolder\${MAINBINARYNAME}.lnk"
FunctionEnd
