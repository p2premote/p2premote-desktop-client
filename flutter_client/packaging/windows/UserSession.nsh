; Process, version and unelevated-launch helpers for installer.nsi.
; They use the NSIS System plugin and the Windows tools that ship with every
; supported system, so the installer needs no third-party NSIS plugins.

!ifndef P2PREMOTE_USER_SESSION_NSH
!define P2PREMOTE_USER_SESSION_NSH

!include LogicLib.nsh
!include StrFunc.nsh
!include WordFunc.nsh
${StrStr}
${UnStrStr}
${StrLoc}

Var CompareFirst
Var CompareSecond
Var CompareResult
Var VersionTrimmed
Var ProcessName
Var ProcessFound
Var RunAsUserExe
Var RunAsUserArgs
Var RunAsUserDir
Var PrivilegeName

; Removes everything from the first character that is neither a digit nor a
; dot. Installed versions record a "-commit" suffix and Flutter versions may
; carry a "+build" suffix; neither takes part in the comparison.
Function StripVersionSuffix
  ; $VersionTrimmed holds the version on entry and the trimmed value on exit.
  Push $0
  Push $1
  StrCpy $0 0
  loop:
    StrCpy $1 $VersionTrimmed 1 $0
    StrCmp $1 "" done
    ${StrLoc} $1 "0123456789." $1 ">"
    StrCmp $1 "" done
    IntOp $0 $0 + 1
    Goto loop
  done:
  StrCpy $VersionTrimmed $VersionTrimmed $0
  Pop $1
  Pop $0
FunctionEnd

; Compares two dotted versions. Sets CompareResult to 1 when the first is
; newer, 0 when both are equal and -1 when the first is older.
!macro CompareVersions first second
  StrCpy $CompareFirst "${first}"
  StrCpy $CompareSecond "${second}"
  StrCpy $VersionTrimmed $CompareFirst
  Call StripVersionSuffix
  StrCpy $CompareFirst $VersionTrimmed
  StrCpy $VersionTrimmed $CompareSecond
  Call StripVersionSuffix
  StrCpy $CompareSecond $VersionTrimmed
  ${VersionCompare} "$CompareFirst" "$CompareSecond" $CompareResult
  ${If} $CompareResult == 2
    StrCpy $CompareResult -1
  ${EndIf}
!macroend

; Defines FindProcess and KillProcess for the installer and the uninstaller.
; FindProcess sets ProcessFound to 1 when a process named $ProcessName is
; running in any session; the image name is matched in CSV output, which every
; locale prints verbatim. KillProcess ends every process with that name and
; reports 0 in ProcessFound when none is left, 1 when one survived.
!macro DefineProcessHelpers un strfind
  Function ${un}FindProcess
    Push $0
    Push $1
    StrCpy $ProcessFound 0
    nsExec::ExecToStack '"$SYSDIR\tasklist.exe" /FI "IMAGENAME eq $ProcessName" /NH /FO CSV'
    Pop $0
    Pop $1
    StrCmp $0 0 0 done
    ${${strfind}} $0 $1 '"$ProcessName"'
    StrCmp $0 "" done
    StrCpy $ProcessFound 1
    done:
    Pop $1
    Pop $0
  FunctionEnd

  Function ${un}KillProcess
    Push $0
    nsExec::ExecToLog '"$SYSDIR\taskkill.exe" /F /IM $ProcessName /T'
    Pop $0
    Sleep 500
    Call ${un}FindProcess
    Pop $0
  FunctionEnd
!macroend
!insertmacro DefineProcessHelpers "" StrStr
!insertmacro DefineProcessHelpers "un." UnStrStr

; Enables the privilege named $PrivilegeName for the installer's own process.
; Privileges the token does not hold are left as they are.
Function EnableTokenPrivilege
  Push $0
  Push $1
  Push $2
  Push $3
  ; TOKEN_ADJUST_PRIVILEGES | TOKEN_QUERY
  System::Call 'kernel32::OpenProcessToken(i -1,i0x28,*i0r0)i.r3'
  ${If} $3 = 0
    Goto done
  ${EndIf}
  System::Call 'advapi32::LookupPrivilegeValue(t"",t"$PrivilegeName",*i0r1,*i0r2)i.r3'
  ${If} $3 = 0
    Goto close_token
  ${EndIf}
  ; TOKEN_PRIVILEGES: one entry, SE_PRIVILEGE_ENABLED
  System::Call '*(i 1,i r1,i r2,i 2)p.r3'
  System::Call 'advapi32::AdjustTokenPrivileges(ir0,i0,ir3,i0,i0,i0)'
  System::Free $3
  close_token:
  System::Call 'kernel32::CloseHandle(ir0)'
  done:
  Pop $3
  Pop $2
  Pop $1
  Pop $0
FunctionEnd

; Starts $RunAsUserExe with $RunAsUserArgs in $RunAsUserDir as the desktop user.
; The token comes from the shell process, so an installer that runs elevated
; still launches the GUI and the notification agent unelevated, under the
; account that is actually signed in. Without an interactive desktop there is
; no such user and nothing is started.
Function RunAsUser
  Push $0
  Push $1
  Push $2
  Push $3
  Push $4
  Push $5
  Push $6
  Push $7
  System::Call 'user32::GetShellWindow()i.r0'
  ${If} $0 = 0
    DetailPrint "No interactive desktop session; not starting $RunAsUserExe"
    Goto done
  ${EndIf}
  StrCpy $PrivilegeName "SeAssignPrimaryTokenPrivilege"
  Call EnableTokenPrivilege
  StrCpy $PrivilegeName "SeIncreaseQuotaPrivilege"
  Call EnableTokenPrivilege
  System::Call 'user32::GetWindowThreadProcessId(ir0,*i0r1)'
  System::Call 'kernel32::OpenProcess(i0x1000,i0,ir1)i.r0'
  System::Call 'advapi32::OpenProcessToken(ir0,i0xE,*i0r1)'
  System::Call 'kernel32::CloseHandle(ir0)'
  System::Call 'advapi32::DuplicateTokenEx(ir1,i0x02000000,i0,i2,i1,*i0r2)'
  System::Call 'kernel32::CloseHandle(ir1)'
  System::Call 'userenv::CreateEnvironmentBlock(*i0r5,ir2,i0)i.r0'
  ; STARTUPINFO is 68 bytes for the 32-bit installer process; only cb is set.
  System::Call '*(i 68,i 0,i 0,i 0,i 0,i 0,i 0,i 0,i 0,i 0,i 0,i 0,i 0,i 0,i 0,i 0,i 0)p.r3'
  System::Call '*(i 0,i 0,i 0,i 0)p.r4'
  StrCpy $6 '"$RunAsUserExe" $RunAsUserArgs'
  System::Alloc ${NSIS_MAX_STRLEN}
  Pop $7
  System::Call 'kernel32::lstrcpyn(ir7,tr6,i ${NSIS_MAX_STRLEN})'
  ; CREATE_UNICODE_ENVIRONMENT (0x400) pairs with the block made above.
  System::Call 'advapi32::CreateProcessAsUser(ir2,t"$RunAsUserExe",ir7,i0,i0,i0,i0x400,ir5,t"$RunAsUserDir",ir3,ir4)i.r0 ?e'
  Pop $1
  System::Call 'kernel32::CloseHandle(ir2)'
  ${If} $0 = 0
    DetailPrint "Could not start $RunAsUserExe as the desktop user (error $1)"
  ${EndIf}
  System::Call '*$4(i.r1,i.r2)'
  System::Call 'kernel32::CloseHandle(ir1)'
  System::Call 'kernel32::CloseHandle(ir2)'
  ${If} $5 <> 0
    System::Call 'userenv::DestroyEnvironmentBlock(ir5)'
  ${EndIf}
  System::Free $7
  System::Free $4
  System::Free $3
  done:
  Pop $7
  Pop $6
  Pop $5
  Pop $4
  Pop $3
  Pop $2
  Pop $1
  Pop $0
FunctionEnd

!endif
