# fake sshd test for server_run.py (Docker alpine, fake secrets, no real server)
# usage: powershell -ExecutionPolicy Bypass -File test_server_run.ps1     (needs: docker, py -3 + paramiko)
# ASCII only: Windows PowerShell 5.1 reads a BOM-less script as the ANSI code page.
$ErrorActionPreference = "Continue"
$root = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $MyInvocation.MyCommand.Path))
$run  = Join-Path $root "bin\server_run.py"
$hook = Join-Path $root "hooks\server_hooks.py"
$work = Join-Path $env:TEMP ("server-plugin-test-" + [guid]::NewGuid().ToString("N").Substring(0,8))
New-Item -ItemType Directory $work | Out-Null
$state = Join-Path $work "state"
$DEV = "devFake123"; $ROOT = "rootFake456"
$LEDGER = @"
# name`tgroup`thost`tport`tmode`tenv
t`thc3`t127.0.0.1`t2222`tsu`tdev
tdev`thc3`t127.0.0.1`t2222`tdev`tdev
tdeny`thc3`t127.0.0.1`t2222`tdeny`tdev
tleg`thc3`t127.0.0.1`t2222`tlegacy`tprod
t30003`thc3`t127.0.0.1`t30003`tsu`tprod
tpk`thc3`t127.0.0.1`t2223`tsu`tdev
"@
function NewSec($name, $files, $enc = "ascii") {
  $d = Join-Path $work $name; New-Item -ItemType Directory $d | Out-Null
  Set-Content "$d\servers.tsv" $LEDGER -Encoding ascii
  foreach ($k in $files.Keys) { Set-Content "$d\$k" $files[$k] -NoNewline -Encoding $enc }
  return $d
}
$sec  = NewSec "sec_ok"     @{ "server-develop.pw"=$DEV; "server-root.pw"=$ROOT }
$sec2 = NewSec "sec_baddev" @{ "server-develop.pw"="wrongDev"; "server-root.pw"=$ROOT }
$sec3 = NewSec "sec_badrt"  @{ "server-develop.pw"=$DEV; "server-root.pw"="wrongRoot" }
$sec4 = NewSec "sec_empty"  @{}
$sec6 = NewSec "sec_group"  @{ "server-develop-hc3.pw"=$DEV; "root@t.pw"=$ROOT; "server-root.pw"="wrongRoot" }
$sec7 = NewSec "sec_bom"    @{ "server-develop.pw"=$DEV; "server-root.pw"=$ROOT } "utf8"     # PS 5.1 utf8 = with BOM
$sec8 = NewSec "sec_utf16"  @{ "server-develop.pw"=$DEV; "server-root.pw"=$ROOT } "unicode"

function StartSshd($extra) {
  docker rm -f srvrun-sshd 2>$null | Out-Null
  docker run -d --name srvrun-sshd -p 127.0.0.1:2222:22 alpine:3.20 sh -c "apk add --no-cache openssh bash >/dev/null && ssh-keygen -A && adduser -D -s /bin/bash develop && echo 'develop:$DEV' | chpasswd && echo 'root:$ROOT' | chpasswd && chmod u+s /bin/busybox && $extra /usr/sbin/sshd -D -e -o PasswordAuthentication=yes -o PermitRootLogin=no" | Out-Null
  for($i=0;$i -lt 40;$i++){ if((docker exec srvrun-sshd sh -c "pgrep sshd" 2>$null)){break}; Start-Sleep 2 }
}
function ClearLock { foreach($f in "auth-lock","attempt","retry-allow"){ Remove-Item (Join-Path $state $f) -ErrorAction SilentlyContinue } }
function Failed { return (docker logs srvrun-sshd 2>&1 | Select-String "Failed password").Count }
# user prompt through the real UserPromptSubmit judge (records prompts.jsonl, handles "<name> again")
function Say($text) {
  # non-ASCII -> JSON unicode escape (backslash + u + 4 hex), so the pipe stays ASCII
  $esc = -join ($text.ToCharArray() | ForEach-Object { if ([int]$_ -gt 127) { '{0}u{1:x4}' -f [char]92, [int]$_ } else { $_ } })
  $env:SERVER_STATE_DIR = $state; $env:CLAUDE_CODE_SESSION_ATTENDED = "1"; $env:CLAUDE_CODE_ENTRYPOINT = "cli"
  $o = ('{"prompt":"' + $esc + '"}') | & py -3 $hook unlock 2>&1 | Out-String
  Remove-Item env:SERVER_STATE_DIR
  return $o
}

Set-Content "$work\s_ok.sh"    "echo WHO=`$(id -un)`necho HELLO" -Encoding ascii
Set-Content "$work\s_fail.sh"  "echo before`nexit 7" -Encoding ascii
Set-Content "$work\s_sleep.sh" "sleep 20" -Encoding ascii
Set-Content "$work\s_read.sh"  "read x`necho AFTER_READ" -Encoding ascii
Set-Content "$work\s_bad.sh"   "echo x > /tmp/leak`nnginx -T" -Encoding ascii
Set-Content "$work\s_dq.sh"    "V=`"`$(mktemp)`"" -Encoding ascii
Set-Content "$work\s_big.sh"   ("echo BIG_START`n" + (("# " + ("x" * 98) + "`n") * 850) + "echo BIG_END") -Encoding ascii
Set-Content "$work\s_cr.sh"    "echo a`r# ; echo b" -Encoding ascii -NoNewline
Set-Content "$work\s_huge.sh"  ("echo H`n" + (("# " + ("y" * 98) + "`n") * 3000)) -Encoding ascii

$results = @(); $alltext = ""
function T($name, $expectRc, $argList, $mustContain) {
  $out = & py -3 $run @argList --state-dir $state 2>&1 | ForEach-Object { "$_" } | Out-String   # ErrorRecord -> text only
  $rc = $LASTEXITCODE
  $script:alltext += $out
  $ok = ($rc -eq $expectRc) -and ((-not $mustContain) -or ($out -match [regex]::Escape($mustContain)))
  $script:results += [pscustomobject]@{ case=$name; expect=$expectRc; rc=$rc; pass=$ok; last=(($out.Trim() -split "`n")[-1]).Trim() }
  return $out
}
function Check($name, $cond, $detail) {
  $script:results += [pscustomobject]@{ case=$name; expect="-"; rc="-"; pass=[bool]$cond; last=$detail }
}
$APPROVAL = "test-approver yes"
$A = @("--approval", $APPROVAL)
function Mk($name, $script, $secdir) { return @($name, "$work\$script", "--secrets-dir", $secdir) + $A }

# --- refused before connect (no sshd needed)
T "24 usage-no-script"   14 @("t")                                  "USAGE" | Out-Null
T "24b usage-abbrev"     14 @("t", "$work\s_ok.sh", "--appr", "x")  "USAGE" | Out-Null
T "25 script-missing"    14 (Mk "t" "nope.sh" $sec)                 "SCRIPT UNREADABLE" | Out-Null
T "25b script-lone-cr"   14 (Mk "t" "s_cr.sh" $sec)                 "LONE CR" | Out-Null
$sec9 = Join-Path $work "sec_badport"; New-Item -ItemType Directory $sec9 | Out-Null
Set-Content "$sec9\servers.tsv" ("t`thc3`t127.0.0.1`t2222`tsu`tdev`nt95539`thc3`t127.0.0.1`t95539`tsu`tprod") -Encoding ascii
T "17b ledger-port-range" 13 (Mk "t" "s_ok.sh" $sec9)             "port" | Out-Null
T "17 unknown-name"      13 (Mk "nope"   "s_ok.sh" $sec)  "LEDGER UNKNOWN" | Out-Null
T "18 deny-mode"         13 (Mk "tdeny"  "s_ok.sh" $sec)  "LEDGER DENIED" | Out-Null
T "19 legacy-mode"       13 (Mk "tleg"   "s_ok.sh" $sec)  "LEGACY UNSUPPORTED" | Out-Null
T "20 port-30003"        13 (Mk "t30003" "s_ok.sh" $sec)  "LEDGER DENIED" | Out-Null
T "15 forbidden-script"  11 (Mk "t"      "s_bad.sh" $sec) "FORBIDDEN" | Out-Null
T "15b forbidden-dq"     11 (Mk "t"      "s_dq.sh" $sec)  "mktemp" | Out-Null
T "16 approval-missing"  12 @("t", "$work\s_ok.sh", "--secrets-dir", $sec) "APPROVAL MISSING" | Out-Null
T "22 approval-not-said" 12 (Mk "t" "s_ok.sh" $sec)       "APPROVAL NOT FOUND" | Out-Null
Say $APPROVAL | Out-Null
T "23 approval-short"    12 @("t", "$work\s_ok.sh", "--secrets-dir", $sec, "--approval", "yes") "APPROVAL NOT FOUND" | Out-Null
Say "t nginx check please" | Out-Null
T "23b approval-no-yes"  12 @("t", "$work\s_ok.sh", "--secrets-dir", $sec, "--approval", "t nginx check") "APPROVAL NOT A YES" | Out-Null
# approval said before the script was (re)written = request or old approval -> 12
Say "late check ok go yes" | Out-Null
Start-Sleep -Milliseconds 300
Set-Content "$work\s_late.sh" "echo LATE" -Encoding ascii
T "23c approval-before-script" 12 @("t", "$work\s_late.sh", "--secrets-dir", $sec, "--approval", "late check ok go yes") "APPROVAL BEFORE SCRIPT" | Out-Null
Say "ok but stop t" | Out-Null
T "23d approval-negation" 12 @("t", "$work\s_ok.sh", "--secrets-dir", $sec, "--approval", "ok but stop t") "APPROVAL NOT A YES" | Out-Null
# a dead "attempt" marker (owner gone) blocks everything until "<name> again"; the again-run clears retry even if it stops early
New-Item -ItemType Directory $state -Force | Out-Null
Set-Content (Join-Path $state "attempt") "t`t99999`tx" -Encoding ascii
T "32 attempt-dead"      10 (Mk "tdev" "s_ok.sh" $sec)  "AUTH INTERRUPTED t" | Out-Null
Say ("t " + [char]0xB2E4 + [char]0xC2DC) | Out-Null
Check "32b dead-cleared" ((-not (Test-Path (Join-Path $state "attempt"))) -and (Test-Path (Join-Path $state "retry-allow"))) ""
T "32c retry-run-stops"   9 (Mk "t" "s_ok.sh" $sec4)    "SECRET MISSING" | Out-Null
Check "32d retry-used" (-not (Test-Path (Join-Path $state "retry-allow"))) ""
T "05b huge-refused"      8 (Mk "t" "s_huge.sh" $sec)     "PAYLOAD TOO LARGE" | Out-Null
T "08 secret-missing"     9 (Mk "t" "s_ok.sh" $sec4)      "SECRET MISSING" | Out-Null
T "27 secret-utf16"       9 (Mk "t" "s_ok.sh" $sec8)      "SECRET BAD" | Out-Null

# --- develop .bashrc prints a line ending with "password:" before su prompt
StartSshd "echo 'echo please change your password:' >> /home/develop/.bashrc &&"
$o = T "10 unknown-hostkey"   6 (Mk "t" "s_ok.sh" $sec) "HOSTKEY UNKNOWN"
$fp = [regex]::Match($o, "SHA256:[A-Za-z0-9+/]+").Value
T "11 wrong-fp"           6 ((Mk "t" "s_ok.sh" $sec) + @("--trust-fp","SHA256:AAAAwrong")) "HOSTKEY UNKNOWN" | Out-Null
T "11b fp-not-said"      12 ((Mk "t" "s_ok.sh" $sec) + @("--trust-fp",$fp)) "TRUST NOT CONFIRMED" | Out-Null
Say ("fingerprint ok " + $fp) | Out-Null
T "01 ok-trust-fp"        0 ((Mk "t" "s_ok.sh" $sec) + @("--trust-fp",$fp)) "WHO=root" | Out-Null
T "01b ok-known+banner"   0 (Mk "t" "s_ok.sh" $sec)    "### RC 0" | Out-Null
T "07 dev-mode"           0 (Mk "tdev" "s_ok.sh" $sec) "WHO=develop" | Out-Null
foreach($d in $sec2,$sec3,$sec6,$sec7){ Copy-Item "$sec\server_known_hosts" $d }
T "21 group+per-server"   0 (Mk "t" "s_ok.sh" $sec6)   "WHO=root" | Out-Null
T "26 secret-bom"         0 (Mk "t" "s_ok.sh" $sec7)   "WHO=root" | Out-Null

# parallel race: two runs with a wrong develop password -> exactly one password attempt reaches sshd
$r0 = Failed
$pa = @("-3", "`"$run`"", "t", "`"$work\s_ok.sh`"", "--secrets-dir", "`"$sec2`"", "--state-dir", "`"$state`"", "--approval", "`"$APPROVAL`"")
$p1 = Start-Process py -ArgumentList $pa -PassThru -NoNewWindow -RedirectStandardError "$work\race1.err" -RedirectStandardOutput "$work\race1.out"
$p2 = Start-Process py -ArgumentList $pa -PassThru -NoNewWindow -RedirectStandardError "$work\race2.err" -RedirectStandardOutput "$work\race2.out"
$null = $p1.Handle; $null = $p2.Handle   # PS 5.1: ExitCode stays null unless the handle was opened
$p1.WaitForExit(); $p2.WaitForExit()
$rcs = @($p1.ExitCode, $p2.ExitCode) | Sort-Object
$r1 = Failed
Check "28 race-one-attempt" (($r1 - $r0) -eq 1 -and $rcs[0] -eq 2 -and $rcs[1] -eq 10) "rcs=$($rcs -join ',') failed=$($r1 - $r0)"
$alltext += (Get-Content "$work\race1.err","$work\race2.err" -Raw) -join ""

# "<name> again" flow: only that name, once
$u = Say ("t " + [char]0xB2E4 + [char]0xC2DC)   # "t" + Korean "again"
Check "29 unlock-by-phrase" ((-not (Test-Path (Join-Path $state "auth-lock"))) -and ((Get-Content (Join-Path $state "retry-allow")) -match "^t`t")) $u.Trim()
T "29b retry-other-name" 10 (Mk "tdev" "s_ok.sh" $sec) "RETRY ONLY t" | Out-Null
T "29c retry-that-name"   0 (Mk "t" "s_ok.sh" $sec)    "WHO=root" | Out-Null
Check "29d retry-cleared" (-not (Test-Path (Join-Path $state "retry-allow"))) ""
ClearLock

$fb = Failed
T "02 bad-develop-pw"     2 (Mk "t" "s_ok.sh" $sec2)   "SSH AUTH FAIL" | Out-Null
$fa = Failed
T "02b locked-after-ssh" 10 (Mk "t" "s_ok.sh" $sec)    "AUTH LOCKED t SSH" | Out-Null
$fc = Failed
ClearLock
T "03 bad-root-pw"        3 (Mk "t" "s_ok.sh" $sec3)   "SU AUTH FAIL" | Out-Null
T "03b locked-after-su"  10 (Mk "tdev" "s_ok.sh" $sec) "AUTH LOCKED t SU" | Out-Null
ClearLock
T "04 remote-rc7"         1 (Mk "t" "s_fail.sh" $sec)  "### RC 7" | Out-Null
T "05 big-85KB"           0 (Mk "t" "s_big.sh" $sec)   "BIG_END" | Out-Null
T "09 timeout"            4 ((Mk "t" "s_sleep.sh" $sec) + @("--timeout","8")) "TIMEOUT" | Out-Null
T "12 stdin-read-no-eat"  0 (Mk "t" "s_read.sh" $sec)  "AFTER_READ" | Out-Null
$tmpFiles = docker exec srvrun-sshd sh -c "ls -A /tmp | wc -l"

# su prompt that looks like a password-change prompt -> root password is not sent, no lock
# develop login shell -> wrapper that prints "(current) UNIX password: " first (base64: avoids PS 5.1 native quoting)
$chg = "cHJpbnRmICcjIS9iaW4vYmFzaFxucHJpbnRmICIoY3VycmVudCkgVU5JWCBwYXNzd29yZDogIlxuZXhlYyAvYmluL2Jhc2ggIiRAIlxuJyA+IC91c3IvbG9jYWwvYmluL3B3c2hlbGwgJiYgY2htb2QgK3ggL3Vzci9sb2NhbC9iaW4vcHdzaGVsbCAmJiBzZWQgLWkgInMjOi9iaW4vYmFzaFwkIzovdXNyL2xvY2FsL2Jpbi9wd3NoZWxsIyIgL2V0Yy9wYXNzd2Q="
docker exec srvrun-sshd sh -c "echo $chg | base64 -d | sh" | Out-Null
T "30 change-prompt"      7 (Mk "t" "s_ok.sh" $sec)    "PASSWORD CHANGE PROMPT" | Out-Null
Check "30b no-lock" (-not (Test-Path (Join-Path $state "auth-lock"))) ""
ClearLock

# --- new container = new host key; root login profile exits early
StartSshd "echo 'exit 0' > /root/.profile &&"
T "14 hostkey-changed"    6 (Mk "t" "s_ok.sh" $sec) "HOSTKEY CHANGED" | Out-Null
$sec5 = NewSec "sec_ok2" @{ "server-develop.pw"=$DEV; "server-root.pw"=$ROOT }
$o2 = & py -3 $run @(Mk "t" "s_ok.sh" $sec5) --state-dir $state 2>&1 | Out-String
$fp2 = [regex]::Match($o2, "SHA256:[A-Za-z0-9+/]+").Value
Say $fp2 | Out-Null
T "13 su-ok-no-begin"     7 ((Mk "t" "s_ok.sh" $sec5) + @("--trust-fp",$fp2)) "NO BEGIN after su" | Out-Null
T "13b locked-no-begin"  10 (Mk "t" "s_ok.sh" $sec5) "AUTH LOCKED t SU?" | Out-Null
ClearLock
docker rm -f srvrun-sshd | Out-Null

# --- server without password auth: the password must not be sent at all (auth_none first)
docker rm -f srvrun-sshd-pk 2>$null | Out-Null
docker run -d --name srvrun-sshd-pk -p 127.0.0.1:2223:22 alpine:3.20 sh -c "apk add --no-cache openssh bash >/dev/null && ssh-keygen -A && adduser -D -s /bin/bash develop && echo 'develop:$DEV' | chpasswd && /usr/sbin/sshd -D -e -o LogLevel=DEBUG1 -o PasswordAuthentication=no -o KbdInteractiveAuthentication=no" | Out-Null
for($i=0;$i -lt 40;$i++){ if((docker exec srvrun-sshd-pk sh -c "pgrep sshd" 2>$null)){break}; Start-Sleep 2 }
$o3 = & py -3 $run @(Mk "tpk" "s_ok.sh" $sec) --state-dir $state 2>&1 | Out-String
$fp3 = [regex]::Match($o3, "SHA256:[A-Za-z0-9+/]+").Value
Say $fp3 | Out-Null
T "31 auth-method-pubkey" 5 ((Mk "tpk" "s_ok.sh" $sec) + @("--trust-fp",$fp3)) "AUTH METHOD" | Out-Null
# sshd debug1 logs "userauth-request ... method <m>" per attempt: none must appear (control), password must not
$pkLog = docker logs srvrun-sshd-pk 2>&1 | Out-String
$pkNone = ([regex]::Matches($pkLog, "method none")).Count
$pkPw = ([regex]::Matches($pkLog, "method password")).Count
Check "31b no-password-sent" ($pkNone -ge 1 -and $pkPw -eq 0 -and -not (Test-Path (Join-Path $state "auth-lock"))) "none=$pkNone password=$pkPw"
docker rm -f srvrun-sshd-pk | Out-Null

$log = Get-Content (Join-Path $state "run-log.tsv") -Raw
$prompts = Get-Content (Join-Path $state "prompts.jsonl") -Raw
$results | Format-Table -AutoSize | Out-String -Width 220
"failed-password-attempts(02): $($fa - $fb) (expect 1) / while-locked: $($fc - $fa) (expect 0)"
"secret-leak: " + (($alltext + $log + $prompts) -match "$DEV|$ROOT|wrongDev|wrongRoot")
"ip-in-run-log: " + ($log -match "127\.0\.0\.1")
"run-log-lines: " + (($log.Trim() -split "`n").Count)
"attempt-left: " + (Test-Path (Join-Path $state "attempt"))
"server-tmp-files: $tmpFiles"
"PASS $(@($results | Where-Object pass).Count)/$($results.Count)"
Remove-Item -Recurse -Force $work
