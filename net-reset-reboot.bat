@echo off
setlocal EnableExtensions EnableDelayedExpansion
set "ALLARGS=%*"
set "RELAUNCH=%*"
set "SCRIPT=%~f0"
set "SCRIPTDIR=%~dp0"
title Windows Network Stack Reset

rem  cmd looks in the current folder before System32, so a planted netsh.exe
rem  or powershell.exe next to this script would be run instead of the real
rem  one, as administrator. This variable switches that lookup off.
set "NoDefaultCurrentDirectoryInExePath=1"

rem =====================================================================
rem  net-reset-reboot.bat  -  full TCP/IP + Winsock + DNS reset for Windows
rem
rem  Usage:
rem    net-reset-reboot.bat [/firewall] [/y] [/force] [/dryrun]
rem                         [/restart] [/shutdown] [/none]
rem    net-reset-reboot.bat /verify
rem    net-reset-reboot.bat /restore
rem
rem  Run it with no arguments - double-clicking counts - and it shows a
rem  menu: run the reset, dry run, verify, or put static settings back.
rem  Pressing Enter picks the reset.
rem
rem    /firewall  also reset Windows Firewall to defaults (deletes custom rules)
rem    /y         skip the "are you sure" prompt
rem    /force     run even from a remote/RDP session (you WILL be disconnected)
rem    /restart   restart when finished (recommended)
rem    /shutdown  shut down when finished
rem    /none      leave the machine running (a reboot is still required)
rem    /dryrun    print every command without running anything
rem    /verify    run ONLY the connectivity checks and append them to the
rem               last reset log - use this after the reboot to see whether
rem               anything actually improved. Changes nothing, needs no
rem               admin rights.
rem    /restore   put the static IP addresses, routes and DNS servers saved
rem               by the last reset back on. Only needed if /verify says
rem               something is missing after the reboot.
rem
rem  Static IP addresses, gateways, persistent routes and DNS servers are
rem  saved before the reset, put back afterwards, and checked. The WinHTTP
rem  proxy is NOT put back - clearing it is one of the steps - but the old
rem  setting is written to the log.
rem
rem  Exit codes, so this can be driven from another script:
rem      0   finished, or a dry run
rem      1   cancelled at the confirmation prompt
rem      2   refused: remote session without /force, or a network folder
rem      3   static settings could not be read (nothing was changed) or
rem          could not all be put back - the log says which
rem
rem  Files written to netreset-logs\ next to this script:
rem    netreset_<stamp>.log          the readable step-by-step record
rem    netsh-config_<stamp>.txt      full netsh config, restore with
rem                                    netsh -f "netsh-config_<stamp>.txt"
rem    winsock-catalog_<stamp>.txt   Winsock providers as they were before
rem                                    the reset removed the third-party ones
rem    ipreset_<stamp>.log           netsh's own reset logs
rem    static-ip_<stamp>.txt         your static addresses, gateways and
rem                                    persistent routes. /restore reads it.
rem    dns-static_<stamp>.txt        your hand-set DNS servers, the same
rem    firewall_<stamp>.wfw          with /firewall: the firewall policy from
rem                                    before, restore with
rem                                    netsh advfirewall import "<file>"
rem =====================================================================

set "DO_FIREWALL=0"
set "ASSUME_YES=0"
set "ENDACTION=ask"
set "DRYRUN=0"
set "FORCE=0"
set "VERIFY=0"
set "RESTORE=0"
set "NOMENU=0"
set "RC=0"
set "STEPNUM=0"
set "FAILS=0"

rem ---------- parse arguments ------------------------------------------
:parse
if "%~1"=="" goto :parsed
if /i "%~1"=="/firewall" set "DO_FIREWALL=1"
if /i "%~1"=="/y"        set "ASSUME_YES=1"
if /i "%~1"=="/force"    set "FORCE=1"
if /i "%~1"=="/verify"   set "VERIFY=1"
if /i "%~1"=="/restore"  set "RESTORE=1"
if /i "%~1"=="/restart"  set "ENDACTION=restart"
if /i "%~1"=="/shutdown" set "ENDACTION=shutdown"
if /i "%~1"=="/none"     set "ENDACTION=none"
if /i "%~1"=="/dryrun"   set "DRYRUN=1"
if /i "%~1"=="/nomenu"   set "NOMENU=1"
if /i "%~1"=="/?"        goto :usage
if /i "%~1"=="-h"        goto :usage
shift /1
goto :parse
:parsed

rem ---------- menu, shown when double-clicked with no arguments ---------
rem  Double-clicking passes no arguments, so offer the things you
rem  would actually want. Anything given on the command line skips this.
rem  /nomenu is internal: it is what the elevated copy gets relaunched
rem  with, so the menu is not shown a second time after the UAC prompt.
if not "%ALLARGS%"=="" goto :nomenu
if "%NOMENU%"=="1" goto :nomenu

:menu
cls
echo ===============================================================
echo   NETWORK STACK RESET  -  reboot required
echo ===============================================================
echo.
echo   What do you want to do?
echo.
echo     [1]  RUN THE RESET        (default - just press Enter)
echo          Resets the whole network stack. Needs admin rights,
echo          and the machine has to reboot afterwards.
echo.
echo     [2]  DRY RUN              (safe - changes nothing)
echo          Print every command it would run, then stop.
echo.
echo     [3]  VERIFY               (safe - changes nothing)
echo          Re-run the connectivity checks after a reboot and add
echo          the results to the last reset log.
echo.
echo     [4]  PUT STATIC SETTINGS BACK
echo          Only if VERIFY says a static IP, route or DNS server went
echo          missing. Shows you what it saved and asks first.
echo.
set "SEL=1"
set /p "SEL=  Choose 1 to 4, or press Enter for 1: "
if "!SEL!"=="1" ( set "RELAUNCH=/nomenu" & goto :nomenu )
if "!SEL!"=="2" ( set "DRYRUN=1" & goto :nomenu )
if "!SEL!"=="3" ( set "VERIFY=1" & goto :nomenu )
if "!SEL!"=="4" ( set "RESTORE=1" & set "RELAUNCH=/restore" & goto :nomenu )
echo.
echo   That was not one of the options. Try again.
echo.
pause
goto :menu

:nomenu

rem ---------- re-launch as administrator if needed ----------------------
rem  The path and the arguments get embedded in a single-quoted PowerShell
rem  string below, so a single quote in either one would end that string
rem  early - a folder like C:\Users\Bob's PC breaks the launch outright,
rem  and an argument could inject PowerShell of its own. PowerShell escapes
rem  a quote inside a single-quoted string by doubling it, so do that.
rem  The "if defined" guard is not decorative: on an undefined variable cmd
rem  does not perform the substitution at all and leaks the literal text,
rem  and the substitution has to be !delayed! so it happens after the guard.
set "PSSCRIPT=%SCRIPT:'=''%"
set "PSARGS="
if defined RELAUNCH set "PSARGS=!RELAUNCH:'=''!"

rem  Mid-reset there is no network, and cmd reads a batch file from disk line
rem  by line, so a copy on a network share would stop half way through.
if "%DRYRUN%"=="0" if "%VERIFY%"=="0" if "!SCRIPTDIR:~0,2!"=="\\" goto :unc_abort

rem  /verify only reads, and /dryrun only prints, so neither needs elevating.
rem  fltmc rather than "net session": that one also fails when the Server
rem  service is off, and then the elevated copy relaunches itself forever.
if "%DRYRUN%"=="0" if "%VERIFY%"=="0" (
    fltmc >nul 2>&1
    if errorlevel 1 (
        echo Administrator rights are required - re-launching elevated...
        if not defined PSARGS (
            powershell -NoProfile -Command "try { Start-Process -FilePath '!PSSCRIPT!' -Verb RunAs -ErrorAction Stop } catch { exit 1 }"
        ) else (
            powershell -NoProfile -Command "try { Start-Process -FilePath '!PSSCRIPT!' -ArgumentList '!PSARGS!' -Verb RunAs -ErrorAction Stop } catch { exit 1 }"
        )
        if errorlevel 1 (
            echo.
            echo Elevation was declined - nothing has been changed.
            echo.
            pause
        )
        exit /b
    )
)

rem ---------- set up logging -------------------------------------------
set "LOGDIR=%SCRIPTDIR%netreset-logs"
if not exist "%LOGDIR%" mkdir "%LOGDIR%" 2>nul
>"%LOGDIR%\write.test" echo ok 2>nul
if not exist "%LOGDIR%\write.test" (
    set "LOGDIR=%TEMP%\netreset-logs"
    if not exist "!LOGDIR!" mkdir "!LOGDIR!" 2>nul
)
del "%LOGDIR%\write.test" 2>nul

set "STAMP=%RANDOM%"
for /f "delims=" %%A in ('powershell -NoProfile -Command "Get-Date -Format yyyy-MM-dd_HHmmss"') do set "STAMP=%%A"
set "LOG=%LOGDIR%\netreset_%STAMP%.log"
rem  their own names, so /verify never mistakes either for the last reset
if "%RESTORE%"=="1" set "LOG=%LOGDIR%\netreset-restore_%STAMP%.log"
if "%DRYRUN%"=="1" set "LOG=%LOGDIR%\netreset-dryrun_%STAMP%.log"
set "BACKUP=%LOGDIR%\netsh-config_%STAMP%.txt"
set "DNSBAK=%LOGDIR%\dns-static_%STAMP%.txt"
set "WSBAK=%LOGDIR%\winsock-catalog_%STAMP%.txt"
set "STATBAK=%LOGDIR%\static-ip_%STAMP%.txt"
set "FWBAK=%LOGDIR%\firewall_%STAMP%.wfw"

if "%VERIFY%"=="1" goto :verify_mode

>"%LOG%" echo Windows network reset - started %DATE% %TIME%
>>"%LOG%" echo Computer: %COMPUTERNAME%   User: %USERNAME%   Session: %SESSIONNAME%
>>"%LOG%" echo Options: firewall=%DO_FIREWALL% endaction=%ENDACTION% dryrun=%DRYRUN% force=%FORCE%
>>"%LOG%" echo.

rem ---------- refuse to cut the branch we are sitting on -----------------
set "REMOTE=0"
if defined SESSIONNAME if /i not "%SESSIONNAME%"=="Console" set "REMOTE=1"
if defined CLIENTNAME set "REMOTE=1"
if "%REMOTE%"=="1" if "%FORCE%"=="0" goto :remote_abort

if "%RESTORE%"=="1" goto :restore_mode

rem ---------- find static addresses and routes, before asking -----------
rem  netsh int ip reset puts every adapter on DHCP. On a machine with a
rem  static address that is a changed IP at best and no network at worst, so
rem  look first and say so on the confirmation screen.
set "HAS_STATIC_IP=0"
call :capture_static
if exist "%STATBAK%" for %%F in ("%STATBAK%") do if %%~zF GTR 0 set "HAS_STATIC_IP=1"

rem Only clear when double-clicked. %ALLARGS% is populated when the debloat script
rem calls this with /y /none - clearing there wipes the scrollback of everything the
rem script has done up to this point, which is exactly what you want to read afterwards.
if "%ALLARGS%"=="" cls
echo ===============================================================
echo   WINDOWS NETWORK STACK RESET
echo ===============================================================
echo.
echo   This releases your IP, flushes the DNS/NetBIOS/ARP caches and
echo   resets the TCP/IP, IPv6, Winsock and WinHTTP proxy stacks.
if "%DO_FIREWALL%"=="1" echo   It will ALSO reset Windows Firewall, deleting custom rules.
echo.
if "%HAS_STATIC_IP%"=="1" (
    echo   Static settings found. They are saved, and put back at the end:
    call :list_static "%STATBAK%"
    echo.
)
if not "%STATIC_RC%"=="0" (
    echo   WARNING: could not check for static IP addresses. If you have any,
    echo   the reset REMOVES them and this script cannot put them back.
    echo.
)
echo   You will have no network connectivity until the machine
echo   reboots. Save your work first.
echo.
echo   Log:    %LOG%
echo   Backup: %BACKUP%
if "%DRYRUN%"=="1" echo   *** DRY RUN - nothing will actually be changed ***
echo.

rem  set /p rather than choice, so a mistyped key does not beep at the
rem  console - choice.exe always beeps on a key outside its list and no
rem  flag turns that off. Only Y continues, same as before.
rem  The attempt counter matters: set /p returns an empty string instantly
rem  when stdin is not a console, which would otherwise spin this loop
rem  forever if the script were ever driven non-interactively without /y.
if "%DRYRUN%"=="1" goto :confirmed
rem  /y means nobody is reading the warning above, so do not reset blind
if "%ASSUME_YES%"=="1" if not "%STATIC_RC%"=="0" goto :static_abort
if "%ASSUME_YES%"=="1" goto :confirmed
set "TRIES=0"
:confirm
set "YN="
set /p "YN=  Continue? [Y/N] "
if /i "!YN!"=="Y" goto :confirmed
if /i "!YN!"=="YES" goto :confirmed
if /i "!YN!"=="N" goto :aborted
if /i "!YN!"=="NO" goto :aborted
set /a TRIES+=1
if !TRIES! GEQ 10 (
    echo.
    echo   No usable answer after 10 attempts - cancelling.
    goto :aborted
)
echo   Type Y to continue, or N to cancel.
goto :confirm
:confirmed

echo.
echo ---------------------------------------------------------------
echo  PRE-FLIGHT
echo ---------------------------------------------------------------

rem ---------- back up current config before touching anything -----------
echo.
echo Saving netsh configuration backup...
if "%DRYRUN%"=="0" (
    netsh dump > "%BACKUP%" 2>&1
    set "BKSIZE=0"
    for %%F in ("%BACKUP%") do set "BKSIZE=%%~zF"
    if !BKSIZE! GTR 0 (echo      [ ok ] !BACKUP!) else (echo      [FAIL] could not write backup)
) else (
    echo      netsh dump  ^>  "%BACKUP%"
)

rem ---------- record the Winsock providers before we wipe them ----------
rem  netsh winsock reset removes third-party layered service providers -
rem  VPN clients, VMware, proxies, some AV. netsh dump does not cover
rem  them, so if networking misbehaves afterwards this file is the only
rem  record of what used to be registered. It is ~540 lines, hence its
rem  own file rather than burying the main log.
echo.
echo Saving the Winsock provider catalog...
if "%DRYRUN%"=="0" (
    call :capture_winsock
    echo      [ ok ] !WSCOUNT! providers - winsock-catalog_%STAMP%.txt
    >>"%LOG%" echo Winsock catalog saved to !WSBAK! - entries: !WSCOUNT!
) else (
    echo      netsh winsock show catalog  ^>  "%WSBAK%"
)

rem ---------- note the WinHTTP proxy, because the reset clears it --------
echo.
echo Noting the system-wide WinHTTP proxy (the reset clears it)...
>>"%LOG%" echo WinHTTP proxy before the reset:
for /f "delims=" %%A in ('netsh winhttp show proxy 2^>nul') do (
    echo      %%A
    >>"%LOG%" echo     %%A
)

rem ---------- remember statically configured DNS servers ----------------
rem  read straight from the registry: locale independent, and it only
rem  returns servers that were set by hand, not ones handed out by DHCP
echo.
echo Looking for statically configured DNS servers...
set "HAS_STATIC_DNS=0"
call :capture_dns
for %%F in ("%DNSBAK%") do if %%~zF GTR 0 set "HAS_STATIC_DNS=1"
if "%HAS_STATIC_DNS%"=="1" (
    >>"%LOG%" echo Static DNS servers found before reset:
    for /f "usebackq tokens=1,2 delims=|" %%A in ("%DNSBAK%") do (
        echo      %%A  ^>  %%B
        >>"%LOG%" echo     %%A = %%B
    )
    echo.
    echo      Saved - these get re-applied after the reset.
) else (
    echo      None found - every adapter takes its DNS from DHCP.
    >>"%LOG%" echo No statically configured DNS servers found.
    del "%DNSBAK%" 2>nul
)
>>"%LOG%" echo.

rem ---------- baseline connectivity, for comparison afterwards ----------
echo.
echo Recording a connectivity baseline...
>>"%LOG%" echo --- BASELINE (before reset) ---
set "GW="
call :find_gateway
if defined GW (
    call :check_ping "Default gateway !GW!" "!GW!"
) else (
    echo      No default gateway found
    echo        [none]
    >>"%LOG%" echo CHECK: no default gateway found
)
call :check_net
call :check_dns

rem ---------- the actual work -------------------------------------------
echo.
echo ---------------------------------------------------------------
echo  RESET
echo ---------------------------------------------------------------

set "CMD=ipconfig /all"
call :step "Record current adapter configuration in the log"

set "CMD=ipconfig /release"
call :step "Release IPv4 DHCP leases"

set "CMD=ipconfig /release6"
call :step "Release IPv6 DHCP leases"

set "CMD=ipconfig /flushdns"
call :step "Flush the DNS resolver cache"

set "CMD=nbtstat -R"
call :step "Purge the NetBIOS name cache"

set "CMD=nbtstat -RR"
call :step "Release and refresh NetBIOS names"

set "CMD=arp -d *"
call :step "Clear the ARP cache"

set "CMD=netsh int ip reset "%LOGDIR%\ipreset_%STAMP%.log""
call :step "Reset the TCP/IPv4 stack"

set "CMD=netsh int ipv6 reset "%LOGDIR%\ipv6reset_%STAMP%.log""
call :step "Reset the TCP/IPv6 stack"

set "CMD=netsh winsock reset"
call :step "Reset the Winsock catalog"

set "CMD=netsh winhttp reset proxy"
call :step "Clear the system-wide WinHTTP proxy"

if "%DO_FIREWALL%"=="1" call :reset_firewall

rem  the ip reset above puts every adapter on DHCP, for its address as well
rem  as its DNS. Put the saved settings back before renewing any lease, the
rem  addresses first: the routes and DNS servers are reached through them.
if "%HAS_STATIC_IP%"=="1" call :restore_static
if "%HAS_STATIC_DNS%"=="1" call :restore_dns

set "CMD=ipconfig /renew"
call :step "Request a fresh IPv4 lease"

set "CMD=ipconfig /registerdns"
call :step "Re-register this machine in DNS"

rem ---------- summary ---------------------------------------------------
echo.
echo ===============================================================
if "%FAILS%"=="0" (
    echo   All %STEPNUM% steps completed without errors.
) else (
    echo   %STEPNUM% steps run, %FAILS% reported an error - check the log.
    echo   Some errors are normal here. The two TCP/IP resets often report one:
    echo   Windows refuses a single entry and resets the rest. Renewing a lease
    echo   can fail too, until the reboot has re-armed the Winsock catalog.
)
echo   Log: %LOG%
echo ===============================================================
>>"%LOG%" echo.
>>"%LOG%" echo Finished %DATE% %TIME% - %STEPNUM% steps, %FAILS% failures.

echo.
echo   A REBOOT IS REQUIRED for the Winsock and TCP/IP resets to apply.
if "%RC%"=="3" (
    echo.
    echo   SOME STATIC SETTINGS WERE NOT PUT BACK. The log names them. After
    echo   the reboot, run:  net-reset-reboot.bat /restore
)
if "%RC%%DRYRUN%"=="00" if not "%HAS_STATIC_IP%%HAS_STATIC_DNS%"=="00" echo   Your static settings were put back. /verify checks they stuck.
echo.
echo   Once it is back up, run:  net-reset-reboot.bat /verify
echo   That re-runs the checks above and appends them to the same log,
echo   so you can see whether any of this actually helped.
echo.

if "%DRYRUN%"=="1" (
    echo Dry run complete - no changes were made.
    goto :done
)

rem  Same reasoning as the Continue prompt: no console beep, and a bounded
rem  loop. If no answer can be read at all, the safe fallback is to leave
rem  the machine running rather than reboot it out from under someone.
if /i not "%ENDACTION%"=="ask" goto :act
set "TRIES=0"
:endask
set "EA="
set /p "EA=  Restart now [R], shut down [S], or do nothing [N]? "
if /i "!EA!"=="R" set "ENDACTION=restart"
if /i "!EA!"=="S" set "ENDACTION=shutdown"
if /i "!EA!"=="N" set "ENDACTION=none"
if /i not "!ENDACTION!"=="ask" goto :act
set /a TRIES+=1
if !TRIES! GEQ 10 (
    echo.
    echo   No usable answer after 10 attempts - leaving the machine running.
    set "ENDACTION=none"
    goto :act
)
echo   Type R, S or N.
goto :endask

:act
echo.
if /i "%ENDACTION%"=="restart" (
    echo Restarting in 15 seconds.  Run  shutdown /a  to cancel.
    shutdown /r /t 15 /c "Network stack reset complete - restarting in 15 seconds..."
)
if /i "%ENDACTION%"=="shutdown" (
    echo Shutting down in 15 seconds.  Run  shutdown /a  to cancel.
    shutdown /s /t 15 /c "Network stack reset complete - shutting down in 15 seconds..."
)
if /i "%ENDACTION%"=="none" (
    echo Reboot when you are ready - the network stays broken until you do.
)

:done
echo.
if "%ASSUME_YES%"=="0" pause
endlocal & exit /b %RC%

rem =====================================================================
rem  /verify - the other half of the baseline taken before the reset
rem =====================================================================
:verify_mode
set "PREVLOG="
for /f "delims=" %%A in ('dir /b /a-d /o-d "%LOGDIR%\netreset_*.log" 2^>nul') do if not defined PREVLOG set "PREVLOG=%LOGDIR%\%%A"
if defined PREVLOG (set "LOG=%PREVLOG%") else (set "LOG=%LOGDIR%\verify_%STAMP%.log")

cls
echo ===============================================================
echo   POST-RESET VERIFICATION
echo ===============================================================
echo.
if defined PREVLOG (
    echo   Appending to the log from the last reset:
) else (
    echo   No previous reset log found, starting a new one:
)
echo   %LOG%
echo.
>>"%LOG%" echo.
>>"%LOG%" echo --- VERIFY (after reset) - %DATE% %TIME% ---

echo Re-running the connectivity checks...
echo.
set "GW="
call :find_gateway
if defined GW (
    call :check_ping "Default gateway !GW!" "!GW!"
) else (
    echo      No default gateway found
    echo        [none]
    >>"%LOG%" echo CHECK: no default gateway found
)
call :check_net
call :check_dns

echo.
echo Static IP addresses and routes:
rem  the saved file has the same stamp as the log it belongs to, so this
rem  never compares against settings from some older reset
set "STATBAK="
if defined PREVLOG for %%F in ("%PREVLOG%") do set "PREVNAME=%%~nF"
if defined PREVLOG set "STATBAK=!LOGDIR!\static-ip_!PREVNAME:~9!.txt"
if defined STATBAK if not exist "!STATBAK!" set "STATBAK="
if defined STATBAK (
    call :check_static
    if errorlevel 1 (
        echo      SOMETHING IS MISSING - put it back with:
        echo        net-reset-reboot.bat /restore
    ) else (
        echo      [ ok ] everything saved before the reset is in place
    )
) else (
    echo      None were saved by the last reset.
)

echo.
echo Statically configured DNS servers right now:
call :show_dns

echo.
echo ===============================================================
echo   Compare these against the BASELINE section higher up in:
echo   %LOG%
echo ===============================================================
echo.
pause
endlocal
exit /b 0

rem =====================================================================
rem  /restore - put back what the last reset saved, and nothing else
rem =====================================================================
:restore_mode
set "STATBAK="
set "DNSBAK="
for /f "delims=" %%A in ('dir /b /a-d /o-n "%LOGDIR%\static-ip_*.txt" 2^>nul') do if not defined STATBAK set "STATBAK=%LOGDIR%\%%A"
for /f "delims=" %%A in ('dir /b /a-d /o-n "%LOGDIR%\dns-static_*.txt" 2^>nul') do if not defined DNSBAK set "DNSBAK=%LOGDIR%\%%A"
cls
echo ===============================================================
echo   PUT STATIC SETTINGS BACK
echo ===============================================================
echo.
if not defined STATBAK if not defined DNSBAK (
    echo   Nothing to put back: no saved static settings were found in
    echo   !LOGDIR!
    echo.
    goto :done
)
if defined STATBAK (
    echo   From !STATBAK!
    call :list_static "!STATBAK!"
    echo.
)
if defined DNSBAK (
    echo   From !DNSBAK!
    call :list_dns "!DNSBAK!"
    echo.
)
if "%DRYRUN%"=="1" goto :restore_go
if "%ASSUME_YES%"=="1" goto :restore_go
set "YN="
set /p "YN=  Put these back? [Y/N] "
if /i "!YN!"=="Y" goto :restore_go
if /i "!YN!"=="YES" goto :restore_go
goto :aborted
:restore_go
if defined STATBAK call :restore_static
if defined DNSBAK call :restore_dns
echo.
echo   Log: %LOG%
goto :done

rem =====================================================================
rem  helpers
rem
rem  The PowerShell one-liners below live in their own subroutines on
rem  purpose. Inside a parenthesised IF block cmd would treat the pipes
rem  and brackets in them as its own syntax and the line would not parse.
rem =====================================================================

rem  :capture_static - static addresses and routes, one per line, as
rem      A|adapter guid|adapter name|address|prefix length
rem      R|adapter guid|adapter name|destination|next hop|metric
rem      P|destination,mask,gateway,metric        (added with: route -p add)
rem  The persistent store is what Windows loads at boot: hand-set addresses,
rem  never leases. On real adapters the live addresses marked Manual are
rem  added too. Adapters are saved by GUID, which survives a rename.
rem  STATIC_RC is 0 when the answer can be trusted, even if it is "none".
:capture_static
set "PS=$ErrorActionPreference = 'Stop'; try {"
set "PS=!PS! $ad = @(Get-NetAdapter); $live = @(Get-NetIPAddress); $rl = @(Get-NetRoute);"
set "PS=!PS! $per = @(Get-NetIPAddress -PolicyStore PersistentStore -ErrorAction SilentlyContinue);"
set "PS=!PS! $rp = @(Get-NetRoute -PolicyStore PersistentStore -ErrorAction SilentlyContinue);"
set "PS=!PS! $off = @(Get-NetIPInterface -AddressFamily IPv4 | Where-Object { [string]$_.Dhcp -eq 'Disabled' } | ForEach-Object { $_.InterfaceIndex });"
set "PS=!PS! $k = 'HKLM:\SYSTEM\CurrentControlSet\Services\Tcpip\Parameters\PersistentRoutes'; $old = @(); if (Test-Path $k) { $old = @((Get-Item $k).Property | Where-Object { $_ }) };"
set "PS=!PS! $dup = @{}; foreach ($o in $old) { $f = $o -split ','; $bits = 0; foreach ($b in ([ipaddress]$f[1]).GetAddressBytes()) { $bits += ([Convert]::ToString($b, 2) -replace '0', '').Length }; $dup[$f[0] + '/' + $bits + '>' + $f[2]] = 1 };"
set "PS=!PS! foreach ($a in $ad) { $i = $a.ifIndex; $h = '|' + $a.InterfaceGuid + '|' + $a.Name + '|'; $seen = @{};"
set "PS=!PS! $ips = @($per | Where-Object { $_.InterfaceIndex -eq $i }); if ($a.HardwareInterface) { $ips += @($live | Where-Object { $_.InterfaceIndex -eq $i -and [string]$_.PrefixOrigin -eq 'Manual' }) };"
set "PS=!PS! foreach ($x in $ips) { $ip = [string]$x.IPAddress; if ($ip -like 'fe80:*' -or $ip -like '169.254.*' -or $seen[$ip]) { continue }; $seen[$ip] = 1; 'A' + $h + $ip + '|' + $x.PrefixLength };"
set "PS=!PS! $rts = @($rp | Where-Object { $_.InterfaceIndex -eq $i }); if ($a.HardwareInterface -and $off -contains $i) { $rts += @($rl | Where-Object { $_.InterfaceIndex -eq $i -and $_.DestinationPrefix -eq '0.0.0.0/0' }) };"
set "PS=!PS! foreach ($x in $rts) { $key = $x.DestinationPrefix + '>' + $x.NextHop; if ($dup[$key] -or $seen[$key]) { continue }; $seen[$key] = 1; 'R' + $h + $x.DestinationPrefix + '|' + $x.NextHop + '|' + $x.RouteMetric } };"
set "PS=!PS! foreach ($o in $old) { 'P|' + $o }; exit 0 } catch { [Console]::Error.WriteLine('static settings: ' + $_.Exception.Message); exit 1 }"
powershell -NoProfile -Command "!PS!" > "%STATBAK%" 2>>"%LOG%"
set "STATIC_RC=%errorlevel%"
for %%F in ("%STATBAK%") do if "%%~zF"=="0" del "%STATBAK%" 2>nul
if "%STATIC_RC%"=="0" (
    if exist "%STATBAK%" (
        >>"%LOG%" echo Static addresses and routes found before the reset:
        >>"%LOG%" type "%STATBAK%"
    ) else (
        >>"%LOG%" echo No static addresses or routes found.
    )
) else (
    >>"%LOG%" echo Could not read the static addresses and routes.
    rem  half a list is worse than none: it would look complete
    del "%STATBAK%" 2>nul
)
>>"%LOG%" echo.
exit /b 0

rem  :list_static <file> - the saved settings, readable
:list_static
for /f "usebackq tokens=1-6 delims=|" %%A in ("%~1") do (
    if "%%A"=="A" echo      %%C  address %%D/%%E
    if "%%A"=="R" echo      %%C  route %%D via %%E
    if "%%A"=="P" echo      persistent route %%B
)
exit /b 0

rem  :list_dns <file> - the saved DNS servers, readable
:list_dns
for /f "usebackq tokens=1,2 delims=|" %%A in ("%~1") do echo      %%A  DNS %%B
exit /b 0

rem  :restore_static - put the saved addresses and routes back
rem  Each entry is tried on its own, so one bad adapter does not stop the
rem  rest. Whatever is still live is removed first, because adding an
rem  address that exists fails. Success is then judged by reading the
rem  settings back, not by the commands having run.
:restore_static
set /a STEPNUM+=1
set "N=0!STEPNUM!"
echo.
echo [!N:~-2!] Put static IP addresses and routes back
echo      New-NetIPAddress, New-NetRoute and route -p add, from the saved file
>>"%LOG%" echo === [!N:~-2!] Put static IP addresses and routes back
>>"%LOG%" echo     source: !STATBAK!
if "%DRYRUN%"=="1" (
    echo      [dry ] skipped
    >>"%LOG%" echo     result: skipped - dry run
    if "%RESTORE%"=="0" del "!STATBAK!" 2>nul
    exit /b 0
)
set "PS=$ad = @(Get-NetAdapter); $waited = $false; foreach ($l in Get-Content -LiteralPath $env:STATBAK) { $f = $l -split '\|';"
set "PS=!PS! if ($f[0] -eq 'P') { if (-not $waited) { Start-Sleep -Seconds 3; $waited = $true }; $r = $f[1] -split ','; 'route -p add ' + $f[1]; & ($env:SystemRoot + '\System32\route.exe') -p add $r[0] mask $r[1] $r[2] metric $r[3]; continue };"
set "PS=!PS! $a = $ad | Where-Object { $_.InterfaceGuid -eq $f[1] } | Select-Object -First 1; if (-not $a) { '    adapter not present, skipped: ' + $f[2]; continue }; $i = $a.ifIndex;"
set "PS=!PS! try { if ($f[0] -eq 'A') { Remove-NetIPAddress -InterfaceIndex $i -IPAddress $f[3] -Confirm:$false -ErrorAction SilentlyContinue; $null = New-NetIPAddress -InterfaceIndex $i -IPAddress $f[3] -PrefixLength $f[4] -ErrorAction Stop }"
set "PS=!PS! elseif ($f[0] -eq 'R') { Remove-NetRoute -InterfaceIndex $i -DestinationPrefix $f[3] -NextHop $f[4] -Confirm:$false -ErrorAction SilentlyContinue; $null = New-NetRoute -InterfaceIndex $i -DestinationPrefix $f[3] -NextHop $f[4] -RouteMetric $f[5] -ErrorAction Stop };"
set "PS=!PS! '    set: ' + $a.Name + ' ' + $f[3] } catch { '    FAILED: ' + $a.Name + ' ' + $f[3] + ' - ' + $_.Exception.Message.Split([char]10)[0] } }"
powershell -NoProfile -Command "!PS!" >>"%LOG%" 2>&1
call :check_static
if errorlevel 1 (
    set /a FAILS+=1
    set "RC=3"
    echo      [FAIL] not everything went back - the log names what is missing
    >>"%LOG%" echo     result: FAILED
) else (
    echo      [ ok ] read back and checked
    >>"%LOG%" echo     result: ok
)
>>"%LOG%" echo.
exit /b 0

rem  :check_static - is everything in STATBAK in the persistent store, the
rem  one Windows loads at boot? Errorlevel 1 if anything is missing.
:check_static
set "PS=$bad = 0; $ad = @(Get-NetAdapter); $ips = @(Get-NetIPAddress -PolicyStore PersistentStore -ErrorAction SilentlyContinue); $rts = @(Get-NetRoute -PolicyStore PersistentStore -ErrorAction SilentlyContinue);"
set "PS=!PS! $k = 'HKLM:\SYSTEM\CurrentControlSet\Services\Tcpip\Parameters\PersistentRoutes'; $old = @(); if (Test-Path $k) { $old = @((Get-Item $k).Property) };"
set "PS=!PS! foreach ($l in @(Get-Content -LiteralPath $env:STATBAK -ErrorAction Stop)) { $f = $l -split '\|'; $ok = $false; if ($f[0] -eq 'P') { $ok = $old -contains $f[1]; $what = 'route ' + $f[1] }"
set "PS=!PS! else { $a = $ad | Where-Object { $_.InterfaceGuid -eq $f[1] } | Select-Object -First 1; $what = $f[2] + ' ' + $f[3]; if (-not $a) { '    not checked, adapter not present: ' + $what; continue }; $i = $a.ifIndex;"
set "PS=!PS! if ($f[0] -eq 'A') { $ok = @($ips | Where-Object { $_.InterfaceIndex -eq $i -and $_.IPAddress -eq $f[3] -and [string]$_.PrefixLength -eq $f[4] }).Count -gt 0 }"
set "PS=!PS! else { $ok = @($rts | Where-Object { $_.InterfaceIndex -eq $i -and $_.DestinationPrefix -eq $f[3] -and $_.NextHop -eq $f[4] }).Count -gt 0 } };"
set "PS=!PS! if ($ok) { '    in place: ' + $what } else { $bad++; '    MISSING: ' + $what } }; exit [int]($bad -gt 0)"
>>"%LOG%" echo Checking the static addresses and routes:
powershell -NoProfile -Command "!PS!" >>"%LOG%" 2>&1
exit /b %errorlevel%

rem  :reset_firewall - export the policy first; no export, no reset
:reset_firewall
if "%DRYRUN%"=="0" (
    netsh advfirewall export "%FWBAK%" >>"%LOG%" 2>&1
    if not exist "%FWBAK%" (
        set /a FAILS+=1
        echo.
        echo [--] Reset Windows Firewall to default rules
        echo      [FAIL] could not save the current rules, so they were left alone
        >>"%LOG%" echo Firewall NOT reset: the policy export failed.
        exit /b 0
    )
    >>"%LOG%" echo Firewall policy saved to !FWBAK!
)
set "CMD=netsh advfirewall reset"
call :step "Reset Windows Firewall to default rules"
exit /b 0

rem  :capture_dns - list adapters with hand-set DNS as  name|servers|guid,
rem  one line for IPv4 and one for IPv6. The restore goes by the guid.
:capture_dns
powershell -NoProfile -Command "Get-NetAdapter | ForEach-Object { foreach ($v in 'Tcpip', 'Tcpip6') { $p = 'HKLM:\SYSTEM\CurrentControlSet\Services\' + $v + '\Parameters\Interfaces\' + $_.InterfaceGuid; $ns = [string](Get-ItemProperty -Path $p -Name NameServer -ErrorAction SilentlyContinue).NameServer; $ns = (@($ns -split '[,\s\0]+' | Where-Object { $_ }) -join ','); if ($ns) { $_.Name + '|' + $ns + '|' + $_.InterfaceGuid } } }" > "%DNSBAK%" 2>nul
exit /b 0

rem  :show_dns - print the static DNS servers as they stand right now
:show_dns
call :capture_dns
set "FOUND=0"
for %%F in ("%DNSBAK%") do if %%~zF GTR 0 set "FOUND=1"
if "%FOUND%"=="1" (
    for /f "usebackq tokens=1,2 delims=|" %%A in ("%DNSBAK%") do (
        echo      %%A  ^>  %%B
        >>"%LOG%" echo     DNS now: %%A = %%B
    )
) else (
    echo      None - every adapter is on DHCP-supplied DNS.
    >>"%LOG%" echo     DNS now: none set statically
)
del "%DNSBAK%" 2>nul
exit /b 0

rem  :capture_winsock - save the provider catalog and count the entries
:capture_winsock
set "WSCOUNT=?"
netsh winsock show catalog > "%WSBAK%" 2>&1
for /f "delims=" %%A in ('powershell -NoProfile -Command "(Select-String -LiteralPath $env:WSBAK -Pattern 'Entry Type' -SimpleMatch).Count"') do set "WSCOUNT=%%A"
exit /b 0

rem  :find_gateway - lowest-metric IPv4 default gateway, into GW
:find_gateway
for /f "delims=" %%A in ('powershell -NoProfile -Command "(Get-NetRoute -DestinationPrefix 0.0.0.0/0 -ErrorAction SilentlyContinue | Sort-Object RouteMetric | Select-Object -First 1).NextHop"') do set "GW=%%A"
exit /b 0

rem  :restore_dns - write the saved DNS servers back onto their adapters
:restore_dns
set /a STEPNUM+=1
set "N=0!STEPNUM!"
echo.
echo [!N:~-2!] Restore statically configured DNS servers
echo      Set-DnsClientServerAddress, from the saved file
>>"%LOG%" echo === [!N:~-2!] Restore statically configured DNS servers
>>"%LOG%" echo     source: %DNSBAK%
if "%DRYRUN%"=="1" (
    echo      [dry ] skipped
    >>"%LOG%" echo     result: skipped - dry run
    if "%RESTORE%"=="0" del "%DNSBAK%" 2>nul
    exit /b 0
)
rem  One adapter at a time, not one pipeline. A single bad adapter - say one
rem  that is Not Present on this machine but still carries static DNS in the
rem  registry - used to abort the whole restore via -ErrorAction Stop, so
rem  every adapter after it was silently skipped and the step reported one
rem  vague failure. Now each is tried on its own, the log names the ones that
rem  fail, and the dns-static file stays so /restore can try again. By guid
rem  where the line has one: a name with an accent in it does not survive
rem  the trip through a cmd redirect. Older files have only the name.
powershell -NoProfile -Command "$ad = @(Get-NetAdapter); $bad = @(); foreach ($line in Get-Content -LiteralPath $env:DNSBAK) { $a, $s, $g = $line -split '\|'; try { $n = $ad | Where-Object { ($g -and $_.InterfaceGuid -eq $g) -or (-not $g -and $_.Name -eq $a) } | Select-Object -First 1; if (-not $n) { throw 'adapter not present' }; Set-DnsClientServerAddress -InterfaceIndex $n.ifIndex -ServerAddresses @($s -split '[,\0]+' | Where-Object { $_ }) -ErrorAction Stop; '    ok: ' + $n.Name + ' -> ' + $s } catch { $bad += $a; '    FAILED: ' + $a + ' - ' + $_.Exception.Message.Split([char]10)[0] } }; if ($bad.Count) { '    could not restore: ' + ($bad -join ', '); exit 1 }" >>"%LOG%" 2>&1
if errorlevel 1 (
    set /a FAILS+=1
    set "RC=3"
    echo      [FAIL] could not restore - servers are listed in the log
    >>"%LOG%" echo     result: FAILED
) else (
    echo      [ ok ]
    >>"%LOG%" echo     result: ok
)
>>"%LOG%" echo.
exit /b 0

rem  :step - runs a command that changes something. Counts towards FAILS.
:step
set /a STEPNUM+=1
set "N=0!STEPNUM!"
echo.
echo [!N:~-2!] %~1
echo      %CMD%
>>"%LOG%" echo === [!N:~-2!] %~1
>>"%LOG%" echo     command: %CMD%
if "%DRYRUN%"=="1" (
    echo      [dry ] skipped
    >>"%LOG%" echo     result: skipped - dry run
    exit /b 0
)
%CMD% >>"%LOG%" 2>&1
set "STEPRC=!errorlevel!"
if not "!STEPRC!"=="0" (
    set /a FAILS+=1
    echo      [FAIL] exit code !STEPRC!
    >>"%LOG%" echo     result: FAILED
) else (
    echo      [ ok ]
    >>"%LOG%" echo     result: ok
)
>>"%LOG%" echo.
exit /b 0

rem  The three checks below are read-only probes. A failure is information,
rem  not an error, so none of them counts towards FAILS: no connectivity is
rem  usually the whole reason someone is running this script. None of them
rem  trusts ping.exe or nslookup: ping can exit 0 when a router answers
rem  "destination host unreachable", and nslookup exits 0 for a name that
rem  does not exist.

rem  :check_ping <label> <address>
:check_ping
set "PINGTO=%~2"
set "PS=$r = Test-Connection -ComputerName $env:PINGTO -Count 2 -ErrorAction SilentlyContinue; if ($r) { $r | Format-Table -AutoSize | Out-String; exit 0 }; 'no reply from ' + $env:PINGTO; exit 1"
call :probe "%~1"
exit /b 0

rem  :check_net - ping first, because it is quick. Plenty of networks drop
rem  ping and are otherwise fine, so then try a real TCP connection, and
rem  last ask Windows itself, which also knows about proxies.
:check_net
set "PS=$ProgressPreference = 'SilentlyContinue'; if (Test-Connection -ComputerName 8.8.8.8 -Count 2 -ErrorAction SilentlyContinue) { 'ping reply from 8.8.8.8'; exit 0 }; 'no ping reply from 8.8.8.8 - some networks block ping, so looking further';"
set "PS=!PS! if (Test-NetConnection -ComputerName 1.1.1.1 -Port 443 -InformationLevel Quiet -WarningAction SilentlyContinue) { 'connected to 1.1.1.1 on TCP port 443'; exit 0 }; 'no TCP connection to 1.1.1.1 port 443';"
set "PS=!PS! if (@(Get-NetConnectionProfile -ErrorAction SilentlyContinue | Where-Object { [string]$_.IPv4Connectivity -eq 'Internet' -or [string]$_.IPv6Connectivity -eq 'Internet' }).Count) { 'Windows reports internet access'; exit 0 }; 'Windows reports no internet access'; exit 1"
call :probe "Internet reachability"
exit /b 0

:check_dns
set "PS=try { Resolve-DnsName -Name www.microsoft.com -DnsOnly -ErrorAction Stop | Select-Object -First 4 | Out-String; exit 0 } catch { $_.Exception.Message; exit 1 }"
call :probe "DNS resolution"
exit /b 0

rem  :probe <label> - run the check in PS and report it
:probe
echo      %~1
>>"%LOG%" echo CHECK: %~1
if "%DRYRUN%"=="1" (
    echo        [dry ] skipped
    >>"%LOG%" echo     result: skipped - dry run
    exit /b 0
)
powershell -NoProfile -Command "!PS!" >>"%LOG%" 2>&1
if errorlevel 1 (
    echo        [down] no response
    >>"%LOG%" echo     result: unreachable
) else (
    echo        [ up ]
    >>"%LOG%" echo     result: reachable
)
>>"%LOG%" echo.
exit /b 0

:unc_abort
echo.
echo   This script is on a network folder:
echo     !SCRIPTDIR!
echo   The reset drops the network, and Windows would lose the script half
echo   way through. Copy it to a folder on this PC and run it from there.
echo   Nothing was changed.
echo.
if "%ASSUME_YES%"=="0" pause
endlocal
exit /b 2

:static_abort
echo.
echo   Stopped before changing anything: the static IP settings could not be
echo   read, so they could not be put back. Run it without /y to decide for
echo   yourself. The reason is in the log.
>>"%LOG%" echo ABORTED: static settings unreadable, and /y was given.
endlocal
exit /b 3

:remote_abort
echo.
echo ===============================================================
echo   REMOTE SESSION DETECTED
echo ===============================================================
echo.
echo   Session: %SESSIONNAME%   Client: %CLIENTNAME%
echo.
echo   This script releases the IP address and resets the network
echo   stack. Run over Remote Desktop it drops your connection at
echo   the second step, and you will not be able to reconnect to
echo   finish the job or reboot the machine.
echo.
echo   Run it from the console instead. If you genuinely have
echo   another way back in, re-run with  /force
echo.
>>"%LOG%" echo ABORTED: remote session detected and /force was not given.
pause
endlocal
exit /b 2

:aborted
echo.
echo Cancelled - nothing was changed.
>>"%LOG%" echo ABORTED: user declined at the confirmation prompt.
echo.
pause
endlocal
exit /b 1

:usage
echo net-reset-reboot.bat [/firewall] [/y] [/force] [/dryrun]
echo                      [/restart] [/shutdown] [/none]
echo net-reset-reboot.bat /verify
echo net-reset-reboot.bat /restore
echo.
echo   /firewall  also reset Windows Firewall - deletes custom rules
echo   /y         skip the confirmation prompt
echo   /force     run even from a remote session - you will be disconnected
echo   /restart   restart when finished - recommended
echo   /shutdown  shut down when finished
echo   /none      leave the machine running
echo   /dryrun    print the commands without running them
echo   /verify    after the reboot: re-run the connectivity checks only
echo              and append them to the last reset log. Changes nothing.
echo   /restore   put the saved static IPs, routes and DNS servers back, if
echo              /verify says something is missing.
echo.
echo   Exit codes: 0 done, 1 cancelled, 2 refused, 3 static settings not
echo               read or not all put back.
echo.
echo   With no arguments at all it shows a menu.
endlocal
exit /b 0