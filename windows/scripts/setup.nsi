Unicode true
Name "Линия VPN"
BrandingText "Линия VPN"
OutFile "${OUTPUT_FILE}"
InstallDir "$PROGRAMFILES64\Linia VPN"
RequestExecutionLevel admin
SetCompressor /SOLID lzma
VIProductVersion "0.1.0.0"
VIAddVersionKey "ProductName" "Линия VPN"
VIAddVersionKey "FileDescription" "Установщик Линии VPN для Windows 11"
VIAddVersionKey "FileVersion" "0.1.0"
VIAddVersionKey "ProductVersion" "0.1.0"
VIAddVersionKey "LegalCopyright" "Линия VPN"

!include "MUI2.nsh"
!include "LogicLib.nsh"
!include "x64.nsh"
!define MUI_ICON "${PACKAGE_DIR}\Linia.ico"
!define MUI_UNICON "${PACKAGE_DIR}\Linia.ico"
!define MUI_ABORTWARNING

!insertmacro MUI_PAGE_WELCOME
!insertmacro MUI_PAGE_INSTFILES
!insertmacro MUI_PAGE_FINISH
!insertmacro MUI_UNPAGE_CONFIRM
!insertmacro MUI_UNPAGE_INSTFILES
!insertmacro MUI_LANGUAGE "Russian"

Function .onInit
  ${IfNot} ${IsNativeAMD64}
    MessageBox MB_ICONSTOP "Нужна 64-разрядная Windows 11."
    Abort
  ${EndIf}
  StrCpy $INSTDIR "$PROGRAMFILES64\Linia VPN"
  SetRegView 64
  ReadRegStr $0 HKLM "SOFTWARE\Microsoft\Windows NT\CurrentVersion" "CurrentBuildNumber"
  ${If} $0 < 22000
    MessageBox MB_ICONSTOP "Этот установщик предназначен для Windows 11."
    Abort
  ${EndIf}
  FindWindow $1 "" "Линия VPN"
  ${If} $1 != 0
    MessageBox MB_ICONINFORMATION "Закройте Линию VPN и запустите установщик снова."
    Abort
  ${EndIf}
FunctionEnd

Section "Линия VPN"
  SetRegView 64
  SetShellVarContext all
  SetOutPath "$INSTDIR"
  ${If} ${FileExists} "$INSTDIR\LiniaService.exe"
    ExecWait '"$INSTDIR\LiniaService.exe" --remove' $0
    ${If} $0 != 0
      MessageBox MB_ICONSTOP "Не удалось остановить предыдущую службу Линии."
      Abort
    ${EndIf}
  ${EndIf}

  File "${PACKAGE_DIR}/Linia.exe"
  File "${PACKAGE_DIR}/LiniaService.exe"
  File "${PACKAGE_DIR}/mihomo.exe"
  File "${PACKAGE_DIR}/wintun.dll"
  File "${PACKAGE_DIR}/Linia.ico"
  SetOutPath "$INSTDIR\Licenses"
  File "${PACKAGE_DIR}/Licenses/Mihomo-LICENSE.txt"
  File "${PACKAGE_DIR}/Licenses/mihomo-v1.19.33-source.tar.gz"
  File "${PACKAGE_DIR}/Licenses/Wintun-LICENSE.txt"

  SetOutPath "$INSTDIR"
  ExecWait '"$INSTDIR\LiniaService.exe" --install' $0
  ${If} $0 != 0
    MessageBox MB_ICONSTOP "Не удалось запустить службу VPN. Установщик не завершил настройку."
    Abort
  ${EndIf}

  WriteUninstaller "$INSTDIR\Uninstall.exe"
  CreateDirectory "$SMPROGRAMS\Линия VPN"
  CreateShortcut "$SMPROGRAMS\Линия VPN\Линия VPN.lnk" "$INSTDIR\Linia.exe" "" "$INSTDIR\Linia.ico"
  CreateShortcut "$DESKTOP\Линия VPN.lnk" "$INSTDIR\Linia.exe" "" "$INSTDIR\Linia.ico"
  WriteRegStr HKLM "Software\Microsoft\Windows\CurrentVersion\Uninstall\LiniaVPN" "DisplayName" "Линия VPN"
  WriteRegStr HKLM "Software\Microsoft\Windows\CurrentVersion\Uninstall\LiniaVPN" "DisplayVersion" "0.1.0"
  WriteRegStr HKLM "Software\Microsoft\Windows\CurrentVersion\Uninstall\LiniaVPN" "DisplayIcon" "$INSTDIR\Linia.ico"
  WriteRegStr HKLM "Software\Microsoft\Windows\CurrentVersion\Uninstall\LiniaVPN" "UninstallString" '"$INSTDIR\Uninstall.exe"'
  WriteRegStr HKLM "Software\Microsoft\Windows\CurrentVersion\Uninstall\LiniaVPN" "InstallLocation" "$INSTDIR"
  WriteRegDWORD HKLM "Software\Microsoft\Windows\CurrentVersion\Uninstall\LiniaVPN" "NoModify" 1
  WriteRegDWORD HKLM "Software\Microsoft\Windows\CurrentVersion\Uninstall\LiniaVPN" "NoRepair" 1
SectionEnd

Section "Uninstall"
  SetRegView 64
  SetShellVarContext all
  ExecWait '"$INSTDIR\LiniaService.exe" --remove' $0
  ${If} $0 != 0
    MessageBox MB_ICONSTOP "Не удалось остановить службу VPN. Удаление прервано."
    Abort
  ${EndIf}
  Delete "$SMPROGRAMS\Линия VPN\Линия VPN.lnk"
  RMDir "$SMPROGRAMS\Линия VPN"
  Delete "$DESKTOP\Линия VPN.lnk"
  DeleteRegKey HKLM "Software\Microsoft\Windows\CurrentVersion\Uninstall\LiniaVPN"
  Delete /REBOOTOK "$INSTDIR\Linia.exe"
  Delete /REBOOTOK "$INSTDIR\LiniaService.exe"
  Delete /REBOOTOK "$INSTDIR\mihomo.exe"
  Delete /REBOOTOK "$INSTDIR\wintun.dll"
  Delete "$INSTDIR\Linia.ico"
  Delete "$INSTDIR\Licenses\Mihomo-LICENSE.txt"
  Delete "$INSTDIR\Licenses\mihomo-v1.19.33-source.tar.gz"
  Delete "$INSTDIR\Licenses\Wintun-LICENSE.txt"
  RMDir "$INSTDIR\Licenses"
  RMDir /r /REBOOTOK "$INSTDIR\Runtime"
  Delete "$INSTDIR\Uninstall.exe"
  RMDir /REBOOTOK "$INSTDIR"
SectionEnd
