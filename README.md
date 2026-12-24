# Network Stack Reset

A Windows batch script that resets the TCP/IP, IPv6, Winsock and WinHTTP proxy
stacks, flushes every name and address cache, and logs exactly what it did. Static
IP addresses, gateways, persistent routes and DNS servers are saved first and put back.

**A reboot is required.** Three of the commands it runs only take effect once
Windows reloads the network stack. The script says so, and offers to restart for
you. If you want a fix that works without rebooting, see
[Network Refresh](#if-you-dont-want-to-reboot) instead.

This is the standalone copy of the `net-reset-reboot.bat` that
[winGG10&11](https://github.com/su-Alexis/winGG10-11) writes to the Desktop. The two
are kept byte-identical: if they ever differ, the copy embedded in winGG10&11 is the
current one. winGG10&11 also runs it once as `net-reset-reboot.bat /y /none` (reset,
no prompt, no reboot) and leaves the restart to the end of its own run.

---

## Usage

Double-click it and you get a menu:

```
    [1]  RUN THE RESET        (default - just press Enter)
    [2]  DRY RUN              (safe - changes nothing)
    [3]  VERIFY               (safe - changes nothing)
    [4]  PUT STATIC SETTINGS BACK
```

Or drive it from a command line:

```bat
net-reset-reboot.bat /dryrun     print every command, change nothing
net-reset-reboot.bat             run it (asks before it starts)
net-reset-reboot.bat /verify     after the reboot: did it actually help?
net-reset-reboot.bat /restore    put saved static settings back, if one went missing
net-reset-reboot.bat /?          list every option
```

Passing any flag skips the menu, so existing command lines keep working.

| Flag | Effect |
|---|---|
| `/dryrun` | Print every command without running anything. Needs no admin. |
| `/verify` | Re-run only the connectivity checks and append them to the last log. Changes nothing, needs no admin. |
| `/restore` | Put the static addresses, routes and DNS servers saved by the last reset back on. Shows them and asks first. |
| `/y` | Skip the confirmation prompt. If the static settings cannot be read, it stops instead of resetting blind. |
| `/force` | Run even from a remote session (see below). |
| `/firewall` | Also reset Windows Firewall to defaults. **Deletes custom rules**, after exporting them to a file. No export, no reset. Off by default. |
| `/restart` | Restart when finished. Recommended. |
| `/shutdown` | Shut down when finished. |
| `/none` | Leave the machine running. A reboot is still required. |

It needs administrator rights and elevates itself. Declining the UAC prompt stops
it cleanly without changing anything.

Exit codes:

| Code | Meaning |
|---|---|
| `0` | Finished, or a dry run |
| `1` | Cancelled at the confirmation prompt |
| `2` | Refused: remote session without `/force`, or started from a network folder |
| `3` | Static settings could not be read (nothing was reset) or did not all go back |

## What it does

Up to fifteen steps, in this order (12 and 13 only if you have static settings):

1. Record the current adapter configuration in the log
2. Release IPv4 DHCP leases
3. Release IPv6 DHCP leases
4. Flush the DNS resolver cache
5. Purge the NetBIOS name cache
6. Release and refresh NetBIOS names
7. Clear the ARP cache
8. Reset the TCP/IPv4 stack &nbsp;&nbsp;*(reboot required)*
9. Reset the TCP/IPv6 stack &nbsp;&nbsp;*(reboot required)*
10. Reset the Winsock catalog &nbsp;&nbsp;*(reboot required)*
11. Clear the system-wide WinHTTP proxy
12. Put static IP addresses and routes back
13. Restore statically configured DNS servers
14. Request a fresh IPv4 lease
15. Re-register this machine in DNS

With `/firewall` the firewall reset slots in as step 12 and the rest shift down.

A routing-table flush (`route -f`) is deliberately **not** included: it drops the
default gateway immediately, and a reboot rebuilds the routes anyway.

## Static IP addresses and routes are put back

`netsh int ip reset` puts every adapter on DHCP. A PC with an address set by hand
comes back from the reboot with a different one, or with no network at all.

So before it asks you anything, this script looks for static IPv4 and IPv6
addresses, gateways and persistent routes, and lists what it found on the
confirmation screen. After the reset it puts them back, then reads them back from the
store Windows loads at boot. The step only says ok if everything is there. If they
could not be read in the first place, the screen says so, and `/y` stops.

`/verify` checks them again after the reboot. If something is missing, `/restore`
puts it back from the saved file.

**Not tested on Windows 11: whether a static IP is still there after the reboot.** On
Windows Server 2022 and 2025 the settings came back after a real reset and survived
switching the adapter off and on, but those test machines could not reboot. If you use
a static IP, write it down first and run `/verify` afterwards.

The WinHTTP proxy is not put back, because clearing it is one of the steps. The old
setting is written to the log.

## Custom DNS servers survive

`netsh int ip reset` reverts every adapter to DHCP-supplied DNS. If you have set
resolvers by hand, they are silently lost.

This script reads them, IPv4 and IPv6, from the registry before the reset and writes
them back at step 13. It reads the registry rather than querying adapters because a
disconnected or disabled adapter still has its setting stored but will not report
it to a live query.

Each adapter is restored independently. An adapter that cannot be written — one
that is no longer present but still has a setting in the registry, for instance —
is named in the log and does not stop the others from being restored.

## It refuses to run over Remote Desktop

Step 2 releases the IP address, which severs a remote session with no way back in
to finish the job or reboot the machine. The script detects a remote session and
stops, unless you pass `/force`.

## What it writes

Everything lands in `netreset-logs\` beside the script. If that folder is not
writable it falls back to `%TEMP%`.

| File | Contents |
|---|---|
| `netreset_<stamp>.log` | Readable step-by-step record, with ok/FAIL per step |
| `netsh-config_<stamp>.txt` | Full `netsh` configuration backup |
| `winsock-catalog_<stamp>.txt` | Winsock providers as they were before the reset |
| `ipreset_<stamp>.log` | `netsh`'s own reset logs |
| `static-ip_<stamp>.txt` | Your static addresses, gateways and persistent routes, for `/restore` |
| `dns-static_<stamp>.txt` | Your hand-set DNS servers, for `/restore` |
| `firewall_<stamp>.wfw` | With `/firewall`: the firewall policy from before. Restore it with `netsh advfirewall import` |

To restore the configuration backup:

```bat
netsh -f "netsh-config_<stamp>.txt"
```

A dry run logs to `netreset-dryrun_<stamp>.log` and `/restore` to
`netreset-restore_<stamp>.log`, so `/verify` never mistakes one for the last reset.

## Before and after

Before touching anything it pings the default gateway, checks that the internet is
reachable and resolves a hostname, recording the results as a baseline. Plenty of
networks block ping, so if the internet does not answer one, it tries a TCP
connection and then asks Windows before it says down. After you reboot:

```bat
net-reset-reboot.bat /verify
```

re-runs those same three checks and appends them beneath the baseline in the same
log, so you can see whether the reset changed anything rather than guessing.

A failed check is recorded as information, not an error — no connectivity is
usually the reason you are running this in the first place.

## Design notes

- Nothing destructive happens before the backups exist. The configuration dump,
  the Winsock catalog and your static IP, route and DNS settings are all captured
  first.
- It asks twice: once before starting, once before rebooting. The reboot
  countdown can be cancelled with `shutdown /a`.
- The firewall reset is opt-in, because it deletes custom rules.
- Every command is a standard, documented Microsoft tool: `ipconfig`, `netsh`,
  `nbtstat`, `arp`, `route`, `shutdown`, and PowerShell's networking cmdlets. Nothing
  is downloaded. The only registry access is *reading* DNS and route settings.
- Prompts re-ask quietly on a mistyped key rather than beeping, and give up after
  ten unusable answers so the script cannot hang when another script drives it.

## Caveats

- **The network is down until you reboot.** That is the design, not a fault.
- `netsh winsock reset` removes third-party Winsock providers. VPN clients and
  some security software register these and may need repairing afterwards. The
  catalog is saved first so you have a record of what was there.
- It does not run from a network folder: the reset drops the network, and Windows
  would lose the script half way through. Copy it to the PC first.
- `/firewall` deletes every custom firewall rule. Only pass it if you mean it.

## If you don't want to reboot

[Network Refresh](https://github.com/su-Alexis/Network-Refresh)
(`net-reset-lite.bat`) is the smaller sibling: it flushes the caches and renews the
DHCP leases, and deliberately excludes the three commands that need a restart.
Try that first — if it does not fix the problem, this script is the next step up.

## Related tools

- [winGG10&11](https://github.com/su-Alexis/winGG10-11): the Windows setup script
  that deploys this and the other two tools.
- [Windows Cleanup](https://github.com/su-Alexis/Windows-Cleanup)
  (`cleanup_main.bat`): scan-first temp, cache and memory cleanup.
- [Network Refresh](https://github.com/su-Alexis/Network-Refresh)
  (`net-reset-lite.bat`): clears network caches and renews leases, no reboot.

## Requirements

Windows 10 or 11. Administrator rights (it elevates itself). No dependencies.

## License

MIT - see [LICENSE](LICENSE).
