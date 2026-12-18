# Windows x64 local packaging trial

This is a verification trial, not a qualified Windows release. The
[hosted trials](WINDOWS-OTP-CRYPTO-BUILD-TRIAL.md#observed-hosted-result)
passed native toolchain, CRT and NTFS checks but did not produce or run
a complete installed Windows package. The target is a stock Windows 11
x64 user account with
a local NTFS profile and the built-in .NET Framework and Windows PowerShell.
Windows on ARM, network profiles, junction-based profiles, and POSIX tools
are outside this trial. There is no service, registry registration, auto
updater, firewall change, or internet request at runtime.

## Build on a real Windows x64 machine

The builder uses the versions in `.tool-versions`, the x64 MSVC Rust target,
Git and the x64 Visual C++ development environment. Use an ordinary user
account and a clean checkout, without local scenes or custom build
variables. Use the approved, signed Microsoft x64 app-local CRT from the
active Visual Studio toolset: `Microsoft.VC143.CRT` with supported v143
and `Microsoft.VC145.CRT` with supported v145. The hosted VS2026 trial
selected v145 and confirmed all three app-local DLLs at file version
14.52.37029.0 with Valid Microsoft Authenticode. That is a CRT check,
not a completed Windows package or an OS support declaration.
The build checks the supplied DLL signatures and headers, runs locked Rust tests, builds the Mix release,
compiles the two native console entry points using the Windows .NET
Framework compiler and runs the staged release through the native wall
pair. No third-party runtimes should be installed on the test machine.

In 64-bit Windows PowerShell, from the repository:

```powershell
.\windows\Test-Package.ps1
.\windows\Build-Trial.ps1 -Id trial-a -Output 'C:\Chronos Trials\trial-a.zip' -VcRedist 'C:\path to the approved matching x64 CRT directory'
```

The builder will not overwrite an existing ZIP. It returns the archive
SHA-256. Transfer the digest separately from the ZIP through a trusted
channel. It is an integrity check, not proof of who produced the bundle.
The app and trial package are unsigned. Do not send them to general users
as an installer or disable SmartScreen or enterprise policy.

## Install, reopen, roll back and uninstall

Run the trusted `windows\Manage-Trial.ps1` script from the source checkout,
on the Windows machine with the ZIP. The local script and its sibling
source files are a maintainer trial prerequisite. Use a PowerShell session
that allows these trusted local scripts. The shortcut uses a process-local
`RemoteSigned` policy; it cannot override organizational policy.

```powershell
.\windows\Manage-Trial.ps1 Install -Archive 'C:\Chronos Trials\trial-a.zip' -Sha256 '<trusted lowercase digest>' -AllowUnsignedTrial
.\windows\Manage-Trial.ps1 Status
```

Open `%LOCALAPPDATA%\Chronos DSP Trial\Chronos Studio.lnk`. Keep the console
open. Closing the browser alone leaves the studio running. Use Ctrl+C in
the owning console to ask it to shut down; a force-closed console may
interrupt work. Repeat the launch to reopen the verified local instance.
If another process owns the default port (41763), the launcher refuses
to open a browser. Use the installed `ChronosStudio.exe --port 41800` on a
known free port. `--no-browser` keeps the listener in the foreground;
`--check` exercises the native library and stops a new listener. The
server binds only to IPv4 loopback, checks the recorded instance before
opening the browser, and uses the same short-lived grant as the Unix
launcher. No grant or private key belongs in a support log.

For an upgrade, close Studio and install a different release ID with the
same command, pointing to the new archive and digest. The installer stages
and verifies the new payload before switching the active record. The prior
version stays on disk for rollback:

```powershell
.\windows\Manage-Trial.ps1 Rollback
.\windows\Manage-Trial.ps1 Uninstall
```

Uninstall leaves user data intact. Projects, scenes, and their recovery
files live under `%LOCALAPPDATA%\Chronos DSP Data`, outside the program
store. Keep that folder; transfer only project files, not private launcher
state. The program store and launcher data check their owners and ACLs.
This is not protection against other software running as your own user
or an administrator. Do not move installed program files into a shared
folder.

## Replay offline without a browser

`Status` prints the installed `ChronosRun.exe` path. The ZIP also permits
a portable, offline run from a trusted unpacked tree. In a directory with
spaces, for example:

```powershell
$run = 'C:\Chronos Trials\unpacked\bin\ChronosRun.exe'
$project = 'C:\Chronos Trials\unpacked\examples\open-field-wall.chronos.json'
& $run $project --variant baseline --receiver rx1 --tick 7 --output 'C:\Chronos Trials\baseline.json'
& $run $project --variant concrete-wall --receiver rx1 --tick 7 --output 'C:\Chronos Trials\wall.json'
$LASTEXITCODE
```

The CLI uses the same project decoder, native DSP and outputs as Unix.
On Windows, choose an existing output directory on local NTFS that your
account owns and that grants no access to other regular users. The same
requirement applies to the parent of a new sweep checkpoint directory.
For example, create a directory within your private Windows profile rather
than using a public or network folder. Success is 0. Invalid input is 2;
incompatible versions are 3; output errors are 4; runtime errors are 5;
cooperative cancellation is 130.
Windows shell signal delivery and preservation of checkpoints on Ctrl+C
are acceptance checks, not confirmed results.

## Preview support information

On a package built with the support entry point, Status prints the
`ChronosSupport.exe` path. Run `ChronosSupport.exe diagnostics` to preview the
redacted report. That entry point does not start Studio or create a support
file. Explicit support-file save is disabled in the Windows trial pending a
private ACL-preserving implementation. Run `ChronosSupport.exe verify-update
ARCHIVE MANIFEST SIGNATURE` to check a supplied candidate offline. This trial
has no distributor pin and rejects candidates with `no_trusted_update_key`.
The support call cannot activate an update and its native Windows behavior
still needs target verification.

Source-only verification on Debian used PowerShell 7.4.13 to parse the four
changed PowerShell scripts and Roslyn to compile the launcher C#. The ZIP
fixture accepted the expected package and rejected invalid digest, payload,
architecture and path records. Neither this check nor the built-in parsing
gate ran the Windows executable, P/Invoke calls, or native installer.


## Acceptance and release blockers

| Target | Evidence | Missing evidence |
| --- | --- | --- |
| Standard hosted Windows x64 VM | Native C# x64 launcher/storage compilation and NTFS ACL, file-identity and replacement checks passed. Official source pins, x64 MSVC and signed app-local CRT checks reached actual runner properties. See [the isolated crypto trial](WINDOWS-OTP-CRYPTO-BUILD-TRIAL.md). | Maintain GNU make on the approved toolchain and resolve the separately observed locked Mix dependency stage. Then verify actual packaged native private launch, wall replay, update and rollback. |
| Windows 11 x64, clean physical device | No physical device trial | Offline launch, real default browser, second launch, busy port, shutdown, cross-account privacy and clean install without developer tools. |
| Windows 11 x64, clean physical upgrade | No physical device trial | Distinct valid releases, known-good state after a corrupt update or interrupted install, rollback, program-only removal and retained project data. |
| Signed release | No signature or approved signing identity | Complete third-party notices, approved signer, signatures verified offline, publisher identity and trust pinned before activation, SmartScreen behavior on a clean download |
| macOS arm64 / Linux x64 | Separate trials | This document provides no platform qualification |

On the clean Windows machine, disconnect the network and run
`.\windows\Test-Release.ps1 -Release '<installed release dir>'`.
Run it again after an update and rollback. It must load actual native DSP,
bind the local listener, reproduce the wall pair at tick 7 as native, and
return exit 2 for invalid input. Save a generated project, make a newer
autosave, forcibly close the console, then reopen and recover. Compare the
selected frame and next ten ticks; compare cross-machine results using the
units and precision declarations, not a raw JSON hash. Test failed writes
to an unwritable location and repeated atomic overwrite on NTFS. Project
and sweep storage now use Windows ACL and link checks in place of POSIX
mode bits. The Windows helper checks actual file IDs before CLI overwrite
and publishes within the same NTFS directory without a copy fallback.
The hosted NTFS helper checks are not a full clean-device lifecycle. OTP flushes regular file
contents through FlushFileBuffers. Chronos requests write-through
publication, but does not promise a directory fsync equivalent or survival
of arbitrary power loss on Windows. Test resume after cancellation,
untrusted directory refusal and retention of the previous checkpoint.

Also attempt two launches, a reserved alternate port, and exit with both
Ctrl+C and window-close. Verify no remaining listener or Erlang process.
Check that downloading another project and starting a sweep uses your
private data directory. From a distinct standard account, verify that
opening those files is denied, not merely hidden. Keep only a redacted
support record: OS build, CPU architecture, app ID, whether the native
check passed, exact exit code and a minimal sanitized error. Do not include
local paths, browser grant URLs, keys, project content, or crash dumps.

## Do not distribute the stock-OTP trial

See the [exact Windows crypto audit and release gate](WINDOWS-CRYPTO-AUDIT.md)
for the stock DLL digests, both native components and the tested scope.

Read-only inspection of the checksum-pinned Windows OTP zip found
`OpenSSL 3.1.0 14 Mar 2023` in its x64 `crypto.dll`. The PE imports do
not include an external OpenSSL DLL, consistent with a statically linked
copy. This identifies a bundled-runtime concern, not an exploit or a
confirmed runtime binding; confirm the loaded version separately with
`crypto:info_lib()` on the actual Windows package. The
[OpenSSL support roadmap](https://www.openssl-library.org/roadmap/)
lists 3.1 as end-of-life since March 2025.

Keep the hosted fixture an isolated, unsigned engineering trial. Do
not distribute a Windows package until a maintained crypto dependency
is verified in the loaded runtime, the shipped notices/hash/dependency
inventory matches that package, and the normal Windows signing and
clean-install gates pass.
