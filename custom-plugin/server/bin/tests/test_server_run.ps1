# fake sshd test for server_run.py (Docker alpine, fake secrets, no real server)
# usage: powershell -File test_server_run.ps1     (needs: docker, py -3 + paramiko)
$ErrorActionPreference = "Continue"
$run  = Join-Path (Split-Path -Parent (Split-Path -Parent $MyInvocation.MyCommand.Path)) "server_run.py"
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
"@
function NewSec($name, $files) {
  $d = Join-Path $work $name; New-Item -ItemType Directory $d | Out-Null
  Set-Content "$d\servers.tsv" $LEDGER -Encoding ascii
  foreach ($k in $files.Keys) { Set-Content "$d\$k" $files[$k] -NoNewline -Encoding ascii }
  return $d
}
$sec  = NewSec "sec_ok"     @{ "server-develop.pw"=$DEV; "server-root.pw"=$ROOT }
$sec2 = NewSec "sec_baddev" @{ "server-develop.pw"="wrongDev"; "server-root.pw"=$ROOT }
$sec3 = NewSec "sec_badrt"  @{ "server-develop.pw"=$DEV; "server-root.pw"="wrongRoot" }
$sec4 = NewSec "sec_empty"  @{}
$sec6 = NewSec "sec_group"  @{ "server-develop-hc3.pw"=$DEV; "root@t.pw"=$ROOT; "server-root.pw"="wrongRoot" }

function StartSshd($extra) {
  docker rm -f srvrun-sshd 2>$null | Out-Null
  docker run -d --name srvrun-sshd -p 127.0.0.1:2222:22 alpine:3.20 sh -c "apk add --no-cache openssh bash >/dev/null && ssh-keygen -A && adduser -D -s /bin/bash develop && echo 'develop:$DEV' | chpasswd && echo 'root:$ROOT' | chpasswd && chmod u+s /bin/busybox && $extra /usr/sbin/sshd -D -e -o PasswordAuthentication=yes -o PermitRootLogin=no" | Out-Null
  for($i=0;$i -lt 40;$i++){ if((docker exec srvrun-sshd sh -c "pgrep sshd" 2>$null)){break}; Start-Sleep 2 }
}
function ClearLock { Remove-Item (Join-Path $state "auth-lock") -ErrorAction SilentlyContinue }

Set-Content "$work\s_ok.sh"    "echo WHO=`$(id -un)`necho HELLO" -Encoding ascii
Set-Content "$work\s_fail.sh"  "echo before`nexit 7" -Encoding ascii
Set-Content "$work\s_sleep.sh" "sleep 20" -Encoding ascii
Set-Content "$work\s_read.sh"  "read x`necho AFTER_READ" -Encoding ascii
Set-Content "$work\s_bad.sh"   "echo x > /tmp/leak`nnginx -T" -Encoding ascii
Set-Content "$work\s_big.sh"   ("echo BIG_START`n" + (("# " + ("x" * 98) + "`n") * 850) + "echo BIG_END") -Encoding ascii
Set-Content "$work\s_huge.sh"  ("echo H`n" + (("# " + ("y" * 98) + "`n") * 3000)) -Encoding ascii

$results = @(); $alltext = ""
function T($name, $expectRc, $argList, $mustContain) {
  $out = & py -3 $run @argList --state-dir $state 2>&1 | Out-String
  $rc = $LASTEXITCODE
  $script:alltext += $out
  $ok = ($rc -eq $expectRc) -and ((-not $mustContain) -or ($out -match [regex]::Escape($mustContain)))
  $script:results += [pscustomobject]@{ case=$name; expect=$expectRc; rc=$rc; pass=$ok; last=(($out.Trim() -split "`n")[-1]).Trim() }
  return $out
}
$A = @("--approval", "test-approver yes")
function Mk($name, $script, $secdir) { return @($name, "$work\$script", "--secrets-dir", $secdir) + $A }

# --- refused before connect (no sshd needed)
T "17 unknown-name"      13 (Mk "nope"   "s_ok.sh" $sec)  "LEDGER UNKNOWN" | Out-Null
T "18 deny-mode"         13 (Mk "tdeny"  "s_ok.sh" $sec)  "LEDGER DENIED" | Out-Null
T "19 legacy-mode"       13 (Mk "tleg"   "s_ok.sh" $sec)  "LEGACY UNSUPPORTED" | Out-Null
T "20 port-30003"        13 (Mk "t30003" "s_ok.sh" $sec)  "LEDGER DENIED" | Out-Null
T "15 forbidden-script"  11 (Mk "t"      "s_bad.sh" $sec) "FORBIDDEN" | Out-Null
T "16 approval-missing"  12 @("t", "$work\s_ok.sh", "--secrets-dir", $sec) "APPROVAL MISSING" | Out-Null
T "05b huge-refused"      8 (Mk "t" "s_huge.sh" $sec)     "PAYLOAD TOO LARGE" | Out-Null
T "08 secret-missing"     9 (Mk "t" "s_ok.sh" $sec4)      "SECRET MISSING" | Out-Null

# --- develop .bashrc prints a line ending with "password:" before su prompt
StartSshd "echo 'echo please change your password:' >> /home/develop/.bashrc &&"
$o = T "10 unknown-hostkey"   6 (Mk "t" "s_ok.sh" $sec) "HOSTKEY UNKNOWN"
$fp = [regex]::Match($o, "SHA256:[A-Za-z0-9+/]+").Value
T "11 wrong-fp"           6 ((Mk "t" "s_ok.sh" $sec) + @("--trust-fp","SHA256:AAAAwrong")) "HOSTKEY UNKNOWN" | Out-Null
T "01 ok-trust-fp"        0 ((Mk "t" "s_ok.sh" $sec) + @("--trust-fp",$fp)) "WHO=root" | Out-Null
T "01b ok-known+banner"   0 (Mk "t" "s_ok.sh" $sec)    "### RC 0" | Out-Null
T "07 dev-mode"           0 (Mk "tdev" "s_ok.sh" $sec) "WHO=develop" | Out-Null
foreach($d in $sec2,$sec3,$sec6){ Copy-Item "$sec\server_known_hosts" $d }
T "21 group+per-server"   0 (Mk "t" "s_ok.sh" $sec6)   "WHO=root" | Out-Null
$fb = (docker logs srvrun-sshd 2>&1 | Select-String "Failed password").Count
T "02 bad-develop-pw"     2 (Mk "t" "s_ok.sh" $sec2)   "SSH AUTH FAIL" | Out-Null
$fa = (docker logs srvrun-sshd 2>&1 | Select-String "Failed password").Count
T "02b locked-after-ssh" 10 (Mk "t" "s_ok.sh" $sec)    "AUTH LOCKED t SSH" | Out-Null
$fc = (docker logs srvrun-sshd 2>&1 | Select-String "Failed password").Count
ClearLock
T "03 bad-root-pw"        3 (Mk "t" "s_ok.sh" $sec3)   "SU AUTH FAIL" | Out-Null
T "03b locked-after-su"  10 (Mk "tdev" "s_ok.sh" $sec) "AUTH LOCKED t SU" | Out-Null
ClearLock
T "04 remote-rc7"         1 (Mk "t" "s_fail.sh" $sec)  "### RC 7" | Out-Null
T "05 big-85KB"           0 (Mk "t" "s_big.sh" $sec)   "BIG_END" | Out-Null
T "09 timeout"            4 ((Mk "t" "s_sleep.sh" $sec) + @("--timeout","5")) "TIMEOUT" | Out-Null
T "12 stdin-read-no-eat"  0 (Mk "t" "s_read.sh" $sec)  "AFTER_READ" | Out-Null
$tmpFiles = docker exec srvrun-sshd sh -c "ls -A /tmp | wc -l"

# --- new container = new host key; root login profile exits early
StartSshd "echo 'exit 0' > /root/.profile &&"
T "14 hostkey-changed"    6 (Mk "t" "s_ok.sh" $sec) "HOSTKEY CHANGED" | Out-Null
$sec5 = NewSec "sec_ok2" @{ "server-develop.pw"=$DEV; "server-root.pw"=$ROOT }
$o2 = & py -3 $run @(Mk "t" "s_ok.sh" $sec5) --state-dir $state 2>&1 | Out-String
$fp2 = [regex]::Match($o2, "SHA256:[A-Za-z0-9+/]+").Value
T "13 su-ok-no-begin"     7 ((Mk "t" "s_ok.sh" $sec5) + @("--trust-fp",$fp2)) "NO BEGIN" | Out-Null
docker rm -f srvrun-sshd | Out-Null

$log = Get-Content (Join-Path $state "run-log.tsv") -Raw
$results | Format-Table -AutoSize | Out-String -Width 200
"failed-password-attempts(02): $($fa - $fb) (expect 1) / while-locked: $($fc - $fa) (expect 0)"
"secret-leak: " + (($alltext + $log) -match "$DEV|$ROOT|wrongDev|wrongRoot")
"ip-in-run-log: " + ($log -match "127\.0\.0\.1")
"run-log-lines: " + (($log.Trim() -split "`n").Count)
"server-tmp-files: $tmpFiles"
"PASS $(@($results | Where-Object pass).Count)/$($results.Count)"
Remove-Item -Recurse -Force $work
